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
 "testReads": [{"package": "./reader", "paths": ["docs/plan\\.md"]}, {"package": "./mid", "paths": ["docs/mid\\.md", "core/testdata/named/.*", "core/core\\.go"]}],
 "runs": [{"package": "./runner", "packages": ["./top"]}]}
M
fails=''
check() { # name want got
  if [ "$2" = "$3" ]; then printf 'ok   %s\n' "$1"; else printf 'FAIL %s\n  want %s\n  got  %s\n' "$1" "$2" "$3"; fails="$fails $1"; fi
}
all() { case "$2" in "all: "*"$3"*) printf 'ok   %s\n' "$1" ;; *) printf 'FAIL %s\n  want all: ...%s\n  got  %s\n' "$1" "$3" "$2"; fails="$fails $1" ;; esac; }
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
check test-importers-not-propagated no "$(case " $(edit core/core.go) " in (*" useintest "*) echo yes ;; (*) echo no ;; esac)"
check test-file-only 'core' "$(edit core/core_test.go)"
all testdata "$(edit core/testdata/in/a.txt)" 'in the tree of a package'
# An embedded file is code of the package that embeds it, so what imports that package runs too.
check embedded 'assets shop' "$(start; put shop/a.go 'package shop\n\nimport _ "example.test/m/assets"\n'; commit; b="$(git rev-parse HEAD)"; printf '\n' >> assets/web/x.html; commit; "$tool" --map "$map" "$b" | short)"
check embedded-added 'guide' "$(start; put guide/fresh.md 'x'; commit; pick)"
check embedded-beats-ignored 'guide' "$(start; printf '\n' >> guide/forge.md; commit; jq '.ignore += ["guide/.*"]' "$map" > "$tmp/guide.json"; "$tool" --map "$tmp/guide.json" "$base" | short)"
check embedded-by-tests-only 'mid' "$(start; put mid/fix/a.txt 'x'; put mid/mid_test.go 'package mid\n\nimport _ "embed"\n\n//go:embed fix/a.txt\nvar a string\n'; commit; b="$(git rev-parse HEAD)"; printf '\n' >> mid/fix/a.txt; commit; "$tool" --map "$map" "$b" | short)"
all embed-pattern-changed "$(start; perl -pi -e 's/f\*/fo*/' guide/embed.go; commit; pick)" 'an embed pattern changed in guide/embed.go'
all embed-pattern-added "$(start; put alone/b.go 'package alone\n\nimport _ "embed"\n\nvar (\n\t//go:embed a.go\n\ta string\n)\n'; commit; pick)" 'an embed pattern changed'
check embedding-file-changed-elsewhere 'guide' "$(edit guide/embed.go)"
check embedded-go-file "example.test/m $core_users" "$(start; put doc.go 'package m\n\nimport _ "embed"\n\n//go:embed core/core.go\nvar Core string\n'; commit; b="$(git rev-parse HEAD)"; printf '\n' >> core/core.go; commit; "$tool" --map "$map" "$b" | short)"
# The root package embeds core/input.*; its last Go match goes away while another match and core/core.go stay.
all deleted-last-embedded-go-file "$(start; put core/input.txt 'x'; put core/input.go 'package core\n'; put doc.go 'package m\n\nimport "embed"\n\n//go:embed core/input.*\nvar In embed.FS\n'; commit; b="$(git rev-parse HEAD)"; git rm -q core/input.go; git commit -qm gone; "$tool" --map "$map" "$b" | short)" 'was removed'
check runs 'runner top' "$(edit top/top.go)"
check reads 'reader' "$(edit docs/matrix.md)"
# testReads runs the tests of the reader only; reads counts as a change of its code.
check test-reads 'mid' "$(edit docs/mid.md)"
check reads-reach-importers 'intest mid runner top' "$(start; printf '\n' >> docs/mid.md; commit; "$tool" --map <(jq '.reads += [{package: "./mid", paths: ["docs/mid\\.md"]}]' "$map") "$base" | short)"
check test-reads-keep-other-rules "$core_users" "$(edit core/core.go)"
check named-file-in-a-package-tree 'core mid' "$(edit core/testdata/named/a.txt)"
# A test of core may build this program in another process, which neither the graph nor a log shows.
check fixture-program-named-for-another-package 'core mid' "$(edit core/testdata/named/program/main.go)"
check fixture-below-an-ignored-path 'alone' "$(start; put alone/testdata/deep/testdata/a.txt x; commit; jq '.ignore += ["alone/testdata/.*"]' "$map" > "$tmp/ignore.json"; "$tool" --map "$tmp/ignore.json" "$base" | short)"
all named-file-deleted "$(start; put core/testdata/named/a.txt 'x'; commit; b="$(git rev-parse HEAD)"; git rm -q core/testdata/named/a.txt; git commit -qm gone; "$tool" --map "$map" "$b" | short)" 'was removed'
check reads-unknown-tree 'reader' "$(edit schemas/a.json)"
check ignored '' "$(edit docs/a.md)"
check several 'alone reader' "$(edit alone/a.go docs/a.md docs/matrix.md)"
check new-package 'fresh' "$(start; put fresh/a.go 'package fresh\n'; commit; pick)"
all deleted-go-file "$(start; put core/extra.go 'package core\n'; commit; b="$(git rev-parse HEAD)"; git rm -q core/extra.go; git commit -qm gone; "$tool" --map "$map" "$b" | short)" 'was removed'
all type-change "$(start; rm alone/a.go; ln -s ../mid/mid.go alone/a.go; commit; pick)" 'changed its type'
start; printf '\n' >> core/core.go; commit; printf '{"builds":[{"goos":"linux"}]}' > "$tmp/linux.json"
check windows-needs-its-build no "$(case " $("$tool" --map "$tmp/linux.json" "$base" | short) " in (*" winonly "*) echo yes ;; (*) echo no ;; esac)"

check ignored-path-in-a-package-tree '' "$(start; printf 'x' > guide/other.md; commit; jq '.ignore += ["guide/.*"]' "$map" > "$tmp/guide.json"; "$tool" --map "$tmp/guide.json" "$base" | short)"
all ignored-c-header-in-a-package "$(start; put guide/x.h 'x'; commit; "$tool" --map "$tmp/guide.json" "$base" | short)" 'may be compiled'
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
printf '%s\n' '{"ignore":["docs/.*"]}' '{"always":["./reader"]}' > "$tmp/two.json"
all map-two-documents "$(start; printf '\n' >> docs/a.md; commit; "$tool" --map "$tmp/two.json" "$base" | short)" 'map cannot be read'
all map-unknown-key "$(bad '{"ignored":[]}')" 'unknown key'
all map-wrong-type "$(bad '{"ignore":"docs"}')" 'wrong type'
all map-builds-is-an-object "$(bad '{"builds":{"goos":"linux"}}')" 'wrong type'
all map-builds-is-null "$(bad '{"builds":null}')" 'wrong type'
all map-builds-of-strings "$(bad '{"builds":["linux"]}')" 'wrong type'
all map-reads-is-an-object "$(bad '{"reads":{"package":"./reader","paths":[]}}')" 'wrong type'
all map-lists-with-paths "$(bad '{"lists":[{"package":"./reader","paths":[]}]}')" 'wrong type'
all map-test-reads-is-an-object "$(bad '{"testReads":{"package":"./reader","paths":[]}}')" 'wrong type'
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

# The recording of real test runs against the map.
linked="$tmp/linked"; ln -s "$tmp/repo" "$linked"
record() { # REPO PACKAGE...: run the tests with recording, then check the reads
  local repo="$1" logs; shift
  logs="$(mktemp -d "$tmp/logs.XXXXXX")"
  (cd "$repo" && go test -count=1 -exec "$tool --record $logs" "$@" > "$tmp/go.log" 2>&1) || { cat "$tmp/go.log"; return 9; }
  "$tool" --map "$map" --check-reads "$logs" "$@" 2>&1
}
reads_test() { # PACKAGE STATEMENT: a test that runs the statement
  put "$1/read_test.go" "package $1\n\nimport (\n\t\"os\"\n\t\"testing\"\n)\n\nfunc TestRead(t *testing.T) {\n\tvar err error\n\t$2\n\tif err != nil {\n\t\tt.Fatal(err)\n\t}\n}\n"
}
covered() { # NAME WANT-STATUS WANT-TEXT COMMAND...
  local name="$1" want="$2" text="$3" got=0 out; shift 3
  out="$("$@")" || got=$?
  case "$got:$out" in "$want:"*"$text"*) printf 'ok   %s\n' "$name" ;; *) printf 'FAIL %s\n  want %s: ...%s\n  got  %s: %s\n' "$name" "$want" "$text" "$got" "$out"; fails="$fails $name" ;; esac
}
start; reads_test core '_, err = os.ReadFile("testdata/in/a.txt")'; commit
covered own-unnamed-file-gives-all-so-it-is-covered 0 '1 files of the repository are read by the tests of 1 packages, 0 without' record . ./core
start; put core/testdata/named/a.txt x; reads_test alone '_, err = os.ReadFile("../core/testdata/named/a.txt")'; commit
covered named-for-another-package-only 1 'alone reads core/testdata/named/a.txt' record . ./...
covered found-through-a-linked-root 1 'alone reads core/testdata/named/a.txt' record "$linked" ./alone
start; reads_test alone '_, err = os.ReadFile("../docs/a.md")'; commit
covered ignored-but-read 1 'alone reads docs/a.md' record . ./alone
start; reads_test alone 'err = os.Chdir("../docs"); if err == nil { _, err = os.Stat("a.md") }'; commit
covered read-after-chdir 1 'alone reads docs/a.md' record . ./alone
start; reads_test alone '_, err = os.ReadDir("../docs")'; commit
covered listed-directory-without-entry 1 'alone lists docs, but a file added there' record . ./alone
jq '.lists = [{package: "./alone", dirs: ["docs"]}]' "$map" > "$tmp/lists.json"
with_lists() { local map="$tmp/lists.json"; "$@"; }
covered listed-directory 0 '0 without' with_lists record . ./alone
listing="$(git rev-parse HEAD)"
after_listing() { git checkout -q --detach "$listing"; "$@"; commit; "$tool" --map "$tmp/lists.json" "$listing" | short; }
check listing-file-added 'alone' "$(after_listing put docs/b.md x)"
check listing-directory-added 'alone' "$(after_listing put docs/new/file.txt x)"
check listing-nested-directory-added 'alone' "$(after_listing put docs/new/deep/er/file.txt x)"
check listing-neighbour-added '' "$(jq '.ignore += ["docsother/.*"]' "$tmp/lists.json" > "$tmp/l2.json"; git checkout -q --detach "$listing"; put docsother/file.txt x; commit; "$tool" --map "$tmp/l2.json" "$listing" | short)"
check listing-file-modified '' "$(after_listing put docs/a.md changed)"
start; put docs/sub/deep/b.md x; commit; listing="$(git rev-parse HEAD)"
all listing-directory-deleted "$(after_listing git rm -qr docs/sub)" 'was removed'
all listing-directory-renamed "$(after_listing git mv docs/sub docs/other)" 'was removed'
start; put docs/sub/b.md x; reads_test alone 'err = filepath.WalkDir("../docs", func(string, fs.DirEntry, error) error { return nil })'
perl -pi -e 's|^\t"os"|\t"io/fs"\n\t"path/filepath"|' alone/read_test.go; commit
covered walked-tree 0 '0 without' with_lists record . ./alone
jq '.lists = [{package: "./alone", dirs: ["docs/sub"]}]' "$map" > "$tmp/lists.json"
covered walked-tree-partly-named 1 'alone lists docs, but' with_lists record . ./alone
jq '.lists = [{package: "./alone", dirs: ["."]}]' "$map" > "$tmp/lists.json"
covered whole-repository-named 0 '0 without' with_lists record . ./alone
start; reads_test alone '_, err = os.ReadFile("../mid/mid.go")'; commit
covered go-file-of-a-package-it-does-not-import 1 'alone reads mid/mid.go' record . ./alone
start; reads_test mid '_, err = os.ReadFile("../core/core.go")'; commit
covered go-file-of-an-import 0 '0 without' record . ./mid
start; put docs/plan.md x; git add -A; reads_test reader '_, err = os.ReadFile("../docs/plan.md")'; commit
covered named-read 0 '0 without' record . ./reader
start; put .gitignore '*.tmp\n'; reads_test alone '_, err = os.Stat("../docs"); _, _ = os.Stat("../docs/new.tmp"); _, _ = os.Stat("../.git/HEAD")'; commit
covered ignored-file-and-plain-directory-do-not-count 0 '0 without' record . ./alone
start; reads_test alone '_, _ = os.Stat("../docs/later.md")'; commit
covered missing-file-that-a-change-can-add 1 'alone reads docs/later.md' record . ./alone
# Links: the target counts, and so does each link on the way, also for "link/..", which leaves the target, not the link.
start; ln -s ../docs/a.md alone/alias; reads_test alone '_, err = os.ReadFile("alias")'; commit
covered link-to-a-file 1 'alone reads docs/a.md' record . ./alone
check target-of-that-link '' "$(b="$(git rev-parse HEAD)"; printf 'y' >> docs/a.md; commit; "$tool" --map "$map" "$b" | short)"
start; put docs/sub/b.md x; ln -s ../docs/sub alone/dir; reads_test alone '_, err = os.ReadFile("dir/b.md")'; commit
covered link-to-a-directory 1 'alone reads docs/sub/b.md' record . ./alone
start; put docs/sub/b.md x; ln -s ../docs/sub alone/dir; reads_test alone '_, err = os.ReadFile("dir/../a.md")'; commit
covered parent-of-a-linked-directory 1 'alone reads docs/a.md' record . ./alone
start; ln -s a.md docs/second; ln -s ../docs/second alone/alias; reads_test alone '_, err = os.ReadFile("alias")'; commit
covered link-to-a-link 1 'alone reads docs/second' record . ./alone
start; ln -s "$tmp/repo/docs/a.md" alone/alias; reads_test alone '_, err = os.ReadFile("alias")'; commit
covered absolute-link 1 'alone reads docs/a.md' record . ./alone
start; ln -s loop alone/loop; reads_test alone '_, _ = os.ReadFile("loop")'; commit
covered endless-link 1 'too many links' record . ./alone
# Reads before the tests start are in no log.
early_test() { put alone/main_test.go "package alone\n\nimport (\n\t\"os\"\n\t\"testing\"\n)\n\nfunc TestMain(m *testing.M) {\n\t$1\n\tos.Exit(m.Run())\n}\n\nfunc TestNothing(t *testing.T) {}\n"; }
start; early_test '_, _ = os.ReadFile("../docs/a.md")'; commit
covered read-in-test-main 1 'alone reads files in init or TestMain' record . ./alone
jq '.always = ["./alone"]' "$map" > "$tmp/always.json"
with_always() { local map="$tmp/always.json"; record . ./alone; }
covered read-in-test-main-always-run 0 '0 without' with_always
start; early_test '_ = 1'; commit
covered test-main-is-listed 0 'note: example.test/m/alone has init or TestMain' record . ./alone
incomplete() { local logs; logs="$(mktemp -d "$tmp/logs.XXXXXX")"; go test -count=1 -exec "$tool --record $logs" ./alone > /dev/null && "$1" "$logs" && "$tool" --map "$map" --check-reads "$logs" ./alone ./core 2>&1; }
covered package-without-a-log 1 'whose tests were not recorded' incomplete true
cut_log() { local log; for log in "$1"/*; do case "$log" in *.dir) ;; *) : > "$log" ;; esac; done; }
covered cut-log 1 'is not complete' incomplete cut_log
# shellcheck disable=SC2016 # expanded by the started shell
covered no-logs 1 'there is no log' bash -c 'mkdir -p "$1" && "$2" --check-reads "$1" ./alone 2>&1' _ "$tmp/none" "$tool"
start; reads_test alone '_, err = os.Getwd()'; commit
cacheable() { local logs; logs="$(mktemp -d "$tmp/logs.XXXXXX")"; go test -exec "$tool --record $logs" ./alone > /dev/null; "$tool" --map "$map" --check-reads "$logs" ./alone 2>&1; }
covered cacheable-run-keeps-the-log 0 '0 without' cacheable
start; reads_test alone 'if os.Getenv("GOFLAGS") != "-mod=mod" || os.Getenv("LC_ALL") != "POSIX" { err = os.ErrInvalid }'; commit
callers_environment() { GOFLAGS=-mod=mod LC_ALL=POSIX record . ./alone; }
covered a-recorded-test-keeps-the-environment 0 '0 without' callers_environment

got=0; "$tool" --nope > /dev/null 2>&1 || got=$?; check usage-error 2 "$got"
got=0; "$tool" > /dev/null 2>&1 || got=$?; check missing-base 2 "$got"
check help 'Usage: affected-go-packages' "$("$tool" --help | head -1 | cut -c1-27)"
[ -z "$fails" ] || { echo "failed:$fails"; exit 1; }
