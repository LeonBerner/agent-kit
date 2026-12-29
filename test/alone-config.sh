#!/usr/bin/env bash
# Checks which settings skills/alone/scripts/config.sh prints for a global file and the file of a repo, and what it
# refuses. A fake gh command stands in for GitHub.
set -euo pipefail

cd "$(dirname "$0")/.."

folder="$(mktemp -d)"
trap 'rm -rf "$folder"' EXIT
mkdir -p "$folder/bin" "$folder/config/agent-kit"
global="$folder/config/agent-kit/alone.conf"

# GITHUB is the answer of GitHub: "file", "no file", "no access" or "no network".
cat >"$folder/bin/gh" <<'EOF2'
#!/bin/sh
echo "$2" >>"$FOLDER/calls"
not_found() { echo '{"message":"Not Found","status":"404"}'; echo 'gh: Not Found (HTTP 404)' >&2; exit 1; }
[ "$GITHUB" != "no network" ] || { echo 'error connecting to api.github.com' >&2; exit 1; }
case "$1 $2" in
  "api repos/o/r/contents/.kit/alone.conf") [ "$GITHUB" = file ] || not_found; cat "$FOLDER/repo.conf" ;;
  "api repos/o/r/commits/HEAD") [ "$GITHUB" != "no access" ] || not_found; echo '{}' ;;
  *) echo "the fake gh does not know: $*" >&2; exit 9 ;;
esac
EOF2
chmod +x "$folder/bin/gh"

run() {
  code=0
  FOLDER="$folder" GITHUB="$github" XDG_CONFIG_HOME="$folder/config" PATH="$folder/bin:$PATH" \
    sh skills/alone/scripts/config.sh "$@" >"$folder/out" 2>"$folder/err" || code=$?
}

fail() {
  echo "alone-config: $1" >&2
  cat "$folder/out" "$folder/err" >&2
  exit 1
}

# prints <name> <expected lines, with a space for each tab> [<repo>]
prints() {
  run ${3:+"$3"}
  [[ "$code" == 0 && ! -s "$folder/err" ]] || fail "$1: exit code $code, not 0 without a message"
  diff <(printf '%s\n' "$2" | tr ' ' '\t') "$folder/out" >&2 || fail "$1: wrong settings"
}

# refuses <name> <expected exit code> <text in the message> [<argument>...]
refuses() {
  local name="$1" expected="$2" text="$3"
  shift 3
  run "$@"
  [[ "$code" == "$expected" ]] || fail "$name: exit code $code, not $expected"
  [[ ! -s "$folder/out" ]] || fail "$name: a caller could use the settings"
  grep -qF -- "$text" "$folder/err" || fail "$name: the message does not have: $text"
  ! LC_ALL=C grep -q $'[\001-\010\013-\037\177]' "$folder/err" || fail "$name: a control character in the message"
}

needed=$'[machine]\naccount = separate\n[start]\nrepo = o/r\n'

# wrong <name> <text in the message> <lines of the global file>
wrong() {
  printf '%s\n' "$3" >"$global"
  refuses "global, $1" 3 "$global: $2"
}

# wrong_repo <name> <text in the message> <lines of the file of the repo>
wrong_repo() {
  printf '%s\n' "$3" >"$folder/repo.conf"
  refuses "repo, $1" 3 "o/r .kit/alone.conf: $2" o/r
}

github="no network"
refuses "no global file" 3 "$global: it is missing"
refuses "a wrong repo" 2 "owner/name" "o/r/../../x"
refuses "an option" 2 "owner/name" --help

cp skills/alone/example.conf "$global"
refuses "the example as it is" 3 "machine.account: it is missing"
sed 's/^;//' skills/alone/example.conf >"$global"
prints "each setting of the example" 'machine.account separate global
start.repo owner/name global
start.unprotected-repo owner/name global
start.label kit-ready global
start.epics true global
start.per-day 3 global
start.hours 6 global
always-ask.path billing/ global
always-ask.path docs/a#b.md global
always-ask.path docs/\[draft\].md global'

defaults='machine.account separate global
start.repo o/r global
start.label kit-ready default
start.epics true default
start.per-day 3 default
start.hours 6 default'
printf '%s' "$needed" >"$global"
prints "the defaults" "$defaults"
mkdir "$folder/home"
echo '[wrong' >"$folder/home/.gitconfig"
HOME="$folder/home" prints "a wrong line in the settings of git" "$defaults"
printf '%s[always-ask]\npath = /a/.b/..c/\n' "$needed" >"$global"
prints "a pattern with slashes at both ends, and names with dots" "$defaults"$'\nalways-ask.path /a/.b/..c/ global'
[[ ! -e "$folder/calls" ]] || fail "it asked GitHub without a repo, or with a wrong argument"

wrong "a wrong line" "line 5: " "${needed}[start"
wrong "an unknown key" "start.hour: unknown key" "${needed}hour = 3"
wrong "no account" "machine.account: it is missing" $'[start]\nrepo = o/r'
wrong "no repo" "start.repo: it is missing" $'[machine]\naccount = own'
wrong "an unknown account" "machine.account: it must be" "${needed}[machine]"$'\naccount = other'
wrong "a label without kit-" "start.label: it must begin with kit-" "${needed}label = ready"
# shellcheck disable=SC2016
wrong "a label that a shell runs" "start.label: it must begin with kit-" "${needed}"'label = "kit-$(id)"'
wrong "a label of a run" "start.label: the kit uses" "${needed}label = kit-Waits"
wrong "a repo that is an option" "start.repo: it must be owner/name" "${needed}repo = --x/y"
wrong "no hours" "start.hours: it must be" "${needed}hours = 0"
wrong "too many hours" "start.hours: it must be" "${needed}hours = 25"
wrong "a limit with a letter" "start.per-day: it must be" "${needed}per-day = 3k"
wrong "a key without a value" "start.epics: it has no value" "${needed}epics"
wrong "a key that is there twice" "start.hours: it is there twice" "${needed}hours = 3"$'\nhours = 4'
printf '%shours = 1\0002\n' "$needed" >"$global"
refuses "a value that git cuts off" 3 "$global: it has a control character"
for pattern in ./billing/ ../x a/./b a//b / // /./; do
  wrong "the pattern $pattern" "always-ask.path: a pattern cannot" "${needed}[always-ask]"$'\n'"path = $pattern"
done

printf '%s' "$needed" >"$global"
github="no file"
prints "a repo without a file" "$defaults" o/r
github="no access"
refuses "a repo that the account cannot read" 1 "GitHub does not say" o/r
github="no network"
refuses "no network" 1 "error connecting" o/r

github="file"
cat >"$global" <<'EOF2'
[machine]
account = own
[start]
repo = o/r
label = kit-go
hours = 10
[always-ask]
path = a/
path = both/
EOF2
printf '[START]\nLabel = kit-now\nhours = 9\nepics = false\n[always-ask]\npath = both/\npath = b/\n' >"$folder/repo.conf"
prints "a stricter repo" 'machine.account own global
start.repo o/r global
start.label kit-now repo
start.epics false repo
start.per-day 3 default
start.hours 9 repo
always-ask.path a/ global
always-ask.path both/ global
always-ask.path b/ repo' o/r

printf '%shours = 5\nepics = false\n' "$needed" >"$global"
printf '[start]\nhours = 20\nepics = true\n' >"$folder/repo.conf"
prints "a repo that asks for more" 'machine.account separate global
start.repo o/r global
start.label kit-ready default
start.epics false global
start.per-day 3 default
start.hours 5 global' o/r

printf '%s' "$needed" >"$global"
wrong_repo "a wrong line" "line 1: " "[start"
wrong_repo "a key of the global file" "start.per-day: only the global file" $'[start]\nper-day = 0'
wrong_repo "a repo that takes its protection away" "start.unprotected-repo: only the global file" $'[start]\nunprotected-repo = o/r'
wrong_repo "an include" "include.path: unknown key" "[include]"$'\n'"path = $global"
wrong_repo "a tab in a value" "always-ask.path: it has a control character" $'[always-ask]\npath = "a\\tglobal"'
wrong_repo "a new line in a value" "always-ask.path: it has a control character" $'[always-ask]\npath = "a\\nstart.hours"'
wrong_repo "a control character of Unicode" "always-ask.path: it has a control character" $'[always-ask]\npath = a\302\233b'
wrong_repo "a control character in a key" "start.a?b.x: unknown key" $'[start "a\302\233b"]\nx = 1'
wrong_repo "a pattern that takes paths away" "always-ask.path: a pattern with !" $'[always-ask]\npath = !*'
wrong_repo "a pattern that is a comment" "always-ask.path: a pattern with #" $'[always-ask]\npath = "#a"'
wrong_repo "a pattern that never matches" "always-ask.path: a pattern cannot end" $'[always-ask]\npath = a\\\\'

echo "alone-config: ok"
