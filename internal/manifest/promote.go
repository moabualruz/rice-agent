package manifest

import (
	"fmt"
	"os"
	"path/filepath"
	"regexp"
)

var trialStatus = regexp.MustCompile(`("status"\s*:\s*)"trial"`)

// PromoteIfTrial atomically changes a trial tool's manifest status to active.
func PromoteIfTrial(t *Tool) (bool, error) {
	current, err := Load(t.Dir)
	if err != nil {
		return false, err
	}
	if current.Status != "trial" {
		return false, nil
	}
	path := filepath.Join(current.Dir, FileName)
	original, err := os.ReadFile(path)
	if err != nil {
		return false, err
	}
	matches := trialStatus.FindAll(original, -1)
	if len(matches) != 1 {
		return false, fmt.Errorf("%s: want exactly one \"status\": \"trial\" line, found %d", path, len(matches))
	}
	raw := trialStatus.ReplaceAll(original, []byte(`${1}"active"`))
	if err := Validate(raw); err != nil {
		return false, err
	}

	info, err := os.Stat(path)
	if err != nil {
		return false, err
	}
	f, err := os.CreateTemp(current.Dir, ".tool.json-*")
	if err != nil {
		return false, err
	}
	temp := f.Name()
	defer os.Remove(temp)
	if err := f.Chmod(info.Mode().Perm()); err != nil {
		f.Close()
		return false, err
	}
	if _, err := f.Write(raw); err != nil {
		f.Close()
		return false, err
	}
	if err := f.Sync(); err != nil {
		f.Close()
		return false, err
	}
	if err := f.Close(); err != nil {
		return false, err
	}
	if err := os.Rename(temp, path); err != nil {
		return false, fmt.Errorf("replace %s: %w", path, err)
	}
	t.Status = "active"
	return true, nil
}
