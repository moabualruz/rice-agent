#!/usr/bin/env bash
# Tests for rust-audit with a stand-in for osv-scanner.
set -euo pipefail
tool="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/rust-audit"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
unset GITHUB_STEP_SUMMARY FINDINGS_FILE
app="$tmp/app"
other="$tmp/other & app"
mkdir "$tmp/bin" "$app" "$other"
cat > "$tmp/bin/osv-scanner" <<'OSV'
#!/usr/bin/env bash
set -eu
printf '%s\n' "$4" >> "$SEEN"
[ "$#" = 8 ] && [ "$1 $2 $3" = "scan source --lockfile" ] && [ "$5 $6 $7" = "--format json --config" ] || exit 3
[ -f "$8" ] && [ ! -s "$8" ] || exit 4
if [ "$4" = "$BROKEN" ]; then echo 'scan failed' >&2; exit 5; fi
printf '%s' "$ANSWER"
exit "$OSV_EXIT"
OSV
chmod +x "$tmp/bin/osv-scanner"
export SEEN="$tmp/seen" BROKEN=''
cat > "$app/Cargo.lock" <<'LOCK'
version = 4

[[package]]
name = "app"
version = "0.1.0"

[[package]]
name = "demo"
version = "1.2.3"
source = "registry+https://example.org/index"
LOCK
cp "$app/Cargo.lock" "$other/Cargo.lock"
clean='{"results":[]}'
answer='{"results":[{"packages":[{"package":{"name":"demo","version":"1.2.3"},
  "vulnerabilities":[{"id":"GHSA-a","summary":"first title"},{"id":"RUSTSEC-a","summary":"another title"}],
  "groups":[{"ids":["GHSA-a","RUSTSEC-a"],"max_severity":"8.1"}]}]}]}'
two="$(jq '.results[0].packages[0] |= (.vulnerabilities += [{"id":"GHSA-b","summary":"second title"}] |
  .groups += [{"ids":["GHSA-b"],"max_severity":"4.2"}])' <<< "$answer")"
first='8.1 demo 1.2.3 GHSA-a,RUSTSEC-a first title'
second='4.2 demo 1.2.3 GHSA-b second title'
fail=0
check() { # name want got
  if [ "$2" = "$3" ]; then echo "rust-audit-test: $1: ok"; else echo "rust-audit-test: $1: want '$2', got '$3'" >&2; fail=1; fi
}
audit() { # OSV-EXIT ANSWER [DIR...]
  local got=0 status="$1" report="$2"
  shift 2
  if [ "$#" = 0 ]; then set -- "$app"; fi
  : > "$SEEN"
  OSV_EXIT="$status" ANSWER="$report" PATH="$tmp/bin:$PATH" "$BASH" "$tool" "$@" > "$tmp/out" 2>&1 || got=$?
  printf '%s ' "$got"
  sed -n '1s/^rust audit (.*): //p' "$tmp/out" | cut -d, -f1
}
got=0
PATH="$tmp/bin:$PATH" "$BASH" "$tool" > "$tmp/out" 2>&1 || got=$?
check no-directory 2 "$got"
check help 'Usage: rust-audit DIR...' "$(PATH="$tmp/bin:$PATH" "$BASH" "$tool" --help | sed -n '1p')"
check clean '0 no findings' "$(audit 0 "$clean")"
check findings '0 findings' "$(audit 1 "$two")"
check one-line-per-group "FINDING $first
FINDING $second" "$(grep '^FINDING' "$tmp/out")"
both="$(jq '.results[0].packages += [.results[0].packages[0] | .package.version = "2.0.0"]' <<< "$answer")"
unrated="$(jq '.results[0].packages[0].groups[0].max_severity = ""' <<< "$answer")"
check no-severity '0 findings' "$(audit 1 "$unrated")"
check no-severity-is-said "FINDING unknown ${first#8.1 }" "$(grep '^FINDING' "$tmp/out")"
check two-versions '0 findings' "$(audit 1 "$both")"
check per-version '1.2.3 2.0.0' "$(awk '/^FINDING/ {print $4}' "$tmp/out" | paste -sd' ' -)"

check no-answer '1 ERROR: exit 0' "$(audit 0 '')"
check invalid-json '1 ERROR: exit 0' "$(audit 0 '{')"
check empty-object '1 ERROR: exit 0' "$(audit 0 '{}')"
check two-answers '1 ERROR: exit 0' "$(audit 0 "$clean$clean")"
check failed-without-findings '1 ERROR: exit 1' "$(audit 1 "$clean")"
check group-without-advisory '1 ERROR: exit 1' "$(audit 1 "$(jq 'del(.results[].packages[].vulnerabilities)' <<< "$answer")")"
check findings-with-success '1 ERROR: exit 0' "$(audit 0 "$answer")"
check killed '1 ERROR: exit 137' "$(audit 137 "$answer")"
check scanner-error '1 ERROR: exit 2' "$(audit 2 "$clean")"
check missing-lock '1 ERROR: no Cargo.lock' "$(audit 0 "$clean" "$tmp")"
sed 's/registry+/git+/' "$app/Cargo.lock" > "$other/Cargo.lock"
check no-registry '1 ERROR: the audit checked no package' "$(audit 0 "$clean" "$other")"
sed 's/registry+/sparse+/' "$app/Cargo.lock" > "$other/Cargo.lock"
check sparse-registry '0 no findings' "$(audit 0 "$clean" "$other")"
cp "$app/Cargo.lock" "$other/Cargo.lock"
mkdir "$tmp/missing"
for cmd in mktemp rm date awk jq tail cat grep; do ln -s "$(command -v "$cmd")" "$tmp/missing/$cmd"; done
got=0
PATH="$tmp/missing" "$BASH" "$tool" "$app" > "$tmp/out" 2>&1 || got=$?
check missing-scanner 1 "$got"
check missing-scanner-report 1 "$(grep -c 'ERROR: exit 127' "$tmp/out")"

except() { printf '# a comment\n\n' > "$tmp/app/osv-scanner.toml"; while [ "$#" -gt 0 ]; do printf '[[IgnoredVulns]]\nid = "%s"\nignoreUntil = %s\nreason = "%s"\n\n' "$1" "$2" "$3" >> "$tmp/app/osv-scanner.toml"; shift 3; done; }
today="$(date -u +%F)"
except RUSTSEC-a "$today" 'a test tool'
check excepted-by-alias '0 only excepted findings' "$(audit 1 "$answer")"
check excepted-once "excepted until $today: 8.1 demo 1.2.3 GHSA-a,RUSTSEC-a" "$(sed 1d "$tmp/out")"
check another-finding-stays '0 findings' "$(audit 1 "$two")"
check only-the-other-is-named "FINDING $second" "$(grep '^FINDING' "$tmp/out")"
check exception-without-its-finding '0 findings' "$(audit 0 "$clean")"
check unused 'FINDING exception RUSTSEC-a is not needed any more' "$(sed 1d "$tmp/out")"
for date in 2000-01-01 soon 2999-1-1 2999-01-01; do
  reason='a test tool'
  if [ "$date" = 2999-01-01 ]; then reason=''; fi
  except GHSA-a "$date" "$reason"
  check "bad-exception-$date" '0 findings' "$(audit 1 "$answer")"
  check "both-named-$date" "FINDING $first
FINDING exception GHSA-a ended or has no date or reason" "$(sed 1d "$tmp/out")"
done
except GHSA-a 2999-01-01 one GHSA-b 2999-01-01 two
check two-exceptions '0 only excepted findings' "$(audit 1 "$two")"

export GITHUB_STEP_SUMMARY="$tmp/summary" FINDINGS_FILE="$tmp/findings"
echo earlier > "$GITHUB_STEP_SUMMARY"
echo earlier > "$FINDINGS_FILE"
BROKEN="$app/Cargo.lock"
check continue-after-error '1 ERROR: exit 5' "$(audit 1 "$two" "$app" "$other")"
check once-per-directory "$app/Cargo.lock
$other/Cargo.lock" "$(cat "$SEEN")"
check separate-exceptions "earlier
rust $first ($other)
rust $second ($other)" "$(cat "$FINDINGS_FILE")"
check summary "earlier
### rust audit ($app): ERROR: exit 5, the audit did not finish, so it says nothing about the packages

\`\`\`text
scan failed

\`\`\`
### rust audit ($other): findings

\`\`\`text
FINDING $first
FINDING $second

\`\`\`" "$(cat "$GITHUB_STEP_SUMMARY")"
BROKEN=''
except GHSA-a 2999-01-01 one GHSA-old 2999-01-01 two
check mixed '0 findings' "$(audit 1 "$two")"
check findings-only "earlier
rust $first ($other)
rust $second ($other)
rust $second ($app)
rust exception GHSA-old is not needed any more ($app)" "$(cat "$FINDINGS_FILE")"
exit "$fail"
