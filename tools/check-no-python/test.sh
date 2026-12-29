#!/usr/bin/env bash
# Tests for check-no-python. Run from anywhere: bash test.sh (exit 0 only when every case passes).
# Uses throwaway Git repositories in a private temporary directory that is always removed.
# The tool runs under the shell that runs this file, so /bin/bash on macOS tests Bash 3.2.
# shellcheck disable=SC2015 # ok never fails, so "a && ok || bad" is an if-then-else here
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOL="$HERE/check-no-python"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/check-no-python-test.XXXXXX")"
trap 'chmod -R u+rwX "$TMP"; rm -rf "$TMP"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_CEILING_DIRECTORIES="$TMP"
W='pyth''on'
fails=0
R=""
IN=.

ok() { printf '  ok   %s\n' "$1"; }
bad() { printf '  FAIL %s\n' "$1"; sed 's/^/       /' "$TMP/err" | head -n 8; fails=$((fails + 1)); }

# fresh: a new repository in $R with one clean script and a justfile that calls this check.
fresh() {
  R="$(mktemp -d "$TMP/repo.XXXXXX")"
  git -C "$R" init -q
  mkdir -p "$R/scripts" "$R/.github/workflows" "$R/.githooks" "$R/third party"
  printf 'echo hello\n' >"$R/scripts/run.sh"
  printf 'check:\n    bash scripts/check-no-%s.sh\n' "$W" >"$R/justfile"
  cp "$TOOL" "$R/scripts/check-no-$W.sh"
}
# expect NAME CODE TEXT [ARGS...]: TEXT must be in the output (both streams); stages everything first.
expect() {
  local name="$1" want="$2" text="$3" rc=0
  shift 3
  git -C "$R" add -A
  (cd "$R/$IN" && "$BASH" "$TOOL" "$@") >"$TMP/out" 2>"$TMP/err" || rc=$?
  if [ "$rc" -ne "$want" ]; then bad "$name: exit $rc, want $want"; return; fi
  if grep -qF -e "$text" "$TMP/out" "$TMP/err"; then ok "$name"; else bad "$name: no '$text'"; fi
}

fresh
expect "a clean repository with this check vendored and called" 0 "clean, 3 tracked files"
expect "help" 0 "Exit codes:" --help
grep -q '^Usage: check-no-' "$TMP/out" && ok "help starts with Usage" || bad "help starts with Usage"

for f in tool.py deep/er/tool.py requirements-dev.txt pyproject.toml Pipfile "with space.py"; do
  fresh; mkdir -p "$R/deep/er"; : >"$R/$f"
  expect "tracked file $f" 1 "no-python: $f"
done
fresh; : >"$R/$(printf 'two\nlines.py')"
expect "a newline in a name stays one finding" 1 "1 finding(s)"

for call in "$W x" "${W}3 -c 1" "/usr/bin/${W}3" "PIP install x" "pip3 install x" "uv run x"; do
  fresh; printf 'true\n%s\n' "$call" >"$R/scripts/with space.sh"
  expect "call '$call'" 1 "no-python: scripts/with space.sh:2: "
done
for f in .githooks/pre-commit .github/workflows/ci.yml justfile; do
  fresh; printf '%s x\n' "$W" >"$R/$f"
  expect "call in $f" 1 "no-python: $f:1:"
done
fresh; printf 'bash scripts/check-no-%s.sh; %s3 x\n' "$W" "$W" >"$R/scripts/both.sh"
expect "a call beside the name of this check" 1 "scripts/both.sh:1: bash scripts/<this check>; "
fresh; printf 'expect_fail no-%s bash scripts/check-no-%s.sh\n' "$W" "$W" >"$R/scripts/label.sh"
expect "the name of the rule is no call" 0 "clean"
fresh; printf 'my%sic\n' "$W" >"$R/scripts/word.sh"
expect "part of a longer word is no call" 0 "clean"
fresh; printf 'about %s\n' "$W" >"$R/README.md"
expect "text outside of the tooling is no call" 0 "clean"
fresh; printf 'a\000b\n%s x\n' "$W" >"$R/scripts/binary"
expect "a call in a file with a zero byte" 1 "scripts/binary:2:"

fresh; : >"$R/third party/a.py"
expect "a vendored folder counts" 1 "third party/a.py"
expect "and is left out by --exclude" 0 "clean" --exclude "third party"
mkdir -p "$R/scripts/v"; printf '%s x\n' "$W" >"$R/scripts/v/x.sh"
expect "--exclude can repeat and holds for calls too" 0 "clean" --exclude "third party" --exclude scripts/v
fresh; : >"$R/top.py"; IN=scripts; expect "from a subdirectory the whole repository counts" 1 "no-python: top.py"; IN=.

fresh; for i in 1 2 3 4 5; do : >"$R/$i.py"; done
expect "--limit shows less and says so" 1 "3 more not shown" --limit 2
expect "the total stays right" 1 "5 finding(s)" --limit 2
expect "--limit 0 shows all" 1 "no-python: 5.py" --limit 0

fresh; git -C "$R" add -A; git -C "$R" -c user.name=t -c user.email=t@t.invalid commit -qm x
ln -s nowhere "$R/scripts/link"; git -C "$R" add -A; rm "$R/scripts/run.sh"
(cd "$R" && "$BASH" "$TOOL") >"$TMP/out" 2>"$TMP/err" && ok "a deleted file and a dead link do not break it" || bad "a deleted file and a dead link do not break it"

for args in "--bogus" "path" "--limit" "--limit x" "--exclude" "--exclude :(top)a"; do
  fresh
  # shellcheck disable=SC2086 # split on purpose
  expect "usage error: $args" 2 "--help' for usage" $args
done
fresh; expect "an empty --exclude is a usage error" 2 "plain path" --exclude ""

mkdir "$TMP/plain" "$TMP/no-git"
rc=0; (cd "$TMP/plain" && "$BASH" "$TOOL") >"$TMP/out" 2>"$TMP/err" || rc=$?
[ "$rc" -eq 3 ] && ok "outside of a repository nothing is known" || bad "outside of a repository: exit $rc, want 3"
rc=0; (cd "$TMP/plain" && PATH="$TMP/no-git" "$BASH" "$TOOL") >"$TMP/out" 2>"$TMP/err" || rc=$?
[ "$rc" -eq 3 ] && grep -q 'git is not installed' "$TMP/err" && ok "without git nothing is known" || bad "without git: exit $rc, want 3"
fresh; expect "everything left out is not clean" 3 "nothing is known" --exclude '*'
fresh; git -C "$R" add -A; printf 'broken' >"$R/.git/index"
rc=0; (cd "$R" && "$BASH" "$TOOL") >"$TMP/out" 2>"$TMP/err" || rc=$?
[ "$rc" -eq 3 ] && ok "a broken index is not clean" || bad "a broken index: exit $rc, want 3"
if [ "$(id -u)" -ne 0 ]; then
  fresh; git -C "$R" add -A; chmod 000 "$R/scripts/run.sh"
  rc=0; (cd "$R" && "$BASH" "$TOOL") >"$TMP/out" 2>"$TMP/err" || rc=$?
  [ "$rc" -eq 3 ] && ok "a file that cannot be read is not clean" || bad "a file that cannot be read: exit $rc, want 3"
fi

[ "$fails" -eq 0 ] || { printf 'check-no-python: %s test(s) failed\n' "$fails"; exit 1; }
echo "check-no-python: all tests passed"
