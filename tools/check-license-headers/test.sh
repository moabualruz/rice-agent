#!/usr/bin/env bash
# Tests for check-license-headers. Run from anywhere: bash test.sh (exit 0 only when every case passes).
# Uses throwaway Git repositories in a private temporary directory that is always removed.
# The tool runs under the shell that runs this file, so /bin/bash on macOS tests Bash 3.2.
# shellcheck disable=SC2015 # ok never fails, so "a && ok || bad" is an if-then-else here
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOL="$HERE/check-license-headers"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/check-license-headers-test.XXXXXX")"
trap 'chmod -R u+rwX "$TMP"; rm -rf "$TMP"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_CEILING_DIRECTORIES="$TMP"
HEAD='// SPDX-License-Identifier: Apache-2.0'
OWNER='Copyright 2026 The example Authors'
fails=0
R=""
IN=.

ok() { printf '  ok   %s\n' "$1"; }
bad() { printf '  FAIL %s\n' "$1"; sed 's/^/       /' "$TMP/err" | head -n 8; fails=$((fails + 1)); }

# fresh: a new repository in $R with one good source, LICENSE and NOTICE.
fresh() {
  R="$(mktemp -d "$TMP/repo.XXXXXX")"
  git -C "$R" init -q
  mkdir -p "$R/sub/dir" "$R/vendored"
  printf '%s\npackage a\n' "$HEAD" >"$R/a.go"
  printf 'Apache License\nVersion 2.0, January 2004\n' >"$R/LICENSE"
  printf '%s\nLicensed under the Apache License, Version 2.0\n' "$OWNER" >"$R/NOTICE"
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
expect "a clean repository" 0 "clean, 1 sources"
expect "a clean repository with LICENSE and NOTICE" 0 "clean, 1 sources" --notice "$OWNER"
expect "help" 0 "Exit codes:" --help
grep -q '^Usage: check-license-headers ' "$TMP/out" && ok "help starts with Usage" || bad "help starts with Usage"

fresh; printf '\n\n\n\n%s\npackage a\n' "$HEAD" >"$R/a.go"
expect "header on line 5" 0 "clean"
fresh; printf '\n\n\n\n\n%s\npackage a\n' "$HEAD" >"$R/a.go"
expect "header on line 6" 1 "license-headers: a.go: no 'SPDX"
fresh; printf 'package a\n' >"$R/sub/dir/with space.go"
expect "a deep file with a space" 1 "license-headers: sub/dir/with space.go: "
fresh; : >"$R/empty.go"
expect "an empty source" 1 "empty.go"
fresh; printf 'package a\n' >"$R/one.go"; printf 'package a\n' >"$R/two.go"
expect "every finding is shown" 1 "2 finding(s), 3 sources"
grep -q 'one.go' "$TMP/err" && grep -q 'two.go' "$TMP/err" && ok "by name" || bad "by name"
expect "--limit shows less and says so" 1 "1 more not shown" --limit 1

fresh; printf 'package v\n' >"$R/vendored/v.go"
expect "a vendored copy counts" 1 "vendored/v.go"
expect "and is left out by --exclude" 0 "clean, 1 sources" --exclude vendored
printf 'package v\n' >"$R/sub/v.go"
expect "--exclude can repeat" 0 "clean, 1 sources" --exclude vendored --exclude sub
fresh; printf 'package a\n' >"$R/top.go"; IN=sub; expect "from a subdirectory the whole repository counts" 1 "top.go"; IN=.

fresh; printf 'fn main() {}\n' >"$R/m.rs"
expect "other suffixes only when named" 0 "clean, 1 sources"
expect "--ext rs" 1 "license-headers: m.rs" --ext rs
expect "--ext can repeat" 1 "1 finding(s), 2 sources" --ext rs --ext go

fresh; rm "$R/LICENSE" "$R/NOTICE"
expect "without --notice nobody looks at LICENSE" 0 "clean"
expect "LICENSE missing" 1 "LICENSE: missing" --notice "$OWNER"
expect "NOTICE missing" 1 "NOTICE: missing" --notice "$OWNER"
fresh; printf 'MIT License\n' >"$R/LICENSE"
expect "another license" 1 "LICENSE: not the Apache License 2.0" --notice "$OWNER"
fresh; printf 'Apache License, Version 2.0\n' >"$R/NOTICE"
expect "NOTICE without the owner" 1 "NOTICE: lacks '$OWNER'" --notice "$OWNER"
fresh; printf '%s\n' "$OWNER" >"$R/NOTICE"
expect "NOTICE without the license" 1 "NOTICE: does not name" --notice "$OWNER"

fresh; rm "$R/a.go"
expect "no source is not clean" 3 "nothing is known"
expect "unless it is allowed" 0 "clean, 0 sources" --allow-empty
expect "--allow-empty still checks NOTICE" 1 "NOTICE: lacks" --allow-empty --notice "somebody else"

fresh; printf 'package a\n' >"$R/gone.go"; ln -s nowhere "$R/link.go"; git -C "$R" add -A; rm "$R/gone.go"
(cd "$R" && "$BASH" "$TOOL") >"$TMP/out" 2>"$TMP/err" && ok "a deleted file and a dead link do not break it" || bad "a deleted file and a dead link do not break it"

for args in "--bogus" "path" "--limit" "--limit x" "--ext" "--ext .go" "--exclude" "--exclude :(top)a" "--notice"; do
  fresh
  # shellcheck disable=SC2086 # split on purpose
  expect "usage error: $args" 2 "--help' for usage" $args
done
fresh; expect "an empty --notice is a usage error" 2 "needs a text" --notice ""

mkdir "$TMP/plain" "$TMP/no-git"
rc=0; (cd "$TMP/plain" && "$BASH" "$TOOL" --allow-empty) >"$TMP/out" 2>"$TMP/err" || rc=$?
[ "$rc" -eq 3 ] && ok "outside of a repository nothing is known" || bad "outside of a repository: exit $rc, want 3"
rc=0; (cd "$TMP/plain" && PATH="$TMP/no-git" "$BASH" "$TOOL") >"$TMP/out" 2>"$TMP/err" || rc=$?
[ "$rc" -eq 3 ] && grep -q 'git is not installed' "$TMP/err" && ok "without git nothing is known" || bad "without git: exit $rc, want 3"
fresh; git -C "$R" add -A; printf 'broken' >"$R/.git/index"
rc=0; (cd "$R" && "$BASH" "$TOOL" --allow-empty) >"$TMP/out" 2>"$TMP/err" || rc=$?
[ "$rc" -eq 3 ] && ok "a broken index is not clean" || bad "a broken index: exit $rc, want 3"
if [ "$(id -u)" -ne 0 ]; then
  fresh; git -C "$R" add -A; chmod 000 "$R/a.go"
  rc=0; (cd "$R" && "$BASH" "$TOOL") >"$TMP/out" 2>"$TMP/err" || rc=$?
  [ "$rc" -eq 3 ] && ok "a file that cannot be read is not clean" || bad "a file that cannot be read: exit $rc, want 3"
fi

[ "$fails" -eq 0 ] || { printf 'check-license-headers: %s test(s) failed\n' "$fails"; exit 1; }
echo "check-license-headers: all tests passed"
