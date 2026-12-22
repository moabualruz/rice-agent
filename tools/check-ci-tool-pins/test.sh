#!/usr/bin/env bash
# Tests for check-ci-tool-pins. Run from anywhere: bash test.sh (exit 0 only when every case passes).
# Two fixture layouts, a scanner matrix (security.yml) and one step per scanner (sast.yml), each beside a ci.yml that
# fetches gitleaks. Every plant changes one fixture file and must fail with the reason given.
# Run with /bin/bash on macOS to exercise Bash 3.2: the tool runs under the shell running this file.
# The plants are Perl substitutions: their $ is Perl's, so single quotes are meant.
# shellcheck disable=SC2016
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOL="$HERE/check-ci-tool-pins"
SH="$BASH"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/check-ci-tool-pins-test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0
ALL=gitleaks,gosec,osv-scanner,govulncheck

GOSEC_URL=https://github.com/securego/gosec/releases/download/v2.30.0/gosec_2.30.0_linux_amd64.tar.gz
GOSEC_SHA=3fcce2c4e802ff4169217874602a7df355e9a37bcb6ffaa34b08f3d5f336cdfb
OSV_URL=https://github.com/google/osv-scanner/releases/download/v2.7.0/osv-scanner_linux_amd64
OSV_SHA=160c6253e2922e9e0a6a9771c5c4c40a4b3c6090b34a3cdd5e80c96cc2e4218b
GL_URL=https://github.com/gitleaks/gitleaks/releases/download/v8.30.0/gitleaks_8.30.0_linux_x64.tar.gz
GL_SHA=79a3ab579b53f71efd634f3aaf7e04a0fa0cf206b7ed434638d1547a2470a66e

mkdir -p "$TMP/matrix" "$TMP/inline"
cat >"$TMP/matrix/security.yml" <<EOF
name: Security
on:
  push:
    branches: [main]
jobs:
  scan:
    runs-on: [self-hosted, linux, x64, light]
    strategy:
      matrix:
        include:
          - scanner: govulncheck
            module: golang.org/x/vuln/cmd/govulncheck@v1.9.0
          - scanner: gosec
            url: $GOSEC_URL
            sha256: $GOSEC_SHA
            member: gosec
          - scanner: osv-scanner
            url: $OSV_URL
            sha256: $OSV_SHA
    steps:
      - name: Name the scanned commit
        run: printf 'Scanned commit %s\n' "\$(git rev-parse HEAD)"
      - name: Install pinned scanner
        env:
          SCANNER: \${{ matrix.scanner }}
          SCANNER_MODULE: \${{ matrix.module }}
          SCANNER_URL: \${{ matrix.url }}
          SCANNER_SHA256: \${{ matrix.sha256 }}
          SCANNER_MEMBER: \${{ matrix.member }}
        run: |
          set -euo pipefail
          export GOTMPDIR="\$RUNNER_TEMP" TMPDIR="\$RUNNER_TEMP"
          tools="\$RUNNER_TEMP/security-\$GITHUB_RUN_ID"
          mkdir -p "\$tools"
          if [[ -n "\$SCANNER_MODULE" ]]; then
            GOBIN="\$tools" go install "\$SCANNER_MODULE"
          else
            # The release assets are linux amd64 builds, matching runs-on x64.
            arch=\$(uname -m)
            [[ "\$arch" == x86_64 ]] || { echo "release asset for \$SCANNER is linux amd64, runner is \$arch" >&2; exit 1; }
            if [[ -n "\$SCANNER_MEMBER" ]]; then
              asset="\$RUNNER_TEMP/\$SCANNER-asset.tar.gz"
              tools/fetch/fetch-asset.sh "\$SCANNER_URL" "\$SCANNER_SHA256" "\$asset"
              tar -xzf "\$asset" -C "\$tools" -- "\$SCANNER_MEMBER"
            else
              tools/fetch/fetch-asset.sh "\$SCANNER_URL" "\$SCANNER_SHA256" "\$tools/\$SCANNER"
            fi
            chmod 0755 "\$tools/\$SCANNER"
          fi
EOF
cat >"$TMP/matrix/ci.yml" <<EOF
name: CI
on: [push]
jobs:
  checks:
    runs-on: [self-hosted, linux, x64, generic]
    steps:
      - name: Fetch ctags, not a scanner
        run: |
          mkdir -p ctags
          bash tools/fetch/fetch-asset.sh "https://github.com/universal-ctags/ctags-nightly-build/releases/download/x/ctags.tar.gz" "\$CTAGS_SHA256" ctags/ctags.tar.gz
          tar -xzf ctags/ctags.tar.gz -C ctags
      - name: Secret scan (gitleaks)
        shell: bash
        run: |
          set -euo pipefail
          tools="\$(mktemp -d "\$RUNNER_TEMP/gitleaks.XXXXXX")"
          trap 'rm -rf "\$tools"' EXIT
          # A comment may name any asset: $GL_URL is fine, and so is https://github.com/gitleaks/gitleaks/releases/download/v1.0.0/x
          [[ "\$(uname -m)" == x86_64 ]] || { echo "the gitleaks asset is linux amd64, runner is \$(uname -m)" >&2; exit 1; }
          tools/fetch/fetch-asset.sh $GL_URL \\
            $GL_SHA "\$tools/gitleaks.tar.gz"
          tar -xzf "\$tools/gitleaks.tar.gz" -C "\$tools" -- gitleaks
          chmod 0755 "\$tools/gitleaks"
          "\$tools/gitleaks" git --no-banner --redact
EOF
cat >"$TMP/inline/sast.yml" <<EOF
name: SAST reporting
on:
  schedule:
    - cron: '0 3 * * *'
jobs:
  sast:
    runs-on: [self-hosted, linux, x64, generic]
    steps:
      - name: Install pinned scanners
        id: install
        shell: bash
        run: |
          set -euo pipefail
          tools="\$(mktemp -d "\${RUNNER_TEMP}/sast-tools.XXXXXX")"
          GOBIN="\$tools" go install golang.org/x/vuln/cmd/govulncheck@v1.9.0
          [[ "\$(uname -m)" == x86_64 ]] || { echo "the gosec asset is linux amd64, runner is \$(uname -m)" >&2; exit 1; }
          tools/fetch/fetch-asset.sh $GOSEC_URL \\
            $GOSEC_SHA "\$tools/gosec.tar.gz"
          tar -xzf "\$tools/gosec.tar.gz" -C "\$tools" -- gosec
          rm -f -- "\$tools/gosec.tar.gz"
          chmod 0755 "\$tools/gosec"
EOF
cp "$TMP/matrix/ci.yml" "$TMP/inline/ci.yml"

ok() { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL: %s\n' "$*" >&2; }

# run DIR REQUIRE: the tool on every fixture of DIR; sets RC and OUT.
run() {
  OUT="$(cd "$1" && "$SH" "$TOOL" --require "$2" ./*.yml 2>&1)"
  RC=$?
}

# clean LAYOUT REQUIRE NAME: the unchanged fixtures pass.
clean() {
  run "$TMP/$1" "$2"
  if [ "$RC" = 0 ] && [ "$OUT" = 'check-ci-tool-pins: ok' ]; then ok; else bad "$3: rc=$RC: $OUT"; fi
}

# plant NAME LAYOUT FILE PERL REASON [REQUIRE]: one change to a copy of LAYOUT must fail with REASON in the output.
plant() {
  local name="$1" layout="$2" file="$3" expr="$4" reason="$5" require="${6:-}"
  [ -n "$require" ] || { [ "$layout" = matrix ] && require="$ALL" || require=gitleaks,gosec,govulncheck; }
  rm -rf "$TMP/case"
  cp -R "$TMP/$layout" "$TMP/case"
  perl -0pi -e "$expr" "$TMP/case/$file"
  if cmp -s "$TMP/$layout/$file" "$TMP/case/$file"; then bad "$name: the plant did not apply"; return; fi
  run "$TMP/case" "$require"
  if [ "$RC" != 1 ]; then bad "$name: rc=$RC, want 1: $OUT"
  elif [[ "$OUT" != *"$reason"* ]]; then bad "$name: no '$reason' in: $OUT"
  else ok; fi
}

clean matrix "$ALL" 'matrix layout passes'
clean inline gitleaks,gosec,govulncheck 'inline layout passes'

ZEROS="$(printf '%064d' 0)"
PIN='is not followed by its pinned sha256'
ASSET='scanner release asset is not the pinned one'
SOURCE='never built from source'
GOBUILD='must not be built with go install or go run'
STRICT='must start with: set -euo pipefail'
ARCH='must refuse any machine but x86_64'
TEMP='temporary directory outside RUNNER_TEMP'
TAR='tar must end its options with --'

# Another or a missing hash.
plant gosec-other-sha matrix security.yml "s/$GOSEC_SHA/$ZEROS/" "gosec asset $PIN"
plant osv-other-sha matrix security.yml "s/$OSV_SHA/$ZEROS/" "osv-scanner asset $PIN"
plant gitleaks-other-sha matrix ci.yml "s/$GL_SHA/$ZEROS/" "gitleaks asset $PIN"
plant gosec-missing-sha matrix security.yml "s/^ *sha256: $GOSEC_SHA\n//m" "gosec asset $PIN"
plant gitleaks-missing-sha matrix ci.yml "s/$GL_SHA //" "gitleaks asset $PIN"
plant short-sha matrix security.yml "s/(sha256: )160c/\$1/" "osv-scanner asset $PIN"
plant inline-other-sha inline sast.yml "s/$GOSEC_SHA/$ZEROS/" "gosec asset $PIN"
plant sha-too-far inline sast.yml "s/\\\\\n( *)$GOSEC_SHA \"\\\$tools\/gosec.tar.gz\"/\"\\\$tools\/gosec.tar.gz\"\n\$1: one\n\$1: two\n\$1: $GOSEC_SHA/" "gosec asset $PIN"

# Another version, asset, owner or source build.
plant govulncheck-downgrade matrix security.yml 's/govulncheck\@v1\.9\.0/govulncheck\@v1.8.0/' 'govulncheck must be golang.org/x/vuln/cmd/govulncheck@v1.9.0'
plant govulncheck-latest inline sast.yml 's/govulncheck\@v1\.9\.0/govulncheck\@latest/' 'govulncheck must be'
plant gosec-downgrade matrix security.yml 's|v2\.30\.0/gosec_2\.30\.0_|v2.29.0/gosec_2.29.0_|' "$ASSET"
plant osv-downgrade matrix security.yml 's|download/v2\.7\.0/osv|download/v2.6.0/osv|' "$ASSET"
plant gitleaks-downgrade matrix ci.yml 's|v8\.30\.0/gitleaks_8\.30\.0_(linux_x64\.tar\.gz \\)|v8.29.0/gitleaks_8.29.0_$1|' "$ASSET"
plant gosec-version-mismatch matrix security.yml 's|download/v2\.30\.0/gosec_2\.30\.0_|download/v2.30.0/gosec_2.29.0_|' "$ASSET"
plant gitleaks-version-mismatch matrix ci.yml 's|download/v8\.30\.0/gitleaks_8\.30\.0_(linux_x64\.tar\.gz \\)|download/v8.30.0/gitleaks_8.29.0_$1|' "$ASSET"
plant osv-arm64-asset matrix security.yml 's/osv-scanner_linux_amd64$/osv-scanner_linux_arm64/m' "$ASSET"
plant gitleaks-arm64-asset matrix ci.yml 's/gitleaks_8\.30\.0_linux_x64(\.tar\.gz \\)/gitleaks_8.30.0_linux_arm64$1/' "$ASSET"
plant gosec-fork-owner matrix security.yml 's|github.com/securego/gosec/releases|github.com/someone/gosec/releases|' "$ASSET"
plant osv-fork-owner matrix security.yml 's|github.com/google/osv-scanner/releases|github.com/someone/osv-scanner/releases|' "$ASSET"
plant inline-gosec-downgrade inline sast.yml 's|v2\.30\.0/gosec_2\.30\.0_|v2.29.0/gosec_2.29.0_|' "$ASSET"
plant gosec-module matrix security.yml "s|url: \Q$GOSEC_URL\E|module: github.com/securego/gosec/v2/cmd/gosec\@v2.30.0|" "$SOURCE"
for verb in install run; do
  for module in github.com/securego/gosec/v2/cmd/gosec github.com/google/osv-scanner/v2/cmd/osv-scanner github.com/zricethezav/gitleaks/v8; do
    short="${module##*/}"
    plant "$short-go-$verb" matrix security.yml "s|^( *)chmod 0755 \"\\\$tools/\\\$SCANNER\"\$|\$&\n\$1go $verb $module\@latest|m" "$SOURCE"
    plant "$short-go-$verb-ci" matrix ci.yml "s|^( *)chmod 0755 \"\\\$tools/gitleaks\"\$|\$&\n\$1go $verb -mod=mod \\\\\n\$1  $module|m" "$GOBUILD"
  done
done

# Fail-closed lines that must be live.
plant arch-guard-commented matrix security.yml 's/^( *)(\[\[ "\$arch" == x86_64)/$1# $2/m' "$ARCH"
plant arch-guard-removed matrix security.yml 's/^ *\[\[ "\$arch" == x86_64.*\n//m' "$ARCH"
plant arch-from-a-literal matrix security.yml 's/arch=\$\(uname -m\)/arch=x86_64/' "$ARCH"
plant gitleaks-arch-guard-commented matrix ci.yml 's/^( *)(\[\[ "\$\(uname -m\)" == x86_64)/$1# $2/m' "$ARCH"
plant inline-arch-guard-removed inline sast.yml 's/^ *\[\[ "\$\(uname -m\)" == x86_64.*\n//m' "$ARCH"
plant guard-after-fetch inline sast.yml 's/^( *\[\[ "\$\(uname -m\)" == x86_64[^\n]*\n)((?: *[^\n]*\n){2})/$2$1/m' "$ARCH"
plant no-strict-mode matrix security.yml 's/(Install pinned scanner(?:.*\n)*?) *set -euo pipefail\n/$1/' "$STRICT"
plant strict-mode-commented matrix security.yml 's/(Install pinned scanner(?:.*\n)*?)( *)(set -euo pipefail)/$1$2# $3/' "$STRICT"
plant strict-mode-weakened inline sast.yml 's/set -euo pipefail/set -eu/' "$STRICT"
plant gitleaks-no-strict-mode matrix ci.yml 's/(Secret scan \(gitleaks\)(?:.*\n)*?) *set -euo pipefail\n/$1/' "$STRICT"
plant gitleaks-outside-runner-temp matrix ci.yml 's|mktemp -d "\$RUNNER_TEMP/gitleaks.XXXXXX"|mktemp -d|' "$TEMP"
plant inline-outside-runner-temp inline sast.yml 's|mktemp -d "\$\{RUNNER_TEMP\}/sast-tools.XXXXXX"|mktemp -d|' "$TEMP"
plant tar-without-separator matrix security.yml 's/-C "\$tools" -- "\$SCANNER_MEMBER"/-C "\$tools" "\$SCANNER_MEMBER"/' "$TAR"
plant gitleaks-tar-without-separator matrix ci.yml 's/-C "\$tools" -- gitleaks/-C "\$tools" gitleaks/' "$TAR"

# A scanner the repository requires is gone.
plant osv-removed matrix security.yml 's/ *- scanner: osv-scanner\n(?: *(?:url|sha256): [^\n]*\n)*//' 'osv-scanner is required but no workflow fetches its pinned asset'
plant govulncheck-removed inline sast.yml 's/^ *GOBIN="\$tools" go install golang.org[^\n]*\n//m' 'govulncheck is required but no workflow fetches its pinned module'
SCAN='no run block scans with it and --redact'
plant gitleaks-scan-removed matrix ci.yml 's/^ *"\$tools\/gitleaks" git --no-banner --redact\n//m' "$SCAN"
plant gitleaks-scan-unredacted matrix ci.yml 's/(git --no-banner) --redact/$1/' 'every gitleaks scan must pass --redact'
plant gitleaks-scan-redact-zero matrix ci.yml 's/(git --no-banner) --redact/$1 --redact=0/' 'every gitleaks scan must pass --redact'
plant gitleaks-second-scan-unredacted matrix ci.yml 's/^( *)("\$tools\/gitleaks" git --no-banner --redact\n)/$1$2$1gitleaks dir .\n/m' 'every gitleaks scan must pass --redact'
plant gitleaks-scan-commented matrix ci.yml 's/^( *)("\$tools\/gitleaks" git )/$1# $2/m' "$SCAN"

# control NAME LAYOUT FILE PERL [REQUIRE]: a valid variation must still pass.
control() {
  local name="$1" layout="$2" file="$3" expr="$4" require="${5:-}"
  [ -n "$require" ] || { [ "$layout" = matrix ] && require="$ALL" || require=gitleaks,gosec,govulncheck; }
  rm -rf "$TMP/case"
  cp -R "$TMP/$layout" "$TMP/case"
  perl -0pi -e "$expr" "$TMP/case/$file"
  if cmp -s "$TMP/$layout/$file" "$TMP/case/$file"; then bad "$name: the control did not apply"; return; fi
  run "$TMP/case" "$require"
  if [ "$RC" = 0 ] && [ "$OUT" = 'check-ci-tool-pins: ok' ]; then ok; else bad "$name: rc=$RC: $OUT"; fi
}

# Finding 1: trailing comment hash must not satisfy pinned sha256.
plant sha-in-trailing-comment matrix security.yml "s/$GOSEC_SHA/$ZEROS # was $GOSEC_SHA/" "gosec asset $PIN"
plant sha-in-comment-next-line matrix ci.yml "s/$GL_SHA/\"\\\$tools\/gitleaks.tar.gz\"\n          # $GL_SHA/" "gitleaks asset $PIN"
control valid-sha-with-trailing-comment matrix security.yml "s/(sha256: $GOSEC_SHA)/\$1 # pinned v2.30.0/"

# Finding 2: block scalar headers with comments, indentation or chomping indicators.
plant block-header-comment-no-strict matrix security.yml 's/(run: \|)\n( *)set -euo pipefail\n/$1 # install\n/' "$STRICT"
plant block-header-indent-chomp-no-arch inline sast.yml 's/run: \|(\n(?:.*\n)*?) *\[\[ "\$\(uname -m\)" == x86_64.*\n/run: |2-$1/' "$ARCH"
control block-header-with-comment matrix security.yml 's/run: \|/run: | # install/'
control block-header-with-indent-chomp-and-comment inline sast.yml 's/run: \|/run: |2- # strip/'

# Finding 3: non-fetch-asset downloads, releases/latest/download, and non-GitHub URLs.
CURL_MSG='scanners must be fetched with fetch-asset.sh and a pinned sha256, not curl or wget'
plant curl-scanner-download matrix ci.yml "s|tools/fetch/fetch-asset.sh $GL_URL|curl -fsSL $GL_URL|" "$CURL_MSG"
plant releases-latest-download matrix security.yml 's|download/v2\.7\.0/osv-scanner_linux_amd64|latest/download/osv-scanner_linux_amd64|' "$ASSET"
plant non-github-matrix-url matrix security.yml "s|\Q$OSV_URL\E|https://mirror.example.com/osv-scanner_linux_amd64|" "$ASSET"
control non-scanner-curl matrix ci.yml 's|(mkdir -p ctags)|$1\n          curl -fsSL https://example.com/notes.txt -o ctags/notes.txt|'

# Finding 4: arch guard echo-only, arch overwritten, set +e after strict mode, unpinned container image.
STRICT_DROP='must keep strict mode (set -euo pipefail)'
IMAGE_MSG='scanner container image must be pinned by @sha256 digest'
plant arch-guard-echo-only matrix ci.yml 's|\{ echo "the gitleaks asset[^}]*; exit 1; \}|echo "would exit 1"|' "$ARCH"
plant arch-overwritten matrix security.yml 's|(arch=\$\(uname -m\))|$1\n            arch=x86_64|' "$ARCH"
plant strict-mode-dropped matrix security.yml 's|(set -euo pipefail)|$1\n          set +e|' "$STRICT_DROP"
plant strict-mode-dropped-errexit matrix security.yml 's|(set -euo pipefail)|$1\n          set +o errexit|' "$STRICT_DROP"
plant strict-mode-dropped-nounset matrix security.yml 's|(set -euo pipefail)|$1\n          set +o nounset|' "$STRICT_DROP"
plant apostrophe-before-comment-sha matrix ci.yml "s|$GL_SHA \"\\\$tools/gitleaks.tar.gz\"|\"\\\$tools/gitleaks.tar.gz\"\n          echo it's ok # $GL_SHA|" "gitleaks asset $PIN"
plant two-apostrophes-comment-sha matrix ci.yml "s|$GL_SHA \"\\\$tools/gitleaks.tar.gz\"|\"\\\$tools/gitleaks.tar.gz\"\n          echo it's ok # don't $GL_SHA|" "gitleaks asset $PIN"
plant unpinned-scanner-image matrix ci.yml 's|(shell: bash)|$1\n        env:\n          X: 1\n      - name: Container\n        image: ghcr.io/gitleaks/gitleaks:latest\n        shell: bash|' "$IMAGE_MSG"
control pinned-scanner-image matrix ci.yml "s|(shell: bash)|\$1\n        env:\n          X: 1\n      - name: Container\n        image: ghcr.io/gitleaks/gitleaks\@sha256:$GL_SHA\n        shell: bash|"
control valid-sha-with-apostrophe-comment matrix security.yml "s/(sha256: $GOSEC_SHA)/\$1 # it's pinned/"

# Usage.
OUT="$("$SH" "$TOOL" 2>&1)"; RC=$?
if [ "$RC" = 2 ] && [[ "$OUT" == *'name at least one workflow file'* ]]; then ok; else bad "no file: rc=$RC: $OUT"; fi
OUT="$("$SH" "$TOOL" --require trivy "$TMP/matrix/ci.yml" 2>&1)"; RC=$?
if [ "$RC" = 2 ] && [[ "$OUT" == *'unknown scanner in --require: trivy'* ]]; then ok; else bad "unknown scanner: rc=$RC: $OUT"; fi
OUT="$("$SH" "$TOOL" --bogus "$TMP/matrix/ci.yml" 2>&1)"; RC=$?
if [ "$RC" = 2 ]; then ok; else bad "unknown option: rc=$RC: $OUT"; fi
OUT="$("$SH" "$TOOL" "$TMP/missing.yml" 2>&1)"; RC=$?
if [ "$RC" = 2 ] && [[ "$OUT" == *'not a readable file'* ]]; then ok; else bad "missing file: rc=$RC: $OUT"; fi
OUT="$("$SH" "$TOOL" --help 2>&1)"; RC=$?
if [ "$RC" = 0 ] && [[ "$OUT" == Usage:* ]]; then ok; else bad "help: rc=$RC"; fi

printf 'check-ci-tool-pins tests: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
