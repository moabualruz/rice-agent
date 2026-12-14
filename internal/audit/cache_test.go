package audit

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/moabualruz/rice-agent/internal/manifest"
	"github.com/moabualruz/rice-agent/internal/paths"
)

func TestTranscriptCacheHitChangedDeletedAndRollback(t *testing.T) {
	f := setup(t, nil)
	f.vars["HOSTNAME"] = "test-host"
	stateDir := f.vars["AGENT_DRY_STATE"]

	// 1. Cold run populates audit-cache/ and produces baseline report.
	code1, out1, err1 := f.run(t, "--transcripts", f.projects, "--since", "14d", "--json")
	if code1 != 0 {
		t.Fatalf("cold run exit %d, stderr=%s", code1, err1)
	}
	cacheDir := filepath.Join(stateDir, "audit-cache")
	info, err := os.Stat(cacheDir)
	if err != nil || !info.IsDir() {
		t.Fatalf("expected audit-cache dir at %s: %v", cacheDir, err)
	}
	if perm := info.Mode().Perm(); perm != 0o700 {
		t.Fatalf("audit-cache dir mode = %o, want 0700", perm)
	}
	entries, err := os.ReadDir(cacheDir)
	if err != nil || len(entries) == 0 {
		t.Fatalf("expected cached files in %s, got %d (%v)", cacheDir, len(entries), err)
	}
	for _, e := range entries {
		fi, err := e.Info()
		if err != nil {
			t.Fatal(err)
		}
		if perm := fi.Mode().Perm(); perm != 0o600 {
			t.Fatalf("cache file %s mode = %o, want 0600", e.Name(), perm)
		}
	}

	// 2. Warm run gets 100% cache hits and produces byte-identical JSON report.
	tools, err := manifest.LoadAll(filepath.Join(f.root, "tools"))
	if err != nil {
		t.Fatal(err)
	}
	cfg, err := paths.LoadConfig(func(k string) string {
		if k == "AGENT_DRY_CONFIG" {
			return f.config
		}
		return ""
	})
	if err != nil {
		t.Fatal(err)
	}
	cutoff := fixedNow.Add(-14 * 24 * time.Hour)
	files, _, err := discover(f.projects, cutoff, 0)
	if err != nil || len(files) == 0 {
		t.Fatalf("discover failed: %d files, err=%v", len(files), err)
	}
	tc := newTranscriptCache(stateDir, tools, cfg.Hosts, "test-host")
	// Prime for localHost="test-host" then verify warm pass.
	collectTranscripts(files, cutoff, tools, cfg.Hosts, "test-host", tc, func(string, ...any) {})
	tc.hits, tc.misses = 0, 0
	collectTranscripts(files, cutoff, tools, cfg.Hosts, "test-host", tc, func(string, ...any) {})
	if tc.hits != len(files) || tc.misses != 0 {
		t.Fatalf("warm run hits=%d misses=%d, want hits=%d misses=0", tc.hits, tc.misses, len(files))
	}

	code2, out2, err2 := f.run(t, "--transcripts", f.projects, "--since", "14d", "--json")
	if code2 != 0 {
		t.Fatalf("warm run exit %d, stderr=%s", code2, err2)
	}
	// Run 1 may promote trial tools to active on disk, so clear promotion lists before comparing cold vs warm.
	var r1, r2 report
	if err := json.Unmarshal([]byte(out1), &r1); err != nil {
		t.Fatal(err)
	}
	if err := json.Unmarshal([]byte(out2), &r2); err != nil {
		t.Fatal(err)
	}
	r1.Hygiene.Promoted, r1.Hygiene.PromotionCandidates = nil, nil
	r2.Hygiene.Promoted, r2.Hygiene.PromotionCandidates = nil, nil
	b1, _ := json.Marshal(r1)
	b2, _ := json.Marshal(r2)
	if !bytes.Equal(b1, b2) {
		t.Fatalf("warm report differs from cold report:\ncold:\n%s\nwarm:\n%s", b1, b2)
	}

	// 3. Changed file invalidates only that file and updates counts.
	target := files[0].path
	extraLine := `{"type":"assistant","timestamp":"2026-10-16T10:00:00Z","message":{"content":[{"type":"tool_use","id":"toolu_cache_changed_1","name":"Bash","input":{"command":"rice-agent find changed-query"}}]}}` + "\n"
	raw, err := os.ReadFile(target)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(target, append(raw, []byte(extraLine)...), 0o644); err != nil {
		t.Fatal(err)
	}
	newMT := fixedNow.Add(-1 * time.Hour)
	if err := os.Chtimes(target, newMT, newMT); err != nil {
		t.Fatal(err)
	}
	filesChanged, _, err := discover(f.projects, cutoff, 0)
	if err != nil {
		t.Fatal(err)
	}
	tc.hits, tc.misses = 0, 0
	collectTranscripts(filesChanged, cutoff, tools, cfg.Hosts, "test-host", tc, func(string, ...any) {})
	if tc.misses != 1 || tc.hits != len(filesChanged)-1 {
		t.Fatalf("after 1 file change: hits=%d misses=%d, want hits=%d misses=1", tc.hits, tc.misses, len(filesChanged)-1)
	}

	// Same size, different mtime also misses.
	newerMT := fixedNow.Add(-30 * time.Minute)
	if err := os.Chtimes(target, newerMT, newerMT); err != nil {
		t.Fatal(err)
	}
	filesMtime, _, err := discover(f.projects, cutoff, 0)
	if err != nil {
		t.Fatal(err)
	}
	tc.hits, tc.misses = 0, 0
	collectTranscripts(filesMtime, cutoff, tools, cfg.Hosts, "test-host", tc, func(string, ...any) {})
	if tc.misses != 1 {
		t.Fatalf("after mtime change: misses=%d, want 1", tc.misses)
	}

	// 4. Deleted file is excluded from report and pruned from audit-cache/.
	deletedKey := cacheKey(target) + ".json"
	if _, err := os.Stat(filepath.Join(cacheDir, deletedKey)); err != nil {
		t.Fatalf("expected cache entry %s before delete: %v", deletedKey, err)
	}
	if err := os.Remove(target); err != nil {
		t.Fatal(err)
	}
	code3, out3, err3 := f.run(t, "--transcripts", f.projects, "--since", "14d", "--json")
	if code3 != 0 {
		t.Fatalf("post-delete run exit %d, stderr=%s", code3, err3)
	}
	if _, err := os.Stat(filepath.Join(cacheDir, deletedKey)); !os.IsNotExist(err) {
		t.Fatalf("deleted transcript cache entry %s was not pruned", deletedKey)
	}
	var repBefore, repAfter report
	if err := json.Unmarshal([]byte(out1), &repBefore); err != nil {
		t.Fatal(err)
	}
	if err := json.Unmarshal([]byte(out3), &repAfter); err != nil {
		t.Fatal(err)
	}
	if repAfter.Transcripts.Files != repBefore.Transcripts.Files-1 {
		t.Fatalf("after delete files=%d, want %d", repAfter.Transcripts.Files, repBefore.Transcripts.Files-1)
	}

	// 5. Corrupt cache entry recovers cleanly; deleting cache directory (rollback) reproduces identical report.
	remainingEntries, err := os.ReadDir(cacheDir)
	if err != nil || len(remainingEntries) == 0 {
		t.Fatalf("expected remaining cache entries, got %d (%v)", len(remainingEntries), err)
	}
	if err := os.WriteFile(filepath.Join(cacheDir, remainingEntries[0].Name()), []byte("{corrupt"), 0o600); err != nil {
		t.Fatal(err)
	}
	code4, out4, err4 := f.run(t, "--transcripts", f.projects, "--since", "14d", "--json")
	if code4 != 0 || out4 != out3 {
		t.Fatalf("corrupt cache recovery failed: exit=%d err=%s", code4, err4)
	}
	if err := os.RemoveAll(cacheDir); err != nil {
		t.Fatal(err)
	}
	code5, out5, err5 := f.run(t, "--transcripts", f.projects, "--since", "14d", "--json")
	if code5 != 0 || out5 != out3 {
		t.Fatalf("rollback after deleting cache dir failed: exit=%d err=%s", code5, err5)
	}
}

func TestTranscriptCacheRedaction(t *testing.T) {
	f := setup(t, nil)
	stateDir := f.vars["AGENT_DRY_STATE"]

	const (
		secretCanary = "canary-fixture-value-987654321"
		bearerCanary = "canary-bearer-fixture-xyz"
		urlCanary    = "https://canary.invalid/private-endpoint"
	)
	pdir := filepath.Join(f.projects, "redaction-proj")
	if err := os.MkdirAll(pdir, 0o755); err != nil {
		t.Fatal(err)
	}
	tpath := filepath.Join(pdir, "99999999-aaaa-4aaa-8aaa-000000000099.jsonl")
	line := `{"type":"assistant","timestamp":"2026-10-16T11:00:00Z","message":{"content":[{"type":"tool_use","id":"toolu_redact_1","name":"Bash","input":{"command":"curl -H 'Authorization: Bearer ` + bearerCanary + `' -H 'X-Key: ` + secretCanary + `' ` + urlCanary + ` && rice-agent find deploy"}}]}}` + "\n"
	if err := os.WriteFile(tpath, []byte(line), 0o644); err != nil {
		t.Fatal(err)
	}
	mt := fixedNow.Add(-2 * time.Hour)
	if err := os.Chtimes(tpath, mt, mt); err != nil {
		t.Fatal(err)
	}

	code, _, stderr := f.run(t, "--transcripts", f.projects, "--since", "14d", "--json")
	if code != 0 {
		t.Fatalf("redaction run exit %d, stderr=%s", code, stderr)
	}
	cacheDir := filepath.Join(stateDir, "audit-cache")
	entries, err := os.ReadDir(cacheDir)
	if err != nil || len(entries) == 0 {
		t.Fatalf("expected cache files in %s", cacheDir)
	}
	for _, e := range entries {
		raw, err := os.ReadFile(filepath.Join(cacheDir, e.Name()))
		if err != nil {
			t.Fatal(err)
		}
		for _, forbidden := range []string{secretCanary, bearerCanary, urlCanary, "Authorization", "curl"} {
			if bytes.Contains(raw, []byte(forbidden)) {
				t.Fatalf("cache file %s leaked command text %q:\n%s", e.Name(), forbidden, string(raw))
			}
		}
		// Ensure no raw command field exists in the serialized JSON.
		if strings.Contains(string(raw), `"cmd"`) || strings.Contains(string(raw), `"command"`) {
			t.Fatalf("cache file %s contains a command field:\n%s", e.Name(), string(raw))
		}
	}
}
