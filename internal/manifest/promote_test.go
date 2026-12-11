package manifest

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestPromoteIfTrialEditsOnlyTheStatusLine(t *testing.T) {
	raw := `{"schema":"tool/v1","name":"ab","summary":"Use when testing a thing","intents":["a b c","d e f","g h i"],"kind":"script","scope":"global","entry":"ab","language":"bash","side_effects":"read","exit_codes":{"0":"ok","2":"usage"},"platforms":["linux-amd64"],"test":"bash test.sh","status":"trial","origin":{"date":"2026-10-17","builder":"model","task":"task-1"}}` + "\n"
	dir := filepath.Join(t.TempDir(), "ab")
	if err := os.Mkdir(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(dir, FileName)
	if err := os.WriteFile(path, []byte(raw), 0o644); err != nil {
		t.Fatal(err)
	}
	tool, err := Load(dir)
	if err != nil {
		t.Fatal(err)
	}
	changed, err := PromoteIfTrial(tool)
	if err != nil || !changed {
		t.Fatalf("promote: changed=%v err=%v", changed, err)
	}
	got, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if want := strings.Replace(raw, `"status":"trial"`, `"status":"active"`, 1); string(got) != want {
		t.Fatalf("manifest changed beyond status:\n%s", got)
	}
	if changed, err := PromoteIfTrial(tool); err != nil || changed {
		t.Fatalf("second promote: changed=%v err=%v", changed, err)
	}
}
