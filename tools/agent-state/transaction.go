package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"sort"
	"strings"
)

type stateBefore struct {
	path     string
	mode     fs.FileMode
	data     []byte
	exists   bool
	created  fs.FileInfo
	preserve bool
}

var renameStatePath = os.Rename

type bundleMove struct {
	Bundle string `json:"bundle"`
	Trash  string `json:"trash"`
	Tree   string `json:"tree_sha256"`
}

func bundleMovePath(cfg config) string {
	return filepath.Join(registryPath(cfg), "bundle-move.json")
}

// The registry lock permits only one pending replacement. Leave its record
// intact if the original cannot be moved back immediately.
func (tx *stateTransaction) replaceBundle(idx registryIndex, bundle, trash, stage, tree string) error {
	record := bundleMovePath(tx.cfg)
	if err := writeJSONAtomic(record, bundleMove{bundle, trash, tree}, 0o600); err != nil {
		return err
	}
	if len(protectionCheck(tx.cfg, idx, bundle)) != 0 {
		return errors.Join(errArchiveBlocked, os.Remove(record))
	}
	if err := renameStatePath(bundle, trash); err != nil {
		return errors.Join(err, os.Remove(record))
	}
	if err := renameStatePath(stage, bundle); err != nil {
		if restoreErr := renameStatePath(trash, bundle); restoreErr != nil {
			return errors.Join(err, restoreErr)
		}
		return errors.Join(err, os.Remove(record))
	}
	tx.commit()
	return os.Remove(record)
}

// Only the gap between the two renames needs repair. Before the move or
// after publication, the canonical directory already holds a complete bundle.
func recoverBundle(cfg config) error {
	record := bundleMovePath(cfg)
	info, err := os.Lstat(record)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil || !info.Mode().IsRegular() {
		return errors.New("unsafe bundle move record")
	}
	var move bundleMove
	if err := readJSONFile(record, &move); err != nil {
		return err
	}
	if err := validateExistingPath(cfg.Root, move.Bundle); err != nil {
		return err
	}
	if err := validateExistingPath(cfg.Root, move.Trash); err != nil {
		return err
	}
	if filepath.Dir(move.Trash) != rootPath(cfg, "_registry", "trash") || inside(registryPath(cfg), move.Bundle) {
		return errors.New("invalid bundle move paths")
	}
	if _, err := os.Lstat(move.Bundle); errors.Is(err, os.ErrNotExist) {
		m, err := readManifest(move.Trash)
		name := filepath.Base(move.Trash)
		if err != nil || (name != "archive-"+m.ID && !strings.HasPrefix(name, "restore-"+m.ID+"-")) {
			return errors.New("invalid bundle in trash")
		}
		tree, err := treeFingerprint(move.Trash)
		if err != nil || tree != move.Tree {
			return errors.New("bundle changed in trash")
		}
		if err := renameStatePath(move.Trash, move.Bundle); err != nil {
			return err
		}
	} else if err != nil {
		return err
	} else if _, err := readManifest(move.Bundle); err != nil {
		return err
	}
	return os.Remove(record)
}

// Journal only the paths owned by this mutation. Existing payload directories
// are moved back by the caller; new scaffolding is removed deepest first.
type stateTransaction struct {
	cfg       config
	before    []stateBefore
	seen      map[string]bool
	committed bool
}

func beginStateMutation(cfg config) (*stateTransaction, error) {
	return &stateTransaction{cfg: cfg, seen: map[string]bool{}}, nil
}

func (tx *stateTransaction) track(path string) error {
	if tx.seen[path] {
		return nil
	}
	if inside(tx.cfg.Root, path) {
		if err := validateExistingPath(tx.cfg.Root, path); err != nil {
			return err
		}
	} else if !inside(path, tx.cfg.Root) {
		return errors.New("transaction path is outside state root")
	}
	b := stateBefore{path: path}
	info, err := os.Lstat(path)
	if err == nil {
		b.exists = true
		b.mode = info.Mode()
		if info.Mode().IsRegular() {
			b.data, err = readStateFile(path)
		} else if !info.IsDir() {
			return errors.New("transaction path is not regular")
		}
	} else if errors.Is(err, os.ErrNotExist) {
		err = nil
	}
	if err != nil {
		return err
	}
	tx.before = append(tx.before, b)
	tx.seen[path] = true
	return nil
}

func (tx *stateTransaction) mkdir(path string) error {
	if err := validateExistingPath(tx.cfg.Root, path); err != nil {
		return err
	}
	var missing []string
	for p := path; ; p = filepath.Dir(p) {
		info, err := os.Lstat(p)
		if err == nil {
			if !info.IsDir() || info.Mode()&fs.ModeSymlink != 0 {
				return errors.New("directory path is unsafe")
			}
			break
		}
		if !errors.Is(err, os.ErrNotExist) {
			return err
		}
		missing = append(missing, p)
	}
	for i := len(missing) - 1; i >= 0; i-- {
		if err := tx.track(missing[i]); err != nil {
			return err
		}
	}
	return mkdirState(tx.cfg.Root, path)
}

func withIndexTransaction(cfg config, stderr io.Writer, fn func(*registryIndex, *stateTransaction) int) int {
	return withIndexLock(cfg, func(idx *registryIndex) int {
		return withStateTransaction(cfg, stderr, func(tx *stateTransaction) int { return fn(idx, tx) })
	})
}

func withStateTransaction(cfg config, stderr io.Writer, fn func(*stateTransaction) int) (code int) {
	tx, _ := beginStateMutation(cfg)
	defer func() {
		if code == exitOK {
			tx.commit()
			return
		}
		if err := tx.rollback(); err != nil {
			fmt.Fprintln(stderr, "agent-state: rollback failed")
			code = exitEnv
		}
	}()
	return fn(tx)
}

func (tx *stateTransaction) saveIndex(idx registryIndex) error {
	if err := tx.track(indexPath(tx.cfg)); err != nil {
		return err
	}
	if err := tx.mkdir(registryPath(tx.cfg)); err != nil {
		return err
	}
	return saveIndex(tx.cfg, idx)
}

// Create-only writes join the journal only after publication succeeds. In
// particular, EEXIST must never make a concurrent writer's file ours to remove.
func (tx *stateTransaction) createJSON(path string, value any, mode fs.FileMode) error {
	if tx.seen[path] {
		return errors.New("create-only path is already journaled")
	}
	data, err := json.MarshalIndent(value, "", "  ")
	if err != nil {
		return err
	}
	if err := tx.mkdir(filepath.Dir(path)); err != nil {
		return err
	}
	info, err := createStateBytes(path, append(data, '\n'), mode)
	if info != nil {
		tx.before = append(tx.before, stateBefore{path: path, created: info})
		tx.seen[path] = true
	} else if errors.Is(err, os.ErrExist) {
		tx.preserveAncestors(path)
	}
	return err
}

func (tx *stateTransaction) preserveAncestors(path string) {
	for i := range tx.before {
		b := &tx.before[i]
		if !b.exists && b.created == nil && b.path != path && inside(b.path, path) {
			b.preserve = true
		}
	}
}

func (tx *stateTransaction) commit() { tx.committed = true }
func (tx *stateTransaction) rollback() error {
	if tx.committed {
		return nil
	}
	var errs []error
	sort.SliceStable(tx.before, func(i, j int) bool { return len(tx.before[i].path) > len(tx.before[j].path) })
	for _, b := range tx.before {
		if b.preserve {
			continue
		}
		var err error
		if b.created != nil {
			var current fs.FileInfo
			current, err = os.Lstat(b.path)
			if err == nil {
				if !os.SameFile(b.created, current) {
					tx.preserveAncestors(b.path)
					continue
				}
				err = os.Remove(b.path)
			}
			if errors.Is(err, os.ErrNotExist) {
				err = nil
			}
		} else if !b.exists {
			err = os.Remove(b.path)
			if errors.Is(err, os.ErrNotExist) {
				err = nil
			}
		} else if b.mode.IsRegular() {
			current, readErr := readStateFile(b.path)
			info, statErr := os.Stat(b.path)
			if readErr != nil || statErr != nil || info.Mode().Perm() != b.mode.Perm() || !bytes.Equal(current, b.data) {
				err = writeBytesAtomic(b.path, b.data, b.mode.Perm())
			}
		}
		if err != nil {
			errs = append(errs, err)
		}
	}
	tx.committed = true
	return errors.Join(errs...)
}
