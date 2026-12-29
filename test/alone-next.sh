#!/usr/bin/env bash
# Checks which issue skills/alone/scripts/next.sh claims, and what stays on GitHub if two machines claim at once, if the
# script dies between two steps, or if GitHub gives no answer. A fake gh command with a small GitHub in files stands in
# for the real one. Its answers have the form after the filters. If jq is there, the end checks the filters with raw
# answers.
set -euo pipefail

cd "$(dirname "$0")/.."

folder="$(mktemp -d)"
trap 'rm -rf "$folder"' EXIT
export TMPDIR="$folder/tmp" XDG_CONFIG_HOME="$folder/config" HUB="$folder/hub"
mkdir -p "$folder/bin" "$TMPDIR" "$XDG_CONFIG_HOME/agent-kit"

# An issue is a folder $HUB/<number> with these files:
#   issue     <state> <writer> <open blockers> <number of the epic or -> [<repo>]
#   labels    a label in each line
#   timeline  the lines that read_timeline of next.sh describes
# FAIL=<n>: call n gives no answer. LOST=<n>: write n works, but its answer gets lost. DIE=<n>: the script dies before
# write n. DIE=<n>+: right after it. HOLD=1: the script stops before it sets kit-working, until $HUB/go is there.
cat >"$folder/bin/gh" <<'END'
#!/usr/bin/env bash
set -eu
[ "$1" = api ]
shift
count() { local n; n=$(($(cat "$HUB/$1" 2>/dev/null || echo 0) + 1)); echo "$n" >"$HUB/$1"; echo "$n"; }
now() { printf '2026-12-29T%02d:%02d:00Z' $(($1 / 60)) $(($1 % 60)); }
[ "${FAIL:-}" != "$(count calls)" ] || { echo 'gh: Bad Gateway (HTTP 502)' >&2; exit 1; }
write=""
before_write() { write="$(count writes)"; [ "${DIE:-}" != "$write" ] || { kill -9 $PPID; exit 1; }; }
done_writing() {
  [ "${DIE:-}" != "$write+" ] || kill -9 $PPID
  [ "${LOST:-}" != "$write" ] || { echo 'unexpected EOF' >&2; exit 1; }
  exit 0
}
# event <on|off> <label>: the timeline of the issue $number gets an event
event() {
  local time
  time="$(count time)"
  echo "$1 $2 L$time $(now "$time") kit" >>"$HUB/$number/timeline"
}
until_there() { for _ in {1..200}; do [ -e "$1" ] && return; /bin/sleep 0.05; done; echo "nobody made $1" >&2; exit 9; }

method=GET path="" query="" filter=""
while [ $# -gt 0 ]; do
  case "$1" in
    --paginate | --include) ;;
    -X) method="$2"; shift ;;
    -H) shift ;;
    --jq) filter="$2"; shift ;;
    -f | -F)
      name="${2%%=*}" value="${2#*=}"
      case "$name" in
        query) query="$(sed -n '1s/^query \([A-Za-z]*\).*/\1/p' <<<"$value")" ;;
        'labels[]') method=POST label="$value" ;;
        'states[]') state="$value" ;;
        body) method=POST body="$value" ;;
        id) id="${value#I}" ;;
        number) number="$value" ;;
        label) label="$value" ;;
        name) new="$value" ;;
        color) method=POST ;;
      esac
      shift ;;
    *) path="$1" ;;
  esac
  shift
done
[ -z "$query" ] || printf '%s' "$filter" >"$HUB/$query.jq"

issue() {
  read -r state writer blockers parent repo <"$HUB/$1/issue"
  children="$(cat "$HUB"/[0-9]*/issue | awk -v n="$1" '$4 == n' | wc -l)"
  [ "$parent" = - ] || parent="I$parent"
  echo "I$1 ${repo:-o/r}#$1 $state $writer $((children)) ,$(tr '\n' ',' <"$HUB/$1/labels") $blockers $parent"
}

case "$method $path $query" in
  *" graphql Viewer") printf 'HTTP/2.0 200 OK\r\nDate: Tue, 29 Dec 2026 12:00:00 GMT\r\n\r\nviewer kit\n' ;;
  *" graphql Issue") issue "$number" ;;
  *" graphql Parent") issue "$id" ;;
  *" graphql Children")
    for file in "$HUB"/[0-9]*/issue; do
      child="$(basename "$(dirname "$file")")"
      [ "$(cut -d ' ' -f 4 "$file")" != "$id" ] || [ -e "$HUB/$child/hidden" ] || issue "$child"
    done ;;
  *" graphql Timeline") cat "$HUB/$id/timeline" ;;
  *" graphql Labeled")
    for file in "$HUB"/[0-9]*/labels; do
      number="$(basename "$(dirname "$file")")"
      grep -qx "$label" "$file" || continue
      [ "${state:-}" != OPEN ] || grep -q ^OPEN "$HUB/$number/issue" || continue
      echo "$number I$number ,$(tr '\n' ',' <"$HUB/$number/labels")"
    done ;;
  "GET repos/o/r/contents/"*) cat "$HUB/repo.conf" ;;
  "GET repos/o/r/labels?"*) cat "$HUB/names" ;;
  "POST repos/o/r/labels "*) before_write; echo "$new" >>"$HUB/names"; done_writing ;;
  "GET repos/o/r/collaborators/"*)
    case "$path" in */owner/*) echo admin ;; */kit/*) echo write ;; *) echo read ;; esac ;;
  "POST repos/o/r/issues/"*/comments*)
    number="$(cut -d / -f 5 <<<"$path")"
    echo "$body" >>"$HUB/bodies"
    mark="$(sed -n '2s/^<!-- agent-kit \(.*\) -->$/\1/p' <<<"$body")"
    [ "$(sed -n 1p <<<"$body")" = '<!-- agent-kit -->' ] && [ -n "$mark" ]
    if [ -e "$HUB/together" ] && [[ "$mark" == claim* ]]; then
      # Both machines have checked the rules before the first claim is there. The machine m1 is first.
      touch "$HUB/ready-$MACHINE"
      until_there "$HUB/ready-m1"
      until_there "$HUB/ready-m2"
      [ "$MACHINE" = m1 ] || until_there "$HUB/claimed-m1"
    fi
    before_write
    time="$(count time)"
    if [[ "$mark" == claim* ]]; then
      echo "claim $time $(now "$time") ${mark#claim }" >>"$HUB/$number/timeline"
    else
      echo "$mark" >>"$HUB/$number/timeline"
    fi
    echo "$time $(now "$time")"
    touch "$HUB/claimed-$MACHINE"
    done_writing ;;
  "DELETE repos/o/r/issues/comments/"*)
    before_write
    for file in "$HUB"/[0-9]*/timeline; do
      sed "/^claim ${path##*/} /d" "$file" >"$HUB/new" && cat "$HUB/new" >"$file"
    done
    done_writing ;;
  "GET repos/o/r/issues/"*/labels*) cat "$HUB/$(cut -d / -f 5 <<<"$path")/labels" ;;
  "POST repos/o/r/issues/"*/labels*)
    if [ -n "${HOLD:-}" ] && [ "$label" = kit-working ]; then
      touch "$HUB/held"
      until_there "$HUB/go"
    fi
    before_write
    number="$(cut -d / -f 5 <<<"$path")"
    grep -qx "$label" "$HUB/$number/labels" || { echo "$label" >>"$HUB/$number/labels"; event on "$label"; }
    [ "$label" != kit-working ] || [ ! -e "$HUB/late" ] || sh "$HUB/late"
    done_writing ;;
  "DELETE repos/o/r/issues/"*/labels/*)
    before_write
    number="$(cut -d / -f 5 <<<"$path")"
    file="$HUB/$number/labels"
    grep -qx "${path##*/}" "$file" || { echo 'gh: Label does not exist (HTTP 404)' >&2; exit 1; }
    { grep -vx "${path##*/}" "$file" || true; } >"$HUB/new.$$"
    mv "$HUB/new.$$" "$file"
    event off "${path##*/}"
    done_writing ;;
  *) echo "the fake gh does not know: $method $path $query" >&2; exit 9 ;;
esac
END
# The wait after a claim.
cat >"$folder/bin/sleep" <<'END'
#!/usr/bin/env bash
[ ! -e "$HUB/together" ] || for _ in {1..200}; do
  [ -e "$HUB/claimed-m1" ] && [ -e "$HUB/claimed-m2" ] && break
  /bin/sleep 0.05
done
END
chmod +x "$folder/bin/gh" "$folder/bin/sleep"

fail() {
  echo "alone-next: $test: $1" >&2
  tail -n 20 "$folder"/m*.out "$folder"/m*.err "$HUB"/[0-9]*/{labels,timeline} >&2
  exit 1
}

# start <name>: a new GitHub without issues, and new machines
start() {
  test="$1"
  rm -rf "$HUB" "$folder"/m*
  mkdir -p "$HUB"
  printf 'kit-ready\nkit-working\nkit-waits\n' >"$HUB/names"
  : >"$HUB/repo.conf"
  config separate
}

# config <account> [<more lines of [start]>]
config() {
  printf '[machine]\naccount = %s\n[start]\nrepo = o/r\nrepo = O/R\n%s\n' "$1" "${2:-}" >"$XDG_CONFIG_HOME/agent-kit/alone.conf"
}

# issue <number> [<writer> [<open blockers> [<epic> [<state> [<repo>]]]]]
issue() {
  mkdir -p "$HUB/$1"
  echo "${5:-OPEN} ${2:-user:owner} ${3:-0} ${4:--} ${6:-}" >"$HUB/$1/issue"
  : >"$HUB/$1/labels"
  : >"$HUB/$1/timeline"
}

# label <number> [<who> [<label>]]: somebody sets a start label
label() {
  local time name="${3:-kit-ready}"
  time=$(($(cat "$HUB/time" 2>/dev/null || echo 0) + 1))
  echo "$time" >"$HUB/time"
  grep -qx "$name" "$HUB/$1/labels" || echo "$name" >>"$HUB/$1/labels"
  printf 'on %s E%s 2026-12-29T%02d:%02d:00Z %s\n' "$name" "$time" $((time / 60)) $((time % 60)) "${2:-user:owner}" \
    >>"$HUB/$1/timeline"
}

# works <number>: the machine m9 has a run on the issue
works() {
  label "$1"
  echo kit-working >"$HUB/$1/labels"
  {
    echo 'claim 5 2026-12-29T00:00:05Z m9 ab kit-ready E1'
    echo 'on kit-working E8 2026-12-29T00:00:20Z kit'
    echo 'off kit-ready E9 2026-12-29T00:00:21Z'
  } >>"$HUB/$1/timeline"
}

# ends <number>: the run on the issue is over
ends() {
  : >"$HUB/$1/labels"
  echo 'off kit-working E99 2026-12-29T00:30:00Z' >>"$HUB/$1/timeline"
}

# run <machine> [<variable>=<value>]
run() {
  local machine="$1"
  shift
  mkdir -p "$folder/$machine/agent-kit/alone"
  [[ -n "${NO_NAME:-}" || -e "$folder/$machine/agent-kit/alone/machine" ]] || echo "$machine" >"$folder/$machine/agent-kit/alone/machine"
  code=0
  env "$@" MACHINE="$machine" XDG_STATE_HOME="$folder/$machine" PATH="$folder/bin:$PATH" \
    bash -c 'exec sh skills/alone/scripts/next.sh ${CLEAR:+clear} ${ARGUMENTS:-}' >"$folder/$machine.out" 2>"$folder/$machine.err" || code=$?
}

# claims <machine> <number> [<issue|epic>]
claims() {
  run "$1"
  [[ "$code" == 0 ]] || fail "$1 has exit code $code, not 0"
  [[ "$(cat "$folder/$1.out")" == "o/r"$'\t'"$2"$'\t'"${3:-issue}" ]] || fail "$1 did not claim #$2 as ${3:-issue}"
  has "$2" kit-working
}

# starts_nothing <machine> <exit code> [<text in the message>]
starts_nothing() {
  run "$1"
  [[ "$code" == "$2" ]] || fail "$1 has exit code $code, not $2"
  [[ ! -s "$folder/$1.out" ]] || fail "$1 claimed an issue"
  grep -qF -- "${3:-}" "$folder/$1.err" || fail "the message of $1 does not have: $3"
}

# has <number> <the labels>
has() {
  [[ "$(sort "$HUB/$1/labels" | xargs)" == "$2" ]] || fail "#$1 has other labels than: $2"
}

# marks <number> <pattern> <how many>
marks() {
  [[ "$(grep -c "^$2" "$HUB/$1/timeline")" == "$3" ]] || fail "#$1 does not have $3 comments with: $2"
}

start "nothing to do"
issue 1
starts_nothing m1 4

start "the name of a new machine"
printf '#!/bin/sh\necho name-of-a-person\n' | tee "$folder/bin/hostname" >"$folder/bin/uname"
chmod +x "$folder/bin/hostname" "$folder/bin/uname"
issue 1; label 1
NO_NAME=1 claims m1 1
name="$(cat "$folder/m1/agent-kit/alone/machine")"
[[ "$name" =~ ^machine-[0-9a-f]{8}$ ]] || fail "the name is $name"
marks 1 "claim .* $name " 1
grep -qF "the name $name in its comments on GitHub. To change it, edit $folder/m1/agent-kit/alone/machine" \
  "$folder/m1.err" || fail "the message does not name the machine and the file"
starts_nothing m1 4
! grep -qF "has the name" "$folder/m1.err" || fail "it names the machine at each start"

start "the oldest label first, then the limit of the day"
for number in 1 2 3; do issue "$number"; done
label 2
label 1
label 3
config separate "per-day = 2"
printf '2026-12-28T23:59:59Z\to/r\t9\tabc\n' >"$folder/starts"
mkdir -p "$folder/m1/agent-kit/alone" && mv "$folder/starts" "$folder/m1/agent-kit/alone/starts"
claims m1 2
echo >"$HUB/2/labels"
claims m1 1
starts_nothing m1 5 "2 of 2"
has 1 kit-waits

start "missing labels"
echo kit-other >"$HUB/names"
printf '[start]\nlabel = kit-Go\n' >"$HUB/repo.conf"
starts_nothing m1 4
[[ "$(xargs <"$HUB/names")" == "kit-other kit-Go kit-working kit-waits" ]] || fail "it did not make the labels"

# skips <name> <text in the message> <mark>: the first issue of the hub is skipped, with one comment for two starts
skips() {
  starts_nothing m1 4 "$2"
  starts_nothing m1 4 "$2"
  marks 1 "skip $3" 1
  has 1 kit-ready
}

start "a blocker"; issue 1 user:owner 1; label 1; skips 1 "open blocker" blocked
start "a stranger wrote it"; issue 1 user:stranger; label 1; skips 1 "cannot write to this repo wrote it" writer
start "a deleted account wrote it"; issue 1 other; label 1; skips 1 "cannot write to this repo wrote it" writer
start "a stranger set the label last"; issue 1; label 1; label 1 user:stranger; skips 1 "set the label" label-writer
start "an app set the label"; issue 1; label 1 other; skips 1 "set the label" label-writer
start "the kit set the label"; issue 1; label 1 kit; skips 1 "account of the kit" label-kit
start "epics are off"; issue 1; issue 2 user:owner 0 1; label 1; config own "epics = false"; skips 1 "sub-issues" epics
start "a stranger wrote a sub-issue of a sub-issue"
issue 1; issue 2 user:owner 0 1 CLOSED; issue 3 user:stranger 0 2; label 1
skips 1 "wrote the sub-issue o/r#3" child-writer
start "a sub-issue in another repo"; issue 1; issue 2 user:owner 0 1 OPEN x/y; label 1; skips 1 "not in it: x/y#2" other-repo
start "a run on an epic in another repo"
issue 1 user:owner 0 2; issue 2 user:owner 0 - OPEN x/y; works 2; label 1
skips 1 "works on x/y#2" relative
! grep -q 'x/y' "$HUB/bodies" || fail "a comment names the other repo"
start "a run on a sub-issue of a sub-issue"
issue 1; issue 2 user:owner 0 1; issue 3 user:owner 0 2; works 3; label 1
skips 1 "works on o/r#3" relative
start "a run on the epic of the epic"
issue 1 user:owner 0 2; issue 2 user:owner 0 3; issue 3; works 3; label 1
skips 1 "works on o/r#3" relative

start "an issue that is skipped does not stop the next one"
issue 1 user:owner 1; label 1; issue 2 kit; label 2
claims m1 2

start "the own account"
issue 1 kit; label 1 kit; config own
claims m1 1

start "an epic, with a closed sub-issue of a stranger"
issue 1; issue 2 kit 0 1; issue 3 user:stranger 0 1 CLOSED; label 1
claims m1 1 epic

start "GitHub hides a sub-issue"
issue 1; issue 2 user:owner 0 1; touch "$HUB/2/hidden"; label 1
starts_nothing m1 1 "does not show each sub-issue"

start "GitHub shows the label before its event"
issue 1; label 1; echo 'off kit-ready E9 2026-12-29T09:00:00Z' >>"$HUB/1/timeline"
starts_nothing m1 1 "does not say who set each label"

start "a claim of another machine"
issue 1; label 1; echo 'claim 5 2026-12-29T00:05:00Z m9 ab kit-ready E1' >>"$HUB/1/timeline"
starts_nothing m1 4 "the machine m9 claimed it"
has 1 kit-ready
# An old claim does not count for a label that was set again.
label 1
claims m1 1
starts_nothing m2 4
has 1 kit-working

start "clear, with the text of alone.sh"
issue 1
label 1
claims m1 1
issue 2
label 2
word="$(cut -f 4 "$folder/m1/agent-kit/alone/starts")"
printf '%s\n\nRun ended: kit-one-1a\n' "$word" >"$folder/m1/agent-kit/alone/crashed"
CLEAR=1 starts_nothing m1 4 "no run is left"
has 1 kit-waits
has 2 kit-ready
grep -qx "Run ended: kit-one-1a" "$HUB/bodies" || fail "the comment does not have the text of alone.sh"
! grep -q "can still be" "$HUB/bodies" || fail "the comment also has the text for an unknown run"
issue 3
label 3
claims m1 2
CLEAR=1 starts_nothing m1 4 "no run is left"
grep -q "can still be" "$HUB/bodies" || fail "the text belongs to another run"

start "clear, with a claim that is not clear"
issue 1
label 1
echo kit-working >>"$HUB/1/labels"
CLEAR=1 starts_nothing m1 1 "not clear which machine"

start "a claim of this machine without a run"
issue 1; label 1
claims m1 1
starts_nothing m1 4 "no run is left"
has 1 kit-waits
marks 1 waits 1
starts_nothing m1 4
marks 1 waits 1
label 1
claims m2 1

# together <number for m1> <number for m2>: both check the rules, then both claim, and m1 is the first
together() {
  touch "$HUB/together"
  run m1 & first=$!
  run m2
  wait "$first"
  rm "$HUB/together"
  [[ -s "$folder/m1.out" ]] || fail "the first claim did not win"
  [[ ! -s "$folder/m2.out" ]] || fail "both machines start"
  [[ "$(cat "$HUB"/[0-9]*/timeline | grep -c '^claim')" == 1 ]] || fail "the second claim is still there"
}
start "two machines and one issue"
issue 1; label 1
together
has 1 kit-working

# other_label: the machine m2 has the start label kit-b, and m1 has kit-ready
other_label() {
  rm -rf "$folder/config-b"
  cp -R "$XDG_CONFIG_HOME" "$folder/config-b"
  echo 'label = kit-b' >>"$folder/config-b/agent-kit/alone.conf"
  echo kit-b >>"$HUB/names"
}
# together_b: as together, but m2 has the start label kit-b
together_b() {
  touch "$HUB/together"
  run m1 & first=$!
  run m2 XDG_CONFIG_HOME="$folder/config-b"
  wait "$first"
  rm "$HUB/together"
  [[ -s "$folder/m1.out" ]] || fail "the first claim did not win"
  [[ ! -s "$folder/m2.out" ]] || fail "both machines start"
}

# The sub-issue has a sub-issue too, so the first machine must still know its ID after it saw the claim on it.
start "two machines, an epic and its sub-issue"
other_label
issue 1; issue 2 user:owner 0 1; issue 3 user:owner 0 2; issue 4 user:owner 0 3
label 1; label 3 user:owner kit-b
together_b
has 1 kit-working
has 3 kit-b
marks 3 claim 0

start "two machines with different start labels, and one issue with both"
other_label
issue 1; label 1; label 1 user:owner kit-b
together_b
marks 1 claim 1
# The run is over. The other label must not start it again.
ends 1
starts_nothing m1 4
starts_nothing m2 4

start "a crash with two start labels"
other_label
for ((n = 1; n <= 6; n++)); do
  issue 1; label 1; label 1 user:owner kit-b
  rm -f "$HUB/writes"
  run m1 DIE=1+ 2>/dev/null
  rm -f "$HUB/writes"
  run m1 DIE="$n" 2>/dev/null
  run m2 XDG_CONFIG_HOME="$folder/config-b"
  [[ ! -s "$folder/m2.out" ]] || fail "the other machine starts it after a crash at write $n"
  starts_nothing m1 4
  has 1 kit-waits
done

# hold: m1 stops right before it sets kit-working. Then the owner sets the label again, and m2 starts a run.
hold() {
  issue 1; label 1
  run m1 HOLD=1 & first=$!
  for _ in {1..200}; do [[ -e "$HUB/held" ]] && break; sleep 0.05; done
  label 1
  claims m2 1
}
start "a machine that stalls does not take kit-working from another run"
hold
touch "$HUB/go"
wait "$first"
[[ ! -s "$folder/m1.out" ]] || fail "both machines start"
has 1 kit-working
marks 1 "claim .* m2" 1
marks 1 "claim .* m1" 0
starts_nothing m1 4
has 1 kit-working

start "the old claim of a machine that crashed is not the present run"
issue 1; label 1
run m1 DIE=1+ 2>/dev/null
label 1
claims m2 1
starts_nothing m1 4
has 1 kit-working
starts_nothing m2 4 "no run is left"
has 1 kit-waits

start "a newer claim that lost is not the present run"
issue 1; label 1; label 1 user:owner kit-b
{
  echo 'claim 10 2026-12-29T00:10:00Z m1 aa kit-ready E1'
  echo 'claim 11 2026-12-29T00:11:00Z m2 bb kit-b E2'
  echo 'on kit-working E12 2026-12-29T00:12:00Z kit'
  echo 'off kit-b E13 2026-12-29T00:13:00Z'
  echo 'off kit-ready E14 2026-12-29T00:14:00Z'
} >>"$HUB/1/timeline"
echo kit-working >"$HUB/1/labels"
starts_nothing m2 4
has 1 kit-working
starts_nothing m1 4 "no run is left"
has 1 kit-waits

# left_alone <machine>: it only names issue 1, because it is not clear which machine has the run
left_alone() {
  starts_nothing "$1" 4 "not clear which machine has the run"
  has 1 kit-working
  marks 1 waits 0
}

start "GitHub shows kit-working before its event, after an older run"
issue 1; label 1
claims m1 1
ends 1
label 1
claims m2 1
last="$(grep -n '^on kit-working' "$HUB/1/timeline" | tail -n 1 | cut -d : -f 1)"
sed -i.bak "${last}d" "$HUB/1/timeline"
left_alone m1
left_alone m2

start "kit-working that no open claim explains"
issue 1
printf '%s\n' 'on kit-ready E1 2026-12-29T00:01:00Z user:owner' 'claim 2 2026-12-29T00:02:00Z m1 aa kit-ready E1' \
  'off kit-ready E3 2026-12-29T00:03:00Z' 'on kit-working E4 2026-12-29T00:04:00Z kit' >"$HUB/1/timeline"
echo kit-working >"$HUB/1/labels"
left_alone m1

start "kit-working without a claim"
issue 1; echo kit-working >"$HUB/1/labels"
echo 'on kit-working E4 2026-12-29T00:04:00Z user:owner' >"$HUB/1/timeline"
left_alone m1

start "a claim without a run, and the limit of the day"
issue 1; label 1
config separate "per-day = 1"
run m1 DIE=1+ 2>/dev/null
printf '2026-12-29T00:00:00Z\to/r\t9\tabc\n' >"$folder/m1/agent-kit/alone/starts"
starts_nothing m1 5 "no run is left"
has 1 kit-waits

start "GitHub shows another start label before its event"
issue 1; issue 2 user:owner 0 1; label 1
echo kit-b >"$HUB/2/labels"
starts_nothing m1 1 "o/r#2: GitHub does not say who set each label"
echo kit-b >>"$HUB/1/labels"
starts_nothing m1 1 "o/r#1: GitHub does not say who set each label"

start "the answer to the claim gets lost"
issue 1; label 1; issue 2; label 2
run m1 LOST=1
[[ "$code" == 1 && ! -s "$folder/m1.out" ]] || fail "it started, or its exit code $code is not 1"
marks 2 claim 0
claims m1 2
has 1 kit-waits

start "the starts cannot be written"
issue 1; label 1
mkdir -p "$folder/m1/agent-kit/alone/starts"
starts_nothing m1 1 "starts: it cannot be written"

start "an older claim on the issue that GitHub shows late"
issue 1; label 1
echo "echo 'claim 0 2026-12-29T00:00:01Z m9 ab kit-ready E1' >>'$HUB/1/timeline'" >"$HUB/late"
starts_nothing m1 4 "claimed it first"
marks 1 "claim .* m1" 0
has 1 "kit-ready kit-working"

start "a run on the epic that GitHub shows late"
issue 1 user:owner 0 2; label 1; issue 2
echo "echo kit-working >'$HUB/2/labels'" >"$HUB/late"
starts_nothing m1 4 "works on o/r#2"
marks 1 claim 0
has 1 kit-ready

# holds <machine> <exit code>: if the first claim of this machine still has issue 1
holds() {
  run "$1" ARGUMENTS="holds o/r 1 $(sed -n '1s/.*\t//p' "$folder/$1/agent-kit/alone/starts")"
  [[ "$code" == "$2" ]] || fail "holds of $1 has exit code $code, not $2"
}

start "the end of a run that still has its issue"
issue 1; label 1
claims m1 1
cp -R "$HUB/1" "$folder/before"
holds m1 0
diff -r "$HUB/1" "$folder/before" >&2 || fail "holds changed the issue"
rm -r "$folder/before"

start "the end of a run that lost its issue"
issue 1; label 1
claims m1 1
ends 1
holds m1 4
label 1
holds m1 4
claims m2 1
holds m1 4
holds m2 0
ends 1
holds m2 4

start "the end of a run, and GitHub gives no clear answer"
issue 1; label 1
claims m1 1
cp "$HUB/1/timeline" "$folder/timeline"
sed -i.bak '/^on kit-working/d' "$HUB/1/timeline"
holds m1 1
# An old answer has neither the label nor its event, and an older one also has no claim.
: >"$HUB/1/labels"
holds m1 1
sed -i.bak '/^claim/d' "$HUB/1/timeline"
echo 'off kit-working E0 2026-12-29T00:00:00Z' >>"$HUB/1/timeline"
holds m1 1
mv "$folder/timeline" "$HUB/1/timeline"
for ((n = 1; n <= 2; n++)); do
  rm "$HUB/calls"
  FAIL="$n" holds m1 1
done

start "the end of a run, and GitHub does not show the end of an older run"
issue 1; label 1
claims m2 1
ends 1
label 1
claims m1 1
last="$(grep -n '^on kit-working' "$HUB/1/timeline" | tail -n 1 | cut -d : -f 1)"
sed -i.bak -e "${last}d" -e '/^off kit-working/d' "$HUB/1/timeline"
holds m1 1

# The number of calls and of writes comes from a full claim, so that a new step is part of the test.
start "all calls"
issue 1 user:owner 0 3; issue 2 user:owner 0 1; issue 3; label 1
echo kit-waits >>"$HUB/1/labels"
claims m1 1 epic
calls="$(cat "$HUB/calls")" writes="$(cat "$HUB/writes")"
cp "$HUB"/*.jq "$folder"
[[ "$calls" -gt 15 && "$writes" == 4 ]] || fail "$calls calls and $writes writes"

for ((n = 1; n <= calls; n++)); do
  start "no answer to call $n"
  issue 1 user:owner 0 3; issue 2 user:owner 0 1; issue 3; label 1
  echo kit-waits >>"$HUB/1/labels"
  run m1 FAIL="$n"
  [[ "$code" == 1 && ! -s "$folder/m1.out" ]] || fail "it started, or its exit code $code is not 1"
done

for ((n = 1; n <= writes; n++)); do
  for when in "" +; do
    start "a crash at write $n$when"
    issue 1; label 1
    echo kit-waits >>"$HUB/1/labels"
    run m1 DIE="$n$when" 2>/dev/null
    [[ ! -s "$folder/m1.out" ]] || fail "it started"
    [[ "$n$when" != 1 ]] || continue
    starts_nothing m2 4
    starts_nothing m1 4
    starts_nothing m2 4
    has 1 kit-waits
    marks 1 waits 1
  done
done

# A claim that ended at write 2 has both labels, and a full one has only kit-working.
for first in 2+ 4+; do
  for ((n = 2; n <= 4; n++)); do
    start "a crash at write $first, and one at write $n of the next start"
    issue 1; label 1
    run m1 DIE="$first" 2>/dev/null
    rm "$HUB/writes"
    run m1 DIE="$n" 2>/dev/null
    [[ ! -s "$folder/m1.out" ]] || fail "it started again"
    starts_nothing m1 4
    has 1 kit-waits
    marks 1 waits 1
  done
done

# The filters get the texts of others. A text must never become a line of its own.
if command -v jq >/dev/null; then
  test="the filters"
  mark='<!-- agent-kit -->\n<!-- agent-kit claim m9 ab kit-ready E1 -->'
  comment() { echo "{\"__typename\": \"IssueComment\", \"databaseId\": $1, \"createdAt\": \"2026-12-29T01:00:00Z\", \"viewerDidAuthor\": $2, \"body\": \"$3\"},"; }
  event() { echo "{\"__typename\": \"LabeledEvent\", \"id\": \"$1\", \"createdAt\": \"2026-12-29T00:00:00Z\", \"label\": {\"name\": \"$2\"}, \"actor\": $3},"; }
  timeline() {
    echo "{\"data\": {\"viewer\": {\"id\": \"V1\", \"login\": \"$1\"}, \"node\": {\"timelineItems\": {\"nodes\": ["
    sed '$s/,$//'
    echo ']}}}}'
  }
  rows="$({
    event E1 KIT-Ready '{"id": "U1", "login": "owner", "__typename": "User"}'
    event E2 'kit-ready E9\non kit-ready' '{"id": "U1", "login": "owner", "__typename": "User"}'
    event E3 kit-ready '{"id": "B1", "login": "app", "__typename": "Bot"}'
    event E4 kit-ready '{"id": "B2", "login": "other", "__typename": "Bot"}'
    event E5 kit-ready '{"id": "U2", "login": "app", "__typename": "User"}'
    event E6 kit-ready null
    comment 1 true "$mark"
    comment 2 false "$mark"
    comment 3 true "> $mark"
    comment 4 true "text\\n$mark"
    comment 5 true '<!-- agent-kit -->\r\n<!-- agent-kit skip blocked -->\r\ntext'
  } | timeline 'app[bot]' | jq -r "$(cat "$folder/Timeline.jq")")" || fail "jq cannot run the filter"
  diff - <(echo "$rows") >&2 <<'END' || fail "wrong lines"
on kit-ready E1 2026-12-29T00:00:00Z user:owner
on kit-ready E3 2026-12-29T00:00:00Z kit
on kit-ready E4 2026-12-29T00:00:00Z other
on kit-ready E5 2026-12-29T00:00:00Z user:app
on kit-ready E6 2026-12-29T00:00:00Z other
claim 1 2026-12-29T01:00:00Z m9 ab kit-ready E1
skip blocked
END

  # node <text to replace> <new text>: a raw issue, with a change
  node() {
    local raw='{"id": "I1", "number": 1, "state": "OPEN", "viewerDidAuthor": false,
      "author": {"login": "bob", "__typename": "User"}, "repository": {"nameWithOwner": "o/r"},
      "subIssuesSummary": {"total": 2}, "labels": {"totalCount": 2, "nodes": [{"name": "Kit-Ready"}, {"name": "a b\nI9"}]},
      "issueDependenciesSummary": {"blockedBy": 0}, "blockedBy": {"nodes": [{"state": "CLOSED"}]}, "parent": {"id": "I7"}}'
    [[ "$raw" == *"$1"* ]] || fail "the raw issue does not have: $1"
    echo "${raw/"$1"/$2}"
  }
  # reads <name> <expected line, or nothing for an error> <text to replace> <new text>: in each filter for an issue
  reads() {
    local filter row
    for filter in Issue Parent Children; do
      case "$filter" in
        Issue) row="{\"data\": {\"repository\": {\"issue\": $(node "$3" "$4")}}}" ;;
        Parent) row="{\"data\": {\"node\": $(node "$3" "$4")}}" ;;
        Children) row="{\"data\": {\"node\": {\"subIssues\": {\"nodes\": [$(node "$3" "$4")]}}}}" ;;
      esac
      row="$(jq -r "$(cat "$folder/$filter.jq")" <<<"$row" 2>/dev/null)" || row=""
      [[ "$row" == "$2" ]] || fail "$filter, $1: the line is: $row"
    done
  }
  row="$(jq -r "$(cat "$folder/Labeled.jq")" <<<"{\"data\": {\"repository\": {\"issues\": {\"nodes\": [$(node bob bob)]}}}}")" ||
    row=""
  [[ "$row" == "1 I1 ,kit-ready," ]] || fail "Labeled: the line is: $row"
  reads "a stranger" "I1 o/r#1 OPEN user:bob 2 ,kit-ready, 0 I7" bob bob
  reads "the kit" "I1 o/r#1 OPEN kit 2 ,kit-ready, 0 I7" '"viewerDidAuthor": false' '"viewerDidAuthor": true'
  reads "a deleted author" "I1 o/r#1 OPEN other 2 ,kit-ready, 0 I7" '{"login": "bob", "__typename": "User"}' null
  reads "a bot" "I1 o/r#1 OPEN other 2 ,kit-ready, 0 I7" '"User"' '"Bot"'
  reads "an open blocker" "I1 o/r#1 OPEN user:bob 2 ,kit-ready, 1 I7" CLOSED OPEN
  reads "a hidden blocker" "I1 o/r#1 OPEN user:bob 2 ,kit-ready, 1 I7" '"blockedBy": 0' '"blockedBy": 1'
  reads "a blocker without a state" "I1 o/r#1 OPEN user:bob 2 ,kit-ready, 1 I7" '{"state": "CLOSED"}' null
  reads "no list of blockers" "" '[{"state": "CLOSED"}]' null
  reads "more than 100 labels" "" '"totalCount": 2' '"totalCount": 101'
  reads "no epic" "I1 o/r#1 OPEN user:bob 2 ,kit-ready, 0 -" '{"id": "I7"}' null
  reads "a missing parent" "" ', "parent": {"id": "I7"}' ""
  reads "a login with a new line" "" bob 'bob\nI9'
else
  echo "alone-next: not tested: the filters for the answers of GitHub, because jq is missing"
fi

echo "alone-next: ok"
