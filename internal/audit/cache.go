package audit

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"github.com/moabualruz/rice-agent/internal/manifest"
	"github.com/moabualruz/rice-agent/internal/paths"
)

const cacheSchemaVersion = 1

// cachedFile stores per-file classified counts, tool names and session metadata.
// It never stores command text, arguments, outputs or secrets.
type cachedFile struct {
	Version       int           `json:"v"`
	ConfigHash    string        `json:"cfg"`
	Path          string        `json:"path"`
	Size          int64         `json:"size"`
	MtimeUnixNano int64         `json:"mtime_ns"`
	Session       string        `json:"session"`
	Harness       string        `json:"harness"`
	Events        []cachedEvent `json:"events,omitempty"`
}

type cachedEvent struct {
	ID           string        `json:"id,omitempty"`
	At           *time.Time    `json:"at,omitempty"`
	Host         string        `json:"h,omitempty"`
	Mutated      bool          `json:"m,omitempty"`
	IsBash       bool          `json:"b,omitempty"`
	CmdUsage     commandCounts `json:"u,omitempty"`
	IsFind       bool          `json:"f,omitempty"`
	IsMerge      bool          `json:"mg,omitempty"`
	IsLifecycle  bool          `json:"lc,omitempty"`
	IsHostRun    bool          `json:"hr,omitempty"`
	SSHHosts     []string      `json:"sh,omitempty"`
	IsBaoLogin   bool          `json:"bl,omitempty"`
	IsBaoRun     bool          `json:"br,omitempty"`
	InvokedTools []string      `json:"it,omitempty"`
	InlineTools  []string      `json:"il,omitempty"`
	OKTools      []string      `json:"ok,omitempty"`
}

type transcriptCache struct {
	dir        string
	configHash string
	hits       int
	misses     int
}

func newTranscriptCache(stateDir string, tools []*manifest.Tool, hosts map[string]paths.Host, localHost string) *transcriptCache {
	if stateDir == "" {
		return nil
	}
	return &transcriptCache{
		dir:        filepath.Join(stateDir, "audit-cache"),
		configHash: computeCacheConfigHash(tools, hosts, localHost),
	}
}

func computeCacheConfigHash(tools []*manifest.Tool, hosts map[string]paths.Host, localHost string) string {
	h := sha256.New()
	fmt.Fprintf(h, "v=%d\nlocalHost=%s\n", cacheSchemaVersion, localHost)

	sortedTools := make([]*manifest.Tool, len(tools))
	copy(sortedTools, tools)
	sort.Slice(sortedTools, func(i, j int) bool {
		return sortedTools[i].Name < sortedTools[j].Name
	})
	for _, t := range sortedTools {
		fmt.Fprintf(h, "tool=%s\n", t.Name)
		for _, p := range t.Replaces {
			fmt.Fprintf(h, "replaces=%s\n", p)
		}
	}

	hostNames := make([]string, 0, len(hosts))
	for name := range hosts {
		hostNames = append(hostNames, name)
	}
	sort.Strings(hostNames)
	for _, name := range hostNames {
		fmt.Fprintf(h, "host=%s:%s\n", name, hosts[name].SSH)
	}
	return hex.EncodeToString(h.Sum(nil))
}

func cacheKey(path string) string {
	sum := sha256.Sum256([]byte(path))
	return hex.EncodeToString(sum[:])
}

func (tc *transcriptCache) entryPath(path string) string {
	return filepath.Join(tc.dir, cacheKey(path)+".json")
}

func (tc *transcriptCache) load(t transcript) (*cachedFile, bool) {
	if tc == nil {
		return nil, false
	}
	raw, err := os.ReadFile(tc.entryPath(t.path))
	if err != nil {
		return nil, false
	}
	var cf cachedFile
	if err := json.Unmarshal(raw, &cf); err != nil {
		return nil, false
	}
	if cf.Version != cacheSchemaVersion ||
		cf.ConfigHash != tc.configHash ||
		cf.Path != t.path ||
		cf.Size != t.size ||
		cf.MtimeUnixNano != t.mtime.UnixNano() {
		return nil, false
	}
	return &cf, true
}

func (tc *transcriptCache) save(cf *cachedFile) {
	if tc == nil || cf == nil {
		return
	}
	if err := os.MkdirAll(tc.dir, 0o700); err != nil {
		return
	}
	raw, err := json.Marshal(cf)
	if err != nil {
		return
	}
	tmp, err := os.CreateTemp(tc.dir, ".tmp-*.json")
	if err != nil {
		return
	}
	tmpName := tmp.Name()
	ok := false
	defer func() {
		if !ok {
			_ = os.Remove(tmpName)
		}
	}()
	if _, err := tmp.Write(raw); err != nil {
		_ = tmp.Close()
		return
	}
	if err := tmp.Chmod(0o600); err != nil {
		_ = tmp.Close()
		return
	}
	if err := tmp.Close(); err != nil {
		return
	}
	if err := os.Rename(tmpName, tc.entryPath(cf.Path)); err != nil {
		return
	}
	ok = true
}

// prune removes cache files whose source transcript no longer exists on disk.
func (tc *transcriptCache) prune(activeKeys map[string]bool) {
	if tc == nil {
		return
	}
	entries, err := os.ReadDir(tc.dir)
	if err != nil {
		return
	}
	for _, e := range entries {
		if e.IsDir() || !strings.HasSuffix(e.Name(), ".json") || strings.HasPrefix(e.Name(), ".tmp-") {
			continue
		}
		key := strings.TrimSuffix(e.Name(), ".json")
		if activeKeys[key] {
			continue
		}
		full := filepath.Join(tc.dir, e.Name())
		raw, err := os.ReadFile(full)
		if err != nil {
			continue
		}
		var header struct {
			Path string `json:"path"`
		}
		if json.Unmarshal(raw, &header) != nil || header.Path == "" {
			_ = os.Remove(full)
			continue
		}
		if _, err := os.Stat(header.Path); errors.Is(err, os.ErrNotExist) {
			_ = os.Remove(full)
		}
	}
}

// scanAndClassify reads one transcript file in full (independent of cutoff) and returns its
// redacted, classified events ready to be cached and replayed for any window.
func scanAndClassify(f transcript, c *collector, localHost string) (*cachedFile, error) {
	cf := &cachedFile{
		Version:       cacheSchemaVersion,
		Path:          f.path,
		Size:          f.size,
		MtimeUnixNano: f.mtime.UnixNano(),
		Session:       f.session,
		Harness:       f.harness,
	}
	pendingIdx := map[string]int{}
	onEvent := func(ev event) {
		ev.host = c.commandHost(ev.cmd, localHost)
		ce := classifyEvent(c, ev)
		idx := len(cf.Events)
		cf.Events = append(cf.Events, ce)
		if len(ce.InvokedTools) > 0 && ce.ID != "" {
			pendingIdx[ce.ID] = idx
		}
	}
	wantResult := func(line []byte) bool {
		for id := range pendingIdx {
			if bytes.Contains(line, []byte(id)) {
				return true
			}
		}
		return false
	}
	onResult := func(r result) {
		idx, ok := pendingIdx[r.id]
		if !ok {
			return
		}
		delete(pendingIdx, r.id)
		if r.isError {
			return
		}
		cf.Events[idx].OKTools = append(cf.Events[idx].OKTools, cf.Events[idx].InvokedTools...)
	}

	var scanErr error
	if f.harness == "codex" {
		scanErr = scanCodexFile(f.path, time.Time{}, onEvent)
	} else {
		scanErr = scanFile(f.path, time.Time{}, onEvent, wantResult, onResult)
	}
	if scanErr != nil {
		return nil, scanErr
	}
	return cf, nil
}

func classifyEvent(c *collector, ev event) cachedEvent {
	ce := cachedEvent{
		ID:   ev.id,
		Host: ev.host,
	}
	if !ev.at.IsZero() {
		t := ev.at
		ce.At = &t
	}
	if mutatingTool(ev.tool) {
		ce.Mutated = true
		return ce
	}
	if ev.tool != "Bash" || ev.cmd == "" {
		return ce
	}
	ce.IsBash = true
	cmd := ev.cmd

	for name, re := range commandUsageRe {
		count := len(re.FindAllStringIndex(cmd, -1))
		if count > 0 {
			ce.CmdUsage = addCommandCount(ce.CmdUsage, name, count)
		}
	}
	ce.IsFind = findRe.MatchString(cmd)
	ce.Mutated = mutateBashRe.MatchString(cmd)

	flowMerge := prFlowMergeRe.MatchString(cmd)
	ce.IsMerge = ghMergeRe.MatchString(cmd) || flowMerge
	ce.IsLifecycle = prStatusRe.MatchString(cmd) || (!flowMerge && prFlowRe.MatchString(cmd))

	ce.IsHostRun = hostRunRe.MatchString(cmd)
	if !ce.IsHostRun && len(c.hosts) > 0 && sshRe.MatchString(cmd) {
		for _, h := range c.hosts {
			if h.re.MatchString(cmd) {
				ce.SSHHosts = append(ce.SSHHosts, h.name)
			}
		}
	}

	ce.IsBaoLogin = strings.Contains(cmd, baoLogin)
	ce.IsBaoRun = baoRunRe.MatchString(cmd)

	for _, t := range c.tools {
		if t.invoke.MatchString(cmd) {
			ce.InvokedTools = append(ce.InvokedTools, t.tool.Name)
			continue
		}
		for _, re := range t.replaces {
			if re.MatchString(cmd) {
				ce.InlineTools = append(ce.InlineTools, t.tool.Name)
				break
			}
		}
	}
	return ce
}
