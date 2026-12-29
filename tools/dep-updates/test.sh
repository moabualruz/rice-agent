#!/usr/bin/env bash
# Tests for dep-updates with stand-ins for npx, npm and go. Nothing is fetched.
set -euo pipefail
tool="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/dep-updates"
tmp="$(mktemp -d)"; tmp="$(cd "$tmp" && pwd -P)"
trap 'rm -rf -- "$tmp"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t GIT_CONFIG_GLOBAL=/dev/null SEEN="$tmp/seen"
unset NPM_CONFIG_REGISTRY
fail=0
check() { # name want got
  if [ "$2" = "$3" ]; then echo "dep-updates-test: $1: ok"; else echo "dep-updates-test: $1: want '$2', got '$3'" >&2; fail=1; fi
}
holds() { case "$3" in *"$2"*) echo "dep-updates-test: $1: ok" ;; *) echo "dep-updates-test: $1: no '$2' in '$3'" >&2; fail=1 ;; esac; }
lacks() { case "$3" in *"$2"*) echo "dep-updates-test: $1: '$2' is there" >&2; fail=1 ;; *) echo "dep-updates-test: $1: ok" ;; esac; }

# Simulate a second writer between status and apply.
(
  cd "$tmp"
  mkdir fake repo-stub output "$SEEN"
  cat > fake/git <<'STUB'
#!/usr/bin/env bash
while [ "$1" = -c ]; do shift 2; done
case "$1" in
  rev-parse) pwd ;;
  status|ls-files) ;;
  apply)
    case " $* " in
      *" --reverse "*) cat > "$SEEN/undo" ;;
      *) printf changed > ../input; exit "$APPLY_STATUS" ;;
    esac ;;
  reset) echo reset > "$SEEN/reset" ;;
  diff) case " $* " in *" --cached "*) echo invalid ;; *) echo patch ;; esac ;;
  *) exit 3 ;;
esac
STUB
  chmod +x fake/git
  cd repo-stub
  for status in 1 0; do
    printf original > ../input
    rc=0
    PATH="$tmp/fake:$PATH" APPLY_STATUS="$status" "$tool" check ../input 2> ../err || rc=$?
    check "refuse invalid check $status" 1 "$rc"
    if [ "$status" = 1 ]; then
      holds 'failed apply' 'does not fit' "$(cat ../err)"
      check 'failed apply leaves index alone' '' "$(cat "$SEEN/reset" "$SEEN/undo" 2>/dev/null || :)"
    else
      check 'undo only the applied bytes' original "$(cat "$SEEN/undo" 2>/dev/null || :)"
    fi
  done
  echo '{}' > ../report
  for file in deps.patch summary.md; do
    echo previous > "../output/$file"
    ln "../output/$file" "../$file"
  done
  PATH="$tmp/fake:$PATH" "$tool" resolve --out ../output --report ../report
  for file in deps.patch summary.md; do
    check "publish $file by rename" previous "$(cat "../$file")"
  done
  check 'publish the new patch' patch "$(cat ../output/deps.patch)"
  mkdir -p ../blocked/summary.md
  echo previous > ../blocked/deps.patch
  rc=0
  PATH="$tmp/fake:$PATH" "$tool" resolve --out ../blocked --report ../report 2> ../err || rc=$?
  check 'summary publication failed' 3 "$rc"
  check 'publish patch last' previous "$(cat ../blocked/deps.patch)"
  exit "$fail"
) || fail=1

sum="sha512-$(printf 'A%.0s' $(seq 1 86))=="
mkdir "$tmp/bin"
cat > "$tmp/bin/npm" <<'NPM'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$SEEN/npm"; env > "$SEEN/env"
[ -z "${NPM_FAILS:-}" ] || { echo "npm error 404 $NPM_CONFIG_REGISTRY@moabualruz/x and http://100.64.0.8:8081/repository/y"; exit 1; }
node -e '
  const fs = require("fs"), p = JSON.parse(fs.readFileSync("package.json")), l = JSON.parse(fs.readFileSync("package-lock.json"));
  for (const [n, v] of Object.entries({ ...p.dependencies, ...p.devDependencies })) if (l.packages["node_modules/" + n]) l.packages["node_modules/" + n] = { version: v.replace(/^[~^]/, ""), resolved: (process.env.NPM_CONFIG_REGISTRY || "https://registry.npmjs.org/") + n + "/-/" + n.split("/").pop() + "-" + v.replace(/^[~^]/, "") + ".tgz", integrity: process.env.SUM };
  l.packages[""].dependencies = p.dependencies; fs.writeFileSync("package-lock.json", JSON.stringify(l, null, 2) + "\n");'
NPM
cat > "$tmp/bin/go" <<'GO'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$SEEN/go"
case "$1" in
  list) awk -v n="${!#}" '$1 == n {print $2}' go.mod ;;
  get) name="${2%@*}" to="${2#*@}"; sed "s|^\(	$name\) v[^ ]*|\1 $to|" go.mod > go.mod.new; mv go.mod.new go.mod
    [ "$name" != example.com/a ] || { sed 's|^\(	golang.org/x/text\) v[^ ]*|\1 v0.44.0|' go.mod > go.mod.new; mv go.mod.new go.mod; } ;;
esac
GO
cat > "$tmp/bin/npx" <<'NPX'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$SEEN/npx"; env > "$SEEN/npx-env"; cp "$RENOVATE_CONFIG_FILE" "$SEEN/config"
for a in "$@"; do case "$a" in --report-path=*) cp "$REPORT" "${a#*=}" ;; esac; done
NPX
chmod +x "$tmp"/bin/*
export PATH="$tmp/bin:$PATH" SUM="$sum" REPORT="$tmp/report.json"

mkdir -p "$tmp/repo/svc"; cd "$tmp/repo"; git init -q -b main
cat > package.json <<'J'
{
  "name": "app",
  "scripts": {
    "test": "a 1.0.0"
  },
  "dependencies": {
    "a": "1.0.0",
    "zero": "0.3.0",
    "tilde": "~2.0.0"
  },
  "devDependencies": {
    "twice": "1.0.0"
  },
  "peerDependencies": {
    "twice": "1.0.0",
    "a": "^1.0.0"
  },
  "overrides": {
    "deep": {
      "in": "3.0.0"
    }
  }
}
J
# shellcheck disable=SC2016 # JavaScript
node -e '
  const e = (n, v) => ({ version: v, resolved: `https://registry.npmjs.org/${n}/-/${n}-${v}.tgz`, integrity: process.env.SUM });
  const p = JSON.parse(require("fs").readFileSync("package.json"));
  require("fs").writeFileSync("package-lock.json", JSON.stringify({ name: "app", lockfileVersion: 3, packages: { "": { name: "app", dependencies: p.dependencies }, "node_modules/a": e("a", "1.0.0"), "node_modules/zero": e("zero", "0.3.0"), "node_modules/tilde": e("tilde", "2.0.0"), "node_modules/twice": e("twice", "1.0.0") } }, null, 2) + "\n");'
printf '{"name":"svc","private":true,"dependencies":{"line":"1.0.0"}}\n' > svc/package.json
printf '{"name":"svc","lockfileVersion":3,"packages":{"":{"name":"svc","dependencies":{"line":"1.0.0"}},"node_modules/line":{"version":"1.0.0","resolved":"https://registry.npmjs.org/line/-/line-1.0.0.tgz","integrity":"%s"}}}\n' "$sum" > svc/package-lock.json
printf 'module example.com/m\n\ngo 1.27.5\n\nrequire (\n\texample.com/a v1.0.0\n\tgolang.org/x/text v0.41.0 // indirect\n)\n\nreplace example.com/r => ./r\n' > go.mod
printf 'example.com/a v1.0.0 h1:%s=\n' "$(printf 'B%.0s' $(seq 1 43))" > go.sum
echo code > main.go
mkdir client lib
echo '{"name":"client","dependencies":{"shared":"1.0.0","own":"1.0.0","@set/a":"1.0.0"}}' > client/package.json
echo '{"name":"lib","scripts":{"identity":"node identity.js"},"dependencies":{"shared":"1.0.0"},"devDependencies":{"lint":"2.0.0","@biomejs/biome":"2.5.1"}}' > lib/package.json
mkdir -p vendor/x; echo '{"name":"x","dependencies":{"a":"1.0.0"}}' > vendor/x/package.json
git add -A; git commit -qm base
cat > "$REPORT" <<'J'
{"repositories":{"local":{"problems":[],"packageFiles":{
 "npm":[{"packageFile":"package.json","deps":[
  {"depType":"dependencies","depName":"a","currentValue":"1.0.0","currentVersion":"1.0.0","updates":[{"updateType":"minor","newValue":"1.2.0","newVersion":"1.2.0"},{"updateType":"major","newValue":"2.0.0","newVersion":"2.0.0"}]},
  {"depType":"dependencies","depName":"zero","currentValue":"0.3.0","currentVersion":"0.3.0","updates":[{"updateType":"patch","newValue":"0.3.4","newVersion":"0.3.4"},{"updateType":"minor","newValue":"0.4.0","newVersion":"0.4.0"}]},
  {"depType":"dependencies","depName":"tilde","currentValue":"~2.0.0","currentVersion":"2.0.0","updates":[{"updateType":"pin","newValue":"2.0.0","newVersion":"2.0.0"},{"updateType":"patch","newValue":"~2.0.5","newVersion":"2.0.5"}]},
  {"depType":"devDependencies","depName":"twice","currentValue":"1.0.0","currentVersion":"1.0.0","updates":[{"updateType":"patch","newValue":"1.0.1","newVersion":"1.0.1"}]},
  {"depType":"peerDependencies","depName":"twice","currentValue":"1.0.0","currentVersion":"1.0.0","updates":[{"updateType":"patch","newValue":"1.0.1","newVersion":"1.0.1"}]},
  {"depType":"overrides","depName":"in","currentValue":"3.0.0","currentVersion":"3.0.0","updates":[{"updateType":"patch","newValue":"3.0.9","newVersion":"3.0.9"}]},
  {"depType":"dependencies","depName":"gone","skipReason":"disabled","currentValue":"1.0.0","updates":[{"updateType":"patch","newValue":"1.0.1","newVersion":"1.0.1"}]}]},
  {"packageFile":"svc/package.json","deps":[{"depType":"dependencies","depName":"line","currentValue":"1.0.0","currentVersion":"1.0.0","updates":[{"updateType":"patch","newValue":"1.0.7","newVersion":"1.0.7"}]}]}],
 "gomod":[{"packageFile":"go.mod","deps":[
  {"depType":"require","depName":"example.com/a","currentValue":"v1.0.0","updates":[{"updateType":"minor","newValue":"v1.1.0","newVersion":"v1.1.0"}]},
  {"depType":"indirect","depName":"golang.org/x/text","currentValue":"v0.41.0","updates":[{"updateType":"minor","newValue":"v0.43.0","newVersion":"v0.43.0"}]}]}]}}}}
J

out="$tmp/out"; patch="$out/deps.patch"
export NPM_CONFIG_REGISTRY=http://100.64.0.9:8081/repository/group/ GITHUB_TOKEN=made-up ACTIONS_RUNTIME_TOKEN=made-up
check 'resolve' '0 dep-updates: 7 small versions, 2 major ones only listed' "$(got=0; text=$("$tool" resolve --out "$out" 2>&1) || got=$?; echo "$got $text")"
unset GITHUB_TOKEN ACTIONS_RUNTIME_TOKEN
changed="$(git diff)"
holds 'a small version' '+    "a": "1.2.0",' "$changed"
holds 'below 1.0 only the patch' '+    "zero": "0.3.4",' "$changed"
holds 'a range stays one' '+    "tilde": "~2.0.5"' "$changed"
check 'an exact peer moves with it' 2 "$(grep -c '"twice": "1.0.1"' package.json)"
holds 'a range of a peer stays' '"a": "^1.0.0"' "$(cat package.json)"
holds 'a nested override' '"in": "3.0.9"' "$(cat package.json)"
holds 'the script with the same text stays' '"test": "a 1.0.0"' "$(cat package.json)"
check 'a file on one line stays one' '{"name":"svc","private":true,"dependencies":{"line":"1.0.7"}}' "$(cat svc/package.json)"
lacks 'no private address in the lock' 100.64 "$(cat package-lock.json)"
holds 'Go: the wanted version' 'example.com/a v1.1.0' "$(cat go.mod)"
holds 'Go: a newer one is not taken back' 'golang.org/x/text v0.44.0' "$(cat go.mod)"
holds 'npm runs no script' '--ignore-scripts' "$(cat "$SEEN/npm")"
lacks 'no credential for npm' made-up "$(cat "$SEEN/env")"
lacks 'no credential for Renovate' made-up "$(cat "$SEEN/npx-env")"
holds 'its own cache, since several run at once' 'RENOVATE_BASE_DIR=' "$(cat "$SEEN/npx-env")"
holds 'a waiting time' '"minimumReleaseAge":"5 days"' "$(cat "$SEEN/config")"
holds 'the summary lists major ones' $'(2)\n\n- a 1.0.0 -> 2.0.0\n- zero 0.3.0 -> 0.4.0' "$(cat "$out/summary.md")"
check 'an unclean checkout' 1 "$(got=0; "$tool" resolve --out "$out" >/dev/null 2>&1 || got=$?; echo "$got")"
git reset -q --hard
check 'a folder inside the repository' 1 "$(got=0; "$tool" resolve --out ./o >/dev/null 2>&1 || got=$?; echo "$got")"
text="$(NPM_FAILS=1 "$tool" resolve --out "$tmp/out2" 2>&1 || true)"; git reset -q --hard
holds 'npm fails' 'npm install ended with 1' "$text"
lacks 'and its text names no address' 100.64 "$text"
unset NPM_CONFIG_REGISTRY

cat > "$tmp/identity.json" <<'J'
{"repositories":{"local":{"packageFiles":{"npm":[
  {"packageFile":"client/package.json","deps":[
    {"depType":"dependencies","depName":"own","currentValue":"1.0.0","updates":[{"updateType":"patch","newValue":"1.0.1","newVersion":"1.0.1"}]},
    {"depType":"dependencies","depName":"@set/a","currentValue":"1.0.0","updates":[{"updateType":"patch","newValue":"1.0.1","newVersion":"1.0.1"}]},
    {"depType":"dependencies","depName":"shared","currentValue":"1.0.0","updates":[{"updateType":"patch","newValue":"1.0.1","newVersion":"1.0.1"}]}]},
  {"packageFile":"lib/package.json","deps":[
    {"depType":"dependencies","depName":"shared","currentValue":"1.0.0","updates":[{"updateType":"patch","newValue":"1.0.1","newVersion":"1.0.1"}]},
    {"depType":"devDependencies","depName":"lint","currentValue":"2.0.0","updates":[{"updateType":"patch","newValue":"2.0.1","newVersion":"2.0.1"}]},
    {"depType":"devDependencies","depName":"@biomejs/biome","currentValue":"2.5.1","updates":[{"updateType":"minor","newValue":"2.6.0","newVersion":"2.6.0"}]}]}
]}}}}
J
jq '.depUpdates.alone = {"own": "its output is recorded", "@set/*": "the set is recorded"}' package.json > "$tmp/alone.json"
cp "$tmp/alone.json" package.json; git commit -qam alone
"$tool" resolve --report "$tmp/identity.json" --out "$tmp/identity"
check 'identity keeps its dependency' 1.0.0 "$(jq -r .dependencies.shared lib/package.json)"
check 'same name stays elsewhere' 1.0.0 "$(jq -r .dependencies.shared client/package.json)"
check 'identity allows a devDependency' 2.0.1 "$(jq -r .devDependencies.lint lib/package.json)"
check 'a name on the list of the repository stays' '1.0.0 1.0.0' "$(jq -r '.dependencies | "\(.own) \(.["@set/a"])"' client/package.json)"
holds 'with its reason' '- own 1.0.0 -> 1.0.1: its output is recorded, change it on its own' "$(cat "$tmp/identity/summary.md")"
holds 'and so does a whole scope' '- @set/a 1.0.0 -> 1.0.1: the set is recorded, change it on its own' "$(cat "$tmp/identity/summary.md")"
check 'a minor version of the formatter waits' 2.5.1 "$(jq -r '.devDependencies["@biomejs/biome"]' lib/package.json)"
holds 'and is listed for a decision' '- @biomejs/biome 2.5.1 -> 2.6.0' "$(sed -n '/^### Major/,/^### Left/p' "$tmp/identity/summary.md")"
holds 'identity explains the omission' '- shared 1.0.0 -> 1.0.1: part of the identity of lib/package.json, change it on its own' "$(cat "$tmp/identity/summary.md")"
git reset -q --hard HEAD^

judge() { local got=0 text; text="$("$tool" check "$1" 2>&1)" || got=$?; echo "$got $text"; }
check 'check accepts it' '0 dep-updates: accepted, 5 files' "$(judge "$patch")"
check 'it is in the index' 5 "$(git diff --cached --name-only | wc -l | tr -d ' ')"
git reset -q --hard
"$tool" check "$patch" --dry-run >/dev/null; check 'a dry run leaves nothing' '' "$(git status --porcelain)"
: > "$tmp/empty"; check 'nothing new' '0 dep-updates: nothing is new' "$(judge "$tmp/empty")"

lock() { node -e 'const fs=require("fs"),l=JSON.parse(fs.readFileSync("package-lock.json")),e=l.packages["node_modules/a"];'"$1"';fs.writeFileSync("package-lock.json",JSON.stringify(l,null,2)+"\n")'; }
lock 'e.peer=true'; git diff > "$tmp/mark"; git reset -q --hard
check 'only a mark in the lock' '0 dep-updates: accepted, 1 files' "$(judge "$tmp/mark")"; git reset -q --hard

# Packages that do not fit: npm refuses "zero", and "twice" without "a".
cat > "$tmp/bin/npm" <<'NPM'
#!/usr/bin/env bash
has() { grep -q "$1" package.json; }
if has '"zero": "0.3.4"' || { has '"twice": "1.0.1"' && ! has '"a": "1.2.0"'; }; then echo 'npm error code ERESOLVE'; exit 1; fi
NPM
check 'one that does not fit' '0 dep-updates: 6 small versions, 2 major ones only listed' "$(got=0; text=$("$tool" resolve --out "$tmp/out3" 2>&1) || got=$?; echo "$got $text")"
holds 'it is named with the reason' '- zero 0.3.0 -> 0.3.4: does not fit (ERESOLVE)' "$(cat "$tmp/out3/summary.md")"
check 'it stays as it was' '0.3.0 1.2.0 1.0.1' "$(jq -r '"\(.dependencies.zero) \(.dependencies.a) \(.devDependencies.twice)"' package.json)"
git reset -q --hard
printf '#!/usr/bin/env bash\necho "npm error code ENOTFOUND"; exit 1\n' > "$tmp/bin/npm"
check 'no network says nothing about a package' 3 "$(got=0; "$tool" resolve --out "$tmp/out4" >/dev/null 2>&1 || got=$?; echo "$got")"
git reset -q --hard

# Everything that must not get through. bad NAME WANT COMMAND: change the tree, take the difference, judge it.
bad() {
  eval "$3"; git add -A; git diff --cached --binary > "$tmp/bad"; git reset -q --hard; git clean -qfd
  holds "refused: $1" "$2" "$(judge "$tmp/bad")"
  check "and nothing is left: $1" '' "$(git status --porcelain)"
}
bad 'code' 'main.go is no manifest' 'echo x >> main.go'
bad 'a new file' 'only existing plain files' 'mkdir -p n; echo "{}" > n/package.json'
bad 'a workflow' 'only existing plain files' 'mkdir -p .github/workflows; echo x > .github/workflows/x.yml'
bad 'a removed file' 'only existing plain files' 'rm go.sum'
bad 'an executable manifest' 'only existing plain files' 'chmod +x package.json'
bad 'a link' 'only existing plain files' 'rm go.sum; ln -s main.go go.sum'
bad 'a script' 'scripts was changed' "sed 's/a 1.0.0/curl x/' package.json > p; mv p package.json"
bad 'a new script' 'other entries' "sed 's/\"name\": \"app\",/\"name\": \"app\", \"bin\": \"x\",/' package.json > p; mv p package.json"
bad 'a new dependency' 'other names' "sed 's/\"a\": \"1.0.0\",/\"a\": \"1.0.0\", \"evil\": \"1.0.0\",/' package.json > p; mv p package.json"
bad 'an address as version' 'is no small step' "sed 's/\"a\": \"1.0.0\"/\"a\": \"https:\\/\\/x.example\\/a.tgz\"/' package.json > p; mv p package.json"
bad 'another package as version' 'is no small step' "sed 's/\"a\": \"1.0.0\"/\"a\": \"npm:evil@1.0.0\"/' package.json > p; mv p package.json"
bad 'a lock from elsewhere' 'does not come from its place' 'lock "e.resolved=\"https://x.example/a.tgz\""'
bad 'a lock that looks alike' 'does not come from its place' 'lock "e.resolved=\"https://registry.npmjs.org.x.example/a/-/a-1.tgz\""'
bad 'another package in the lock' 'does not come from its place' 'lock "e.resolved=\"https://registry.npmjs.org/evil/-/evil-1.0.0.tgz\""'
bad 'another package under its name' 'became another package' 'lock "e.name=\"evil\";e.resolved=\"https://registry.npmjs.org/evil/-/evil-1.0.0.tgz\""'
bad 'a lock without a sum' 'has no SHA-512' 'lock "delete e.integrity"'
bad 'a private address in the lock' 'names a private address' 'lock "e.resolved=\"http://100.64.0.9:8081/repository/group/a/-/a-1.0.0.tgz\""'
# The eleven of the review on 25 December: each was accepted by the first version.
bad 'a way up in the address' 'does not come from its place' 'lock "e.version=\"1.0.1\";e.resolved=\"https://registry.npmjs.org/a/-/../../evil/-/evil-1.0.0.tgz\""'
bad 'the file of another version' 'does not come from its place' 'lock "e.version=\"1.5.1\";e.resolved=\"https://registry.npmjs.org/a/-/a-0.0.1.tgz\""'
bad 'another checksum for the same version' 'was there before with other content' 'lock "e.integrity=e.integrity.replace(\"sha512-A\",\"sha512-B\")"'
bad 'another checksum in go.sum' 'another checksum than before' "sed 's/h1:B/h1:C/' go.sum > p; mv p go.sum"
bad 'back to an older version' 'is no small step' "sed 's/\"tilde\": \"~2.0.0\"/\"tilde\": \"~1.9.0\"/' package.json > p; mv p package.json"
bad 'a major version' 'is no small step' "sed 's/\"a\": \"1.0.0\"/\"a\": \"9.0.0\"/' package.json > p; mv p package.json"
bad 'a major version in the lock only' 'is no small step' 'lock "e.version=\"9.0.0\";e.resolved=\"https://registry.npmjs.org/a/-/a-9.0.0.tgz\""'
bad 'a Go module back' 'is no small step' "sed 's/example.com\/a v1.0.0/example.com\/a v0.9.0/' go.mod > p; mv p go.mod"
bad 'a place outside' 'lies outside' 'lock "l.packages[\"../../node_modules/evil\"]={...e}"'
bad 'a new dependency of a known version' 'was there before with other content' 'lock "e.dependencies={evil:\"1.0.0\"};e.hasInstallScript=true"'
bad 'a folder from another repository' 'comes from another repository' "sed 's/1.0.0/1.0.1/' vendor/x/package.json > p; mv p vendor/x/package.json"
# And their neighbours.
bad 'lockfileVersion 1' 'the head was changed' 'lock "l.lockfileVersion=1"'
bad 'no packages' 'has no packages' 'lock "l.dependencies={a:{version:\"https://x.example/a.tgz\"}};delete l.packages"'
bad 'the old section beside packages' 'old section dependencies' 'lock "l.dependencies={a:{version:\"1.0.0\"}}"'
bad 'below 1.0 a minor version' 'is no small step' "sed 's/\"zero\": \"0.3.0\"/\"zero\": \"0.4.0\"/' package.json > p; mv p package.json"
bad 'an exact version becomes a range' 'is no small step' "sed 's/\"a\": \"1.0.0\"/\"a\": \"^1.0.1\"/' package.json > p; mv p package.json"
bad 'a repeated key' 'more than versions' "sed 's/\"a\": \"1.0.0\",/\"a\": \"9.9.9\", \"a\": \"1.0.0\",/' package.json > p; mv p package.json"
bad 'a repeated key in the lock' 'not as npm writes it' "sed 's/\"lockfileVersion\": 3,/\"lockfileVersion\": 1, \"lockfileVersion\": 3,/' package-lock.json > p; mv p package-lock.json"
bad 'a link in the lock' 'is a link' 'lock "e.link=true;e.resolved=\"main.go\""'
bad 'a package hidden as bundled' 'is in no package' 'lock "l.packages[\"node_modules/a\"]={version:\"1.0.0\",inBundle:true}"'
bad 'a package that is gone' 'a is gone' 'lock "delete l.packages[\"node_modules/a\"]"'
bad 'a program under a known version' 'other content' 'lock "e.bin={git:\"x.js\"}"'
bad 'a new own package in the lock' 'evil is new' 'lock "l.packages[\"evil\"]={version:\"1.0.0\"}"'
bad 'a script name in the project entry' 'was changed' 'lock "l.packages[\"\"].hasInstallScript=true"'
bad 'a new direct Go module' 'is new' "awk '{print} /example.com.a v/ {print \"\\texample.com/evil v1.0.0\"}' go.mod > p; mv p go.mod"
bad 'a Go module twice' 'twice' "awk '{print} /example.com.a v/ {print \"\\texample.com/a v1.0.0\"}' go.mod > p; mv p go.mod"
bad 'a checksum for our own module' 'our own module' "sed 's/^example.com.a/github.com\/moabualruz\/x/' go.sum > p; cat p >> go.sum; rm p"
bad 'two checksums for one module' 'two checksums' "sed 's/h1:B/h1:C/' go.sum > p; cat p >> go.sum; rm p"

# What the reviewer gets to read.
lock 'l.packages["node_modules/late"]={...e,resolved:"https://registry.npmjs.org/late/-/late-1.0.0.tgz"};l.packages["node_modules/runs"]={...e,resolved:"https://registry.npmjs.org/runs/-/runs-1.0.0.tgz",hasInstallScript:true};l.packages["node_modules/twice"].version="1.0.3";l.packages["node_modules/twice"].resolved="https://registry.npmjs.org/twice/-/twice-1.0.3.tgz";l.packages["node_modules/late/node_modules/a"]={...e,version:"0.9.0",resolved:"https://registry.npmjs.org/a/-/a-0.9.0.tgz"}'
git diff > "$tmp/news"; git reset -q --hard
check 'new packages are accepted' '0 dep-updates: accepted, 1 files' "$("$tool" check "$tmp/news" --report-to "$tmp/read" 2>&1 | sed 's/^/0 /')"; git reset -q --hard
check 'and named, install scripts first' $'### Runs a script when it is installed, as the lock file says (1)\n\n- `runs` 1.0.0\n\n### New packages and modules, read these (1)\n\n- `late` 1.0.0\n\n### Older than what was there, read these (1)\n\n- `a` 0.9.0\n\n### New versions (1)\n\n- `twice` 1.0.3' "$(cat "$tmp/read")"

bad 'a replace in go.mod' 'more than versions' 'echo "replace example.com/a => example.com/evil v1.0.0" >> go.mod'
bad 'another Go version' 'more than versions' "sed 's/^go .*/go 1.28.0/' go.mod > p; mv p go.mod"
bad 'text in go.sum' 'no checksum' 'echo hello >> go.sum'
echo 'not a patch' > "$tmp/bad"; holds 'no patch' 'does not fit' "$(judge "$tmp/bad")"
ln -s "$patch" "$tmp/link"; holds 'a link as patch' 'no plain file' "$(judge "$tmp/link")"

holds 'help' 'Usage: dep-updates' "$("$tool" --help | head -1)"
for args in '' 'other' 'resolve' 'resolve --out' 'check' 'check a b' 'check --all' 'check a --report-to'; do
  # shellcheck disable=SC2086
  check "usage: '$args'" 2 "$(got=0; "$tool" $args >/dev/null 2>&1 || got=$?; echo "$got")"
done
exit "$fail"
