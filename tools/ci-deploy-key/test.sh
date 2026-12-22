#!/usr/bin/env bash
# Tests for ci-deploy-key. Run: bash test.sh. Stand-ins for gh and curl keep their state in files, so no case
# reaches GitHub or OpenBao; ssh-keygen is the real one.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
entry="$here/ci-deploy-key"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/ci-deploy-key-test.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
fails=0
pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
check() { local name=$1; shift; if "$@"; then pass "$name"; else fail "$name"; fi; }

mkdir "$tmp/bin" "$tmp/work"
# State: keys (id|title|read_only|key), secrets (names), stored (what gh got on stdin). BREAK names the call that fails.
cat >"$tmp/bin/gh" <<'GH'
#!/usr/bin/env bash
printf '%s\n' "gh $*" >>"$ST/argv"
pause() { [ "$BREAK" != "slow-$1" ] || { : >"$ST/slow"; sleep 1; }; }
[ -z "${GH_DEBUG:-}${DEBUG:-}" ] || echo "debug is on" >>"$ST/argv"
case "$*" in
  'api repos/acme/contracts --jq .permissions.admin') [ "$BREAK" != source ] || exit 1; echo "${ADMIN:-true}" ;;
  'api repos/acme/app --jq .permissions.admin') echo true ;;
  'api --paginate repos/acme/contracts/keys?per_page=100 --jq .[].title') [ "$BREAK" != keys ] || exit 1; cut -d'|' -f2 "$ST/keys" ;;
  'api --paginate repos/acme/app/actions/secrets?per_page=100 --jq .secrets[].name')
    [ "$BREAK" != secrets ] || exit 1
    [ "$BREAK" != relist ] || [ ! -s "$ST/stored" ] || exit 1
    [ "$BREAK" != lost ] || exit 0
    cat "$ST/secrets" ;;
  'api -X POST repos/acme/contracts/keys -f title=ci-ro-app -f key=ssh-ed25519 '*' -F read_only=true --jq .id')
    [ "$BREAK" != add ] || exit 1
    key=${8#key=}; [ "$BREAK" != otherkey ] || key='ssh-ed25519 AAAAother'
    ro=true; [ "$BREAK" != writable ] || ro=false
    echo "77|ci-ro-app|$ro|$key" >>"$ST/keys"; pause key; [ "$BREAK" != noanswer ] || exit 1; echo 77 ;;
  'secret set APP_KEY --app actions --repo acme/app')
    cat >"$ST/stored"; pause secret; [ "$BREAK" != set ] || exit 1; echo APP_KEY >>"$ST/secrets" ;;
  'api --paginate repos/acme/contracts/keys?per_page=100 --jq .[] | '*) [ -z "${BLIND:-}" ] || exit 1; awk -F'|' '{ print $1 " " $4 }' "$ST/keys" ;;
  'api repos/acme/contracts/keys/77 --jq '*) grep '^77|' "$ST/keys" | cut -d'|' -f2- ;;
  'api -X DELETE repos/acme/contracts/keys/77') [ -z "${STUCK:-}" ] || exit 1; sed -i.bak '/^77|/d' "$ST/keys" ;;
  'secret delete APP_KEY --app actions --repo acme/app') grep -qx APP_KEY "$ST/secrets" || exit 1; sed -i.bak '/^APP_KEY$/d' "$ST/secrets" ;;
  *) echo "unexpected: gh $*" >&2; exit 9 ;;
esac
GH
cat >"$tmp/bin/curl" <<'CURL'
#!/usr/bin/env bash
printf '%s\n' "curl $*" >>"$ST/argv"
[ "$1" = -q ] || { echo 'curl without -q first' >&2; exit 9; }
method='' url="${*: -1}" out=''
while (($# > 1)); do
  case "$1" in -X) method=$2 ;; -o) out=$2 ;; -H) grep -qx 'X-Vault-Token: tok' "${2#@}" || exit 9 ;; esac
  shift
done
body=$(cat); : >"$out"
case "$method $url" in
  'GET http://bao/v1/kv/metadata/ci/app') [ "$BREAK" != baoread ] || { printf 403; exit; }; if [ -s "$ST/bao" ]; then printf 200; else printf 404; fi ;;
  'POST http://bao/v1/kv/data/ci/app') [ "$BREAK" != race ] || { echo '{"data":{"private-key":"other"}}' >"$ST/bao"; printf 400; exit; }; [ "$BREAK" != baowrite ] || { printf 403; exit; }; printf '%s' "$body" >"$ST/bao"; [ "$BREAK" != slow-copy ] || { : >"$ST/slow"; sleep 1; }; [ "$BREAK" != baolost ] || { printf 502; exit; }; printf 200 ;;
  'GET http://bao/v1/kv/data/ci/app') if [ -s "$ST/bao" ]; then jq '{data: {data: .data}}' "$ST/bao" >"$out"; printf 200; else printf 404; fi ;;
  'DELETE http://bao/v1/kv/metadata/ci/app') : >"$ST/bao"; printf 204 ;;
  *) echo "unexpected: $method $url" >&2; exit 9 ;;
esac
CURL
chmod +x "$tmp/bin/gh" "$tmp/bin/curl"
export ST="$tmp/state" BREAK=''
# The one old key and the one old secret must survive every case.
fresh() { rm -rf "$ST"; mkdir "$ST"; echo '5|ci-ro-old|true|ssh-ed25519 AAAAold' >"$ST/keys"; echo OLD_KEY >"$ST/secrets"; : >"$ST/bao"; : >"$ST/argv"; : >"$ST/stored"; }
args=(--source acme/contracts --target acme/app --title ci-ro-app --secret APP_KEY --bao kv/ci/app)
run() { rc=0; env PATH="$tmp/bin:$PATH" TMPDIR="$tmp/work" BAO_ADDR=http://bao BAO_TOKEN=tok GH_DEBUG=api "$@" >"$tmp/out" 2>&1 || rc=$?; }
untouched() { [[ $(cat "$ST/keys") == '5|ci-ro-old|true|ssh-ed25519 AAAAold' && $(cat "$ST/secrets") == OLD_KEY && ! -s $ST/bao ]]; }
no_rest() { [[ -z $(ls -A "$tmp/work") ]]; }
no_writes() { ! grep -qE 'POST|DELETE|secret (set|delete)' "$ST/argv"; }
# A line of the private half anywhere in the output or in an argument is a leak.
no_leak() { ! grep -qE 'PRIVATE KEY|b3BlbnNzaC1rZXk' "$tmp/out" "$ST/argv" && ! grep -qF tok "$ST/argv" "$tmp/out"; }

fresh; run "$entry" "${args[@]}"
check 'dry run exits 0' test "$rc" = 0
check 'dry run says so' grep -q 'DRY RUN' "$tmp/out"
check 'dry run changes nothing' untouched
check 'dry run makes no writing call' no_writes
check 'dry run leaves no file' no_rest

fresh; run "$entry" "${args[@]}" --confirm --dry-run
check '--dry-run wins over --confirm' untouched

fresh; run "$entry" "${args[@]}" --confirm
check 'confirm exits 0' test "$rc" = 0
check 'one read-only key was added' grep -q '^77|ci-ro-app|true|ssh-ed25519 ' "$ST/keys"
check 'the old key is still there' grep -q '^5|ci-ro-old' "$ST/keys"
check 'the secret is there' grep -qx APP_KEY "$ST/secrets"
check 'the secret is a private key' grep -q 'BEGIN OPENSSH PRIVATE KEY' "$ST/stored"
chmod 600 "$ST/stored"
check 'the secret belongs to the deploy key' test "$(ssh-keygen -y -f "$ST/stored" | cut -d' ' -f1,2)" = "$(grep '^77|' "$ST/keys" | cut -d'|' -f4)"
check 'the backup copy equals the secret' test "$(jq -r '.data["private-key"]' "$ST/bao")" = "$(cat "$ST/stored")"
check 'the backup copy cannot replace an item' test "$(jq -r .options.cas "$ST/bao")" = 0
check 'the undo names the key' grep -q 'DELETE repos/acme/contracts/keys/77' "$tmp/out"
check 'the undo names the secret' grep -q 'gh secret delete APP_KEY' "$tmp/out"
check 'nothing secret in output or arguments' no_leak
check 'gh debug output is off' test "$(grep -c 'debug is on' "$ST/argv")" = 0
check 'the key pair is gone' no_rest

fresh; run env -u BAO_ADDR -u BAO_TOKEN "$entry" "${args[@]:0:8}" --confirm
check 'without --bao it works without OpenBao' test "$rc" = 0
check 'without --bao no copy is made' test ! -s "$ST/bao"

# refuse NAME TEXT: exit 1, the reason, no writing call, nothing changed.
refuse() { # NAME TEXT COMMAND...
  local name=$1 text=$2; shift 2
  run "$@"
  if [[ $rc == 1 ]] && grep -q -- "$text" "$tmp/out" && no_writes && no_rest; then pass "$name"; else fail "$name (exit $rc)"; fi
}
fresh; echo '6|CI-RO-APP|true|k' >>"$ST/keys"; refuse 'an existing title is refused' 'already has a deploy key' "$entry" "${args[@]}" --confirm
fresh; echo APP_KEY >>"$ST/secrets"; refuse 'an existing secret is refused' 'already has the Actions secret' "$entry" "${args[@]}" --confirm
fresh; echo x >"$ST/bao"; refuse 'an existing backup copy is refused' 'OpenBao already has' "$entry" "${args[@]}" --confirm
fresh; refuse 'no administrator is refused' 'not logged in as an administrator' env ADMIN=false "$entry" "${args[@]}" --confirm
for b in source keys secrets baoread; do
  fresh; refuse "an unanswered question is refused: $b" 'cannot' env BREAK="$b" "$entry" "${args[@]}" --confirm
done
fresh; refuse '--bao without a token is refused' 'run it under bao-run' env -u BAO_TOKEN "$entry" "${args[@]}" --confirm

# Every later failure takes back what this run made.
for b in baowrite baolost add noanswer set writable otherkey relist lost; do
  fresh; run env BREAK="$b" "$entry" "${args[@]}" --confirm
  if [[ $rc == 1 ]] && untouched && no_rest && no_leak && ! grep -q 'checked:' "$tmp/out"; then pass "rolled back after: $b"; else fail "rolled back after: $b (exit $rc)"; fi
done
fresh; run env BREAK=set STUCK=1 "$entry" "${args[@]}" --confirm
check 'a rollback that fails names the key' grep -q 'MAY STILL EXIST.*deploy key ci-ro-app (id 77)' "$tmp/out"
check 'a secret that was never stored is not reported as left' grep -q 'not there.*Actions secret APP_KEY' "$tmp/out"
fresh; run env BREAK=noanswer BLIND=1 "$entry" "${args[@]}" --confirm
check 'a rollback that cannot look says so' grep -q 'MAY STILL EXIST.*deploy key ci-ro-app of' "$tmp/out"
fresh; run env BREAK=race "$entry" "${args[@]}" --confirm
check 'an item somebody else wrote meanwhile stays' grep -q '"other"' "$ST/bao"
check 'and is named' grep -q 'left alone.*OpenBao item' "$tmp/out"

# Stop the run in the middle of each change, after it took effect and before its answer. TERM reaches only the tool;
# INT and QUIT come from the keyboard and reach gh and curl too, so the whole process group gets them.
set -m
for step in copy key secret; do
  for sig in TERM:143 INT:130 QUIT:131 HUP:129; do
    fresh; rc=0
    env PATH="$tmp/bin:$PATH" TMPDIR="$tmp/work" BAO_ADDR=http://bao BAO_TOKEN=tok BREAK="slow-$step" "$entry" "${args[@]}" --confirm >"$tmp/out" 2>&1 & pid=$!
    for _ in $(seq 100); do [[ ! -e $ST/slow ]] || break; sleep 0.05; done
    if [[ $sig == TERM:* ]]; then kill -TERM "$pid"; else kill "-${sig%:*}" -- "-$pid"; fi
    wait "$pid" 2>/dev/null || rc=$?
    if [[ -e $ST/slow && $rc == "${sig#*:}" ]] && untouched && no_rest && no_leak && grep -q 'removed again' "$tmp/out"; then
      pass "${sig%:*} during: $step"
    else
      fail "${sig%:*} during: $step (exit $rc)"
    fi
  done
done
set +m

# The reader of the output goes away in the middle: the messages of cleanup must not stop cleanup.
fresh
env PATH="$tmp/bin:$PATH" TMPDIR="$tmp/work" BAO_ADDR=http://bao BAO_TOKEN=tok BREAK=slow-key "$entry" "${args[@]}" --confirm 2>&1 | grep -m1 "stored the backup" >"$tmp/out" || true
if [[ -e $ST/slow ]] && untouched && no_rest; then pass "a reader that goes away"; else fail "a reader that goes away"; fi

usage_case() { local name=$1; shift; fresh; run "$entry" "$@"; if [[ $rc == 2 && ! -s $ST/argv ]]; then pass "usage: $name"; else fail "usage: $name (exit $rc)"; fi; }
usage_case 'no arguments'
usage_case 'unknown argument' "${args[@]}" --force
usage_case 'missing value' --source
usage_case 'same repository' --source a/b --target A/b --title t --secret S
usage_case 'path in a repository name' --source a/b/../c --target a/d --title t --secret S
usage_case 'space in the title' --source a/b --target a/c --title 't x' --secret S
usage_case 'small letters in the secret' --source a/b --target a/c --title t --secret s
usage_case 'dots in the OpenBao path' --source a/b --target a/c --title t --secret S --bao kv/../x
run "$entry" --help; check 'help exits 0' test "$rc" = 0

((fails == 0)) || { printf '%d case(s) failed\n' "$fails"; exit 1; }
echo 'all cases passed'
