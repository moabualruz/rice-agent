package app

import (
	"bytes"
	"strings"
	"testing"

	"github.com/moabualruz/rice-agent/internal/cli"
	_ "github.com/moabualruz/rice-agent/internal/commands"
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
