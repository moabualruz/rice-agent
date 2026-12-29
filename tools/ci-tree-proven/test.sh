#!/usr/bin/env bash
# Tests for ci-tree-proven. Run: bash test.sh. A gh stand-in serves JSON files, so no case reaches GitHub.
# The good cases answer true. Every other case changes one fact and must answer false with its reason.
# The $ in the jq filters is one of jq, so single quotes are meant.
# shellcheck disable=SC2016
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
entry="$here/ci-tree-proven"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/ci-tree-proven-test.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
fails=0
pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }

S=1111111111111111111111111111111111111111 B=2222222222222222222222222222222222222222
H=3333333333333333333333333333333333333333 T=4444444444444444444444444444444444444444
O=5555555555555555555555555555555555555555 R=owner/repo
mkdir "$tmp/bin" "$tmp/good" "$tmp/api" "$tmp/nogh"
cat >"$tmp/bin/gh" <<'GH'
#!/usr/bin/env bash
[ "$1" = api ] || exit 9
url="${*: -1}"
case "$url" in
  repos/owner/repo/git/commits/1*) f=commit ;;
  repos/owner/repo/commits/1*/pulls\?*) f=pulls ;;
  repos/owner/repo/actions/workflows/ci.yml/runs\?head_sha=3*\&event=pull_request\&*) f=runs ;;
  repos/owner/repo/actions/runs/77/attempts/1/jobs\?*) f=jobs ;;
  *) echo "unexpected request $url" >&2; exit 9 ;;
esac
cat "$API/$f" || exit 1
GH
chmod +x "$tmp/bin/gh"
ln -s "$(command -v jq)" "$tmp/nogh/jq"
g="$tmp/good"
echo "{\"after\":\"$S\",\"before\":\"$B\",\"forced\":false}" >"$g/event"
echo "{\"tree\":{\"sha\":\"$T\"},\"parents\":[{\"sha\":\"$B\"}]}" >"$g/commit"
echo "[{\"merge_commit_sha\":\"$S\",\"merged_at\":\"2026-12-22T00:00:00Z\",\"base\":{\"ref\":\"main\",\"repo\":{\"full_name\":\"$R\"}},\"head\":{\"sha\":\"$H\",\"repo\":{\"full_name\":\"$R\"}}}]" >"$g/pulls"
echo "{\"total_count\":1,\"workflow_runs\":[{\"id\":77,\"run_number\":5,\"run_attempt\":1,\"status\":\"completed\",\"conclusion\":\"success\",\"event\":\"pull_request\",\"path\":\".github/workflows/ci.yml\",\"head_sha\":\"$H\",\"head_repository\":{\"full_name\":\"$R\"}}]}" >"$g/runs"
echo "{\"total_count\":2,\"jobs\":[{\"name\":\"test (a/b)\",\"status\":\"completed\",\"conclusion\":\"success\",\"steps\":[]},{\"name\":\"ci\",\"status\":\"completed\",\"conclusion\":\"success\",\"steps\":[{\"name\":\"verdict\",\"conclusion\":\"success\"},{\"name\":\"Everything was tested in tree $T\",\"conclusion\":\"success\"}]}]}" >"$g/jobs"

args=() # more arguments of the tool in answer
# answer WANT NAME REASON [VAR=VALUE...]: runs the tool on $tmp/api; stdout must be exactly the one line.
answer() {
  local want="$1" name="$2" reason="$3" rc=0
  shift 3
  env PATH="$tmp/bin:$PATH" API="$tmp/api" GITHUB_EVENT_NAME=push GITHUB_REF=refs/heads/main GITHUB_SHA="$S" \
    GITHUB_REPOSITORY="$R" GITHUB_RUN_ATTEMPT=1 GITHUB_EVENT_PATH="$tmp/api/event" "$@" \
    "$BASH" "$entry" --workflow ci.yml --proof "ci/Everything was tested in tree" ${args[@]+"${args[@]}"} >"$tmp/out" 2>"$tmp/err" || rc=$?
  if [ "$rc" -eq 0 ] && [ "$(cat "$tmp/out")" = "proven=$want" ] && grep -qF -e "$reason" "$tmp/err"; then
    pass "$name"
  else
    fail "$name: exit $rc, $(cat "$tmp/out" "$tmp/err")"
  fi
}
reset() { rm -rf "$tmp/api"; cp -R "$tmp/good" "$tmp/api"; }
# change FILE FILTER REASON NAME: the good case with one file edited by jq.
change() {
  reset
  jq -c "$2" "$tmp/good/$1" >"$tmp/api/$1"
  ! cmp -s "$tmp/good/$1" "$tmp/api/$1" || fail "$4: the edit changed nothing"
  answer false "$4" "$3"
}

reset
answer true "a proven tree" "passed ci.yml in run 77"
for f in event commit pulls runs jobs; do
  reset
  echo '{}' >>"$tmp/api/$f"
  answer false "multiple JSON documents in $f" "run everything"
done
reset
answer false "a pull request run" "not push" GITHUB_EVENT_NAME=pull_request
answer false "a schedule" "not push" GITHUB_EVENT_NAME=schedule
answer false "a tag" "the ref is not main" GITHUB_REF=refs/tags/v1.0.0
answer false "another branch" "the ref is not main" GITHUB_REF=refs/heads/release
answer false "a rerun of main" "rerun" GITHUB_RUN_ATTEMPT=2
answer false "no repository" "GITHUB_REPOSITORY is not set" GITHUB_REPOSITORY=
answer false "a short commit" "not a full SHA" GITHUB_SHA=1111111
answer false "no event file" "the push event" GITHUB_EVENT_PATH="$tmp/none"
answer false "no gh" "gh is not installed" PATH="$tmp/nogh"

change event '.forced = true' "forced" "a forced push"
change event ".after = \"$O\"" "the push event" "an event of another commit"
change event '.before = "0000"' "names no commit" "no commit before the push"
change event ".before = \"$O\"" "not one squashed" "a push of several commits"
change commit ".parents |= [{sha: \"$O\"}] + ." "not one squashed" "a merge commit whose first parent is not main"
reset; jq -c ".parents += [{sha: \"$H\"}]" "$tmp/good/commit" >"$tmp/api/commit"; answer true "a merge commit of the pull request" "passed ci.yml"
change commit 'del(.tree)' "not one squashed" "a commit without a tree"
change pulls '[]' "one merged pull request" "a direct push"
change pulls '. + .' "one merged pull request" "two pull requests"
change pulls '[range(100) as $i | .[0] | if $i > 0 then .merge_commit_sha = "x" else . end]' "one merged pull request" "a full page of pull requests"
change pulls ".[0].merge_commit_sha = \"$O\"" "one merged pull request" "a pull request merged as another commit"
change pulls '.[0].merged_at = null' "one merged pull request" "a pull request that is not merged"
change pulls '.[0].base.ref = "release"' "one merged pull request" "a pull request into another branch"
change pulls '.[0].head.repo.full_name = "fork/repo"' "one merged pull request" "a pull request of a fork"
change pulls '.[0].head.repo = null' "one merged pull request" "a deleted fork"
change commit ".tree.sha = \"$O\"" "another tree" "a head behind main, and main moved after the run of the pull request"
change runs '{total_count: 0, workflow_runs: []}' "not green" "no run"
change runs '.total_count = 101' "not green" "an incomplete list of runs"
for state in failure cancelled skipped neutral timed_out; do
  change runs ".workflow_runs[0].conclusion = \"$state\"" "not green" "a run that ended as $state"
done
change runs '.workflow_runs[0] |= (.status = "in_progress" | .conclusion = null)' "not green" "a run still going"
change runs '.total_count = 2 | .workflow_runs += [.workflow_runs[0] | .id = 78 | .run_number = 6 | .conclusion = "failure"]' "not green" "a newer red run"
change runs '.workflow_runs[0].event = "workflow_dispatch"' "not green" "a run started by hand"
change runs '.workflow_runs[0].path = ".github/workflows/other.yml"' "not green" "a run of another workflow"
change runs ".workflow_runs[0].head_sha = \"$O\"" "not green" "a run of another commit"
change runs '.workflow_runs[0].head_repository.full_name = "fork/repo"' "not green" "a run of a fork"
change runs '.workflow_runs[0].run_attempt = 2' "is a rerun" "a green rerun"
for state in failure cancelled skipped; do
  change jobs ".jobs[0].conclusion = \"$state\"" "left out" "a job that ended as $state"
done
change jobs '.total_count = 3' "left out" "an incomplete list of jobs"
change jobs '{total_count: 0, jobs: []}' "left out" "no jobs"
change jobs '.jobs[1].steps[1].conclusion = "skipped"' "left out" "a run of the affected packages only"
change jobs 'del(.jobs[1].steps[1])' "left out" "no proof step"
change jobs ".jobs[1].steps[1].name = \"Everything was tested in tree $O\"" "another tree" "a run on another base, which tested another merge"
change jobs '.jobs[1].steps[1].name = "Everything was tested in tree"' "left out" "a proof without a tree"
change jobs '.jobs[1].name = "other"' "left out" "the proof step in another job"

# --may-skip: the job "native" may be skipped, nothing else may.
args=(--may-skip native)
reset
answer true "no such job in the run" "passed ci.yml"
native() { jq -c ".total_count = 3 | .jobs += [{name: \"$1\", status: \"$2\", conclusion: \"$3\", steps: []}]" "$tmp/good/jobs" >"$tmp/api/jobs"; }
native native completed skipped; answer true "the named job was skipped" "passed ci.yml"
native native completed success; answer true "the named job ran" "passed ci.yml"
for state in failure cancelled neutral timed_out; do native native completed "$state"; answer false "the named job ended as $state" "left out"; done
native native in_progress null; answer false "the named job still runs" "left out"
native "native (a)" completed skipped; answer false "a skipped job with a longer name" "left out"
change jobs ".jobs[0].conclusion = \"skipped\"" "left out" "another skipped job"
args=(--may-skip other --may-skip native)
native native completed skipped; answer true "the second named job was skipped" "passed ci.yml"
native third completed skipped; answer false "a third job was skipped" "left out"
native other,native completed skipped; answer false "both names in one job" "left out"
args=(--may-skip -native)
native -native completed skipped; answer true "a leading dash in a job name" "passed ci.yml"
printf '#!/usr/bin/env bash\nexit 5\n' > "$tmp/bin/jq"
chmod +x "$tmp/bin/jq"
answer false "jq fails building the list" "run everything"
rm "$tmp/bin/jq"
args=()
native native completed skipped; answer false "the job was skipped without the option" "left out"

for f in commit pulls runs jobs; do
  reset; rm "$tmp/api/$f"; answer false "an API error for $f" "run everything"
  reset; echo '<html>' >"$tmp/api/$f"; answer false "no JSON for $f" "run everything"
  reset; echo '{}' >"$tmp/api/$f"; answer false "an empty object for $f" "run everything"
done

# usage ARGS...: must exit 2 and print no answer, so the step fails and with it the required check.
usage() {
  local rc=0
  "$BASH" "$entry" "$@" >"$tmp/out" 2>"$tmp/err" || rc=$?
  if [ "$rc" -eq 2 ] && [ ! -s "$tmp/out" ]; then pass "usage: $*"; else fail "usage: $*: exit $rc"; fi
}
usage
usage --workflow ci.yml
usage --workflow ../ci.yml --proof ci/x
usage --workflow ci.yml --proof ci
usage --workflow
usage --workflow ci.yml --proof ci/x --may-skip
usage --workflow ci.yml --proof ci/x --may-skip ""
usage --workflow ci.yml --proof ci/x --may-skip ci
usage --workflow ci.yml --proof ci/x --may-skip other --may-skip ci
usage --workflow ci.yml --proof ci/x --branch ""
usage --no-such-option
if grep -q '^Usage: ci-tree-proven ' <<<"$("$BASH" "$entry" --help)"; then pass "--help"; else fail "--help"; fi

[ "$fails" -eq 0 ] || { printf 'ci-tree-proven: %s test(s) failed\n' "$fails"; exit 1; }
echo "ci-tree-proven: all tests passed"
