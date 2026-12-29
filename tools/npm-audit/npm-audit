#!/usr/bin/env bash
# Canonical home: rice-agent tools/npm-audit. Repositories vendor this file unchanged.
#
# npm-audit DIR...: asks the public npm registry for the known vulnerabilities of each lockfile and prints a report.
# Findings do not fail it. What fails it is an audit that says nothing: one that did not finish, that checked no package, or
# whose registry does not know a vulnerability that is there for certain.
#
# The registry is named here, because runners install from a proxy that refuses this question. It is public, so it must not
# learn private names. npm asks about every package with a version, and again about each one that depends on a finding, so in
# a copy of the lockfile the first-party packages have neither a version nor dependencies.
#
# Exceptions are the entries of DIR/osv-scanner.toml: id, ignoreUntil and reason. One that ended or is not needed is a finding.
# With GITHUB_STEP_SUMMARY set the reports go there too, and with FINDINGS_FILE set the findings go there, one per line.
set -euo pipefail
if [ "${1:-}" = -h ] || [ "${1:-}" = --help ]; then
  cat <<'EOF'
Usage: npm-audit DIR...

Ask the public npm registry for the known vulnerabilities of the package-lock.json in each DIR and print a report. It gets no
names of linked and workspace packages and of the scopes in PRIVATE_SCOPES. Exceptions are the entries of
DIR/osv-scanner.toml: id, ignoreUntil and reason.

Environment:
  PRIVATE_SCOPES        your own npm scopes, separated by spaces or lines (default: @moabualruz)
  GITHUB_STEP_SUMMARY   gets the reports too
  FINDINGS_FILE         gets the findings, one per line

Exit codes: 0 every audit finished, also with findings, 1 an audit says nothing about the packages, 2 usage error
EOF
  exit 0
fi
[ "$#" -gt 0 ] || { echo 'usage: npm-audit DIR...' >&2; exit 2; }
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
today="$(date -u +%F)"
# An unset variable of a workflow arrives empty, so empty means the default. The value may have several lines.
read -r -d '' -a scopes <<< "${PRIVATE_SCOPES:-@moabualruz}" || true
[ "${#scopes[@]}" -gt 0 ] || { echo 'npm-audit: PRIVATE_SCOPES names no scope' >&2; exit 2; }
for scope in "${scopes[@]}"; do
  [[ "$scope" =~ ^@[a-zA-Z0-9._~-]+$ ]] || { echo "npm-audit: PRIVATE_SCOPES: $scope is not a scope such as @name" >&2; exit 2; }
done

ask() { # LOCK-DIR: total and problem of the audit; the answer is in report.json
  local status=0 known
  problem='' total=''
  npm audit --prefix "$1" --package-lock-only --json --registry=https://registry.npmjs.org/ > "$tmp/report.json" 2> "$tmp/errors" || status=$?
  # npm exits 1 both for findings and for an audit that failed; only the counts tell them apart.
  known='select(.error == null) | [.metadata.vulnerabilities.total, .metadata.dependencies.total] | select(all(.[]; type == "number" and . >= 0 and floor == .)) | join("/")'
  known="$(jq -ser "select(length == 1) | .[0] | $known" "$tmp/report.json" 2>/dev/null)" || known=''
  case "$status/$known" in
    */*/0) problem='the audit checked no package' ;;
    0/0/* | 1/[1-9]*/*) total="${known%/*}" ;;
    *) problem="exit $status, the audit did not finish" ;;
  esac
}

# A registry that answers everything with "nothing known" looks like a clean project. This one has a finding for certain.
mkdir "$tmp/control"
echo '{"name":"audit","version":"0.0.0","dependencies":{"minimist":"0.0.8"}}' > "$tmp/control/package.json"
echo '{"name":"audit","version":"0.0.0","lockfileVersion":3,"packages":{"":{"dependencies":{"minimist":"0.0.8"}},"node_modules/minimist":{"version":"0.0.8"}}}' > "$tmp/control/package-lock.json"
ask "$tmp/control"
control="$problem"
[ -n "$control" ] || [ "$total" != 0 ] || control='the registry does not report minimist 0.0.8, so it knows nothing'

failed=0
for dir in "$@"; do
  copy="$tmp/lock"
  rm -rf -- "$copy"
  mkdir "$copy"
  jq '{name: "audit", version: "0.0.0"} + del(.name, .version)' "$dir/package.json" > "$copy/package.json"
  jq --arg scopes "${scopes[*]}" '($scopes | split(" ")) as $own | del(.name) | del(.packages[""].name) | .packages |= with_entries(if .key != "" and (.value.link == true or (.key | (contains("node_modules/") | not) or (split("node_modules/") | last | split("/") | first as $scope | length > 1 and ($own | index($scope) != null))))
      then .value |= del(.version, .dependencies, .devDependencies, .optionalDependencies, .peerDependencies, .peerDependenciesMeta) else . end)' \
    "$dir/package-lock.json" > "$copy/package-lock.json"
  if [ -n "$control" ]; then problem="$control"; else ask "$copy"; fi
  : > "$tmp/exceptions"
  if [ -f "$dir/osv-scanner.toml" ]; then
    awk -F' = ' '/^\[\[IgnoredVulns\]\]/ { if (n++) print id "\t" until "\t" reason; id = until = reason = "" }
      $1 == "id" { gsub(/"/, "", $2); id = $2 } $1 == "ignoreUntil" { until = $2 } $1 == "reason" { gsub(/"/, "", $2); reason = $2 }
      END { if (n) print id "\t" until "\t" reason }' "$dir/osv-scanner.toml" > "$tmp/exceptions"
  fi
  if [ -n "$problem" ]; then
    result="ERROR: $problem, so it says nothing about the packages"
    { head -c 20000 "$tmp/report.json"; tail -n 40 "$tmp/errors"; } > "$tmp/report"
  else
    # One line for each advisory; the packages that only depend on it are not named again.
    jq -r '[.vulnerabilities[]?.via[]? | objects | [.severity, .name, (.url | sub(".*/"; "")), .title]] | unique[] | @tsv' "$tmp/report.json" |
      awk -F'\t' -v today="$today" -v exceptions="$tmp/exceptions" '
        BEGIN { while ((getline line < exceptions) > 0) { split(line, e, "\t"); until[e[1]] = e[2]; reason[e[1]] = e[3] } }
        ($3 in until) { used[$3] = 1; if (until[$3] ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/ && until[$3] >= today && reason[$3] != "") { print "excepted until " until[$3] ": " $1 " " $2 " " $3; next } bad[$3] = 1 }
        { print "FINDING " $1 " " $2 " " $3 " " $4 }
        END { for (id in bad) print "FINDING exception " id " ended or has no date or reason"; for (id in until) if (!(id in used)) print "FINDING exception " id " is not needed any more" }' > "$tmp/report"
    result='no findings'
    if grep -q '^excepted' "$tmp/report"; then result='only excepted findings'; fi
    if [ "$total" != 0 ] && ! grep -qE '^(excepted|FINDING)' "$tmp/report"; then result="ERROR: $total findings, but none can be named"; fi
    if grep -q '^FINDING' "$tmp/report"; then result=findings; fi
  fi
  case "$result" in ERROR*) failed=1 ;; esac
  if [ -n "${FINDINGS_FILE:-}" ]; then
    while IFS= read -r line; do
      case "$line" in 'FINDING '*) printf 'npm %s (%s)\n' "${line#FINDING }" "$dir" ;; esac
    done < "$tmp/report" >> "$FINDINGS_FILE"
  fi
  printf 'npm audit (%s): %s\n' "$dir" "$result"
  cat "$tmp/report"
  [ -z "${GITHUB_STEP_SUMMARY:-}" ] || {
    printf '### npm audit (%s): %s\n\n```text\n' "$dir" "$result"
    head -c 200000 "$tmp/report"
    printf '\n```\n'
  } >> "$GITHUB_STEP_SUMMARY"
done
exit "$failed"
