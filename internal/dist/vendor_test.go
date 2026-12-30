package dist

import (
	"encoding/json"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/moabualruz/rice-agent/internal/cli"
)

func vendorVars(root, home string) map[string]string {
	return map[string]string{"HOME": home, "AGENT_DRY_ROOT": root, "AGENT_DRY_CONFIG": filepath.Join(home, "config.json"),
		"PATH": "/usr/bin:/bin"}
}

func TestVendorCopiesWithChecksumsAndDetectsDrift(t *testing.T) {
	root := fixtureRoot(t)
	home := tempDir(t)
	repo := filepath.Join(home, "repo")
	if err := os.MkdirAll(repo, 0o755); err != nil {
		t.Fatal(err)
	}
	vars := vendorVars(root, home)

	code, out, errb := run(t, vars, "vendor", "dfx-hello", "--into", repo, "--dry-run")
	if code != 0 || !strings.Contains(out, "would write tools/dfx-hello/dfx-hello") || exists(filepath.Join(repo, ".agent-dry")) {
		t.Fatalf("dry run: %d %q %s", code, out, errb)
	}
	code, out, errb = run(t, vars, "vendor", "dfx-hello", "--into", repo)
	if code != 0 || out != "tools/dfx-hello/dfx-hello\n.agent-dry/vendor.json\n.agent-dry/SHA256SUMS\n" {
		t.Fatalf("vendor: %d %q %s", code, out, errb)
	}
	code, out, errb = run(t, vars, "vendor", "--into", repo, "--as", "scripts/check.sh", "dfx-active")
	if code != 0 || out != "scripts/check.sh\n.agent-dry/vendor.json\n.agent-dry/SHA256SUMS\n" {
		t.Fatalf("vendor --as: %d %q %s", code, out, errb)
	}
	sourceInfo, err := os.Stat(filepath.Join(root, "tools", "dfx-active", "dfx-active"))
	if err != nil {
		t.Fatal(err)
	}
	info, err := os.Stat(filepath.Join(repo, "scripts", "check.sh"))
	if err != nil {
		t.Fatal(err)
	}
	if info.Mode().Perm() != sourceInfo.Mode().Perm() {
		t.Fatalf("mode not preserved: got %v, want %v", info.Mode().Perm(), sourceInfo.Mode().Perm())
	}
	if got, want := readFile(t, filepath.Join(repo, "scripts", "check.sh")), readFile(t, filepath.Join(root, "tools", "dfx-active", "dfx-active")); got != want {
		t.Fatal("vendored content differs")
	}
	var m VendorManifest
	if err := json.Unmarshal([]byte(readFile(t, filepath.Join(repo, ".agent-dry", "vendor.json"))), &m); err != nil {
		t.Fatal(err)
	}
	if m.Schema != "vendor/v1" || m.Source != "moabualruz/rice-agent" || !strings.HasPrefix(m.Ref, "bundle-") || len(m.Files) != 2 ||
		m.Files[0].Path != "scripts/check.sh" || m.Files[0].Tool != "dfx-active" || m.Files[1].Path != "tools/dfx-hello/dfx-hello" {
		t.Fatalf("vendor.json: %+v", m)
	}
	sums := readFile(t, filepath.Join(repo, ".agent-dry", "SHA256SUMS"))
	if sums != m.Files[0].SHA256+"  scripts/check.sh\n"+m.Files[1].SHA256+"  tools/dfx-hello/dfx-hello\n" {
		t.Fatalf("SHA256SUMS: %q", sums)
	}
	verified := 0
	for _, argv := range [][]string{{"shasum", "-a", "256", "-c", ".agent-dry/SHA256SUMS"}, {"sha256sum", "-c", ".agent-dry/SHA256SUMS"}} {
		if _, err := exec.LookPath(argv[0]); err != nil {
			continue
		}
		cmd := exec.Command(argv[0], argv[1:]...)
		cmd.Dir = repo
		if outb, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("%s: %v\n%s", strings.Join(argv, " "), err, outb)
		}
		verified++
	}
	if verified == 0 {
		t.Log("neither shasum nor sha256sum available; external checksum verification skipped")
	}

	if code, out, _ := run(t, vars, "vendor", "dfx-hello", "--into", repo); code != 0 || out != "vendor: up to date\n" {
		t.Fatalf("idempotent vendor: %d %q", code, out)
	}
	if code, out, _ := run(t, vars, "vendor", "--check", repo); code != 0 || !strings.Contains(out, "vendor check: 2 file(s) clean") {
		t.Fatalf("clean check: %d %q", code, out)
	}

	manifest := filepath.Join(repo, VendorDir, VendorJSON)
	current := readFile(t, manifest)
	legacy := strings.Replace(current, m.Source, "moabualruz/agent-dry", 1)
	writeFile(t, manifest, legacy, 0o644)
	if code, _, errb := run(t, vars, "vendor", "--check", repo); code != 0 || readFile(t, manifest) != legacy {
		t.Fatalf("legacy check must be read-only: %d %s", code, errb)
	}
	if code, out, errb := run(t, vars, "vendor", "dfx-hello", "--into", repo); code != 0 || out != ".agent-dry/vendor.json\n" || readFile(t, manifest) != current {
		t.Fatalf("refresh source only: %d %q %s", code, out, errb)
	}

	// Drift: the tool moved on in the root.
	entry := filepath.Join(root, "tools", "dfx-hello", "dfx-hello")
	writeFile(t, entry, readFile(t, entry)+"# newer\n", 0o755)
	newSum, _ := sha256File(entry)
	code, out, _ = run(t, vars, "vendor", "--check", repo)
	if code != 1 || !strings.Contains(out, "outdated tools/dfx-hello/dfx-hello (dfx-hello): vendored "+m.Files[1].SHA256+" current "+newSum) {
		t.Fatalf("drift: %d %q", code, out)
	}
	if !strings.Contains(out, "ok scripts/check.sh (dfx-active)") {
		t.Fatalf("drift report lost the clean file: %q", out)
	}

	// Integrity: the vendored copy was edited in place.
	writeFile(t, filepath.Join(repo, "scripts", "check.sh"), "#!/bin/sh\necho edited\n", 0o755)
	code, out, _ = run(t, vars, "vendor", "--check", repo)
	if code != 1 || !strings.Contains(out, "integrity scripts/check.sh: content does not match SHA256SUMS") {
		t.Fatalf("integrity: %d %q", code, out)
	}

	// Re-vendoring reconciles both.
	run(t, vars, "vendor", "dfx-hello", "--into", repo)
	run(t, vars, "vendor", "dfx-active", "--into", repo, "--as", "scripts/check.sh")
	if code, out, _ := run(t, vars, "vendor", "--check", repo); code != 0 {
		t.Fatalf("after reconcile: %d %q", code, out)
	}
}

func TestVendorInterruptedCopy(t *testing.T) {
	root, repo := fixtureRoot(t), t.TempDir()
	vars := vendorVars(root, t.TempDir())
	vars["PATH"] = t.TempDir()
	if code, _, msg := run(t, vars, "vendor", "dfx-hello", "--into", repo); code != 0 {
		t.Fatal(msg)
	}
	marker := filepath.Join(repo, VendorDir, "vendor.pending")
	writeFile(t, marker, `{"tool":"dfx-active","path":"v/B"}`, 0o600)
	writeFile(t, filepath.Join(repo, "v/B"), "new", 0o755)
	code, out, msg := run(t, vars, "vendor", "--check", repo)
	if code != 1 || !strings.Contains(msg, "vendor dfx-active") || !strings.Contains(msg, "--as 'v/B'") {
		t.Errorf("incomplete vendor check: %d %s %s", code, out, msg)
	}
	if code, _, _ := run(t, vars, "vendor", "dfx-hello", "--into", repo); code == 0 {
		t.Error("unrelated copy cleared an unfinished install")
	}
	if code, _, msg := run(t, vars, "vendor", "dfx-active", "--into", repo, "--as", "v/B"); code != 0 || exists(marker) {
		t.Fatalf("retry failed to finish installation: %d %s", code, msg)
	}
	if code, _, msg := run(t, vars, "vendor", "--check", repo); code != 0 {
		t.Fatal(msg)
	}
}

func TestVendorRefusals(t *testing.T) {
	root := fixtureRoot(t)
	home := tempDir(t)
	repo := filepath.Join(home, "repo")
	if err := os.MkdirAll(repo, 0o755); err != nil {
		t.Fatal(err)
	}
	vars := vendorVars(root, home)
	cases := []struct {
		args []string
		code int
	}{
		{[]string{"vendor", "no-such-tool", "--into", repo}, 1},
		{[]string{"vendor", "dfx-deprecated", "--into", repo}, 1},
		{[]string{"vendor", "dfx-hello", "--into", repo, "--as", "../escape.sh"}, 2},
		{[]string{"vendor", "dfx-hello", "--into", repo, "--as", "/abs/escape.sh"}, 2},
		{[]string{"vendor", "dfx-hello", "--into", repo, "--as", ".agent-dry/x"}, 2},
		{[]string{"vendor", "dfx-hello", "--into", repo, "--as", ".git/hooks/x"}, 2},
		{[]string{"vendor", "dfx-hello"}, 2},
		{[]string{"vendor", "--check", repo, "dfx-hello"}, 2},
		{[]string{"vendor", "dfx-hello", "--into", filepath.Join(home, "missing")}, 2},
		{[]string{"vendor", "--check", repo}, 1},
	}
	for _, c := range cases {
		if code, _, errb := run(t, vars, c.args...); code != c.code {
			t.Errorf("%v: code %d, want %d (%s)", c.args, code, c.code, errb)
		}
	}
	outside := filepath.Join(home, "outside")
	if err := os.MkdirAll(outside, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(outside, filepath.Join(repo, "scripts")); err != nil {
		t.Fatal(err)
	}
	code, _, errb := run(t, vars, "vendor", "dfx-hello", "--into", repo, "--as", "scripts/x.sh")
	if code != 1 || !strings.Contains(errb, "is a symlink") || exists(filepath.Join(outside, "x.sh")) {
		t.Fatalf("symlinked directory: %d %s", code, errb)
	}
	if exists(filepath.Join(repo, ".agent-dry")) {
		t.Fatal("refusals wrote vendor metadata")
	}
}

func TestCheckVendoredMissingSums(t *testing.T) {
	root := fixtureRoot(t)
	home := tempDir(t)
	repo := filepath.Join(home, "repo")
	if err := os.MkdirAll(repo, 0o755); err != nil {
		t.Fatal(err)
	}
	vars := vendorVars(root, home)
	if code, _, errb := run(t, vars, "vendor", "dfx-hello", "--into", repo); code != 0 {
		t.Fatal(errb)
	}
	if err := os.Remove(filepath.Join(repo, ".agent-dry", "SHA256SUMS")); err != nil {
		t.Fatal(err)
	}
	rep, err := CheckVendored(root, repo)
	if err != nil || rep.Clean() {
		t.Fatalf("missing SHA256SUMS accepted: %+v %v", rep, err)
	}
}

func TestVendorConcurrentUpdates(t *testing.T) {
	root, repo := fixtureRoot(t), tempDir(t)
	vars := vendorVars(root, tempDir(t))
	// vendorRef asks for PATH just after reading the manifest. Let both
	// writers reach that point together unless the first holds the lock.
	ready := make(chan struct{}, 2)
	release := make(chan struct{})
	env := &cli.Env{Stdout: io.Discard, Stderr: io.Discard, Getenv: func(k string) string {
		if k == "PATH" {
			ready <- struct{}{}
			<-release
		}
		return vars[k]
	}}
	done := make(chan int, 2)
	for _, name := range []string{"dfx-hello", "dfx-active"} {
		go func() { done <- vendorCopy(env, name, repo, "", false) }()
	}
	<-ready
	select {
	case <-ready:
	case <-time.After(200 * time.Millisecond):
	}
	close(release)
	a, b := <-done, <-done
	if a != 0 || b != 0 {
		t.Fatalf("vendor exit codes %d and %d", a, b)
	}
	rep, err := CheckVendored(root, repo)
	if err != nil || !rep.Clean() || len(rep.Findings) != 2 {
		t.Fatalf("both successful updates must be recorded: %+v, %v", rep, err)
	}
}

func TestVendorMetadataFailurePreservesCopy(t *testing.T) {
	root, repo := fixtureRoot(t), tempDir(t)
	vars := vendorVars(root, tempDir(t))
	args := []string{"vendor", "dfx-hello", "--into", repo}
	if code, _, msg := run(t, vars, args...); code != 0 {
		t.Fatal(msg)
	}
	entry := filepath.Join("tools", "dfx-hello", "dfx-hello")
	old := readFile(t, filepath.Join(repo, entry))
	writeFile(t, filepath.Join(root, entry), old+"# update\n", 0o755)
	meta := filepath.Join(repo, VendorDir)
	manifest := readFile(t, filepath.Join(meta, VendorJSON))
	sums := filepath.Join(meta, VendorSums)
	checksums := readFile(t, sums)
	if os.Geteuid() == 0 {
		// Root can bypass directory permissions. Block the last rename instead.
		if err := os.Rename(sums, sums+".saved"); err != nil {
			t.Fatal(err)
		}
		if err := os.Mkdir(sums, 0o755); err != nil {
			t.Fatal(err)
		}
		sums += ".saved"
	} else {
		if err := os.Chmod(meta, 0o555); err != nil {
			t.Fatal(err)
		}
		defer os.Chmod(meta, 0o755)
	}
	if code, _, msg := run(t, vars, args...); code != 3 {
		t.Fatalf("metadata write: got %d, want 3: %s", code, msg)
	}
	if readFile(t, filepath.Join(repo, entry)) != old {
		t.Fatal("failed metadata write replaced the script")
	}
	if readFile(t, filepath.Join(meta, VendorJSON)) != manifest || readFile(t, sums) != checksums {
		t.Fatal("failed metadata write changed metadata")
	}
}

func TestVendorPermissionDrift(t *testing.T) {
	root, repo := fixtureRoot(t), tempDir(t)
	vars := vendorVars(root, tempDir(t))
	if code, _, msg := run(t, vars, "vendor", "dfx-hello", "--into", repo, "--as", "script"); code != 0 {
		t.Fatal(msg)
	}
	if err := os.Chmod(filepath.Join(repo, "script"), 0o775); err != nil {
		t.Fatal(err)
	}
	if code, out, _ := run(t, vars, "vendor", "--check", repo); code != 0 {
		t.Fatalf("another umask is no drift: %d %q", code, out)
	}
	if err := os.Chmod(filepath.Join(repo, "script"), 0o644); err != nil {
		t.Fatal(err)
	}
	if code, out, _ := run(t, vars, "vendor", "--check", repo); code != 1 || !strings.Contains(out, "outdated script") {
		t.Fatalf("permission drift: %d %q", code, out)
	}
}

func TestCheckVendoredReadsEveryChecksumLine(t *testing.T) {
	root := fixtureRoot(t)
	home := tempDir(t)
	repo := filepath.Join(home, "repo")
	if err := os.MkdirAll(repo, 0o755); err != nil {
		t.Fatal(err)
	}
	vars := vendorVars(root, home)
	if code, _, errb := run(t, vars, "vendor", "dfx-hello", "--into", repo); code != 0 {
		t.Fatal(errb)
	}
	sums := filepath.Join(repo, ".agent-dry", "SHA256SUMS")
	good := readFile(t, sums)
	path := strings.TrimSpace(good[66:])
	for name, c := range map[string]struct{ raw, want string }{
		"a bad line after a very long one": {good + strings.Repeat("x", 70000) + "\nbad\n", "line 3 is not sha256sum format"},
		"another sum for the same path":    {strings.Repeat("1", 64) + "  " + path + "\n" + good, "line 2 repeats " + path},
	} {
		if err := os.WriteFile(sums, []byte(c.raw), 0o644); err != nil {
			t.Fatal(err)
		}
		rep, err := CheckVendored(root, repo)
		if err != nil {
			t.Fatal(err)
		}
		var details []string
		for _, f := range rep.Findings {
			details = append(details, f.Detail)
		}
		if !slices.Contains(details, c.want) {
			t.Errorf("%s: findings %q, want %q", name, details, c.want)
		}
	}
}
