package gates

import (
	"os"
	"regexp"
	"testing"
)

// CI takes its Go version from go.mod; mise.toml is the only other place that names one.
func TestMiseGoEqualsGoMod(t *testing.T) {
	version := func(path, pattern string) string {
		t.Helper()
		raw, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		m := regexp.MustCompile(pattern).FindSubmatch(raw)
		if m == nil {
			t.Fatalf("%s names no exact Go version", path)
		}
		return string(m[1])
	}
	want := version("../../go.mod", `(?m)^go ([0-9]+\.[0-9]+\.[0-9]+)$`)
	if got := version("../../mise.toml", `(?m)^go = "([^"]+)"$`); got != want {
		t.Errorf("mise.toml pins Go %s, go.mod wants %s", got, want)
	}
}
