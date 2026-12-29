#!/usr/bin/env bash
# Tests for check-forbidden. Run from anywhere: bash test.sh (exit 0 only when every case passes).
# Uses throwaway Git repositories in a private temporary directory that is always removed.
# The tool runs under the shell that runs this file, so /bin/bash on macOS tests Bash 3.2.
# shellcheck disable=SC2015 # ok never fails, so "a && ok || bad" is an if-then-else here
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOL="$HERE/check-forbidden"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/check-forbidden-test.XXXXXX")"
trap 'chmod -R u+rwX "$TMP"; rm -rf "$TMP"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_CEILING_DIRECTORIES="$TMP"
fails=0
R=""
IN=.
BOTH=(--strings lists/strings.txt --rules lists/rules.txt)

ok() { printf '  ok   %s\n' "$1"; }
bad() { printf '  FAIL %s\n' "$1"; sed 's/^/       /' "$TMP/err" | head -n 8; fails=$((fails + 1)); }

# fresh: a new repository in $R with both lists and one clean file.
fresh() {
  R="$(mktemp -d "$TMP/repo.XXXXXX")"
  git -C "$R" init -q
  mkdir -p "$R/lists" "$R/sub" "$R/vendored"
  printf '# modules that must not come back\n\nexample.org/old-module\na.b*c\n' >"$R/lists/strings.txt"
  printf '# label<TAB>expression\naddress\t192\\.0\\.2\\.[0-9]+\nhost\t(^|[^a-z])secret-box\n' >"$R/lists/rules.txt"
  printf 'hello\n' >"$R/file.txt"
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
expect "a clean repository; the lists do not find themselves" 0 "clean, 4 rules" "${BOTH[@]}"
expect "help" 0 "Exit codes:" --help
grep -q '^Usage: check-forbidden ' "$TMP/out" && ok "help starts with Usage" || bad "help starts with Usage"

printf 'one\nimport example.org/old-module/x\n' >"$R/sub/with space.txt"
expect "a fixed string, with the line in the list" 1 "forbidden: sub/with space.txt:2: strings.txt line 3" "${BOTH[@]}"
printf 'example.org/OLD-module\naxbbc\n' >"$R/sub/with space.txt"
expect "fixed strings are exact, no expression, no other case" 0 "clean" "${BOTH[@]}"
printf 'at 192.0.2.7:80\non Secret-Box\n' >"$R/sub/with space.txt"
expect "an expression" 1 "forbidden: sub/with space.txt:1: address" "${BOTH[@]}"
expect "in any case" 1 "forbidden: sub/with space.txt:2: host" "${BOTH[@]}"
expect "the total" 1 "2 finding(s), 4 rules" "${BOTH[@]}"
if grep -q '192.0.2.7\|Secret-Box' "$TMP/err" "$TMP/out"; then bad "the found text is never printed"; else ok "the found text is never printed"; fi
expect "--limit shows less and says so" 1 "1 more not shown" "${BOTH[@]}" --limit 1
fresh; printf 'at 192.0.2.7\r\n' >"$R/$(printf 'two\nlines.txt')"
expect "a newline in a name stays one finding" 1 "1 finding(s)" "${BOTH[@]}"
fresh; printf 'x 192.0.2.7' >"$R/last.txt"
expect "a last line without its end" 1 "last.txt:1: address" "${BOTH[@]}"
fresh; printf 'x 192.0.2.7\n' >"$R/top.txt"; IN=sub
expect "from a subdirectory the whole repository counts" 1 "top.txt:1" --strings ../lists/strings.txt --rules ../lists/rules.txt; IN=.
fresh; printf '#c\r\naddress\t192\\.0\\.2\\.1$\r\n' >"$R/lists/rules.txt"; printf '192.0.2.1\n' >"$R/f"
expect "a list with Windows line ends" 1 "f:1: address" --rules lists/rules.txt
fresh; cp "$R/lists/rules.txt" "$TMP/outside.txt"; printf '192.0.2.1\n' >"$R/f"
expect "a list outside of the repository" 1 "f:1: address" --rules "$TMP/outside.txt"

fresh; printf 'x 192.0.2.7\n' >"$R/vendored/v.txt"; printf 'x 192.0.2.7\n' >"$R/sub/s.txt"
expect "a vendored folder counts" 1 "vendored/v.txt:1" "${BOTH[@]}"
expect "--exclude can repeat" 0 "clean" "${BOTH[@]}" --exclude vendored --exclude sub

fresh; printf 'x 192.0.2.7\ny 192.0.2.7\n' >"$R/doc.md"; printf '# known\ndoc.md\tx 192.0.2.7\n' >"$R/lists/allow.txt"
expect "an allowed line is left out, the next one is not" 1 "doc.md:2: address" "${BOTH[@]}" --allow lists/allow.txt
expect "exactly one finding stays" 1 "1 finding(s)" "${BOTH[@]}" --allow lists/allow.txt
printf 'x 192.0.2.7\n' >"$R/doc.md"
expect "with only the allowed line it is clean" 0 "clean" "${BOTH[@]}" --allow lists/allow.txt
printf 'x 192.0.2.7 \n' >"$R/doc.md"
expect "a changed line is not allowed any more" 1 "doc.md:1: address" "${BOTH[@]}" --allow lists/allow.txt
printf 'gone\n' >"$R/doc.md"
expect "an entry that is not needed" 1 "allow.txt line 2 is not needed" "${BOTH[@]}" --allow lists/allow.txt
printf 'doc.md x\n' >"$R/lists/allow.txt"
expect "a broken --allow entry" 3 "allow.txt is not" "${BOTH[@]}" --allow lists/allow.txt

fresh; printf 'x 192.0.2.7\n' >"$R/sub/mid.dat"; printf 'a\000b\n' >"$R/sub/real.dat"; printf 'z\n' >"$R/z.txt"; printf '*.dat binary\n' >"$R/.gitattributes"
expect "a text file marked as binary is a finding, real binary is not" 1 "sub/mid.dat: text, but .gitattributes" "${BOTH[@]}"
expect "exactly the text file" 1 "1 finding(s)" "${BOTH[@]}"
expect "and can be left out" 0 "clean" "${BOTH[@]}" --exclude '*.dat'
printf 'a\000b\n' >"$R/a.bin"; printf 'x -diff\n' >"$R/.gitattributes"; printf 'text\n' >"$R/x"; rm "$R/sub/mid.dat"
expect "-diff counts too" 1 "forbidden: x: text, but" "${BOTH[@]}"

for list in --strings --rules --allow; do
  fresh; expect "$list: the file is missing" 3 "is missing, nothing is known" --strings lists/strings.txt "$list" lists/none.txt
  printf '# only a comment\n\n' >"$R/lists/none.txt"
  expect "$list: the file is empty" 3 "is empty, nothing is known" --strings lists/strings.txt "$list" lists/none.txt
done
fresh; printf 'good\tzzz\nbroken\t[a\n' >"$R/lists/rules.txt"
expect "a broken expression" 3 "the rule broken cannot be used" "${BOTH[@]}"
fresh; printf 'no tab here\n' >"$R/lists/rules.txt"
expect "a rule without a label" 3 "rules.txt line 1 is not" "${BOTH[@]}"

for args in "" "--bogus" "path" "--strings" "--limit x --strings lists/strings.txt" "--exclude :(top)a" "--allow a --allow b"; do
  fresh
  # shellcheck disable=SC2086 # split on purpose
  expect "usage error: $args" 2 "--help' for usage" $args
done
fresh; expect "an empty --exclude is a usage error" 2 "needs a value" --exclude ""

mkdir "$TMP/plain" "$TMP/no-git"
rc=0; (cd "$TMP/plain" && "$BASH" "$TOOL" --rules "$TMP/outside.txt") >"$TMP/out" 2>"$TMP/err" || rc=$?
[ "$rc" -eq 3 ] && ok "outside of a repository nothing is known" || bad "outside of a repository: exit $rc, want 3"
rc=0; (cd "$TMP/plain" && PATH="$TMP/no-git" "$BASH" "$TOOL" --rules x) >"$TMP/out" 2>"$TMP/err" || rc=$?
[ "$rc" -eq 3 ] && grep -q 'git is not installed' "$TMP/err" && ok "without git nothing is known" || bad "without git: exit $rc, want 3"
fresh; expect "everything left out is not clean" 3 "no tracked file" "${BOTH[@]}" --exclude '*'
fresh; git -C "$R" add -A; printf 'broken' >"$R/.git/index"
rc=0; (cd "$R" && "$BASH" "$TOOL" "${BOTH[@]}") >"$TMP/out" 2>"$TMP/err" || rc=$?
[ "$rc" -eq 3 ] && ok "a broken index is not clean" || bad "a broken index: exit $rc, want 3"
fresh; git -C "$R" add -A; rm "$R/file.txt"; ln -s nowhere "$R/link"; git -C "$R" add link
rc=0; (cd "$R" && "$BASH" "$TOOL" "${BOTH[@]}") >"$TMP/out" 2>"$TMP/err" || rc=$?
[ "$rc" -eq 0 ] && ok "a deleted file and a dead link do not break it" || bad "a deleted file and a dead link: exit $rc, want 0"
if [ "$(id -u)" -ne 0 ]; then
  for f in file.txt lists/rules.txt; do
    fresh; git -C "$R" add -A; chmod 000 "$R/$f"
    rc=0; (cd "$R" && "$BASH" "$TOOL" "${BOTH[@]}") >"$TMP/out" 2>"$TMP/err" || rc=$?
    [ "$rc" -eq 3 ] && ok "unreadable $f is not clean" || bad "unreadable $f: exit $rc, want 3"
  done
fi

[ "$fails" -eq 0 ] || { printf 'check-forbidden: %s test(s) failed\n' "$fails"; exit 1; }
echo "check-forbidden: all tests passed"
