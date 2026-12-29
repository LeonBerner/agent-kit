#!/usr/bin/env bash
# Checks what "alone.sh run" gives to Claude Code, when it refuses to start, and what each end leaves on GitHub and on
# the machine. Fake commands stand in for gh and claude, and a local repo stands in for GitHub. next.sh and review.sh
# have their own tests, so short scripts replace them in a copy of the kit.
# shellcheck disable=SC2016 # The backticks belong to Markdown, and the variables to the fake claude.
set -euo pipefail

cd "$(dirname "$0")/.."

folder="$(cd "$(mktemp -d)" && pwd -P)"
other=""
trap '[ -z "$other" ] || kill "$other"; rm -rf "$folder"' EXIT
kit="$folder/kit"
mkdir -p "$folder"/{bin,tmp,config/agent-kit} "$kit/skills"
cp -R skills/{alone,cleanup} "$kit/skills/"

export FOLDER="$folder" HUB="$folder/hub" TMPDIR="$folder/tmp" XDG_CONFIG_HOME="$folder/config" XDG_STATE_HOME="$folder/state"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=a GIT_AUTHOR_EMAIL=a@example.invalid
export GIT_COMMITTER_NAME=a GIT_COMMITTER_EMAIL=a@example.invalid DOCKER_HOST=unix:///nonexistent
state="$folder/state/agent-kit/alone"
real_git="$(command -v git)"
real_date="$(command -v date)"

# The issue is a folder of files: comments, labels, and writes with each change of GitHub in its order.
cat >"$folder/bin/gh" <<'END'
#!/usr/bin/env bash
case "$*" in
  *contents/.kit/alone.conf*) cat "$HUB/repo.conf" ;;
  "api repos/o/r --jq .default_branch") echo main ;;
  *rules/branches/main*) [ ! -e "$HUB/rules-error" ] || { cat "$HUB/rules-error" >&2; exit 1; }; cat "$HUB/rules" ;;
  *"repos/o/r/pulls?state=open"*) cat "$HUB/pulls" ;;
  *"query Comments"*)
    # The filter of the script is in the last argument. Here, only its two words are important.
    for last; do :; done
    [[ "$last" == *"claim [^ ]+ abc123 "* ]] || exit 9
    cat "$HUB/comments" ;;
  *issues/7/comments*)
    for last; do :; done
    [ "$#" = 4 ] && cat "${4#body=@}" >"$HUB/comment"
    echo comment >>"$HUB/writes" ;;
  *issues/7/labels\ -f\ *) [ ! -e "$HUB/down" ] || exit 1; echo "add ${4#*=}" >>"$HUB/writes" ;;
  *"-X DELETE repos/o/r/issues/7/labels/"*) echo "remove ${4##*/}" >>"$HUB/writes" ;;
  *) echo "the fake gh does not know: $*" >&2; exit 9 ;;
esac
END
cat >"$folder/bin/git" <<END
#!/usr/bin/env bash
exec "$real_git" "\${@/#https:\/\/github.com\/o\/r.git/file://$folder/origin}"
END
# After the file late is there, the limit is over.
cat >"$folder/bin/date" <<END
#!/bin/sh
if [ "\$*" = +%s ] && [ -e "$folder/late" ]; then echo 9999999999; else exec "$real_date" "\$@"; fi
END
cat >"$folder/bin/claude" <<'END'
#!/usr/bin/env bash
if [ "$1 $2" = "auth status" ]; then [ -n "$USER" ] && [ ! -e "$FOLDER/no-login" ]; exit; fi
printf '%s\n' "$@" >"$FOLDER/arguments"
echo "$CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS" >"$FOLDER/ceiling"
while [ $# != 0 ]; do
  [ "$1" != --append-system-prompt-file ] || cp "$2" "$FOLDER/system"
  shift
done
echo '{"type":"system","subtype":"hook_response","output":"{\"subtype\":\"init\"}"}'
echo '{"type":"system","subtype":"init","plugins":[{"permissionMode":"x"}],"permissionMode":"'"${MODE:-auto}"'"}'
ends() { echo '{"permission_denials":[],"is_error":false,"subtype":"success","type":"result","result":"The \"report\" C:\\new\n\n'"$1"'"}'; }
says() { echo "$1" >>"$HUB/comments"; }
# effort <ID> <project>: what "effort.sh begin" writes, which also measures the caches of this machine
effort() { printf 'id\t%s\nstatus\trunning\nproject\t%s\n' "$1" "$2" >"$XDG_STATE_HOME/agent-kit/$1"; }
# work <branch>: a commit on a new branch
work() { git switch -q -c "$1" main && git commit -q --allow-empty -m "$1"; }
# hang: the session and a program below it do not end
hang() { sleep 300 & echo "$$ $!" >"$FOLDER/hang"; touch "$FOLDER/$1"; wait; }
. "$FOLDER/session"
END
cat >"$kit/skills/alone/scripts/next.sh" <<'END'
echo called >>"$HUB/next"
[ ! -e "$FOLDER/slow" ] || sleep 1
[ "$NEXT" = 0 ] || exit "$NEXT"
echo machine-1 >"$XDG_STATE_HOME/agent-kit/alone/machine"
printf '2026-12-29T00:00:00Z\to/r\t7\tabc123\n' >>"$XDG_STATE_HOME/agent-kit/alone/starts"
printf 'o/r\t7\tissue\n'
END
cat >"$kit/skills/alone/scripts/review.sh" <<'END'
[ ! -e "$FOLDER/no-review" ] || exit 1
echo "review $1 $2" >>"$HUB/writes"
printf 'aaaa\tready\tlow\n'
END
chmod +x "$folder/bin/"*

git init -q -b main "$folder/work"
git -C "$folder/work" commit -q --allow-empty -m base
git clone -q --bare "$folder/work" "$folder/base"

fail() {
  echo "alone-run: $test: $1" >&2
  tail -n 30 "$folder/out" "$folder/err" "$HUB"/{writes,comment} "$state"/logs/* >&2 || true
  exit 1
}

# start <name>: a new GitHub and a new machine
start() {
  test="$1"
  rm -rf "$HUB" "$folder"/{origin,state,late,hang,no-login,no-review,slow,arguments}
  mkdir -p "$HUB"
  cp -R "$folder/base" "$folder/origin"
  echo claim >"$HUB/comments"
  : | tee "$HUB/repo.conf" "$HUB/rules" "$HUB/pulls" "$HUB/writes" "$HUB/next" "$folder/out" >"$folder/err"
  config own "unprotected-repo = O/R"
  session 'says end; ends "kit-alone: built"'
}

# config <account> [<more lines of [start]>]
config() {
  printf '[machine]\naccount = %s\n[start]\nrepo = o/r\n%s\n' "$1" "${2:-}" >"$XDG_CONFIG_HOME/agent-kit/alone.conf"
}

# session <commands>: what the fake claude does in the clone
session() {
  echo "$1" >"$folder/session"
}

# run <exit code> [<variable>=<value>...]
run() {
  local expected="$1"
  shift
  code=0
  env NEXT=0 PATH="$folder/bin:$PATH" "$@" sh "$kit/skills/alone/scripts/alone.sh" run >"$folder/out" 2>"$folder/err" ||
    code=$?
  [[ "$code" == "$expected" ]] || fail "exit code $code, not $expected"
  [[ -z "$(find "$folder/tmp" -mindepth 1 -maxdepth 1)" ]] || fail "it left temporary files behind"
}

# wrote <change of GitHub>...: these and no others, in this order
wrote() {
  [[ "$(cat "$HUB/writes")" == "$(printf '%s\n' "$@")" ]] || fail "it did not write: $*"
}

# comment <text>...
comment() {
  local text
  for text in "$@"; do
    grep -qF -- "$text" "$HUB/comment" || fail "the comment does not have: $text"
  done
  ! grep -qF -e "$folder" -e "The \"report\"" "$HUB/comment" || fail "the comment has a path or a text of the session"
}

# gone: the clone is not there. stays: it is.
gone() { [[ ! -e "$state/runs/abc123" ]] || fail "the clone is still there"; }
stays() { [[ -e "$state/runs/abc123/r/.git" ]] || fail "the clone is gone"; }

no_session() { [[ ! -e "$folder/arguments" ]] || fail "it started Claude Code"; }

# ended: the session that hangs and the program below it do not run any more
ended() {
  local program
  # shellcheck disable=SC2013
  for program in $(cat "$folder/hang"); do
    ! kill -0 "$program" 2>/dev/null || fail "a program of the session still runs"
  done
}

waits=("add kit-waits" "remove kit-working")

start "an epic is built"
session 'work feat/a; git push -q origin feat/a; git switch -q main
  git worktree add -q ../r-kit-x-1-b -b feat/b 2>/dev/null; git -C ../r-kit-x-1-b commit -q --allow-empty -m b
  git -C ../r-kit-x-1-b push -q origin feat/b
  git switch -q -c chore/x-combined; git merge -q --no-ff -m one feat/a; git merge -q --no-ff -m two feat/b; ends "kit-alone: question"; says end; ends "kit-alone: built"'
printf '1 feat/a\n2 feat/b\n3 feat/of-somebody\n4 main\n' >"$HUB/pulls"
run 0
wrote "review o/r 1" "review o/r 2" "remove kit-working"
[[ "$(cat "$folder/out")" == $'o/r\t7\tbuilt' ]] || fail "wrong output"
gone
[[ -s "$state/logs/abc123.jsonl" ]] || fail "there is no log"
[[ "$(sed -n 2p "$folder/arguments")" == "/kit:lead 7" && -z "$(sed -n 3p "$folder/arguments")" ]] || fail "wrong prompt"
grep -qx "You may comment on this issue, .* You may not merge, or push to the default branch\." "$folder/arguments" ||
  fail "the prompt does not have only the rights"
for argument in project auto none stream-json --verbose --strict-mcp-config --no-chrome "$kit"; do
  grep -qxF -- "$argument" "$folder/arguments" || fail "Claude Code does not get: $argument"
done
# A rule that is wrong or gone gives no error, so this names one of each kind.
sed '1,/^--disallowedTools$/d' "$folder/arguments" >"$folder/never"
for rule in ScheduleWakeup CronCreate "Bash(gh pr merge*)" "Bash(gh api */merge*)" "Bash(gh repo delete*)" \
  "Bash(gh -* gpg-key delete*)" "Bash(gh project item-delete*)" "Bash(gh repo archive*)" "Bash(gh api *DELETE*)" \
  "Bash(gh api *--method*delete*)" "Bash(gh api *refs/heads/main*)" "Bash(gh api *PUT*/contents/*)" \
  "Bash(git push * main*)" "Bash(git push *:main*)" "Bash(git push *refs/heads/main*)" "Bash(git push *--force*)" \
  "Bash(git -* push *refs/heads/main*)" "Bash(git -* push *--force*)" "Bash(git push *--all*)" "Bash(git -* push *--branches*)" "Bash(gh pr close * -d*)" \
  "Bash(gh repo * delete*)" "Bash(gh codespace delete*)" "Bash(git branch -f* main)" \
  "Bash(git branch -D* main *)" "Bash(git update-ref *refs/heads/main*)" "Read(//**/.env)" \
  "Read(//**/.env.[A-DF-Za-df-z0-9._~-]*)" "Read(//**/.env.example?*)"; do
  grep -qxF -- "$rule" "$folder/never" || fail "Claude Code does not get the rule: $rule"
done
! grep -vE '^(ScheduleWakeup|CronCreate|(Bash|Read)\(.*\))$' "$folder/never" || fail "a rule has a wrong form"
! grep -qF -e '.env.*' -e 'Read(//**/.env.example)' "$folder/never" || fail "a rule covers the example file"
grep -q '"KIT_ALLOW_MERGE":""' "$folder/arguments" || fail "a project can turn off the hook against a merge"
[[ "$(cat "$folder/ceiling")" == 21600000 ]] || fail "the agents have another limit than the run"
[[ "$(tail -n 2 "$folder/system")" == $'\n'"This run uses the owner's own account." ]] || fail "wrong end of the system prompt"
! grep -q "own account" "$folder/arguments" || fail "the prompt has a sentence that only the system prompt can have"

start "another account, label and limit"
config separate "unprotected-repo = o/r"
printf '[start]\nlabel = kit-go\nhours = 2\n' >"$HUB/repo.conf"
run 0 USER=
diff -q skills/alone/alone.md "$folder/system" >/dev/null || fail "the system prompt has more than alone.md"
grep -qF 'default branch. The start label is `kit-go`.' "$folder/arguments" || fail "the prompt does not name the label"
[[ "$(cat "$folder/ceiling")" == 7200000 ]] || fail "the limit of the repo does not count"

start "a question"
session 'says end; ends "kit-alone: question"'
run 0
wrote "${waits[@]}"
[[ "$(cat "$folder/out")" == $'o/r\t7\twaits' ]] || fail "wrong output"
gone

start "a question whose comment was refused"
session 'ends "kit-alone: question"'
run 0
wrote comment "${waits[@]}"
[[ "$(sed -n 1,2p "$HUB/comment")" == $'<!-- agent-kit -->\n<!-- agent-kit waits abc123 -->' ]] || fail "wrong marks"
comment "has a question" "logs/abc123.jsonl" "machine-1" 'set the label `kit-ready` again'

start "built, but the comment was refused"
session 'ends "kit-alone: built"'
run 0
wrote comment "remove kit-working"
comment "its last comment is not here"
! grep -q "agent-kit waits" "$HUB/comment" || fail "a finished issue has the mark of one that waits"

start "a failure with a comment"
session 'says end; ends "kit-alone: failed"'
run 1
wrote "${waits[@]}"

start "a crash"
session 'effort kit-one-1a "$PWD"; effort kit-two-2b "$PWD"; effort kit-other-3c "$FOLDER"
  work feat/a; git push -q origin feat/a; git commit -q --allow-empty -m more; says end; exit 1'
echo "1 feat/a" >"$HUB/pulls"
run 1
wrote "review o/r 1" comment "${waits[@]}"
stays
comment "ended with an error" "runs/abc123"
[[ "$(grep -cE '^Run ended: kit-(one|two)-[0-9a-f]+$' "$HUB/comment")" == 2 ]] || fail "it does not name both efforts"
! grep -q "kit-other" "$HUB/comment" || fail "it names an effort of somebody else"
grep -q "more" "$folder/err" || fail "it does not say which commit is not pushed"

# keeps <name> <commands>: work that is only in the clone
keeps() {
  start "$1 keeps the clone"
  session "$2; says end; ends 'kit-alone: built'"
  run 0
  stays
}
keeps "a new file" 'touch new'
keeps "a stash" 'echo a >a; git add a; git stash -q'
keeps "a commit without a branch" 'git switch -q --detach; git commit -q --allow-empty -m lost'
keeps "a change in a worktree" 'git worktree add -q ../two -b two 2>/dev/null; touch ../two/new'
keeps "a folder beside the clone" 'mkdir ../notes'
keeps "a commit on a combined branch" 'work chore/x-combined'
keeps "a conflict that somebody solved" 'git switch -q -c feat/a; echo a >file; git add file; git commit -qm a
  git switch -q -c feat/b main; echo b >file; git add file; git commit -qm b; git push -q origin feat/a feat/b
  git switch -q -c chore/x-combined; git merge -q feat/a >/dev/null; echo both >file; git commit -qam solved'

start "two close changes without a conflict"
session 'printf "1\n2\n3\n" >file; git add file; git commit -qm base; git push -q origin HEAD:refs/heads/feat/base
  git switch -q -c feat/a; printf "a\n2\n3\n" >file; git commit -qam a
  git switch -q -c feat/b HEAD~1; printf "1\n2\nb\n" >file; git commit -qam b; git push -q origin feat/a feat/b
  git switch -q -c chore/x-combined; git merge -q --no-ff -m one feat/a >/dev/null || touch conflict
  says end; ends "kit-alone: built"'
run 0
gone

# unclear <name> <commands>: an end that does not count as built
unclear() {
  start "$1"
  session "says end; $2"
  run 1
  wrote comment "${waits[@]}"
}
unclear "no last line" 'ends "kit-alone: built."'
unclear "no result" ':'
unclear "an error after the result" 'ends "kit-alone: built"; exit 1'
unclear "a result with an error" 'echo "{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":true,\"result\":\"kit-alone: built\"}"'
unclear "the line in another field" \
  'echo "{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false,\"result\":\"no\",\"denials\":[{\"tool\":\"a\",\"result\":\"kit-alone: built\"}]}"'
unclear "a backslash before the line" 'ends "\\\\nkit-alone: built"'

start "no auto mode"
session 'hang started'
run 1 MODE=default
ended
wrote comment "${waits[@]}"
comment "no auto mode"

start "too much time"
session 'work feat/a; git push -q origin feat/a; hang late'
echo "1 feat/a" >"$HUB/pulls"
run 1
ended
wrote "review o/r 1" comment "${waits[@]}"
comment "longer than the limit of 6 hours"

start "a signal"
session 'hang started; ends "kit-alone: built"'
rm -f "$folder/started"
run 1 & runner=$!
until [[ -e "$folder/started" ]]; do sleep 0.1; done
kill -TERM "$(cut -f 1 "$state"/lock.*)"
wait "$runner" || fail "the end after a signal is wrong"
ended
wrote comment "${waits[@]}"
comment "stopped it" 'their review is missing. Run `review.sh`'

start "a review fails"
session 'work feat/a; git push -q origin feat/a; says end; ends "kit-alone: built"'
echo "1 feat/a" >"$HUB/pulls"
touch "$folder/no-review"
run 0
wrote comment "${waits[@]}"
comment "Pull request #1 has no complete review" 'remove the label `kit-waits`'

start "GitHub does not take the state"
session 'says end; ends "kit-alone: question"'
touch "$HUB/down"
run 1
wrote
stays

# refused <name> <text>: the issue waits, and nothing was built
refused() {
  run 1
  no_session
  wrote comment "${waits[@]}"
  comment "$1" "unprotected-repo = o/r"
}
start "the own account, and no line for the repo"
config own
echo 1 >"$HUB/rules"
refused "account of the owner"
start "a branch without a rule"
config separate
refused "no rule of the branch"
start "a rule without an approval"
config separate
echo 0 >"$HUB/rules"
refused "no rule of the branch"
start "a private repo without rules"
config separate
echo 'gh: Upgrade to GitHub Pro (HTTP 403)' >"$HUB/rules-error"
refused "no rule of the branch"
start "GitHub does not answer about the rules"
config separate
echo 'gh: Bad Gateway (HTTP 502)' >"$HUB/rules-error"
run 1
no_session
comment "does not say if the default branch is protected"
start "a branch with an approval"
config separate
printf '0\n1\n' >"$HUB/rules"
run 0
wrote "remove kit-working"

start "nothing to do"
run 0 NEXT=4
run 0 NEXT=5
run 1 NEXT=1
no_session
wrote

# nothing <exit code>: not even next.sh ran
nothing() {
  run "$1"
  [[ ! -s "$HUB/next" ]] || fail "it looked for an issue"
}
start "a wrong config"; config nobody; nothing 3
start "no login"; touch "$folder/no-login"; nothing 1

start "another run"
mkdir -p "$state/logs"
sleep 300 >/dev/null 2>&1 & other=$!
# shellcheck disable=SC1091,SC2034
other_program() {
  (cd skills/cleanup/scripts && script='' && . ./common.sh && printf '%s\t%s\n' "$other" "$(LC_ALL=C program_start "$other")")
}
other_program >"$state/lock.4"
nothing 6
[[ -e "$state/lock.4" ]] || fail "it took the lock of the other run"
mv "$state/lock.4" "$state/worker"
nothing 6
[[ -e "$state/worker" ]] || fail "it forgot the programs of the earlier run"
# Another program got the process ID of the old one.
printf '%s\tanother start\n' "$other" | tee "$state/lock.9" >"$state/worker"
touch -t 202001010000 "$state/logs/old.jsonl"
run 0
[[ "$(cd "$state" && echo lock*)" == lock.10 ]] || fail "the old locks are still there"
[[ ! -e "$state/logs/old.jsonl" ]] || fail "an old log is still there"
{ kill "$other" && wait "$other"; } 2>/dev/null || other=""

start "two starts at once"
touch "$folder/slow"
codes="$(for _ in 1 2 3 4; do
  (NEXT=4 PATH="$folder/bin:$PATH" sh "$kit/skills/alone/scripts/alone.sh" run >/dev/null 2>&1 && echo 0 || echo $?) &
done; wait)"
[[ "$(sort <<<"$codes" | xargs)" == "0 6 6 6" ]] || fail "the exit codes are: $codes"

echo "alone-run: ok"
