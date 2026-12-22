#!/usr/bin/env bash
# Tests for ci-deploy-key. Run in the foreground: bash test.sh. A stand-in for gh keeps its state in files, so no case
# reaches GitHub; ssh-keygen is the real one.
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
# State: keys (id|title|read_only|key), secrets (names), stored (what gh got on stdin). BREAK names what goes wrong.
cat >"$tmp/bin/gh" <<'GH'
#!/usr/bin/env bash
printf '%s\n' "gh $*" >>"$ST/argv"
[ -z "${GH_DEBUG:-}${DEBUG:-}" ] || echo "debug is on" >>"$ST/argv"
pause() { [ "$BREAK" != "slow-$1" ] || { : >"$ST/slow"; sleep 1; }; }
case "$*" in
  'api repos/acme/contracts --jq .permissions.admin') [ "$BREAK" != source ] || exit 1; echo "${ADMIN:-true}" ;;
  'api repos/acme/app --jq .permissions.admin') echo true ;;
  'api --paginate repos/acme/contracts/keys?per_page=100 --jq '*) [ "$BREAK" != keys ] || exit 1; awk -F'|' '{ print $1, $2, $4 }' "$ST/keys" ;;
  'api --paginate repos/acme/app/actions/secrets?per_page=100 --jq .secrets[].name')
    [ "$BREAK" != secrets ] || exit 1
    [ "$BREAK" != relist ] || [ ! -s "$ST/stored" ] || exit 1
    [ "$BREAK" = lost ] || cat "$ST/secrets" ;;
  'api -X POST repos/acme/contracts/keys -f title=ci-ro-app -f key=ssh-ed25519 '*' -F read_only=true --jq .id')
    [ "$BREAK" != add ] || exit 1
    key=${8#key=}; [ "$BREAK" != otherkey ] || key='ssh-ed25519 AAAAother'
    ro=true; [ "$BREAK" != writable ] || ro=false
    echo "77|ci-ro-app|$ro|$key" >>"$ST/keys"; pause key; [ "$BREAK" != noanswer ] || exit 1; echo 77 ;;
  'secret set APP_KEY --app actions --repo acme/app')
    cat >"$ST/stored"; [ "$BREAK" != set ] || exit 1; echo APP_KEY >>"$ST/secrets"; pause secret ;;
  'api repos/acme/contracts/keys/77 --jq '*) grep '^77|' "$ST/keys" | cut -d'|' -f2- ;;
  'api -X DELETE repos/acme/contracts/keys/77') [ -z "${STUCK:-}" ] || exit 1; sed -i.bak '/^77|/d' "$ST/keys" ;;
  'secret delete APP_KEY --app actions --repo acme/app') grep -qx APP_KEY "$ST/secrets" || exit 1; sed -i.bak '/^APP_KEY$/d' "$ST/secrets" ;;
  *) echo "unexpected: gh $*" >&2; exit 9 ;;
esac
GH
chmod +x "$tmp/bin/gh"
export ST="$tmp/state" BREAK='' PATH="$tmp/bin:$PATH" TMPDIR="$tmp/work" GH_DEBUG=api
old_key='5|ci-ro-old|true|ssh-ed25519 AAAAold'
fresh() { rm -rf "$ST"; mkdir "$ST"; echo "$old_key" >"$ST/keys"; echo OLD_KEY >"$ST/secrets"; : >"$ST/argv"; : >"$ST/stored"; }
args=(--source acme/contracts --target acme/app --title ci-ro-app --secret APP_KEY)
run() { rc=0; env "$@" >"$tmp/out" 2>&1 || rc=$?; }
untouched() { [[ $(cat "$ST/keys") == "$old_key" && $(cat "$ST/secrets") == OLD_KEY ]]; }
complete() { grep -q '^77|ci-ro-app|true|ssh-ed25519 ' "$ST/keys" && grep -qx APP_KEY "$ST/secrets" && grep -qF "$old_key" "$ST/keys"; }
no_rest() { [[ -z $(ls -A "$tmp/work") ]]; }
no_writes() { ! grep -qE 'POST|DELETE|secret (set|delete)' "$ST/argv"; }
# A line of the private half anywhere in the output or in an argument is a leak.
no_leak() { ! grep -qE 'PRIVATE KEY|b3BlbnNzaC1rZXk' "$tmp/out" "$ST/argv"; }

for extra in '' --dry-run '--dry-run --confirm'; do
  fresh
  # shellcheck disable=SC2086 # two flags in one word
  run "$entry" "${args[@]}" $extra
  if [[ $rc == 0 ]] && grep -q 'DRY RUN' "$tmp/out" && untouched && no_writes && no_rest; then pass "dry run: ${extra:-default}"; else fail "dry run: ${extra:-default}"; fi
done

fresh; run "$entry" "${args[@]}" --confirm
check 'confirm exits 0' test "$rc" = 0
check 'the read-only key and the secret are there' complete
chmod 600 "$ST/stored"
check 'the secret belongs to the deploy key' test "$(ssh-keygen -y -f "$ST/stored" | cut -d' ' -f1,2)" = "$(grep '^77|' "$ST/keys" | cut -d'|' -f4)"
check 'the undo names the key' grep -q 'DELETE repos/acme/contracts/keys/77' "$tmp/out"
check 'nothing secret in output or arguments' no_leak
check 'gh debug output is off' test "$(grep -c 'debug is on' "$ST/argv")" = 0
check 'the key pair is gone' no_rest

refuse() { # NAME TEXT [VAR=VALUE]: exit 1, the reason, no writing call
  local name=$1 text=$2; shift 2
  run "$@" "$entry" "${args[@]}" --confirm
  if [[ $rc == 1 ]] && grep -q -- "$text" "$tmp/out" && no_writes && no_rest; then pass "$name"; else fail "$name (exit $rc)"; fi
}
fresh; echo '6|CI-RO-APP|true|ssh-ed25519 k' >>"$ST/keys"; refuse 'an existing title is refused' 'already has a deploy key'
fresh; echo APP_KEY >>"$ST/secrets"; refuse 'an existing secret is refused' 'already has the Actions secret'
fresh; refuse 'no administrator is refused' 'not logged in as an administrator' ADMIN=false
for b in source keys secrets; do fresh; refuse "an unanswered question is refused: $b" 'cannot' BREAK="$b"; done

for b in add noanswer set writable otherkey relist lost; do
  fresh; run BREAK="$b" "$entry" "${args[@]}" --confirm
  if [[ $rc == 1 ]] && untouched && no_rest && no_leak && ! grep -q 'checked:' "$tmp/out"; then pass "taken back after: $b"; else fail "taken back after: $b (exit $rc)"; fi
done
fresh; run BREAK=set STUCK=1 "$entry" "${args[@]}" --confirm
check 'a key that cannot be removed is named' grep -q 'CHECK BY HAND: the deploy key ci-ro-app (id 77) may still be on acme/contracts' "$tmp/out"

# Stop the run after a change took effect and before its answer. TERM reaches only the tool; the others come from a
# terminal and reach gh too, so the whole process group gets them.
set -m
for step in key secret; do
  for sig in TERM:143 INT:130 QUIT:131 HUP:129; do
    fresh; rc=0
    BREAK="slow-$step" "$entry" "${args[@]}" --confirm >"$tmp/out" 2>&1 & pid=$!
    for _ in $(seq 100); do [[ ! -e $ST/slow ]] || break; sleep 0.05; done
    if [[ $sig == TERM:* ]]; then kill -TERM "$pid"; else kill "-${sig%:*}" -- "-$pid"; fi
    wait "$pid" 2>/dev/null || rc=$?
    if [[ -e $ST/slow && $rc == "${sig#*:}" ]] && untouched && no_rest && grep -q 'removed the deploy key' "$tmp/out"; then
      pass "${sig%:*} during: $step"
    else
      fail "${sig%:*} during: $step (exit $rc)"
    fi
  done
done
set +m

# The reader of the output goes away: before the last check everything is taken back, after it the run is complete.
gone() { # STEP LAST-LINE-READ
  fresh; rc=0
  BREAK="slow-$1" "$entry" "${args[@]}" --confirm > >(sed "/$2/q" >/dev/null) 2>&1 || rc=$?
  [[ $rc == 141 && -e $ST/slow ]] && no_rest
}
if gone key 'remove the key pair' && untouched; then pass 'the reader goes away during: key'; else fail "the reader goes away during: key (exit $rc)"; fi
if gone secret 'added the deploy key' && complete; then pass 'the reader goes away before the last lines'; else fail "the reader goes away before the last lines (exit $rc)"; fi

usage_case() { local name=$1; shift; fresh; run "$entry" "$@"; if [[ $rc == 2 && ! -s $ST/argv ]]; then pass "usage: $name"; else fail "usage: $name (exit $rc)"; fi; }
usage_case 'no arguments'
usage_case 'unknown argument' "${args[@]}" --force
usage_case 'missing value' --source
usage_case 'same repository' --source a/b --target A/b --title t --secret S
usage_case 'path in a repository name' --source a/b/../c --target a/d --title t --secret S
usage_case 'space in the title' --source a/b --target a/c --title 't x' --secret S
usage_case 'small letters in the secret' --source a/b --target a/c --title t --secret s
run "$entry" --help; check 'help exits 0' test "$rc" = 0

((fails == 0)) || { printf '%d case(s) failed\n' "$fails"; exit 1; }
echo 'all cases passed'
