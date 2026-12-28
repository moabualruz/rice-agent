#!/usr/bin/env bash
# Tests for go-test-log, on made-up events and on real runs of go test, compared with its own text.
set -euo pipefail
tool="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/go-test-log"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp"
unset GOFLAGS
fail=0
check() { # name want got
  if [ "$2" = "$3" ]; then echo "go-test-log-test: $1: ok"; else printf 'go-test-log-test: %s:\n  want %s\n  got  %s\n' "$1" "$2" "$3" >&2; fail=1; fi
}
out() { printf '{"Action":"output","Package":"m/a"%s,"Output":"%s\\n"}\n' "${2:+,\"Test\":\"$2\"}" "$1"; }
end() { printf '{"Action":"%s","Package":"m/a"%s}\n' "$1" "${2:+,\"Test\":\"$2\"}"; }

{ out '=== RUN TestA' TestA; out 'quiet' TestA; end pass TestA; out PASS; out 'ok m/a 0.1s'; end pass; } > events
check 'a passed test is quiet' 'ok m/a 0.1s' "$(bash "$tool" < events)"
{ out 'one' TestA; out 'two' TestB; end pass TestB; end fail TestA; out FAIL; end fail; } > events
check 'only the failed test' $'one\nFAIL' "$(bash "$tool" < events)"
{ out 'other' TestB; end pass TestB; out 'the last words' TestA; out 'FAIL m/a 0.1s'; end fail; } > events
check 'a test that never ended' $'FAIL m/a 0.1s\nthe last words' "$(bash "$tool" < events)"
{ echo 'go: downloading x'; printf '{"ImportPath":"m/a","Action":"build-output","Output":"a.go:1: wrong\\n"}\n'; echo '{"half'; } > events
check 'build errors and other lines' $'go: downloading x\na.go:1: wrong\n{"half' "$(bash "$tool" < events)"
# With parallel tests the text of a crash can be booked to a test that has passed already.
{ out 'chatter' TestA; out '--- PASS: TestA (0.10s)' TestA; out 'panic: the cause' TestA; end pass TestA; out 'FAIL m/a 0.1s'; end fail; } > events
check 'a crash booked to a passed test' $'FAIL m/a 0.1s\nthe cause' "$(bash "$tool" < events | sed 's/^panic: //')"
{ out 'WARNING: DATA RACE' TestA; out 'Write at' TestA; out '--- PASS: TestA (0.10s)' TestA; end pass TestA; out 'FAIL m/a 0.1s'; end fail; } > events
check 'a race booked to a passed test' $'FAIL m/a 0.1s\nWARNING: DATA RACE\nWrite at\n--- PASS: TestA (0.10s)' "$(bash "$tool" < events)"
{ out '--- PASS: TestA (0.10s)' TestA; out 'a late word' TestA; end pass TestA; out 'ok m/a 0.1s'; end pass; } > events
check 'a late word in a package that passed' 'ok m/a 0.1s' "$(bash "$tool" < events)"
{ out 'before the end' TestA; } > events
check 'the events stop early' 'before the end' "$(bash "$tool" < events)"
check 'no input' '' "$(bash "$tool" < /dev/null)"
code=0; (set -o pipefail; { echo '{"half'; exit 4; } | bash "$tool" > /dev/null) || code=$?; check 'the exit code before the pipe counts' 4 "$code"

text="$(bash "$tool" --help)"; check 'help' 'Usage: go test -json' "${text:0:20}"
code=0; bash "$tool" file < events > /dev/null 2>&1 || code=$?; check 'an argument' 2 "$code"
mkdir nojq; for c in bash cat; do ln -s "$(command -v $c)" "nojq/$c"; done
code=0; PATH="$tmp/nojq" bash "$tool" < events > /dev/null 2>&1 || code=$?; check 'no jq' 3 "$code"

if command -v go > /dev/null; then
  export GOWORK=off GOTOOLCHAIN=local
  mkdir -p m/good m/bad m/none m/broken m/panics m/exits m/stray m/fatal; cd m; printf 'module example.org/m\n\ngo 1.24\n' > go.mod
  printf 'package good\n\nimport "testing"\n\nfunc TestGood(t *testing.T) { t.Log("quiet") }\nfunc TestSkip(t *testing.T) { t.Skip("not today") }\n' > good/a_test.go
  printf 'package bad\n\nimport "testing"\n\nfunc TestQuiet(t *testing.T) { t.Log("quiet") }\nfunc TestBad(t *testing.T) {\n\tt.Log("before")\n\tt.Run("one", func(t *testing.T) { t.Error("wrong one") })\n\tt.Run("two", func(t *testing.T) { t.Log("fine") })\n}\n' > bad/a_test.go
  printf 'package none\n' > none/a.go
  printf 'package broken\n\nfunc F() int { return "x" }\n' > broken/a.go
  printf 'package broken\n\nimport "testing"\n\nfunc TestF(t *testing.T) { F() }\n' > broken/a_test.go
  printf 'package panics\n\nimport "testing"\n\nfunc TestPanics(t *testing.T) {\n\tt.Log("last words")\n\tpanic("over")\n}\n' > panics/a_test.go
  printf 'package exits\n\nimport (\n\t"fmt"\n\t"os"\n\t"testing"\n)\n\nfunc TestExits(t *testing.T) {\n\tfmt.Println("leaving")\n\tos.Exit(3)\n}\n' > exits/a_test.go
  # TestLong is still running when TestShort has passed: go test -json books the cause to TestShort.
  parallel() { # PACKAGE STATEMENT
    printf 'package %s\n\nimport (\n\t"log"\n\t"testing"\n\t"time"\n)\n\nvar _ = log.Fatal\n\nfunc TestShort(t *testing.T) { t.Parallel(); time.Sleep(100 * time.Millisecond) }\nfunc TestLong(t *testing.T) { t.Parallel(); time.Sleep(400 * time.Millisecond); %s }\n' "$1" "$2" > "$1/a_test.go"
  }
  parallel stray 'go func() { panic("the cause") }(); time.Sleep(time.Second)'
  parallel fatal 'log.Fatal("the cause")'
  # The cases stand before their test here, and the events lack the FAIL that go test prints after the last package.
  same() { sed -E 's/^ +//; s/[0-9]+\.[0-9]+s/Ts/g; s/0x[0-9a-f]+/0xN/g; s/goroutine [0-9]+/goroutine N/g' | sed '$ { /^FAIL$/d; }' | LC_ALL=C sort; }
  for p in good bad none broken; do
    check "a real run as go test prints it: $p" "$(go test -count=1 "./$p" 2>&1 | same || true)" "$({ go test -count=1 -json "./$p" 2>&1 || true; } | bash "$tool" | same)"
  done
  text="$({ go test -count=1 -json ./panics 2>&1 || true; } | bash "$tool")"
  case "$text" in *'last words'*'panic: over'* | *'panic: over'*'last words'*) got=yes ;; *) got="$text" ;; esac; check 'a real panic shows its cause' yes "$got"
  text="$({ go test -count=1 -json ./exits 2>&1 || true; } | bash "$tool")"
  case "$text" in *leaving*) got=yes ;; *) got="$text" ;; esac; check 'a real test that ends the process' yes "$got"
  for p in stray fatal; do
    text="$({ go test -count=1 -json "./$p" 2>&1 || true; } | bash "$tool")"
    case "$text" in *'the cause'*) got=yes ;; *) got="$text" ;; esac; check "a real parallel run shows its cause: $p" yes "$got"
  done
else echo 'go-test-log-test: real runs: left out, go is not installed'; fi
exit "$fail"
