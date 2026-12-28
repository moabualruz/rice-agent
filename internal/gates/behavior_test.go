package gates

import (
	"maps"
	"runtime"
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
