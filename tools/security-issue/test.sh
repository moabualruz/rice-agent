#!/usr/bin/env bash
# Tests for security-issue with a stand-in for gh that keeps the issues in a file.
set -euo pipefail
tool="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/security-issue"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
mkdir "$tmp/bin"
cat > "$tmp/bin/gh" <<'GH'
#!/usr/bin/env bash
set -euo pipefail
[ -z "${GH_FAILS:-}" ] || exit 1
if [ "$*" = 'repo view o/r --json visibility --jq .visibility' ]; then echo "${VISIBILITY-PRIVATE}"; exit; fi
[ "$1" = issue ]; verb="$2"; shift 2
number='' title='' body=''
case "${1:-}" in [0-9]*) number="$1"; shift ;; esac
while [ "$#" -gt 0 ]; do
  case "$1" in
    --title) title="$2" ;; --body | --comment) body="$2" ;; --body-file) body="$(cat "$2")" ;;
    --repo) [ "$2" = o/r ] ;; --state | --limit | --json) ;; *) exit 9 ;;
  esac
  shift 2
done
echo "$verb${number:+ $number}" >> "$FAKE/calls"
edit() { jq --argjson n "${number:-0}" --arg title "$title" --arg body "$body" "$1" "$FAKE/issues" > "$FAKE/next"; mv "$FAKE/next" "$FAKE/issues"; }
case "$verb" in
  list) jq '[.[] | select(.open)]' "$FAKE/issues" ;;
  create) edit '. + [{number: (length + 1), title: $title, body: $body, open: true}]' ;;
  edit) edit 'map(if .number == $n then .body = $body else . end)' ;;
  close) edit 'map(if .number == $n then .open = false else . end)' ;;
  comment) printf '%s\n' "$body" > "$FAKE/comment" ;;
esac
GH
chmod +x "$tmp/bin/gh"
fail=0
check() { # name want got
  if [ "$2" = "$3" ]; then echo "security-issue-test: $1: ok"; else printf 'security-issue-test: %s:\n  want %s\n  got  %s\n' "$1" "$2" "$3" >&2; fail=1; fi
}
dry=''
scan() { # COMPLETE FINDINGS [COUNT]: the calls that change something, and the exit code when it is not 0
  local got=0 count="${3-$(printf '%s\n' "$2" | awk 'NF { n++ } END { print n + 0 }')}"
  : > "$tmp/calls"
  FAKE="$tmp" PATH="$tmp/bin:$PATH" COMPLETE="$1" FINDINGS="$2" COUNT="$count" RUN_URL=https://run GITHUB_REPOSITORY=o/r bash "$tool" ${dry:+"$dry"} > /dev/null 2>&1 || got=$?
  grep -v '^list' "$tmp/calls" | paste -sd, - | tr -d '\n' || true
  [ "$got" = 0 ] || printf 'exit %s' "$got"
}
# shellcheck disable=SC2016 # the backticks are text
list() { jq -r --argjson n "$1" '.[] | select(.number == $n).body' "$tmp/issues" | sed -n '/^```text$/,/^```$/p' | sed '/^```/d' | paste -sd, -; }
echo '[{"number":1,"title":"Security scan of main, a question","body":"","open":true}]' > "$tmp/issues"
check clean-without-an-issue '' "$(scan true '')"
check first-finding-opens create "$(scan true $'npm high b\nnpm high a\n\nnpm high a')"
check sorted-and-once 'npm high a,npm high b' "$(list 2)"
check same-list-says-nothing '' "$(scan true $'npm high a\nnpm high b')"
check new-finding-shows 'edit 2,comment 2' "$(scan true $'npm high a\nnpm high c')"
check change-is-named '+ npm high c,- npm high b' "$(grep '^[+-] ' "$tmp/comment" | paste -sd, -)"
check unfinished-scan-only-comments 'comment 2' "$(scan false '')"
check unfinished-scan-keeps-the-list 'npm high a,npm high c' "$(list 2)"
check no-answer-is-unfinished 'comment 2' "$(scan '' 'npm high z')"
check lost-list-only-comments 'comment 2' "$(scan true '' 2)"
check short-list-only-comments 'comment 2' "$(scan true 'npm high a' 2)"
check no-count-only-comments 'comment 2' "$(scan true '' '')"
check lost-list-keeps-the-list 'npm high a,npm high c' "$(list 2)"
dry=--dry-run; for args in 'false:' 'true:' 'true:npm high z'; do check "dry-run-changes-nothing $args" '' "$(scan "${args%%:*}" "${args#*:}")"; done; dry=''
check clean-closes 'close 2' "$(scan true '')"
check only-that-issue-closed '1 true,2 false' "$(jq -r '.[] | "\(.number) \(.open)"' "$tmp/issues" | paste -sd, -)"
check unfinished-scan-opens create "$(scan false '')"
check finding-after-an-unfinished-scan 'edit 3,comment 3' "$(scan true 'npm high a')"
check a-finding-cannot-end-the-list 'edit 3,comment 3' "$(scan true $'npm high a\n```\nnpm high b')"
check list-stays-whole 'npm high a,npm high b' "$(list 3)"
many="$(for i in $(seq 10000 14000); do echo "npm high package-$i"; done)"
check long-list 'edit 3,comment 3' "$(scan true "$many")"
check long-list-fits yes "$([ "$(jq -r '.[2].body | length' "$tmp/issues")" -lt 65536 ] && echo yes)"
check long-list-says-so 1 "$(jq -r '.[2].body' "$tmp/issues" | grep -c '^and more, see the run$')"
check same-long-list-says-nothing '' "$(scan true "$many")"
jq '.[2].body |= sub("npm high package-10000\n"; "") | .[2].body |= sub("\n```\n"; "\nnpm high package-10000\n```\n")' "$tmp/issues" > "$tmp/next"; mv "$tmp/next" "$tmp/issues"
check list-out-of-order '' "$(scan true "$many")"
# A second scan keeps its own issue and leaves the first alone.
second() { ISSUE_TITLE='Lockfiles of another repository' scan "$@"; }
check own-title-opens-its-own create "$(second true 'npm high x')"
check own-title-is-used 'Lockfiles of another repository' "$(jq -r '.[3].title' "$tmp/issues")"
check own-title-closes-only-its-own 'close 4' "$(second true '')"
check the-first-stays-open true "$(jq -r '.[2].open' "$tmp/issues")"
check empty-title-is-the-default '' "$(ISSUE_TITLE='' scan true "$many")"
# Not even a read of the issues, and nothing of the finding in the text.
for v in PUBLIC '' SOMETHING; do VISIBILITY="$v" check "refuses-visibility '$v'" 'exit 3' "$(VISIBILITY="$v" scan true 'npm high secret-weakness')"; check "asks-nothing-more '$v'" 0 "$(wc -l < "$tmp/calls" | tr -d ' ')"; done
check refusal-names-no-finding 0 "$(FAKE="$tmp" PATH="$tmp/bin:$PATH" VISIBILITY=PUBLIC COMPLETE=true FINDINGS='npm high secret-weakness' COUNT=1 RUN_URL=https://run GITHUB_REPOSITORY=o/r bash "$tool" 2>&1 | grep -c secret-weakness || true)"
check internal-is-private '' "$(VISIBILITY=INTERNAL scan true "$many")"
export GH_FAILS=1; check github-does-not-answer 'exit 1' "$(scan true 'npm high a')"
exit "$fail"
