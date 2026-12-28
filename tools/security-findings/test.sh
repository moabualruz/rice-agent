#!/usr/bin/env bash
# Tests for security-findings.
set -euo pipefail
tool="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/security-findings"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp"
fail=0
check() { # name want got
  if [ "$2" = "$3" ]; then echo "security-findings-test: $1: ok"; else printf 'security-findings-test: %s:\n  want %s\n  got  %s\n' "$1" "$2" "$3" >&2; fail=1; fi
}
run() { bash "$tool" "$tmp/in" | sed 's/end-[0-9a-f]\{32\}/END/' | paste -sd'|' -; }
clean() { mkdir -p in; echo 'No vulnerabilities found.' > in/govulncheck; : > in/gosec; : > in/npm; }
clean; check clean 'findings<<END|END|count=0|complete=true' "$(run)"
for scanner in govulncheck gosec npm; do clean; rm "in/$scanner"; check "without $scanner" complete=false "$(run)"; done
printf '=== Symbol Results ===\n\nVulnerability #1: GO-2026-1\n    text\n  Module: m\n    Found in: m@v1.0.0\n    Fixed in: m@v1.1.0\n\nVulnerability #2: GO-2026-2\n    Found in: net/http@go1.27.2\n' > in/govulncheck
printf 'HIGH HIGH G702 %s/a b/x.go:10\nHIGH LOW G702 %s/a b/x.go:20-22\nMEDIUM HIGH G304 %s/a.go:1\nMEDIUM HIGH G304 %s/b.go:1\nLOW HIGH G104 /else/c.go:3\n' "$PWD" "$PWD" "$PWD" "$PWD" > in/gosec
echo 'npm high parse5 GHSA-x title (web/app)' > in/npm
check findings 'findings<<END|gosec HIGH G702 a b/x.go: 2|gosec LOW G104: 1|gosec MEDIUM G304: 2|govulncheck GO-2026-1 m@v1.0.0|govulncheck GO-2026-2 net/http@go1.27.2|npm high parse5 GHSA-x title (web/app)|END|count=6|complete=true' "$(run)"
printf 'MEDIUM HIGH G304 a b.go:7\nMEDIUM HIGH G304 a b.go:9\nHIGH HIGH G702 c.go:1\nSTALE G304 d e.go: 2\nknown: 170\n' > in/gosec
clean_other() { echo 'No vulnerabilities found.' > in/govulncheck; : > in/npm; }
clean_other; check checked-against-a-list 'findings<<END|gosec HIGH G702 c.go: 1|gosec MEDIUM G304 a b.go: 2|gosec entry without a finding: G304 d e.go: 2|END|count=3|complete=true' "$(run)"
echo 'known: 174' > in/gosec; check only-known-findings 'findings<<END|END|count=0|complete=true' "$(run)"
mkdir bin; printf '#!/bin/sh\nexit 1\n' > bin/sort; chmod +x bin/sort
check failing-sort-says-nothing '' "$(PATH="$tmp/bin:$PATH" bash "$tool" "$tmp/in" || true)"
printf 'Vulnerability #1: GO-2026-3\n  no place\n\nVulnerability #2: GO-2026-4\n    Found in: m@v1\n    Found in: n@v1\n' > in/govulncheck; : > in/gosec; : > in/npm
check vulnerability-without-a-place 'findings<<END|govulncheck GO-2026-3|govulncheck GO-2026-4 m@v1|govulncheck GO-2026-4 n@v1|END|count=3|complete=true' "$(run)"
echo 'Finding 1: a new form' > in/govulncheck; check unknown-form complete=false "$(run)"
exit "$fail"
