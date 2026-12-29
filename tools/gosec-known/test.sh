#!/usr/bin/env bash
# Tests for gosec-known, on made-up reports and lists.
set -euo pipefail
tool="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/gosec-known"
tmp="$(cd -- "$(mktemp -d)" && pwd -P)" # one spelling, so that every machine tests the same
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp"
fail=0
check() { # name want got
  if [ "$2" = "$3" ]; then echo "gosec-known-test: $1: ok"; else printf 'gosec-known-test: %s:\n  want %s\n  got  %s\n' "$1" "$2" "$3" >&2; fail=1; fi
}
run() { # runs the tool with the bash that runs this test; sets code, out and err
  code=0
  "${BASH:-bash}" "$tool" "$@" > "$tmp/out" 2> "$tmp/err" || code=$?
  out="$(cat "$tmp/out")"
  err="$(cat "$tmp/err")"
}
hasout() { case "$out" in *"$1"*) echo yes ;; *) echo no ;; esac; }
haserr() { case "$err" in *"$1"*) echo yes ;; *) echo no ;; esac; }
issue() { printf '{"rule_id":"%s","severity":"%s","confidence":"%s","file":"%s","line":%s,"code":"%s"},' "$1" "$2" "$3" "$4" "$5" "$6"; }
entry() { printf '{"rule":"%s","severity":"%s","file":"%s","code":"%s","count":%s,"reason":"%s"},' "$1" "$2" "$3" "$4" "$5" "$6"; }
report() { printf '{"Golang errors":{},"Stats":{"files":5,"lines":10},"Issues":[%s]}' "$(printf '%s' "$@" | sed 's/,$//')"; }
listf() { printf '{"findings":[%s]}' "$(printf '%s' "$@" | sed 's/,$//')"; }
mkdir internal
# The standard pair: one known G304 and one new G301.
report "$(issue G304 MEDIUM HIGH "$tmp/internal/a.go" 10 '10: f, err := os.Open(path)')" \
       "$(issue G301 MEDIUM HIGH "$tmp/internal/b.go" 20 '20: os.MkdirAll(dir, 0755)')" > rep
listf "$(entry G304 MEDIUM internal/a.go 'f, err := os.Open(path)' 1 'path comes from a variable')" > list

run --list list rep
check 'a known finding is counted and a new one is named' '1' "$code"
check 'the output is the new finding then the known count' "$(printf 'MEDIUM HIGH G301 internal/b.go:20\nknown: 1')" "$out"

mkdir bin
REAL_JQ="$(command -v jq)"
export REAL_JQ
cat > bin/jq <<'STUB'
#!/usr/bin/env bash
"$REAL_JQ" "$@" || exit $?
for arg do
  case "$arg" in scan|review) : > "$arg" ;; esac
done
STUB
chmod +x bin/jq
cp rep scan
cp list review
PATH="$tmp/bin:$PATH" run --list review scan
check 'classify the validated inputs once' '1' "$code"
check 'keep the original finding and count' "$(printf 'MEDIUM HIGH G301 internal/b.go:20\nknown: 1')" "$out"

# Moved code stays known: the same finding on another line.
report "$(issue G304 MEDIUM HIGH "$tmp/internal/a.go" 30 '30: f, err := os.Open(path)')" > moved
run --list list moved
check 'moved code stays known' '0' "$code"
check 'the known count' 'known: 1' "$out"

# A second equal finding in the same file is new.
report "$(issue G304 MEDIUM HIGH "$tmp/internal/a.go" 10 '10: f, err := os.Open(path)')" \
       "$(issue G304 MEDIUM HIGH "$tmp/internal/a.go" 40 '40: f, err := os.Open(path)')" > twice
run --list list twice
check 'a second equal finding is new' '1' "$code"
check 'the second finding is named and the first counted' "$(printf 'MEDIUM HIGH G304 internal/a.go:40\nknown: 1')" "$out"

# A count covers only that many findings; the rest and the leftovers are named.
report "$(issue G304 MEDIUM HIGH "$tmp/internal/a.go" 10 '10: f, err := os.Open(path)')" \
       "$(issue G304 MEDIUM HIGH "$tmp/internal/a.go" 40 '40: f, err := os.Open(path)')" \
       "$(issue G304 MEDIUM HIGH "$tmp/internal/a.go" 60 '60: f, err := os.Open(path)')" > thrice
listf "$(entry G304 MEDIUM internal/a.go 'f, err := os.Open(path)' 2 'two are reviewed')" > list2
run --list list2 thrice
check 'two known and one new' '1' "$code"
check 'the third is named' "$(printf 'MEDIUM HIGH G304 internal/a.go:60\nknown: 2')" "$out"
listf "$(entry G304 MEDIUM internal/a.go 'f, err := os.Open(path)' 1 'one is reviewed')" > list3
run --list list3 thrice
check 'one known and two new' '1' "$code"
check 'the first is counted and the rest are named' "$(printf 'MEDIUM HIGH G304 internal/a.go:40\nMEDIUM HIGH G304 internal/a.go:60\nknown: 1')" "$out"

# Severity is part of the key: a raised severity is new and the old entry goes stale.
report "$(issue G304 HIGH HIGH "$tmp/internal/a.go" 10 '10: f, err := os.Open(path)')" > raised
run --list list raised
check 'a raised severity is new' '1' "$code"
check 'the raised finding is new and the old entry stale' "$(printf 'HIGH HIGH G304 internal/a.go:10\nSTALE G304 internal/a.go: 1')" "$out"

# An entry of the same severity covers the finding.
listf "$(entry G304 HIGH internal/a.go 'f, err := os.Open(path)' 1 'high reviewed')" > listh
run --list listh raised
check 'a HIGH entry covers a HIGH finding' '0' "$code"
check 'the known count' 'known: 1' "$out"

# A stale entry is named, and a report without findings still names them.
listf "$(entry G304 MEDIUM internal/z.go 'gone from the code' 1 'old place')" > stale
report '' > empty
run --list stale empty
check 'a stale entry without any finding' '1' "$code"
check 'the stale entry is named' 'STALE G304 internal/z.go: 1' "$out"

# Stale entries are summed per rule and file.
listf "$(entry G304 MEDIUM internal/a.go 'one' 1 'a')" "$(entry G304 MEDIUM internal/a.go 'two' 2 'b')" > summed
run --list summed empty
check 'stale entries are summed per rule and file' "$(printf 'STALE G304 internal/a.go: 3')" "$out"
check 'the exit code of stale entries' '1' "$code"

# An empty report with an empty list gives no output and exit 0.
listf > emptylist
run --list emptylist empty
check 'an empty report with an empty list' '0' "$code"
check 'nothing is printed' '' "$out"

# New findings are sorted, and no source text is printed.
report "$(issue G301 MEDIUM HIGH "$tmp/internal/b.go" 20 '20: MARKERWORD mkdir(dir)')" \
       "$(issue G302 MEDIUM LOW "$tmp/internal/a.go" 30 '30: MARKERWORD chmod')" > news
listf "$(entry G304 MEDIUM internal/z.go 'MARKERWORD gone' 1 'r')" > stalenew
run --list stalenew news
check 'new findings are sorted' "$(printf 'MEDIUM HIGH G301 internal/b.go:20\nMEDIUM LOW G302 internal/a.go:30\nSTALE G304 internal/z.go: 1')" "$out"
check 'no source text in stdout' 'no' "$(hasout MARKERWORD)"
check 'no source text in stderr' 'no' "$(haserr MARKERWORD)"
check 'the exit code with new and stale' '1' "$code"

# Multi-line and tabbed code is compared without line numbers and with single spaces.
report "$(issue G304 MEDIUM HIGH "$tmp/internal/a.go" 12 '12: a\t\tb\n13: c')" > multi
listf "$(entry G304 MEDIUM internal/a.go 'a b\nc' 1 'r')" > multiok
run --list multiok multi
check 'multi-line code without line numbers is known' '0' "$code"
check 'the known count of multi-line code' 'known: 1' "$out"

# --update prints a new list, keeps the reasons that still match and never writes FILE.
cp list list.bak
run --update --list list rep
check 'update exits 0' '0' "$code"
check 'the known entry keeps its reason' 'path comes from a variable' \
  "$(jq -r '.findings[] | select(.rule == "G304") | .reason' <<< "$out")"
check 'the new entry has an empty reason' '' \
  "$(jq -r '.findings[] | select(.rule == "G301") | .reason' <<< "$out")"
check 'the new list holds both findings' '2' \
  "$(jq '.findings | length' <<< "$out")"
check 'the new list keeps the fields' 'code,count,file,reason,rule,severity' \
  "$(jq -r '.findings[0] | keys_unsorted | sort | join(",")' <<< "$out")"
check 'FILE was not written' '' "$(cmp list list.bak)"
jq '.findings[].reason |= if . == "" then "filled in" else . end' <<< "$out" > filled
run --list filled rep
check 'the update output is accepted once reasons are filled in' '0' "$code"
check 'both findings are known' 'known: 2' "$out"

# An empty reason is allowed only as the input of --update.
listf "$(entry G304 MEDIUM internal/a.go 'f, err := os.Open(path)' 1 '')" > noreason
run --update --list noreason rep
check 'an empty reason is allowed in update' '0' "$code"
run --list noreason rep
check 'an empty reason is refused otherwise' '3' "$code"
check 'a refused list prints nothing' '' "$out"
check 'one clear line on stderr' '1' "$(grep -c '' <<< "$err")"
check 'the reason is named' 'yes' "$(haserr 'empty or missing reason')"

# A report without findings gives an empty new list.
run --update --list list empty
check 'update of an empty report' '0' "$code"
check 'the new list is empty' '0' "$(jq '.findings | length' <<< "$out")"

# Every refused list: code 3, nothing on stdout.
refuse() { # name content
  printf '%s\n' "$2" > bad
  run --list bad rep
  check "$1: refused" '3' "$code"
  check "$1: nothing on stdout" '' "$out"
}
refuse 'an empty reason' "$(listf "$(entry G304 MEDIUM internal/a.go 'x' 1 '')")"
refuse 'a missing reason' '{"findings":[{"rule":"G304","severity":"MEDIUM","file":"internal/a.go","code":"x","count":1}]}'
refuse 'a count of 0' "$(listf "$(entry G304 MEDIUM internal/a.go 'x' 0 'r')")"
refuse 'a negative count' "$(listf "$(entry G304 MEDIUM internal/a.go 'x' -1 'r')")"
refuse 'a fractional count' "$(listf "$(entry G304 MEDIUM internal/a.go 'x' 1.5 'r')")"
refuse 'a count that is a string' '{"findings":[{"rule":"G304","severity":"MEDIUM","file":"internal/a.go","code":"x","count":"1","reason":"r"}]}'
refuse 'a count that is true' '{"findings":[{"rule":"G304","severity":"MEDIUM","file":"internal/a.go","code":"x","count":true,"reason":"r"}]}'
refuse 'a missing rule' '{"findings":[{"severity":"MEDIUM","file":"internal/a.go","code":"x","count":1,"reason":"r"}]}'
refuse 'a missing severity' '{"findings":[{"rule":"G304","file":"internal/a.go","code":"x","count":1,"reason":"r"}]}'
refuse 'a missing file' '{"findings":[{"rule":"G304","severity":"MEDIUM","code":"x","count":1,"reason":"r"}]}'
refuse 'a missing code' '{"findings":[{"rule":"G304","severity":"MEDIUM","file":"internal/a.go","count":1,"reason":"r"}]}'
refuse 'the same key twice' "$(listf "$(entry G304 MEDIUM internal/a.go 'x' 1 'a')" "$(entry G304 MEDIUM internal/a.go 'x' 2 'b')")"
refuse 'an absolute file path' "$(listf "$(entry G304 MEDIUM /internal/a.go 'x' 1 'r')")"
refuse 'a .. part in the file path' "$(listf "$(entry G304 MEDIUM internal/../a.go 'x' 1 'r')")"
refuse 'a list that is not JSON' 'hello'
refuse 'a list without findings' '{"x":1}'
refuse 'a list that is not an object' '[1]'
refuse 'an entry that is not an object' '{"findings":["x"]}'
# The other refusals hold in update too.
run --update --list bad rep
check 'a refused list in update' '3' "$code"
printf '{"findings":[{"rule":"G304","severity":"MEDIUM","file":"internal/a.go","code":"x","count":0,"reason":"r"}]}' > bad
run --update --list bad rep
check 'a count of 0 is refused in update' '3' "$code"
printf '{"findings":[{"rule":"G304","severity":"MEDIUM","file":"/internal/a.go","code":"x","count":1,"reason":""}]}' > bad
run --update --list bad rep
check 'an absolute path is refused in update' '3' "$code"

# Every unusable report: code 3, nothing on stdout, one clear line on stderr.
unusable() { # name content
  printf '%s\n' "$2" > badrep
  run --list list badrep
  check "$1: code 3" '3' "$code"
  check "$1: nothing on stdout" '' "$out"
  check "$1: one line on stderr" '1' "$(grep -c '' <<< "$err")"
  check "$1: no source text on stderr" 'no' "$(haserr MARKERWORD)"
}
unusable 'a report that is not JSON' 'MARKERWORD hello'
unusable 'a report without Issues' '{"Golang errors":{},"Stats":{"files":1}}'
unusable 'a report without Golang errors' '{"Issues":[],"Stats":{"files":1}}'
unusable 'a non-empty Golang errors' '{"Golang errors":{"a":"b"},"Issues":[],"Stats":{"files":1}}'
unusable 'a report without Stats' '{"Golang errors":{},"Issues":[]}'
unusable 'a report with Stats.files 0' '{"Golang errors":{},"Stats":{"files":0},"Issues":[]}'
unusable 'an empty report file' ''
unusable 'two reports in one file' "$(cat empty empty)"
refuse 'two lists in one file' "$(cat list list)"
: > emptyfile
run --list list emptyfile
check 'an empty report file: code 3' '3' "$code"
run --list list absent.json
check 'an absent report: code 3' '3' "$code"
check 'an absent report names it' 'yes' "$(haserr 'absent.json')"
run --list absent rep
check 'an absent list: code 3' '3' "$code"
check 'an absent list names it' 'yes' "$(haserr 'no list')"

# Usage errors: code 2.
run --help
check 'help exits 0' '0' "$code"
check 'help starts with Usage:' 'yes' "$(case "$out" in (Usage:*) echo yes ;; (*) echo no ;; esac)"
run --wrong --list list rep; check 'an unknown option' '2' "$code"
run --list; check 'an option without its value' '2' "$code"
run --root; check 'a root without its value' '2' "$code"
run --list list; check 'no report named' '2' "$code"
run --list list rep extra; check 'two reports named' '2' "$code"
run; check 'nothing named' '2' "$code"

# --root and file names with spaces.
mkdir 'dir with space'
report "$(issue G301 MEDIUM HIGH "$tmp/dir with space/a b.go" 5 '5: os.MkdirAll(dir, 0755)')" > spaced
listf "$(entry G301 MEDIUM 'dir with space/a b.go' 'os.MkdirAll(dir, 0755)' 1 'ok')" > spacedlist
run --list spacedlist spaced
check 'a file name with a space under the default root' '0' "$code"
check 'the known count of the spaced file' 'known: 1' "$out"
cd /
run --root "$tmp" --list "$tmp/spacedlist" "$tmp/spaced"
check 'a named root strips the paths' '0' "$code"
check 'the known count with a named root' 'known: 1' "$out"
run --list "$tmp/spacedlist" "$tmp/spaced"
check 'a wrong root leaves the paths' '1' "$code"
cd "$tmp"

# A root behind a link: the report can name the folder either way.
ln -s "$tmp" "$tmp/link"
real="$(pwd -P)"
report "$(issue G304 MEDIUM HIGH "$real/internal/a.go" 10 "10: f, err := os.Open(path)")" > physical
run --root "$tmp/link" --list list physical
check "a report with the resolved path of a linked root" "0" "$code"
report "$(issue G304 MEDIUM HIGH "$tmp/link/internal/a.go" 10 "10: f, err := os.Open(path)")" > linked
run --root "$tmp/link" --list list linked
check "a report with the written path of a linked root" "0" "$code"

# jq is missing.
mkdir nojq
for c in bash cat grep sed awk cmp; do ln -s "$(command -v $c)" "nojq/$c"; done
code=0
PATH="$tmp/nojq" "${BASH:-bash}" "$tool" --list list rep > /dev/null 2>&1 || code=$?
check 'jq is missing' '3' "$code"

exit "$fail"