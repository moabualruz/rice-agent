#!/usr/bin/env bash
# Tests for affected-go-packages in scratch modules with a real Go toolchain. Run: bash test.sh
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tool="$here/affected-go-packages"
for name in $(git rev-parse --local-env-vars); do unset "$name"; done
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t GIT_CONFIG_GLOBAL=/dev/null
export GOWORK=off GOFLAGS='' GOPROXY=off CGO_ENABLED=0 GOOS='' GOARCH=''
mkdir "$tmp/repo" "$tmp/bin"
cd "$tmp/repo"
put() { mkdir -p "$(dirname "$1")"; printf '%b' "$2" > "$1"; }
# core <- mid <- top; only the tests of "intest" and "extest" import core; "winonly" imports core on Windows only,
# "tagged" only with the tag gate; "assets" embeds a file; "reader" and "runner" are for the map; "alone" is unrelated.
put go.mod 'module example.test/m\n\ngo 1.24\n'
put core/core.go 'package core\n\nconst C = 1\n'
put core/core_test.go 'package core\n'
put core/testdata/in/a.txt 'x'
put mid/mid.go 'package mid\n\nimport "example.test/m/core"\n\nconst C = core.C\n'
put top/top.go 'package top\n\nimport "example.test/m/mid"\n\nconst C = mid.C\n'
put intest/a.go 'package intest\n'
put intest/a_test.go 'package intest\n\nimport _ "example.test/m/mid"\n'
put extest/a.go 'package extest\n'
put extest/a_test.go 'package extest_test\n\nimport _ "example.test/m/core"\n'
put useintest/a.go 'package useintest\n\nimport _ "example.test/m/intest"\n'
put winonly/a.go 'package winonly\n'
put winonly/a_windows.go 'package winonly\n\nimport _ "example.test/m/core"\n'
put tagged/a.go 'package tagged\n'
put tagged/b.go '//go:build gate\n\npackage tagged\n\nimport _ "example.test/m/core"\n'
put assets/a.go 'package assets\n\nimport _ "embed"\n\n//go:embed web/x.html\nvar X string\n'
put assets/web/x.html 'x'
put reader/a.go 'package reader\n'
put runner/a.go 'package runner\n'
put alone/a.go 'package alone\n'
put docs/a.md 'x'
put guide/forge.md 'x'
put guide/embed.go 'package guide\n\nimport "embed"\n\n//go:embed f*.md\nvar All embed.FS\n'
put guide/forge2.md 'x'
put scripts/gate.sh 'x'
git init -q -b main . && git add -A && git commit -qm base
base="$(git rev-parse HEAD)"
map="$tmp/map.json"
cat > "$map" <<'M'
{"builds": [{"goos": "linux"}, {"goos": "windows"}, {"goos": "linux", "tags": "gate"}],
 "all": ["scripts/gate\\.sh"], "ignore": ["docs/.*"],
 "reads": [{"package": "./reader", "paths": ["docs/matrix\\.md", "schemas/.*"]}],
 "runs": [{"package": "./runner", "packages": ["./top"]}]}
M
fails=0
check() { # name want got
  if [ "$2" = "$3" ]; then printf 'ok   %s\n' "$1"; else printf 'FAIL %s\n  want %s\n  got  %s\n' "$1" "$2" "$3"; fails=$((fails + 1)); fi
}
all() { case "$2" in "all: "*"$3"*) printf 'ok   %s\n' "$1" ;; *) printf 'FAIL %s\n  want all: ...%s\n  got  %s\n' "$1" "$3" "$2"; fails=$((fails + 1)) ;; esac; }
start() { git checkout -q --detach "$base"; }
commit() { git add -A; git commit -qm change; }
short() { jq -r 'if .all then "all: " + .reason else .packages | map(ltrimstr("example.test/m/")) | join(" ") end'; }
pick() { "$tool" --map "$map" "$base" | short; }
edit() { # append to the given files, then select
  local path
  start
  for path in "$@"; do mkdir -p "$(dirname "$path")"; printf '\n' >> "$path"; done
  commit
  pick
}
core_users='core extest intest mid runner tagged top winonly'
check leaf 'alone' "$(edit alone/a.go)"
check reverse-imports "$core_users" "$(edit core/core.go)"
check modified-and-added 'alone fresh' "$(start; printf '\n' >> alone/a.go; put fresh/a.go 'package fresh\n'; commit; pick)"
all_removed() { start; git rm -q "$1"; git commit -qm gone; pick; }
check middle 'intest mid runner top' "$(edit mid/mid.go)"
check test-importers-not-propagated no "$(case " $(edit core/core.go) " in *" useintest "*) echo yes ;; *) echo no ;; esac)"
check test-file-only 'core' "$(edit core/core_test.go)"
all testdata "$(edit core/testdata/in/a.txt)" 'in the tree of a package'
all embedded "$(edit assets/web/x.html)" 'is embedded'
all embedded-go-file "$(start; put doc.go 'package m\n\nimport _ "embed"\n\n//go:embed core/core.go\nvar Core string\n'; commit; b="$(git rev-parse HEAD)"; printf '\n' >> core/core.go; commit; "$tool" --map "$map" "$b" | short)" 'is embedded'
# The root package embeds core/input.*; its last Go match goes away while another match and core/core.go stay.
all deleted-last-embedded-go-file "$(start; put core/input.txt 'x'; put core/input.go 'package core\n'; put doc.go 'package m\n\nimport "embed"\n\n//go:embed core/input.*\nvar In embed.FS\n'; commit; b="$(git rev-parse HEAD)"; git rm -q core/input.go; git commit -qm gone; "$tool" --map "$map" "$b" | short)" 'was removed'
check runs 'runner top' "$(edit top/top.go)"
check reads 'reader' "$(edit docs/matrix.md)"
check reads-unknown-tree 'reader' "$(edit schemas/a.json)"
check ignored '' "$(edit docs/a.md)"
check several 'alone reader' "$(edit alone/a.go docs/a.md docs/matrix.md)"
check new-package 'fresh' "$(start; put fresh/a.go 'package fresh\n'; commit; pick)"
all deleted-go-file "$(start; put core/extra.go 'package core\n'; commit; b="$(git rev-parse HEAD)"; git rm -q core/extra.go; git commit -qm gone; "$tool" --map "$map" "$b" | short)" 'was removed'
all type-change "$(start; rm alone/a.go; ln -s ../mid/mid.go alone/a.go; commit; pick)" 'changed its type'
start; printf '\n' >> core/core.go; commit; printf '{"builds":[{"goos":"linux"}]}' > "$tmp/linux.json"
check windows-needs-its-build no "$(case " $("$tool" --map "$tmp/linux.json" "$base" | short) " in *" winonly "*) echo yes ;; *) echo no ;; esac)"

all ignored-path-in-a-package-tree "$(start; printf 'x' > guide/other.md; commit; jq '.ignore += ["guide/.*"]' "$map" > "$tmp/guide.json"; "$tool" --map "$tmp/guide.json" "$base" | short)" 'in the tree of a package'
all deleted-embedded-file "$(all_removed guide/forge.md)" 'was removed'
all deleted-ignored-file "$(all_removed docs/a.md)" 'was removed'
all deleted-testdata "$(all_removed core/testdata/in/a.txt)" 'was removed'
all dirty-checkout "$(start; printf '\n' >> alone/a.go; commit; printf '\n' >> core/core.go; pick; git checkout -q -- core/core.go)" 'not in the head commit'
all untracked-file "$(start; printf '\n' >> alone/a.go; commit; put alone/b.go 'package alone\n'; pick; rm alone/b.go)" 'not in the head commit'
all unknown-file "$(edit new-tool/main)" 'is not Go code of a known package'
all unembedded-file-beside-code "$(edit core/rules.yaml)" 'in the tree of a package'
all unknown-beats-known "$(edit alone/a.go new-tool/main)" 'is not Go code of a known package'
all map-all "$(edit scripts/gate.sh)" 'the map sends'
all go-mod "$(edit go.mod)" 'module change'
all go-sum "$(edit go.sum)" 'module change'
all package-named-like-a-test-program "$(start; put cmd/foo/main.go 'package main\n\nfunc main() {}\n'; put cmd/foo.test/main.go 'package main\n\nfunc main() {}\n'; commit; pick)" 'named like a test program'
all module-named-like-a-test-program "$(start; put go.mod 'module example.test\n\ngo 1.24\n'; git rm -qr alone assets core extest guide intest mid reader runner tagged top useintest winonly; put solo/a.go 'package solo\n'; commit; b="$(git rev-parse HEAD)"; printf '\n' >> solo/a.go; commit; "$tool" "$b" | short)" 'named like a test program'
all removed-package "$(start; git rm -qr alone; git commit -qm gone; pick)" 'was removed'
all moved-package "$(start; git mv alone moved; git commit -qm moved; pick)" 'was removed'
all missing-import "$(start; put alone/a.go 'package alone\n\nimport _ "example.test/m/absent"\n'; commit; pick)" 'cannot load'
all unparsable-go "$(start; put alone/a.go 'package\n'; commit; pick)" 'cannot load'
all no-change "$(start; pick)" 'no changed files'
all unknown-base "$(start; "$tool" 1111111111111111111111111111111111111111 | short)" 'unknown base'
all head-not-checked-out "$(start; printf '\n' >> alone/a.go; commit; h="$(git rev-parse HEAD)"; start; "$tool" --head "$h" "$base" | short)" 'not checked out'
all outside-git "$(cd "$tmp" && "$tool" HEAD | short)" 'not a Git checkout'
bad() { start; printf '\n' >> alone/a.go; commit; printf '%s' "$1" > "$tmp/bad.json"; "$tool" --map "$tmp/bad.json" "$base" | short; }
all map-missing "$(start; printf '\n' >> alone/a.go; commit; "$tool" --map absent.json "$base" | short)" 'map cannot be read'
all map-not-json "$(bad '{')" 'map cannot be read'
all map-unknown-key "$(bad '{"ignored":[]}')" 'unknown key'
all map-wrong-type "$(bad '{"ignore":"docs"}')" 'wrong type'
all map-builds-is-an-object "$(bad '{"builds":{"goos":"linux"}}')" 'wrong type'
all map-builds-is-null "$(bad '{"builds":null}')" 'wrong type'
all map-builds-of-strings "$(bad '{"builds":["linux"]}')" 'wrong type'
all map-reads-is-an-object "$(bad '{"reads":{"package":"./reader","paths":[]}}')" 'wrong type'
all map-runs-is-an-object "$(bad '{"runs":{"package":"./runner","packages":[]}}')" 'wrong type'
all map-is-a-list "$(bad '[]')" 'wrong type'
all map-bad-pattern "$(bad '{"ignore":["("],"reads":[{"package":"./reader","paths":["("]}]}')" 'selection failed'
all map-unknown-package "$(bad '{"always":["./absent"]}')" 'not a package'
check map-always 'alone core' "$(bad '{"always":["./core"]}')"
broken() { # command, first argument that fails
  # shellcheck disable=SC2016 # the written script expands these
  printf '#!/usr/bin/env bash\nfor a in "$@"; do [ "$a" != "%s" ] || exit 128; done\nPATH="${PATH#%s:}" exec %s "$@"\n' "$2" "$tmp/bin" "$1" > "$tmp/bin/$1"
  chmod +x "$tmp/bin/$1"
}
broken git --name-status; all git-diff-error "$(PATH="$tmp/bin:$PATH" edit alone/a.go)" 'git diff failed'; rm "$tmp/bin/git"
broken go list; all go-list-error "$(PATH="$tmp/bin:$PATH" edit alone/a.go)" 'go list failed'; rm "$tmp/bin/go"
printf 'GOFLAGS=-nonsense\n' > "$tmp/goenv"
check go-env-goflags alone "$(GOENV="$tmp/goenv" edit alone/a.go)"
check caller-goflags alone "$(GOFLAGS=-tags=gate edit alone/a.go)"
got=0; "$tool" --nope > /dev/null 2>&1 || got=$?; check usage-error 2 "$got"
got=0; "$tool" > /dev/null 2>&1 || got=$?; check missing-base 2 "$got"
check help 'Usage: affected-go-packages' "$("$tool" --help | head -1 | cut -c1-27)"
[ "$fails" = 0 ] || { echo "$fails failed"; exit 1; }
