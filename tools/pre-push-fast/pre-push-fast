#!/usr/bin/env bash
# pre-push-fast: quick checks on what a push changes. The merge gate is the required CI check, not this.
#
# Canonical home: rice-agent tools/pre-push-fast. Repositories vendor this file unchanged.
#
# A finding always stops the push, also when it appears before a time budget ends. Any error while finding out what
# changed stops the push too, and so does a missing or failing secret scanner: the scan has no time budget, because a
# pushed secret cannot be taken back. Only another missing tool or a spent budget without a finding is left to CI, and
# that is printed.
set -euo pipefail
# A caller's flags must not change what is built or tested. Unset or empty, go would still use those of `go env -w`.
export GOFLAGS=-p=4

usage() {
  cat <<'EOF'
Usage: pre-push-fast [--hook] [--base REF]
       pre-push-fast --tree
       pre-push-fast --history
       pre-push-fast --budget SECONDS LABEL -- COMMAND [ARG...]

Check the change from BASE to HEAD: dashes, shell syntax, gofmt, go vet, golangci-lint when configured, and the tests of
the changed Go packages. Before that, look for secrets in the whole history of HEAD. Run it inside the repository.

Modes and options:
  --hook        read the pushed refs from standard input as Git gives them to a pre-push hook, and check each of them.
                Secrets are looked for in every commit after the tip that the remote reports, or in the whole history
                when that tip is not in this repository. Merge commits are included. Format and syntax are read from
                the pushed commit; vet, lint and tests need it checked out without other changes.
                Refused, because they would bypass the required CI check: a push straight to the branch of --base, its
                deletion, and a tag on a commit that this branch did not have at the last git fetch
  --base REF    branch the work will merge into (default origin/main); with --hook a fetched branch of a remote
  --tree        check the format and shell syntax of every tracked file, for the required CI check
  --history     only look for secrets in the whole history of HEAD, for the required CI check; a shallow clone fails
  --budget      run COMMAND for at most SECONDS; fail when it fails or when its output shows a failure by then
  -h, --help    print this help and exit

Environment:
  PRE_PUSH_TEST_SECONDS  budget for the tests (default 75)
  PRE_PUSH_LINT_SECONDS  budget for golangci-lint (default 30)
  PRE_PUSH_SKIP_TESTS    extended regular expression of packages whose tests are left to CI, such as those that start
                         servers an ended budget would leave running
  PRE_PUSH_FULL_GATE_PASSED
                         full id of the commit that passed the full gate here; only that commit may then be pushed
                         straight to the branch of --base. It does not allow a tag or the deletion of the branch

A check that runs out of its budget is stopped with everything it started. A failure that it printed before the limit
stops the push. Anything printed later is not judged: the check is reported as not finished, never as passed, and the
required CI check decides.

When scripts/check-no-dashes.sh or check-no-dashes exists it is used for the dash check. The output of
scripts/go-test-ldflags.sh, when that file exists, is passed to go test as -ldflags.

Exit codes: 0 no finding, 1 finding, missing secret scanner or failure to determine the changes, 2 usage error, 3 git is not installed.

Example (.githooks/pre-push):
  exec bash scripts/pre-push-fast.sh --hook
EOF
}
say() { printf 'pre-push: %s\n' "$*"; }
die() { printf 'pre-push: %s\n' "$*" >&2; exit 1; }
usage_error() { echo "pre-push: $1" >&2; echo "Run 'pre-push-fast --help' for usage." >&2; exit 2; }

mode=range hook=0 base_ref=origin/main
case "${1:-}" in
  --budget)
    [ "$#" -ge 5 ] && [[ "$2" =~ ^[1-9][0-9]*$ ]] && [ "$4" = -- ] || usage_error '--budget needs SECONDS LABEL -- COMMAND'
    mode=budget
    ;;
  *)
    while [ "$#" -gt 0 ]; do
      case "$1" in
        -h | --help) usage; exit 0 ;;
        --hook) hook=1 ;;
        --tree) mode=tree ;;
        --history) mode=history ;;
        --base) [ "$#" -ge 2 ] && [ -n "$2" ] || usage_error '--base needs a value'; base_ref="$2"; shift ;;
        *) usage_error "unknown argument: $1" ;;
      esac
      shift
    done
    [ "$hook" = 0 ] || [ "$mode" = range ] || usage_error "--hook checks the pushed refs, --$mode does not"
    ;;
esac
command -v git >/dev/null 2>&1 || { echo 'pre-push: git is not installed' >&2; exit 3; }

tmp="$(mktemp -d)"
running=''
trap '[ -z "$running" ] || kill -KILL -- "-$running" 2>/dev/null; rm -rf "$tmp"' EXIT
trap 'exit 1' INT TERM HUP

# What a failure looks like in the output of go test -json, go test, vitest, jest, node --test, TAP, tsc and linters that
# print path:line: message.
failure='"Action":"(fail|build-fail)"|^(--- FAIL|FAIL|panic:)|error TS[0-9]+|✖|✗|×|(^|[^0-9.])[1-9][0-9]* (failed|failing)|(^| )FAIL |^ *not ok|^[^ :{]+\.[A-Za-z]+:[0-9]+(:[0-9]+)?[: ]'
budgeted() { # SECONDS LABEL COMMAND...
  local label="$2" log="$tmp/log" status=0 found=0 length='' limit=$((SECONDS + $1)) seconds="$1" _
  shift 2
  # With job control the command gets a process group of its own, so that everything it started can be stopped. The
  # timeout programs of GNU, BSD and others differ in that, and their exit code 124 can come from the command as well.
  set -m
  "$@" >"$log" 2>&1 </dev/null &
  running=$!
  set +m
  while kill -0 "$running" 2>/dev/null; do
    if [ "$SECONDS" -ge "$limit" ]; then
      # First of all the length: what is printed from here on does not count. node --test, for one, reports the file
      # that the stop interrupts as failed.
      length="$(wc -c < "$log" | tr -d ' ')" || length=unknown
      break
    fi
    sleep 0.1
  done
  # Also after a command that ended by itself: it may have left something running.
  kill -KILL -- "-$running" 2>/dev/null || true
  wait "$running" 2>/dev/null || status=$?
  for _ in {1..50}; do kill -0 -- "-$running" 2>/dev/null || break; sleep 0.1; done
  running=''
  # Past the limit the output decides, also when the command still managed to exit 0 before it was killed.
  if [ -n "$length" ] && { [ "$status" -eq 137 ] || [ "$status" -eq 0 ]; }; then
    if [ "$length" = 0 ]; then found=1 # head of BSD refuses to print nothing
    elif head -c "$length" "$log" > "$tmp/judged"; then grep -Eq "$failure" "$tmp/judged" || found=$?; fi
    if [ "$found" -eq 1 ]; then
      say "$label: ${seconds}s budget spent, not finished; no failure seen until then, the required CI check decides"
      return 0
    fi
  elif [ -z "$length" ] && [ "$status" -eq 0 ]; then
    say "$label: ok"
    return 0
  fi
  if grep -q '^{"' "$log" && command -v jq >/dev/null 2>&1; then
    jq -Rrj 'fromjson? // {Output: (. + "\n")} | .Output // empty' "$log" >&2
  else
    cat "$log" >&2 || true
  fi
  printf 'pre-push: %s: failed\n' "$label" >&2
  return 1
}
if [ "$mode" = budget ]; then
  seconds="$2" label="$3"
  shift 4
  budgeted "$seconds" "$label" "$@"
  exit
fi

root="$(git rev-parse --show-toplevel)" || die 'not a Git checkout'
cd "$root"

# Sets go_files and scripts from a NUL-separated list of paths below the directory $2; vendored and fixture trees are
# not this repository's code.
classify() {
  local path first
  go_files=() scripts=()
  while IFS= read -r -d '' path; do
    [ -f "$2/$path" ] && [ ! -L "$2/$path" ] || continue
    case "/$path" in */vendor/* | */testdata/* | */node_modules/*) continue ;; esac
    case "${path##*/}" in
      *.go) go_files+=("$path") ;;
      *.sh) scripts+=("$path") ;;
      *.*) ;;
      *)
        first=''
        IFS= read -r first < "$2/$path" 2>/dev/null || true
        case "$first" in '#!'*[/\ ]bash* | '#!'*[/\ ]sh | '#!'*[/\ ]sh\ *) scripts+=("$path") ;; esac
        ;;
    esac
  done < "$1"
}
static_checks() { # DIR
  local path unformatted bad=0
  for path in ${scripts[@]+"${scripts[@]}"}; do (cd "$1" && bash -n "./$path") || bad=1; done
  [ "$bad" = 0 ] || die 'shell syntax errors'
  if [ "${#go_files[@]}" -gt 0 ]; then
    command -v gofmt >/dev/null 2>&1 || die 'gofmt is not installed'
    unformatted="$(cd "$1" && gofmt -l "${go_files[@]}")" || die 'gofmt cannot read the Go files'
    [ -z "$unformatted" ] || { printf '%s\n' "$unformatted" >&2; die 'gofmt needed for the files above'; }
  fi
}

# Every commit counts: a secret that a later one removed is still pushed. Only the tip that the remote reported tells
# what it already has; a remote-tracking ref may be stale or wrong.
scan_secrets() { # COMMIT TIP_OF_THE_REMOTE
  local range="$1" opts log="$tmp/scan" status=0 git_path
  command -v gitleaks >/dev/null 2>&1 || die 'gitleaks is not installed; nothing is pushed without a secret scan'
  if [[ ! "$2" =~ ^0*$ ]] && git cat-file -e "$2^{commit}" 2>/dev/null; then range="$2..$1"; fi
  # A merge can add lines that are in none of its parents, and a plain log -p shows no merge at all.
  opts="--diff-merges=first-parent --no-ext-diff --no-textconv --src-prefix=a/ --dst-prefix=b/ $range"
  # gitleaks exits 0 and reports no leaks when the git log that it reads ends early, so its git is watched from here.
  git_path="$(command -v git)"
  mkdir -p "$tmp/watched"
  : > "$tmp/git"
  cat > "$tmp/watched/git" <<'WATCH'
#!/usr/bin/env bash
PATH="${PATH#*:}"
# Only the log matters: gitleaks also asks for the address of a remote, which need not exist.
case " $* " in *' log '*) ;; *) exec "$PRE_PUSH_GIT" "$@" ;; esac
echo started >> "$PRE_PUSH_GIT_LOG"
"$PRE_PUSH_GIT" "$@" || exit
echo finished >> "$PRE_PUSH_GIT_LOG"
WATCH
  chmod +x "$tmp/watched/git"
  PRE_PUSH_GIT="$git_path" PRE_PUSH_GIT_LOG="$tmp/git" PATH="$tmp/watched:$PATH" \
    gitleaks git --no-banner --no-color --redact --log-opts="$opts" . > "$log" 2>&1 || status=$?
  cat "$log" >&2
  [ "$status" -eq 0 ] || die 'gitleaks found a secret or failed'
  if grep -Eq '(^| )(ERR|FTL) |stderr is not empty' "$log"; then die 'the secret scan did not finish'; fi
  grep -Eq '(^| )no leaks found$' "$log" || die 'the secret scan did not finish'
  [ "$(grep -c '^started$' "$tmp/git")" -gt 0 ] && [ "$(grep -c '^started$' "$tmp/git")" = "$(grep -c '^finished$' "$tmp/git")" ] ||
    die 'the secret scan did not finish: it did not read the whole git log'
}

if [ "$mode" = history ]; then
  [ "$(git rev-parse --is-shallow-repository)" = false ] || die 'the history is not complete: this is a shallow clone'
  head="$(git rev-parse --verify HEAD)" || die 'no HEAD commit'
  scan_secrets "$head" ''
  say 'history: no secret found'
  exit 0
fi
if [ "$mode" = tree ]; then
  git -c core.quotePath=false ls-files -z > "$tmp/files" || die 'git ls-files failed'
  classify "$tmp/files" .
  static_checks .
  say "tree: ${#go_files[@]} Go files formatted, ${#scripts[@]} shell scripts parse"
  exit 0
fi

head="$(git rev-parse --verify HEAD)" || die 'no HEAD commit'
commits=() old_tips=()
if [ "$hook" = 1 ]; then
  # These checks are quick only because every change passes the required CI check before it is on this branch.
  # Only what was fetched tells what is on it: a local branch can be ahead, and a local branch or tag can have the name
  # origin/main.
  fetched="${base_ref#refs/}" fetched="refs/remotes/${fetched#remotes/}"
  fetched="$(git symbolic-ref --quiet "$fetched" || printf '%s' "$fetched")"
  case "$fetched" in refs/remotes/*) ;; *) die "--base $base_ref is not a branch of a remote" ;; esac
  git show-ref --verify --quiet "$fetched" || die "$base_ref is not a fetched branch of a remote; run git fetch"
  main="${fetched#refs/remotes/}" remote="${fetched#refs/remotes/}" remote="${remote%%/*}"
  # The name of a remote may contain a slash.
  while IFS= read -r name; do case "$main" in "$name"/*) remote="$name" ;; esac; done < <(git remote)
  main="${main#"$remote"/}"
  base_ref="$fetched"
  line=''
  while IFS= read -r line || [ -n "$line" ]; do
    [ -n "$line" ] || continue
    # From the right: the first field is what the caller typed and may contain spaces.
    remote_oid="${line##* }" line="${line% *}"
    remote_ref="${line##* }" line="${line% *}"
    local_oid="${line##* }" local_ref="${line% *}"
    if [[ "$local_oid" =~ ^0+$ ]]; then # the push deletes this ref
      [ "$remote_ref" != "refs/heads/$main" ] || die "this push would delete $main"
      continue
    fi
    commit="$(git rev-parse --verify --quiet "$local_oid^{commit}")" || die "$local_ref is not a commit"
    case "$remote_ref" in
      "refs/heads/$main")
        [ "${PRE_PUSH_FULL_GATE_PASSED:-}" = "$commit" ] ||
          die "no direct push to $main: open a pull request, or run the full gate and set PRE_PUSH_FULL_GATE_PASSED=$commit"
        say "direct push to $main: the caller states that $commit passed the full gate"
        ;;
      refs/tags/*)
        status=0
        git merge-base --is-ancestor "$commit" "$base_ref" || status=$?
        [ "$status" -le 1 ] || die "cannot compare ${remote_ref#refs/tags/} with ${base_ref#refs/remotes/}; run git fetch"
        [ "$status" -eq 0 ] || die "tag ${remote_ref#refs/tags/} is refused: its commit is not on ${base_ref#refs/remotes/} (run git fetch if it was just merged)"
        ;;
    esac
    commits+=("$commit")
    old_tips+=("$remote_oid")
  done
  [ "${#commits[@]}" -gt 0 ] || { say 'no commit is pushed'; exit 0; }
else
  commits=("$head") old_tips=('')
fi
dash_check=()
if [ -f scripts/check-no-dashes.sh ]; then dash_check=(bash scripts/check-no-dashes.sh)
elif command -v check-no-dashes >/dev/null 2>&1; then dash_check=(check-no-dashes)
else say 'check-no-dashes is not installed, the dash check is left to CI'; fi

# Writes the files that differ between two commits to $tmp/files and those of the second commit below $tmp/tree.
take_files() { # BASE COMMIT
  git -c core.quotePath=false diff --name-only --no-renames --no-ext-diff -z "$1" "$2" -- > "$tmp/files" ||
    die 'cannot determine the changed files'
  git -c core.quotePath=false diff --name-only --no-renames --no-ext-diff --diff-filter=d -z "$1" "$2" -- > "$tmp/present" ||
    die 'cannot determine the changed files'
  rm -rf "$tmp/tree" "$tmp/index"
  mkdir "$tmp/tree"
  GIT_INDEX_FILE="$tmp/index" git read-tree "$2" || die 'cannot read the pushed commit'
  GIT_INDEX_FILE="$tmp/index" git checkout-index -q -z --stdin --prefix="$tmp/tree/" < "$tmp/present" || die 'cannot read the pushed files'
}

checked_out=0 head_base=''
for ((i = 0; i < ${#commits[@]}; i++)); do
  commit="${commits[$i]}" old_tip="${old_tips[$i]}"
  scan_secrets "$commit" "$old_tip"
  base="$(git merge-base "$commit" "$base_ref")" || die "no merge base of $commit with $base_ref; run git fetch"
  if [ "${#dash_check[@]}" -gt 0 ]; then "${dash_check[@]}" "$base..$commit" || die 'dash check failed'; fi
  take_files "$base" "$commit"
  classify "$tmp/present" "$tmp/tree"
  static_checks "$tmp/tree"
  if [ "$commit" = "$head" ]; then checked_out=1 head_base="$base"; fi
done
if [ "$checked_out" = 0 ]; then say 'the pushed commit is not checked out: vet, lint and tests are left to CI'; exit 0; fi
dirty="$(git status --porcelain --untracked-files=normal)" || die 'git status failed'
if [ -n "$dirty" ]; then say 'the checkout has other changes than the pushed commit: vet, lint and tests are left to CI'; exit 0; fi
take_files "$head_base" "$head"
[ -s "$tmp/files" ] || { say "no file differs from $base_ref"; exit 0; }
# A deleted Go file changes its package as well.
go_files=()
while IFS= read -r -d '' path; do
  case "/$path" in */vendor/* | */testdata/* | */node_modules/*) ;; *.go) go_files+=("$path") ;; esac
done < "$tmp/files"

packages=()
if [ "${#go_files[@]}" -gt 0 ] && [ -f go.mod ]; then
  for path in "${go_files[@]}"; do
    dir="$(dirname "$path")"
    if [ ! -d "$dir" ]; then say "$dir was removed, its importers are left to CI" >&2; continue; fi
    # A nested module is not part of this one; CI checks it.
    module="$dir"
    while [ "$module" != . ] && [ ! -f "$module/go.mod" ]; do module="$(dirname "$module")"; done
    if [ "$module" = . ]; then printf './%s\n' "$dir"; else say "$path belongs to the module in $module, left to CI" >&2; fi
  done | sort -u > "$tmp/dirs"
  while IFS= read -r dir; do
    # -e reports a package that this platform excludes as one without files; a real load error still fails below.
    go list -e -f '{{if or .GoFiles .CgoFiles .TestGoFiles .XTestGoFiles .InvalidGoFiles}}{{.ImportPath}}{{end}}' "$dir" > "$tmp/package" ||
      die "go list failed for $dir"
    package="$(cat "$tmp/package")"
    if [ -n "$package" ]; then packages+=("$package"); else say "$dir has no Go files for this platform, left to CI"; fi
  done < "$tmp/dirs"
fi
if [ "${#packages[@]}" -gt 0 ]; then
  export CGO_ENABLED=0
  go vet "${packages[@]}" || die 'go vet failed'
  if [ -f .golangci.yml ]; then
    if command -v golangci-lint >/dev/null 2>&1; then
      budgeted "${PRE_PUSH_LINT_SECONDS:-30}" lint golangci-lint run --new-from-rev="$head_base" ./...
    else
      say 'golangci-lint is not installed, lint is left to CI'
    fi
  fi
  tested=() flags=()
  for package in "${packages[@]}"; do
    if [ -n "${PRE_PUSH_SKIP_TESTS:-}" ] && [[ "$package" =~ $PRE_PUSH_SKIP_TESTS ]]; then
      say "tests of $package are left to CI"
    else
      tested+=("$package")
    fi
  done
  if [ -f scripts/go-test-ldflags.sh ]; then
    ldflags="$(bash scripts/go-test-ldflags.sh)" || die 'scripts/go-test-ldflags.sh failed'
    flags=(-ldflags "$ldflags")
  fi
  if [ "${#tested[@]}" -gt 0 ]; then
    # -json streams each result as it happens; without it go test holds a package's failures back until it ends.
    budgeted "${PRE_PUSH_TEST_SECONDS:-75}" "tests of ${#tested[@]} changed packages" \
      go test -json -short ${flags[@]+"${flags[@]}"} "${tested[@]}"
  fi
fi
say 'fast checks passed; the required CI check is the merge gate'
