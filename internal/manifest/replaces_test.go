package manifest

import (
	"path/filepath"
	"regexp"
	"testing"
)

func replacesMatch(t *testing.T, tool, cmd string) bool {
	t.Helper()
	loaded, err := Load(filepath.Join("..", "..", "tools", tool))
	if err != nil {
		t.Fatal(err)
	}
	for _, p := range loaded.Replaces {
		if regexp.MustCompile(p).MatchString(cmd) {
			return true
		}
	}
	return false
}

func TestHostRunAndJobWatchReplacesStayNarrow(t *testing.T) {
	cases := []struct {
		tool, cmd string
		want      bool
	}{
		{"host-run", "ssh mkh@100.77.52.131 'bash -c \"uptime\"'", true},
		{"host-run", "ssh -o ConnectTimeout=8 mkh@100.77.248.2 uptime", true},
		{"host-run", "ssh-keygen -t ed25519 -f key", false},
		{"host-run", "git clone ssh://git@github.com/o/r.git", false},
		{"host-run", "echo ssh is a protocol", false},
		{"job-watch", "until curl -sf http://x; do sleep 5; done", true},
		{"job-watch", "nohup ./run.sh > out.log 2>&1 &", true},
		{"job-watch", "kill -0 1234", true},
		{"job-watch", "while read l; do echo $l; done < f\nsleep 3", false},
		{"job-watch", "nohup ./run.sh > out.log && echo done", false},
		{"job-watch", "pgrep node", false},
		{"job-watch", "sleep 5", false},
	}
	for _, c := range cases {
		if got := replacesMatch(t, c.tool, c.cmd); got != c.want {
			t.Errorf("%s %q: match=%v want %v", c.tool, c.cmd, got, c.want)
		}
	}
}
