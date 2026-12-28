package gates

import (
	"maps"
	"os/signal"
	"runtime"
	"syscall"
	"testing"

	"github.com/moabualruz/rice-agent/internal/manifest"
)

// Each of the first two tests passes only while the other one runs too.
func TestToolTestsRunSideBySide(t *testing.T) {
	if runtime.NumCPU() < 2 {
		t.Skip("one processor runs one test at a time")
	}
	dir := t.TempDir()
	meet := func(mine, other string) string {
		return "touch " + mine + "; for i in {1..100}; do [ -e " + other + " ] && exit 0; sleep 0.1; done; exit 1"
	}
	tools := []*manifest.Tool{
		{Name: "a", Dir: dir, Test: meet("a", "b")},
		{Name: "b", Dir: dir, Test: meet("b", "a")},
		{Name: "red", Dir: dir, Test: "exit 3"},
	}
	want := map[string]bool{"a": true, "b": true, "red": false}
	if got := ToolTestsPass(tools); !maps.Equal(got, want) {
		t.Errorf("tests side by side = %v, want %v", got, want)
	}
}

// A command that a shell starts in the background has SIGINT and SIGQUIT ignored.
func TestToolTestsReceiveSignalsInTheBackground(t *testing.T) {
	signal.Ignore(syscall.SIGINT, syscall.SIGQUIT)
	defer signal.Reset(syscall.SIGINT, syscall.SIGQUIT)
	test := `for s in INT QUIT; do bash -c "trap 'exit 3' $s; kill -$s \$\$; exit 0"; [ $? -eq 3 ] || exit 1; done`
	if got := ToolTestsPass([]*manifest.Tool{{Name: "a", Dir: t.TempDir(), Test: test}}); !got["a"] {
		t.Error("the test of a tool did not receive SIGINT and SIGQUIT")
	}
	if !signal.Ignored(syscall.SIGINT) {
		t.Error("SIGINT is no longer ignored after the tests")
	}
}
