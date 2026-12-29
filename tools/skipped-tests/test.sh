#!/usr/bin/env bash
# Tests for skipped-tests, on made-up events and on one real run of go test.
set -euo pipefail
tool="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/skipped-tests"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp"
unset GITHUB_ACTIONS GITHUB_STEP_SUMMARY GOFLAGS
fail=0
check() { # name want got
  if [ "$2" = "$3" ]; then echo "skipped-tests-test: $1: ok"; else printf 'skipped-tests-test: %s:\n  want %s\n  got  %s\n' "$1" "$2" "$3" >&2; fail=1; fi
}
run() { code=0; out="$(bash "$tool" "$@" 2>&1)" || code=$?; }
has() { case "$out" in *"$1"*) echo yes ;; *) echo "no: $out" ;; esac; }
event() { printf '{"Action":"%s","Package":"example.org/m/%s","Test":"%s"}\n' "$1" "$2" "$3"; end "$2"; }
end() { printf '{"Action":"pass","Package":"example.org/m/%s"}\n' "$1"; }
printf 'module example.org/m\n\ngo 1.24\n' > go.mod
printf '# Need Docker.\n\ninternal/a TestDocker\ninternal/a TestCases/small\n' > list

event pass internal/a TestDocker > e; run --list list e
check 'nothing skipped' 0 "$code"
check 'a listed test that ran is named' yes "$(has 'On the list, but they ran here:
- internal/a TestDocker')"
{ printf '{"Action":"output","Package":"example.org/m/internal/a","Test":"TestDocker","Output":"    a_test.go:7: needs Docker\\n"}\n'; event skip internal/a TestDocker; } > listed; run --list list listed
check 'a listed skip' 0 "$code"
check 'the reason is shown' yes "$(has '- internal/a TestDocker (a_test.go:7: needs Docker)')"
{ event skip internal/b TestB; event skip internal/b TestA; } > new; run --list list listed new
check 'new skips' 1 "$code"
check 'new skips are named' yes "$(has 'not named in list: internal/b TestA, internal/b TestB')"
event skip internal/b TestDocker > e; run --list list e
check 'a listed name in another package' 1 "$code"
event skip internal/a TestDocker/large > e; run --list list e
check 'a case of a listed test' 1 "$code"
event skip internal/a TestCases > e; run --list list e
check 'the test of a listed case' 1 "$code"
{ cat listed; printf '{"Action":"skip","Package":"example.org/m/internal/new"}\n'; } > e; run --list list e
check 'a package without tests' 0 "$code"
{ printf '{"Action":"skip","Package":"example.org/m","Test":"TestRoot"}\n{"Action":"pass","Package":"example.org/m"}\n'; } > e; run --list list e
check 'the package at the root' yes "$(has 'not named in list: . TestRoot')"
run --module example.org/m/internal --list list new
check 'another module path' yes "$(has 'not named in list: b TestA, b TestB')"
: > summary; GITHUB_STEP_SUMMARY=summary GITHUB_ACTIONS=true run --list list new
check 'an annotation on GitHub' yes "$(has '::error::Skipped, but not named in list: internal/b TestA')"
check 'the summary on GitHub' 1 "$(grep -c '^Not named in list:$' summary)"

run --help; check 'help' '0 Usage: skipped-tests' "$code ${out:0:20}"
run new; check 'no list named' 2 "$code"
run --list list; check 'no events named' 2 "$code"
run --list; check 'an option without its value' 2 "$code"
run --wrong --list list new; check 'an unknown option' 2 "$code"
run --list absent new; check 'an absent list' 3 "$code"
run --list list absent; check 'absent events' 3 "$code"
: > empty; run --list list listed empty; check 'one empty file of events' 3 "$code"
echo 'ok example.org/m 0.1s' > text; run --list list text; check 'text instead of events' 3 "$code"
{ cat listed; printf '{"Action":"sk'; } > half; run --list list half; check 'events that end in the middle' 3 "$code"
echo '{}' > other; run --list list other; check 'no event of a test run' 3 "$code"
echo '{"ImportPath":"example.org/m/internal/b","Action":"build-output","Output":"x"}' > built; echo > blank
for part in other built blank; do run --list list listed "$part"; check "a part without a test run beside a good one: $part" "3 yes" "$code $(has "$part holds no event of a test run")"; done
{ cat listed; printf '{"Action":"start","Package":"example.org/m/internal/b"}\n'; } > died; run --list list listed died
check 'a part that was cut off between two lines' '3 yes' "$code $(has 'died ends before the result of example.org/m/internal/b')"
{ cat listed; printf '{"Action":"start","Package":"example.org/m/internal/a"}\n'; } > retry
run --list list retry
check 'a retry cut off after start' '3 yes' "$code $(has 'retry ends before the result of example.org/m/internal/a')"
end internal/a >> retry; run --list list retry
check 'a completed retry' 0 "$code"
printf '# Required\nnet/http TestA\n' > required
printf '{"Action":"pass","Package":"net/http","Test":"TestA"}\n{"Action":"pass","Package":"net/http"}\n' > foreign
run --passed Required --list required foreign
check 'a foreign pass cannot satisfy a local test' '1 yes' "$code $(has 'did not pass: net/http TestA')"
sed 's/pass/skip/g' foreign > foreign-skip; run --list required foreign-skip
check 'a local entry cannot excuse a foreign skip' 1 "$code"
# jq that fails at call number DIES_AT: no failure of it may look like a run without a new skip.
mkdir dies; REAL_JQ="$(command -v jq)"; export REAL_JQ
cat > dies/jq <<'JQ'
#!/usr/bin/env bash
n=$(($(cat "$CALLS") + 1)); echo "$n" > "$CALLS"
[ "$n" != "$DIES_AT" ] || exit 5
exec "$REAL_JQ" "$@"
JQ
chmod +x dies/jq
for at in 1 2 3 4 5 6; do
  echo 0 > calls; code=0; CALLS="$tmp/calls" DIES_AT=$at PATH="$tmp/dies:$PATH" bash "$tool" --passed "Need Docker" --list list new > /dev/null 2>&1 || code=$?
  if [ "$(cat calls)" -lt "$at" ]; then break; fi
  check "jq fails at call $at" 3 "$code"
done
check 'every call of jq was tried' 5 "$((at - 1))"
{ printf '# Mac only.\n\ninternal/a TestMac\n\n# Need Docker. The job containers runs them.\n# Two lines of comment.\ninternal/a TestDocker\n\ninternal/a TestCases/small\n\n# By hand.\ninternal/a TestHand\n'; } > groups
{ event pass internal/a TestDocker; event pass internal/a TestCases/small; event skip internal/a TestMac; } > e; run --passed 'Need Docker' --list groups e
check 'the whole group passed' 0 "$code"
check 'the group is counted' yes "$(has 'Need Docker: 2 of 2 passed here')"
event pass internal/a TestDocker > e; run --passed 'Need Docker' --list groups e
check 'a test of the group did not run' 1 "$code"
check 'it is named, and no other' 'skipped-tests: Need Docker: did not pass here: internal/a TestCases/small' "$(tail -1 <<< "$out")"
event skip internal/a TestCases/small > e2; run --passed 'Need Docker' --list groups e e2; check 'a test of the group was skipped' 1 "$code"
event pass internal/a TestCases/small > e3; run --passed 'Need Docker' --list groups e e2 e3; check 'skipped in one part, passed in another' 0 "$code"
event fail internal/a TestCases/small > e3; run --passed 'Need Docker' --list groups e e3; check 'a test of the group failed' 1 "$code"
event skip internal/b TestNew > e2; run --passed 'Need Docker' --list groups e e2
check 'both problems are named' $'skipped-tests: Skipped, but not named in groups: internal/b TestNew\nskipped-tests: Need Docker: did not pass here: internal/a TestCases/small' "$(tail -2 <<< "$out")"
{ event pass internal/a TestDocker; event pass internal/a TestCases/small; } > e2; event fail internal/a TestDocker > e3
run --passed 'Need Docker' --list groups e2 e3; check 'passed in one part, failed in another' 1 "$code"
run --passed 'Need Docker' --list groups e3 e2; check 'failed in one part, passed in another' 1 "$code"
printf '# Need Docker.\ninternal/a TestDocker\n# slow one:\ninternal/a TestSlow\n\n# By hand.\ninternal/a TestHand\n' > note; run --passed 'Need Docker' --list note e2
check 'a note between two tests does not end the group' 'skipped-tests: Need Docker: did not pass here: internal/a TestSlow' "$(tail -1 <<< "$out")"
{ event pass internal/a TestDocker; event pass internal/a TestSlow; } > e2; run --passed 'Need Docker' --list note e2
check 'a comment after an empty line ends it' yes "$(has 'Need Docker: 2 of 2 passed here')"
run --passed 'Need PostgreSQL' --list groups e; check 'a group that the list does not have' 3 "$code"
run --passed '' --list groups e; check 'an empty group' 2 "$code"
echo 'internal/a TestDocker needs Docker' > prose; run --list prose listed; check 'a list line that names no test' 3 "$code"
mkdir nojq; for c in bash cat grep awk; do ln -s "$(command -v $c)" "nojq/$c"; done
code=0; PATH="$tmp/nojq" bash "$tool" --list list listed > /dev/null 2>&1 || code=$?; check 'no jq' 3 "$code"

mkdir real; printf 'package real\n\nimport "testing"\n\nfunc TestRuns(t *testing.T) {}\nfunc TestCases(t *testing.T) {\n\tt.Run("two words", func(t *testing.T) { t.Skip("not today") })\n}\n' > real/real_test.go
if command -v go > /dev/null; then
  GOWORK=off GOTOOLCHAIN=local go test -count=1 -json ./real > e; run --list list e
  check 'a real run' yes "$(has '- real TestCases/two_words (real_test.go:7: not today)')"
  echo 'real TestCases/two_words' > ok; run --list ok e; check 'a real run with its list' 0 "$code"
else echo 'skipped-tests-test: a real run: left out, go is not installed'; fi
exit "$fail"
