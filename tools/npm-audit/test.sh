#!/usr/bin/env bash
# Tests for npm-audit with a stand-in for npm.
set -euo pipefail
tool="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/npm-audit"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
unset GITHUB_STEP_SUMMARY
mkdir "$tmp/bin" "$tmp/app"
cat > "$tmp/bin/npm" <<'NPM'
#!/usr/bin/env bash
args=("$@")
while [ "$1" != --prefix ]; do shift; done
if grep -q minimist "$2/package-lock.json"; then printf '%s' "$CONTROL"; exit "$CONTROL_EXIT"; fi
printf '%s\n' "${args[@]}" > "$SEEN/args"
cp "$2/package-lock.json" "$2/package.json" "$SEEN/"
printf '%s' "$ANSWER"
exit "$NPM_EXIT"
NPM
chmod +x "$tmp/bin/npm"
echo '{"name":"@moabualruz/app","version":"1.0.0","dependencies":{"react":"1.0.0"}}' > "$tmp/app/package.json"
echo '{"name":"@moabualruz/app","packages":{"":{"name":"@moabualruz/app","version":"1.0.0"},"../api":{"name":"@moabualruz/api","version":"0.1.0","devDependencies":{"react":"1"},"dependencies":{"react":"1"}},
  "packages/own":{"version":"0.2.0","peerDependencies":{"react":"1"}},"node_modules/@moabualruz/api":{"link":true,"resolved":"../api"},
  "node_modules/@moabualruz/ui":{"version":"1.0.2","dependencies":{"react":"2"},"optionalDependencies":{"react":"2"},"peerDependencies":{"react":"2"}},
  "node_modules/@moabualruz/ui/node_modules/react":{"version":"2.0.0"},"node_modules/react":{"version":"1.0.0","dependencies":{"scheduler":"1"}}}}' > "$tmp/app/package-lock.json"
fail=0
check() { # name want got
  if [ "$2" = "$3" ]; then echo "npm-audit-test: $1: ok"; else echo "npm-audit-test: $1: want '$2', got '$3'" >&2; fail=1; fi
}
answer() { # ADVISORY-ID...: what npm prints when the registry knows these about react, with one package that depends on it
  jq -cn '{metadata: {vulnerabilities: {total: (if $ARGS.positional == [] then 0 else 2 end)}, dependencies: {total: 5}},
    vulnerabilities: (if $ARGS.positional == [] then {} else {react: {severity: "high", via: [$ARGS.positional[] | {severity: "high", name: "react", title: "t", url: "https://github.com/advisories/\(.)"}]},
      above: {severity: "high", via: ["react"]}} end)}' --args -- "$@"
}
control="$(answer GHSA-control)" control_exit=1
audit() { # NPM-EXIT ANSWER: the exit code and the first line, without what follows a comma
  local got=0
  SEEN="$tmp" NPM_EXIT="$1" ANSWER="$2" CONTROL="$control" CONTROL_EXIT="$control_exit" PATH="$tmp/bin:$PATH" bash "$tool" "$tmp/app" > "$tmp/out" 2>/dev/null || got=$?
  sed -n "1s#^npm audit ($tmp/app): #$got #p" "$tmp/out" | cut -d, -f1
}
check clean '0 no findings' "$(audit 0 "$(answer)")"
check multiple-reports '1 ERROR: exit 0' "$(audit 0 "$(answer; echo '{}')")"
check findings '0 findings' "$(audit 1 "$(answer GHSA-a GHSA-b)")"
check each-advisory-once 'GHSA-a GHSA-b' "$(sed -n 's/^FINDING high react \([^ ]*\) .*/\1/p' "$tmp/out" | paste -sd' ' -)"

# An audit that says nothing is red.
check refused-by-a-proxy '1 ERROR: exit 1' "$(audit 1 '{"message":"400 Bad Request","statusCode":400,"error":{"summary":"","detail":""}}')"
check no-answer '1 ERROR: exit 1' "$(audit 1 '')"
check no-answer-with-success '1 ERROR: exit 0' "$(audit 0 '')"
check empty-answer '1 ERROR: exit 0' "$(audit 0 '{}')"
check failed-without-findings '1 ERROR: exit 1' "$(audit 1 "$(answer)")"
check findings-with-success '1 ERROR: exit 0' "$(audit 0 "$(answer GHSA-a)")"
check killed '1 ERROR: exit 137' "$(audit 137 "$(answer GHSA-a)")"
check count-is-no-number '1 ERROR: exit 0' "$(audit 0 "$(answer | jq '.metadata.vulnerabilities.total = "0"')")"
check no-package-checked '1 ERROR: the audit checked no package' "$(audit 0 "$(answer | jq '.metadata.dependencies.total = 0')")"
check findings-without-a-name '1 ERROR: 2 findings' "$(audit 1 "$(answer GHSA-a | jq '.vulnerabilities = {}')")"
control="$(answer)" control_exit=0
check registry-that-knows-nothing '1 ERROR: the registry does not report minimist 0.0.8' "$(audit 0 "$(answer)")"
control='' control_exit=1
check control-without-an-answer '1 ERROR: exit 1' "$(audit 0 "$(answer)")"
control="$(answer GHSA-control)"

# Exceptions hold for one advisory and one time.
except() { printf '# a comment\n\n' > "$tmp/app/osv-scanner.toml"; while [ "$#" -gt 0 ]; do printf '[[IgnoredVulns]]\nid = "%s"\nignoreUntil = %s\nreason = "%s"\n\n' "$1" "$2" "$3" >> "$tmp/app/osv-scanner.toml"; shift 3; done; }
today="$(date -u +%F)"
except GHSA-a "$today" 'a test tool'
check excepted '0 only excepted findings' "$(audit 1 "$(answer GHSA-a)")"
check another-finding-stays '0 findings' "$(audit 1 "$(answer GHSA-a GHSA-b)")"
check only-the-other-is-named GHSA-b "$(sed -n 's/^FINDING high react \([^ ]*\) .*/\1/p' "$tmp/out")"
check exception-without-its-finding '0 findings' "$(audit 0 "$(answer)")"
except GHSA-a 2026-01-01 'a test tool'
check exception-that-ended '0 findings' "$(audit 1 "$(answer GHSA-a)")"
except GHSA-a soon 'a test tool'
check exception-without-a-date '0 findings' "$(audit 1 "$(answer GHSA-a)")"
except GHSA-a 2999-1-1 'a test tool'
check exception-with-a-short-date '0 findings' "$(audit 1 "$(answer GHSA-a)")"
except GHSA-a 2999-01-01 ''
check exception-without-a-reason '0 findings' "$(audit 1 "$(answer GHSA-a)")"
except GHSA-a 2999-01-01 one GHSA-b 2999-01-01 two
check that-is-said-once "FINDING high react GHSA-a t,FINDING exception GHSA-a ended or has no date or reason" "$(grep "^FINDING" "$tmp/out" | paste -sd, -)"
check two-exceptions '0 only excepted findings' "$(audit 1 "$(answer GHSA-a GHSA-b)")"
rm "$tmp/app/osv-scanner.toml"
export FINDINGS_FILE="$tmp/findings"; : > "$FINDINGS_FILE"
check findings-for-the-issue '0 findings' "$(audit 1 "$(answer GHSA-a)")"
check one-line-each "npm high react GHSA-a t ($tmp/app)" "$(cat "$FINDINGS_FILE")"
cp -R "$tmp/app" "$tmp/R&D"
: > "$FINDINGS_FILE"
SEEN="$tmp" NPM_EXIT=1 ANSWER="$(answer GHSA-a)" CONTROL="$control" CONTROL_EXIT=1 PATH="$tmp/bin:$PATH" bash "$tool" "$tmp/R&D" >/dev/null
check literal-directory "npm high react GHSA-a t ($tmp/R&D)" "$(cat "$FINDINGS_FILE")"
unset FINDINGS_FILE

# What leaves the host.
check public-registry 1 "$(grep -cx -- '--registry=https://registry.npmjs.org/' "$tmp/args")"
check public-packages-stay-complete '{"version":"1.0.0","dependencies":{"scheduler":"1"}} {"version":"2.0.0"}' \
  "$(jq -r '[.packages | to_entries[] | select(.key | endswith("/react")) | .value | tojson] | sort | join(" ")' "$tmp/package-lock.json")"
# npm asks about a package with a version, and about one that depends on a finding.
check private-packages-give-no-reason-to-ask '' "$(jq -r '.packages | to_entries[] | select((.key | test("^[.][.]/|^packages/|@moabualruz/[^/]+$")) and (.value | has("version") or any(keys[]; test("ependencies")))) | .key' "$tmp/package-lock.json")"
check project-name-stays-here 'audit ' "$(jq -r .name "$tmp/package.json") $(jq -r '.name // .packages[""].name // ""' "$tmp/package-lock.json")"
# Another owner names their own scopes.
versions() { jq -r '[.packages | to_entries[] | select(.value | has("version")) | .key | split("node_modules/") | last // "" | select(startswith("@"))] | join(" ")' "$tmp/package-lock.json"; }
jq '.packages += {"node_modules/@acme/a": {version: "1.0.0"}, "node_modules/x/node_modules/@acme/b": {version: "1.0.0"}, "node_modules/@acme-public/c": {version: "1.0.0"}}' "$tmp/app/package-lock.json" > "$tmp/more"
cat "$tmp/more" > "$tmp/app/package-lock.json"
export PRIVATE_SCOPES='@acme @moabualruz'
audit 0 "$(answer)" >/dev/null; check named-scopes-stay-here '@acme-public/c' "$(versions)"
PRIVATE_SCOPES=$'@acme\n@moabualruz\n'
audit 0 "$(answer)" >/dev/null; check scopes-on-two-lines '@acme-public/c' "$(versions)"
PRIVATE_SCOPES=''
audit 0 "$(answer)" >/dev/null; check empty-means-the-default '@acme/a @acme/b @acme-public/c' "$(versions)"
PRIVATE_SCOPES='  '; got=0; bash "$tool" "$tmp/app" >/dev/null 2>&1 || got=$?; check only-spaces 2 "$got"
PRIVATE_SCOPES=acme; got=0; bash "$tool" "$tmp/app" >/dev/null 2>&1 || got=$?; check no-scope 2 "$got"
unset PRIVATE_SCOPES
got=0; bash "$tool" >/dev/null 2>&1 || got=$?; check no-directory 2 "$got"
exit "$fail"
