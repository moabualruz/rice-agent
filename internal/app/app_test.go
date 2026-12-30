package app

import (
	"bytes"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	_ "github.com/moabualruz/rice-agent/internal/audit"
	"github.com/moabualruz/rice-agent/internal/cli"
	_ "github.com/moabualruz/rice-agent/internal/commands"
	_ "github.com/moabualruz/rice-agent/internal/registry"
)

func TestHelpAndVersionTakeTheirUsualForms(t *testing.T) {
	for _, c := range []struct {
		args   string
		code   int
		stdout string
		stderr string
	}{
		{"help", 0, "Usage: rice-agent <command>", ""},
		{"help version", 0, "Usage: rice-agent version", ""},
		{"version --help", 0, "Usage: rice-agent version", ""},
		{"help nope", cli.ExitUsage, "", `unknown command "nope"`},
		{"version", 0, "dev", ""},
		{"--version", 0, "dev", ""},
		{"--version extra", cli.ExitUsage, "", `unexpected argument "extra"`},
	} {
		var out, errs bytes.Buffer
		code := Run(&cli.Env{Args: strings.Fields(c.args), Stdout: &out, Stderr: &errs})
		if code != c.code || !strings.HasPrefix(out.String(), c.stdout) || !strings.Contains(errs.String(), c.stderr) || (c.stdout == "") != (out.Len() == 0) {
			t.Errorf("%s: exit %d, stdout %q, stderr %q", c.args, code, out.String(), errs.String())
		}
	}
}

type failedOutput struct{ err error }

func (w failedOutput) Write([]byte) (int, error) { return 0, w.err }

func registryFixture(t *testing.T) (string, func(string) string) {
	t.Helper()
	root, err := filepath.Abs("../../testdata/registry")
	if err != nil {
		t.Fatal(err)
	}
	vars := map[string]string{
		"AGENT_DRY_ROOT":  filepath.Join(root, "root"),
		"AGENT_DRY_STATE": t.TempDir(),
		"HOME":            filepath.Join(root, "home"),
	}
	return filepath.Join(root, "project"), func(k string) string { return vars[k] }
}

func TestCommandOutputFailure(t *testing.T) {
	project, getenv := registryFixture(t)
	for _, tc := range []struct {
		args []string
		err  error
		want int
	}{
		{[]string{"find", "--project", project, "watch pr checks"}, io.ErrClosedPipe, 3},
		{[]string{"find", "--json", "--project", project, "watch pr checks"}, io.ErrClosedPipe, 3},
		{[]string{"find", "--json", "--project", project, "bake sourdough bread loaf"}, io.ErrClosedPipe, 1},
		{[]string{"version"}, nil, 3},
		{[]string{"--help"}, io.ErrClosedPipe, 3},
		{nil, io.ErrClosedPipe, 2},
	} {
		var stderr bytes.Buffer
		code := Run(&cli.Env{Args: tc.args, Stdout: failedOutput{tc.err}, Stderr: &stderr, Getenv: getenv})
		if code != tc.want || tc.want == 3 && !strings.Contains(stderr.String(), "stdout") {
			t.Errorf("%v: exit %d, want %d, stderr %q", tc.args, code, tc.want, stderr.String())
		}
	}
}

func TestBrokenPipeExit(t *testing.T) {
	if os.Getenv("TEST_BROKEN_PIPE") == "1" {
		os.Args = []string{"test", "version"}
		Main()
	}
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := r.Close(); err != nil {
		t.Fatal(err)
	}
	defer func() {
		if err := w.Close(); err != nil {
			t.Error(err)
		}
	}()
	cmd := exec.Command(os.Args[0], "-test.run=^TestBrokenPipeExit$")
	cmd.Env = append(os.Environ(), "TEST_BROKEN_PIPE=1")
	cmd.Stdout = w
	if err := cmd.Run(); err == nil || cmd.ProcessState == nil || cmd.ProcessState.ExitCode() != cli.ExitEnv {
		t.Fatalf("broken stdout: %v, want exit 3", err)
	}
}

func TestCommandPositionalTail(t *testing.T) {
	project, getenv := registryFixture(t)
	for _, tc := range []struct {
		args []string
		want int
	}{
		{[]string{"audit", "--", "--help"}, 2},
		{[]string{"guide", "--", "tools"}, 0},
		{[]string{"show", "--project", project, "--", "--help"}, 1},
		{[]string{"index", "--"}, 0},
		{[]string{"version", "--"}, 0},
	} {
		var stderr bytes.Buffer
		code := Run(&cli.Env{Args: tc.args, Stdout: io.Discard, Stderr: &stderr, Getenv: getenv})
		if code != tc.want {
			t.Errorf("%v: exit %d, want %d: %s", tc.args, code, tc.want, stderr.String())
		}
	}
}
