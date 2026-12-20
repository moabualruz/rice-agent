#!/usr/bin/env bash
# Tests for pre-push-fast in scratch repositories with a real Go toolchain. Run: bash test.sh
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tool="$here/pre-push-fast"
for name in $(git rev-parse --local-env-vars); do unset "$name"; done
unset PRE_PUSH_SKIP_TESTS PRE_PUSH_TEST_SECONDS PRE_PUSH_LINT_SECONDS PRE_PUSH_FULL_GATE_PASSED
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t GOWORK=off GOFLAGS='' GIT_CONFIG_GLOBAL=/dev/null
mkdir -p "$tmp/repo/a" "$tmp/repo/b" "$tmp/repo/scripts" "$tmp/bin"
cd "$tmp/repo"
cp "$here/../check-no-dashes/check-no-dashes" scripts/check-no-dashes.sh
printf 'module example.test/m\n\ngo 1.24\n' > go.mod
printf 'package a\n\nfunc A() int { return 1 }\n' > a/a.go
printf 'package b\n\nimport "testing"\n\nfunc TestBroken(t *testing.T) { t.Fatal("unrelated package") }\n' > b/b_test.go
# A harmless rule for the real scanner, so that no secret pattern has to live in this file.
cat > .gitleaks.toml <<'C'
title = "fixture"
[[rules]]
id = "fixture-only-marker"
description = "marker of these tests"
regex = '''PLANTED-[A-Z]+'''
C
git init -q -b main . && git add -A && git commit -qm base
git update-ref refs/remotes/origin/main HEAD
export PATH="$tmp/bin:$PATH"

fails=''
expect() { # name status needle command...
  local name="$1" want="$2" needle="$3" got=0 out
  shift 3
  out="$("$@" 2>&1)" || got=$?
  if [ "$got" = "$want" ] && case "$out" in *"$needle"*) true ;; *) false ;; esac; then printf 'ok   %s\n' "$name"
  else printf 'FAIL %s: exit %s, want %s with "%s"\n%s\n' "$name" "$got" "$want" "$needle" "$out"; fails="$fails $name"; fi
}
start() { git checkout -q --detach origin/main; }
change() { # path content
  mkdir -p "$(dirname "$1")"
  printf '%b' "$2" > "$1"
  git add -A
  git commit -qm change
}
one() { # name status needle path content
  start
  change "$4" "$5"
  expect "$1" "$2" "$3" "$tool"
}
tests() { printf 'package a\\n\\nimport (\\n\\t"testing"\\n\\t"time"\\n)\\n\\nfunc TestA(t *testing.T) { %s }\\n\\nfunc TestB(t *testing.T) { %s }\\n' "$1" "$2"; }

expect help 0 'Usage: pre-push-fast' "$tool" --help
expect bad-option 2 'unknown argument' "$tool" --nope
start
expect unchanged 0 'no file differs' "$tool"
one docs 0 'fast checks passed' README.md 'text\n'
one dash 1 'EM-DASH' README.md 'a \0342\0200\0224 b\n'
one format 1 'gofmt needed' a/a.go 'package a\nfunc  A() int { return 1 }\n'
one unparsable-go 1 'gofmt cannot read' a/a.go 'package a\nfunc {\n'
one vet 1 'go vet failed' a/a.go 'package a\n\nimport "fmt"\n\nfunc A() int { fmt.Printf("%%d", "x"); return 1 }\n'
one shell-syntax 1 'shell syntax' scripts/x.sh 'if true; then\n'
one hook-syntax 1 'shell syntax' .githooks/pre-commit '#!/usr/bin/env bash\nif true; then\n'
one passing-test 0 'tests of 1 changed packages: ok' a/a_test.go "$(tests 'time.Sleep(0)' 'time.Sleep(0)')"
one failing-test 1 'failed' a/a_test.go "$(tests 't.Fatal("x")' 'time.Sleep(0)')"
one other-platform 0 'left to CI' w/only_windows.go 'package w\n'
start; mkdir -p n; printf 'module example.test/n\n\ngo 1.24\n' > n/go.mod; change n/n.go 'package n\n'
expect module-in-directory 0 'belongs to the module' "$tool"

# A failure that happened before the budget ended must fail the push: go test holds it back without -json.
export PRE_PUSH_TEST_SECONDS=12
one failure-then-slow-test 1 'failed' a/a_test.go "$(tests 't.Fatal("x")' 'time.Sleep(time.Minute)')"
one slow-without-failure 0 'not finished; no failure seen until then, the required CI check decides' a/a_test.go "$(tests 'time.Sleep(0)' 'time.Sleep(time.Minute)')"
unset PRE_PUSH_TEST_SECONDS
export PRE_PUSH_SKIP_TESTS='/a$'
one skipped-package 0 'are left to CI' a/a_test.go "$(tests 't.Fatal("x")' 'time.Sleep(0)')"
unset PRE_PUSH_SKIP_TESTS
expect budget-failure-seen 1 'failed' "$tool" --budget 2 js -- bash -c 'echo "Tests  1 failed"; sleep 30'
expect budget-no-failure 0 'not finished' "$tool" --budget 2 js -- bash -c 'echo "Tests  0 failed"; sleep 30'
expect budget-exit-code 1 'failed' "$tool" --budget 9 js -- bash -c 'exit 3'

# Secrets: a commit that a later one reverts is pushed all the same.
start; change leak.txt 'PLANTED-SECRET\n'; git rm -q leak.txt; git commit -qm revert
expect net-zero-secret 1 'gitleaks found a secret' "$tool"
expect history-secret 1 'gitleaks found a secret' "$tool" --history

# Pushed refs come from standard input.
zero=0000000000000000000000000000000000000000
hook() { local refs="$1"; shift; printf '%b' "$refs" | "$tool" --hook "$@"; }
start; change leak.txt 'PLANTED-SECRET\n'; leaked="$(git rev-parse HEAD)"; start; change ok.txt 'fine\n'; clean="$(git rev-parse HEAD)"
expect hook-other-ref-secret 1 'gitleaks found a secret' hook "refs/heads/x $leaked refs/heads/x $zero\n"
expect hook-second-ref-secret 1 'gitleaks found a secret' hook "refs/heads/y $clean refs/heads/y $zero\nrefs/heads/x $leaked refs/heads/x $zero\n"
expect hook-no-final-newline 1 'gitleaks found a secret' hook "refs/heads/x $leaked refs/heads/x $zero"
expect hook-clean 0 'fast checks passed' hook "refs/heads/y $clean refs/heads/y $zero\n"
expect hook-delete 0 'no commit is pushed' hook "(delete) $zero refs/heads/x $leaked\n"
start
expect hook-not-checked-out 0 'not checked out' hook "refs/heads/y $clean refs/heads/y $zero\n"

# Nothing passes by the required check: main takes only a commit that its caller vouches for, a tag only one of main.
passed() { local commit="$1"; shift; PRE_PUSH_FULL_GATE_PASSED="$commit" hook "$@"; }
released="$(git rev-parse origin/main)"
git checkout -q --detach "$clean"
git tag -f -a -m annotated beside "$clean" >/dev/null; git tag -f -a -m annotated on "$released" >/dev/null
expect push-branch 0 "fast checks passed" hook "refs/heads/y $clean refs/heads/y $zero\n"
expect push-branch-named-like-main 0 "fast checks passed" hook "refs/heads/y $clean refs/heads/fix/main $zero\n"
expect push-main 1 "no direct push to main: open a pull request" hook "refs/heads/main $clean refs/heads/main $released\n"
expect push-other-name-to-main 1 "no direct push to main" hook "HEAD $clean refs/heads/main $released\n"
expect push-main-after-a-branch 1 "no direct push to main" hook "refs/heads/y $clean refs/heads/y $zero\nHEAD $clean refs/heads/main $released\n"
expect push-main-with-full-base 1 "no direct push to main" hook "HEAD $clean refs/heads/main $released\n" --base refs/remotes/origin/main
# However the base is written, its branch is the protected one.
git update-ref refs/remotes/origin/release/1.0 "$released"; git update-ref refs/remotes/up/stream/main "$released"
git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
git config remote.up/stream.url "$tmp/none"
for base in origin/release/1.0 refs/remotes/origin/release/1.0; do
  expect "base-$base" 1 "no direct push to release/1.0" hook "HEAD $clean refs/heads/release/1.0 $released\n" --base "$base"
done
for base in origin/HEAD remotes/origin/main up/stream/main; do
  expect "base-$base" 1 "no direct push to main" hook "HEAD $clean refs/heads/main $released\n" --base "$base"
done
# A local branch is no base: it can be ahead of what was merged.
for base in main refs/heads/main origin "$released"; do
  expect "base-local-$base" 1 "is not a fetched branch of a remote" hook "refs/tags/v1 $clean refs/tags/v1 $zero\n" --base "$base"
done
git config --unset remote.up/stream.url
git update-ref -d refs/remotes/origin/release/1.0; git update-ref -d refs/remotes/up/stream/main
git symbolic-ref -d refs/remotes/origin/HEAD
# A local branch or a tag that has the name of the fetched one does not take its place.
git update-ref refs/heads/origin/main "$clean"; git update-ref refs/tags/origin/main "$clean"
expect same-name-push-main 1 "no direct push to main" hook "HEAD $clean refs/heads/main $released\n"
expect same-name-tag 1 "its commit is not on origin/main" hook "refs/tags/v1 $clean refs/tags/v1 $zero\n"
git update-ref -d refs/remotes/origin/main
expect same-name-not-fetched-push 1 "is not a fetched branch of a remote" hook "HEAD $clean refs/heads/main $released\n"
expect same-name-not-fetched-delete 1 "is not a fetched branch of a remote" hook "(delete) $zero refs/heads/main $released\n"
# Nor does a fetched branch whose name only begins like it.
git update-ref refs/remotes/origin/main/HEAD "$clean"
expect longer-name-delete 1 "is not a fetched branch of a remote" hook "(delete) $zero refs/heads/main $released\n"
expect longer-name-tag 1 "is not a fetched branch of a remote" hook "refs/tags/v1 $clean refs/tags/v1 $zero\n"
git update-ref -d refs/remotes/origin/main/HEAD
expect same-name-not-fetched-tag 1 "is not a fetched branch of a remote" hook "refs/tags/v1 $clean refs/tags/v1 $zero\n"
git update-ref refs/remotes/origin/main "$released"
git update-ref -d refs/heads/origin/main; git update-ref -d refs/tags/origin/main
for other in tree history; do
  expect "hook-with-$other" 2 "--hook checks the pushed refs" hook "HEAD $clean refs/heads/main $released\n" "--$other"
done
expect push-typed-with-spaces 1 "no direct push to main" hook "HEAD^{/a HEAD b} $clean refs/heads/main $released\n"
expect push-main-gate-passed 0 "the caller states that $clean passed the full gate" passed "$clean" "HEAD $clean refs/heads/main $released\n"
expect push-main-other-commit-passed 1 "no direct push to main" passed "$released" "HEAD $clean refs/heads/main $released\n"
expect push-main-passed-is-no-switch 1 "no direct push to main" passed 1 "HEAD $clean refs/heads/main $released\n"
expect push-main-passed-still-scans 1 "gitleaks found a secret" passed "$leaked" "HEAD $leaked refs/heads/main $released\n"
expect push-tag-on-main 0 "no leaks found" hook "refs/tags/v1 $released refs/tags/v1 $zero\n"
expect push-annotated-tag-on-main 0 "no leaks found" hook "refs/tags/on $(git rev-parse on) refs/tags/on $zero\n"
expect push-tag-beside-main 1 "tag v1 is refused: its commit is not on origin/main" hook "refs/tags/v1 $clean refs/tags/v1 $zero\n"
expect push-annotated-tag-beside-main 1 "tag beside is refused" hook "refs/tags/beside $(git rev-parse beside) refs/tags/beside $zero\n"
expect push-tag-beside-main-gate-passed 1 "tag v1 is refused" passed "$clean" "refs/tags/v1 $clean refs/tags/v1 $zero\n"
expect push-tag-without-base 1 "origin/none is not a fetched branch of a remote" hook "refs/tags/v1 $released refs/tags/v1 $zero\n" --base origin/none
expect delete-tag 0 "no commit is pushed" hook "(delete) $zero refs/tags/v1 $released\n"
expect delete-main 1 "this push would delete main" hook "(delete) $zero refs/heads/main $released\n"
expect delete-main-gate-passed 1 "this push would delete main" passed "$released" "(delete) $zero refs/heads/main $released\n"
# And with a real push: the remote keeps what it had.
git init -q --bare "$tmp/remote.git"; git push -q "$tmp/remote.git" "$released:refs/heads/main"
mkdir "$tmp/hooks"; printf "#!/usr/bin/env bash\nexec \"%s\" --hook\n" "$tool" > "$tmp/hooks/pre-push"; chmod +x "$tmp/hooks/pre-push"
expect real-push-main 1 "no direct push to main" git -c core.hooksPath="$tmp/hooks" push "$tmp/remote.git" "$clean:refs/heads/main"
expect real-push-main-changed-nothing 0 "$released" git --git-dir="$tmp/remote.git" rev-parse refs/heads/main
expect real-push-branch 0 "fast checks passed" git -c core.hooksPath="$tmp/hooks" push "$tmp/remote.git" "$clean:refs/heads/y"
git tag -d beside on >/dev/null
start

# A merge can add a line that is in none of its parents.
merge() { # number of side branches
  local n sides=()
  start; change base.txt 'x\n'
  for ((n = 1; n <= $1; n++)); do
    git checkout -q --detach origin/main; change "side$n.txt" 'x\n'; sides+=("$(git rev-parse HEAD)")
  done
  start; change top.txt 'x\n'
  git merge -q --no-commit "${sides[@]}" >/dev/null 2>&1
  printf 'PLANTED-SECRET\n' > evil.txt; git add evil.txt; git commit -qm merge; git rm -q evil.txt; git commit -qm gone
}
merge 1; expect merge-only-secret 1 'gitleaks found a secret' "$tool"
merge 2; expect octopus-merge-secret 1 'gitleaks found a secret' "$tool"

# Only the tip that the remote reports tells what it has: no remote-tracking ref may hide a commit.
start; change leak.txt 'PLANTED-SECRET\n'; git rm -q leak.txt; git commit -qm gone; published="$(git rev-parse HEAD)"
old="$(git rev-parse origin/main)"
git update-ref refs/remotes/origin/old "$published"
expect hook-stale-tracking-ref 1 'gitleaks found a secret' hook "refs/heads/x $published refs/heads/x $zero\n"
git update-ref -d refs/remotes/origin/old
git update-ref refs/remotes/origin/main "$published"
expect hook-tracking-main-is-ahead 1 'gitleaks found a secret' hook "refs/heads/x $published refs/heads/x $old\n"
expect hook-unavailable-tip 1 'gitleaks found a secret' hook "refs/heads/x $published refs/heads/x 1111111111111111111111111111111111111111\n"
change ok.txt 'fine\n'; next="$(git rev-parse HEAD)"
expect hook-new-branch-scans-history 1 'gitleaks found a secret' hook "refs/heads/x $next refs/heads/x $zero\n"
expect hook-tip-has-it 0 'fast checks passed' hook "refs/heads/x $next refs/heads/x $published\n"
git update-ref refs/remotes/origin/main "$old"
# The scanner runs for every pushed ref, also when nothing seems to be new.
printf '#!/usr/bin/env bash\necho started >> "%s"\nexit 1\n' "$tmp/started" > "$tmp/bin/gitleaks"; chmod +x "$tmp/bin/gitleaks"
expect hook-scanner-always-starts 1 'found a secret or failed' hook "refs/heads/x $next refs/heads/x $next\n"
expect scanner-did-start 0 started cat "$tmp/started"
rm "$tmp/bin/gitleaks"
expect hook-nothing-new 0 'no leaks found' hook "refs/heads/x $next refs/heads/x $next\n"
expect hook-not-a-commit 1 'is not a commit' hook "refs/tags/t $(git rev-parse 'HEAD^{tree}') refs/tags/t $zero\n"

# Format and syntax are those of the pushed commit, whatever the files on disk say.
start; change a/a.go 'package a\nfunc  A() int { return 1 }\n'; gofmt -w a/a.go
expect unstaged-fix-hides-nothing 1 'gofmt needed' "$tool"
git checkout -q -- a/a.go; rm a/a.go; expect missing-file-hides-nothing 1 'gofmt needed' "$tool"; git checkout -q -- a/a.go
start; change x.go 'package m\nfunc  X() {}\n'; unformatted="$(git rev-parse HEAD)"; start
expect format-of-other-ref 1 'gofmt needed' hook "refs/heads/x $unformatted refs/heads/x $zero\n"

# A deletion changes its package too.
start; change a/init.go 'package a\n\nfunc init() { ready = true }\n\nvar ready bool\n'
change a/state.go 'package a\n\nvar set bool\n'; change a/init.go 'package a\n\nfunc init() { set = true }\n'
change a/a_test.go 'package a\n\nimport "testing"\n\nfunc TestSet(t *testing.T) {\n\tif !set {\n\t\tt.Fatal("not set")\n\t}\n}\n'
git update-ref refs/remotes/origin/main HEAD; git rm -q a/init.go; git commit -qm gone
expect deleted-go-file 1 'failed' "$tool"
git rm -qr a; git commit -qm gone; expect deleted-package 0 'was removed' "$tool"
git update-ref refs/remotes/origin/main "$old"

# Errors while finding the changes stop the push.
start; change ok.txt 'fine\n'
expect unknown-base 1 'no merge base' "$tool" --base origin/absent
broken() { # git subcommand that fails
  cat > "$tmp/bin/git" <<S
#!/usr/bin/env bash
for arg in "\$@"; do [ "\$arg" != "$1" ] || { echo "fatal: planted" >&2; exit 128; }; done
PATH="\${PATH#$tmp/bin:}" exec git "\$@"
S
  chmod +x "$tmp/bin/git"
}
broken --name-only; expect diff-error 1 'cannot determine the changed files' "$tool"
broken merge-base; expect merge-base-error 1 'no merge base' "$tool"
broken log; expect scanner-hides-git-error 1 'the secret scan did not finish' "$tool"
# The git log of the scanner ends early without a word, as after a kill; gitleaks then reports no leaks.
cat > "$tmp/bin/git" <<S
#!/usr/bin/env bash
PATH="\${PATH#$tmp/bin:}"
for arg in "\$@"; do [ "\$arg" != log ] || { git "\$@" | head -n 5; exit 137; }; done
exec git "\$@"
S
chmod +x "$tmp/bin/git"
expect scanner-git-stops-silently 1 'it did not read the whole git log' "$tool" --history
broken checkout-index; expect pushed-files-error 1 'cannot read the pushed files' "$tool"
broken status; expect status-error 1 'git status failed' "$tool"
broken ls-files; expect tree-list-error 1 'ls-files failed' "$tool" --tree
rm "$tmp/bin/git"
start; change a/a_test.go "$(tests 'time.Sleep(0)' 'time.Sleep(0)')"
cat > "$tmp/bin/go" <<S
#!/usr/bin/env bash
[ "\$1" != list ] || exit 1
PATH="\${PATH#$tmp/bin:}" exec go "\$@"
S
chmod +x "$tmp/bin/go"; expect go-list-error 1 'go list failed' "$tool"; rm "$tmp/bin/go"

cat > "$tmp/bin/gitleaks" <<'S'
#!/usr/bin/env bash
kill -KILL $$
S
chmod +x "$tmp/bin/gitleaks"
start; change ok.txt 'fine\n'; expect unfinished-scan 1 'found a secret or failed' "$tool"
mkdir "$tmp/few"
rm "$tmp/bin/gitleaks"
for name in bash git awk grep mktemp rm cat dirname sort; do ln -s "$(command -v "$name")" "$tmp/few/$name"; done
expect missing-scanner-history 1 'nothing is pushed without a secret scan' env PATH="$tmp/few" "$tool" --history
expect missing-scanner 1 'nothing is pushed without a secret scan' env PATH="$tmp/few" "$tool"
printf '#!/usr/bin/env bash\n' > "$tmp/bin/gitleaks"; chmod +x "$tmp/bin/gitleaks"
expect silent-scanner 1 'the secret scan did not finish' "$tool"; rm "$tmp/bin/gitleaks"
start; expect clean-history 0 'history: no secret found' "$tool" --history
git clone -q --depth 1 "file://$PWD" "$tmp/shallow"
# shellcheck disable=SC2016 # the inner bash expands its own arguments
expect shallow-history 1 'shallow clone' bash -c 'cd "$1" && "$2" --history' _ "$tmp/shallow" "$tool"
start; change a/a_test.go "$(tests 'time.Sleep(0)' 'time.Sleep(0)')"
expect caller-goflags 0 'tests of 1 changed packages: ok' env GOFLAGS=-run=Nothing=bad "$tool"

printf 'GOFLAGS=-run=Nothing=bad\n' > "$tmp/goenv"
expect go-env-goflags 0 'tests of 1 changed packages: ok' env GOENV="$tmp/goenv" "$tool"
expect child-exits-124 1 'self: failed' "$tool" --budget 30 self -- bash -c 'exit 124'
expect budget-really-spent 0 'not finished; no failure seen until then, the required CI check decides' "$tool" --budget 1 slow -- sleep 41.7
for ((i = 0; i < 20; i++)); do pgrep -f 'sleep 41[.]7' >/dev/null || break; sleep 0.1; done
expect no-process-left 1 '' pgrep -f 'sleep 41[.]7'
expect kill-what-ignores-the-limit 0 'not finished; no failure seen until then, the required CI check decides' "$tool" --budget 1 stubborn -- bash -c 'trap "" TERM; sleep 43.7 & wait; sleep 43.7'
expect no-stubborn-process-left 1 '' pgrep -f 'sleep 43[.]7'
expect tap-failure-then-slow 1 'tap: failed' "$tool" --budget 1 tap -- bash -c 'echo "not ok 1 - x"; sleep 9'
expect failure-mark-of-the-stop 0 'not finished; no failure seen until then, the required CI check decides' "$tool" --budget 1 node -- bash -c 'trap "echo \"✖ a.test.js\"; exit 1" TERM; sleep 9 & wait'
expect failure-then-stop 1 'node: failed' "$tool" --budget 1 node -- bash -c 'trap "exit 1" TERM; echo "✖ a.test.js"; sleep 9 & wait'
expect leader-ends-with-a-child-running 1 'leader: failed' "$tool" --budget 5 leader -- bash -c 'sleep 45.7 & exit 124'
expect leader-child-is-gone 1 '' pgrep -f '^sleep 45[.]7'
expect leader-passes-with-a-child-running 0 'leader: ok' "$tool" --budget 5 leader -- bash -c 'sleep 46.7 & exit 0'
expect passed-leader-child-is-gone 1 '' pgrep -f '^sleep 46[.]7'
# The command ends by itself just after the limit: a slow wc leaves it the time, and it waits for the mark of that wc.
cat > "$tmp/bin/wc" <<S
#!/usr/bin/env bash
PATH="\${PATH#$tmp/bin:}" command wc "\$@"; status=\$?
: > "$tmp/counted"
sleep 0.5
exit "\$status"
S
chmod +x "$tmp/bin/wc"
after_the_limit() { # first output, exit status
  rm -f "$tmp/counted"
  # shellcheck disable=SC2016 # the started shell expands these
  "$tool" --budget 1 late -- bash -c 'echo "$1"; while [ ! -e "$2" ]; do sleep 0.05; done; exit "$3"' _ "$1" "$tmp/counted" "$2"
}
expect failure-then-exit-0-after-the-limit 1 'late: failed' after_the_limit 'not ok 1 - early' 0
expect exit-0-after-the-limit 0 'late: 1s budget spent, not finished' after_the_limit 'ok 1 - early' 0
expect exit-3-after-the-limit 1 'late: failed' after_the_limit 'ok 1 - early' 3
rm "$tmp/bin/wc"
expect lint-finding-then-slow 1 'lint: failed' "$tool" --budget 1 lint -- bash -c 'echo "a/a.go:3:1: unused (unused)"; sleep 9'
printf '#!/usr/bin/env bash\necho "grep: planted" >&2\nexit 2\n' > "$tmp/bin/grep"; chmod +x "$tmp/bin/grep"
expect unreadable-log 1 'gone: failed' "$tool" --budget 1 gone -- bash -c 'echo text; sleep 9'; rm "$tmp/bin/grep"
expect command-not-found 1 'absent: failed' "$tool" --budget 5 absent -- no-such-command-here
"$tool" --budget 60 stopped -- sleep 44.7 & hook_pid=$!; sleep 1; kill -TERM "$hook_pid"; wait "$hook_pid" 2>/dev/null || true
expect interrupted-hook-leaves-nothing 1 '' pgrep -f '^sleep 44[.]7'
printf '\n' >> a/a.go; expect dirty-tree-tests 0 'vet, lint and tests are left to CI' "$tool"; git checkout -q -- a/a.go
: > forgotten.go; expect untracked-file-tests 0 'vet, lint and tests are left to CI' "$tool"; rm forgotten.go

start; expect tree-clean 0 'Go files formatted' "$tool" --tree
change .githooks/pre-push '#!/bin/sh\nif true; then\n'; expect tree-hook-syntax 1 'shell syntax' "$tool" --tree
start; change b/c.go 'package b\nfunc  C() {}\n'; expect tree-format 1 'gofmt needed' "$tool" --tree
[ -z "$fails" ] || { echo "failed:$fails"; exit 1; }
