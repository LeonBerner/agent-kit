#!/usr/bin/env bash
# Checks what "alone.sh run" gives to Claude Code, when it refuses to start, and what each end leaves on GitHub and on
# the machine, also after a hard kill. Then it checks stop, start and status. Fake commands stand in for gh and claude, and a local repo stands in for GitHub. next.sh and review.sh
# have their own tests, so short scripts replace them in a copy of the kit.
# shellcheck disable=SC2016 # The backticks belong to Markdown, and the variables to the fake claude.
set -euo pipefail

cd "$(dirname "$0")/.."

folder="$(cd "$(mktemp -d)" && pwd -P)"
other=""
trap '[ -z "$other" ] || kill $other; rm -rf "$folder"' EXIT
kit="$folder/kit"
mkdir -p "$folder"/{bin,tmp,config/agent-kit} "$kit/skills"
cp -R skills/{alone,cleanup} "$kit/skills/"

export FOLDER="$folder" HUB="$folder/hub" TMPDIR="$folder/tmp" XDG_CONFIG_HOME="$folder/config" XDG_STATE_HOME="$folder/state"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=a GIT_AUTHOR_EMAIL=a@example.invalid
export GIT_COMMITTER_NAME=a GIT_COMMITTER_EMAIL=a@example.invalid DOCKER_HOST=unix:///nonexistent
state="$folder/state/agent-kit/alone"
# The word of the claim. Two of these tests at once must not end the programs of each other.
WORD="$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
export WORD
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
  *"query Status"*) [ ! -e "$HUB/during" ] || . "$HUB/during"; [ ! -e "$HUB/down" ] || { echo "no network" >&2; exit 1; }
    for last; do :; done
    if [ -e "$HUB/raw" ]; then jq -r "$last" "$HUB/raw"; else cat "$HUB/status"; fi ;;
  *"query Comments"*)
    # The filter of the script is in the last argument. Here, only its two words are important.
    for last; do :; done
    [[ "$last" == *"claim [^ ]+ $WORD "* ]] || exit 9
    if [ -e "$HUB/raw-comments" ]; then jq -r "$last" "$HUB/raw-comments"; else cat "$HUB/comments"; fi ;;
  *issues/7/comments*)
    for last; do :; done
    [ "$#" = 4 ] && cat "${4#body=@}" >"$HUB/comment"
    echo comment >>"$HUB/writes" ;;
  "api repos/x/y/issues/8/labels "*) cat "$HUB/labels-8" ;;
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
effort() { printf 'id\t%s\nstatus\trunning\nproject\t%s\nfolder\t%s\n' "$1" "$2" "$TMPDIR/$1" >"$XDG_STATE_HOME/agent-kit/$1"; }
# work <branch>: a commit on a new branch
work() { git switch -q -c "$1" main && git commit -q --allow-empty -m "$1"; }
# hang: the session and a program below it do not end
hang() { sleep 300 & echo "$$ $!" >"$FOLDER/hang"; touch "$FOLDER/$1"; wait; }
# leaves <file> <command>...: a program in the background that leaves the tree of processes
leaves() { local file="$1"; shift; ("$@" >/dev/null 2>&1 & echo $! >"$FOLDER/$file"); }
# runs_as <file> <name>: notes that the program of leaves runs under this name
runs_as() {
  for _ in {1..50}; do
    [[ "$(ps -ww -o args= -p "$(cat "$FOLDER/$1")")" != "$2 "* ]] || { touch "$FOLDER/$1.ran"; return; }
    sleep 0.1
  done
}
. "$FOLDER/session"
END
# A program that waits, and does not care about its name.
echo 'read -r -t 300 _ <>"$FOLDER/silent"' >"$folder/waits"
mkfifo "$folder/silent"
cat >"$kit/skills/alone/scripts/next.sh" <<'END'
if [ "$1" = holds ]; then
  [ "$*" = "holds o/r 7 $WORD" ] || exit 9
  # A line for each call, and the last one stays.
  code="$(sed -n 1p "$HUB/holds" 2>/dev/null)"
  [ ! -e "$HUB/holds" ] || [ "$(wc -l <"$HUB/holds")" -le 1 ] || { sed 1d "$HUB/holds" >"$HUB/more"; mv "$HUB/more" "$HUB/holds"; }
  exit "${code:-0}"
fi
echo "called $*" >>"$HUB/next"
[ "$*" != clear ] || { [ ! -e "$HUB/down" ] || exit 1; exit 4; }
[ ! -e "$FOLDER/slow" ] || sleep 1
[ "$NEXT" = 0 ] || exit "$NEXT"
echo machine-1 >"$XDG_STATE_HOME/agent-kit/alone/machine"
printf '2026-12-29T00:00:00Z\to/r\t7\t%s\n' "$WORD" >>"$XDG_STATE_HOME/agent-kit/alone/starts"
printf 'o/r\t7\tissue\n'
END
cat >"$kit/skills/alone/scripts/review.sh" <<'END'
[ ! -e "$FOLDER/no-review" ] || exit 1
echo "review $1 $2" >>"$HUB/writes"
printf 'aaaa\tready\tlow\n'
END
# A Docker with nothing in it, and no caches, so that effort.sh has only the files of the test. With the file hold, it
# answers only after somebody made a commit.
cat >"$folder/bin/docker" <<END
#!/bin/sh
[ ! -e "$folder/hold" ] || until [ -e "$folder/committed" ]; do sleep 0.1; done
END
# The script sleeps long only until GitHub shows a label.
cat >"$folder/bin/sleep" <<END
#!/bin/sh
case "\$1" in [1-5][0-9] | 60) echo "\$1" >>"$folder/slept" ;; *) exec /bin/sleep "\$1" ;; esac
END
: >"$kit/skills/cleanup/scripts/caches.sh"
# On macOS, "mktemp -d" ignores TMPDIR, and then nothing here sees a file that a script left.
printf '#!/bin/sh\n[ "$*" != -d ] || set -- -d "$TMPDIR/tmp.XXXXXX"\nexec "%s" "$@"\n' "$(command -v mktemp)" >"$folder/bin/mktemp"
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
  rm -rf "$HUB" "$folder"/{origin,state,late,hang,hold,committed,slept,started,no-login,no-review,slow,arguments}
  mkdir -p "$HUB"
  cp -R "$folder/base" "$folder/origin"
  echo claim >"$HUB/comments"
  : | tee "$HUB/status" "$HUB/repo.conf" "$HUB/rules" "$HUB/pulls" "$HUB/writes" "$HUB/next" "$folder/out" >"$folder/err"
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
  alone run "$expected" "$@"
}

# beside <command>: while a run works. It has another folder for temporary files, because each end of a run looks for
# files that the run left.
beside() {
  mkdir -p "$folder/tmp-beside"
  TMPDIR="$folder/tmp-beside" PATH="$folder/bin:$PATH" sh "$kit/skills/alone/scripts/alone.sh" "$1" || return
  rmdir "$folder/tmp-beside" || fail "$1 left temporary files behind"
}

# alone <command> <exit code> [<variable>=<value>...]
alone() {
  local command="$1" expected="$2"
  shift 2
  code=0
  env NEXT=0 PATH="$folder/bin:$PATH" "$@" sh "$kit/skills/alone/scripts/alone.sh" "$command" >"$folder/out" 2>"$folder/err" ||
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
gone() { [[ ! -e "$state/runs/$WORD" ]] || fail "the clone is still there"; }
stays() { [[ -e "$state/runs/$WORD/r/.git" ]] || fail "the clone is gone"; }

no_session() { [[ ! -e "$folder/arguments" ]] || fail "it started Claude Code"; }

# ended: the session that hangs and the program below it do not run any more
ended() {
  local program
  # shellcheck disable=SC2013
  for program in $(cat "$folder/hang"); do
    ! kill -0 "$program" 2>/dev/null || fail "a program of the session still runs"
  done
}

until_there() {
  local tries
  for ((tries = 0; tries < 300; tries++)); do [[ ! -e "$1" ]] || return 0; sleep 0.1; done
  fail "nobody made $1"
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
[[ -s "$state/logs/$WORD.jsonl" ]] || fail "there is no log"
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
# refuses <command>: Claude Code compares the full text of a command with each rule, and only "*" has a meaning there.
refuses() {
  local rule
  while IFS= read -r rule; do
    [[ "$rule" == "Bash("* ]] || continue
    rule="${rule#Bash(}"
    rule="${rule%)}"
    rule="${rule//[/\\[}"
    # shellcheck disable=SC2053
    [[ "$1" != ${rule//]/\\]} ]] || return 0
  done <"$folder/never"
  return 1
}
while IFS= read -r command; do
  refuses "$command" || fail "a run can start itself again: $command"
done <<'END'
gh issue edit 7 --add-label kit-ready
gh issue edit 7 --remove-label kit-working
gh -R o/r issue edit 7 --add-label kit-ready
gh issue create --title a --body b --label kit-ready
gh issue new -t a -b b -l kit-ready
gh label edit bug --name kit-ready
gh api repos/o/r/issues/7/labels -f labels[]=kit-ready
gh api -X POST /repos/o/r/issues/7/labels --input file
gh api --input file repos/o/r/issues/7/labels
gh api -X DELETE repos/o/r/issues/7/labels/kit-waits
gh api --method delete repos/o/r/issues/7/labels/kit-waits
gh api repos/o/r/issues -f title=a -f 'labels[]=kit-ready'
gh api graphql -f query='mutation { addLabelsToLabelable(input: {labelableId: "I1", labelIds: ["L1"]}) { clientMutationId } }'
gh api graphql -f query='mutation { updateIssue(input: {id: "I1", labelIds: ["L1"]}) { clientMutationId } }'
END
while IFS= read -r command; do
  ! refuses "$command" || fail "a run needs this command: $command"
done <<'END'
gh issue comment 7 --body "To answer, write 1A. Then set the label `kit-ready` again."
gh issue comment 7 --body "Set the label with gh issue edit 7 --add-label kit-ready"
gh issue comment 7 --body-file /tmp/labels.md
gh issue view 7 --json labels,comments
gh issue list --label kit-ready
gh label list
gh pr create --title "feat: edit labels" --body "It adds a label to an issue. Closes #7"
gh pr edit 9 --body "The labels of the issue stay. Refs #7"
gh pr comment 9 --body "labels"
gh api repos/o/r/issues/7/comments -f body="Set the label kit-ready again"
gh api repos/o/r/issues/7/comments -f body="The change is in src/labels.ts and src/labels/a.ts"
gh api graphql -f query='{viewer{login} repository(owner:"o",name:"r"){issue(number:7){viewerDidAuthor lastEditedAt editor{login}}}}'
git push -u origin feat/issue-7-labels
END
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
[[ "$(sed -n 1,2p "$HUB/comment")" == $'<!-- agent-kit -->\n<!-- agent-kit waits '"$WORD"$' -->' ]] || fail "wrong marks"
comment "has a question" "logs/$WORD.jsonl" "machine-1" 'set the label `kit-ready` again'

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
comment "ended with an error" "runs/$WORD"
[[ "$(grep -cE '^Run ended: kit-(one|two)-[0-9a-f]+$' "$HUB/comment")" == 2 ]] || fail "it does not name both efforts"
! grep -q "kit-other" "$HUB/comment" || fail "it names an effort of somebody else"
# has_status <effort> <status>
has_status() { grep -qx "status$(printf '\t')$2" "$folder/state/agent-kit/$1" || fail "the effort $1 is not $2"; }
has_status kit-other-3c running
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
run 1 & runner=$!
until_there "$folder/started"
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

# A machine that sleeps past its limit can find a run of another machine on its issue.
for outcome in question built; do
  start "a run that lost its issue: $outcome"
  session 'effort kit-one-1a "$PWD"; says end; ends "kit-alone: '"$outcome"'"'
  echo 4 >"$HUB/holds"
  run 1
  wrote comment
  comment "does not have this issue any more" "changed no label" "Run ended: kit-one-1a" "<!-- agent-kit lost $WORD -->" \
    'If the issue has `kit-waits`, the earlier comment with the question or the reason still counts.' \
    'work is left, remove `kit-working` if it is there, and set the label `kit-ready` again'
  ! grep -q "agent-kit waits" "$HUB/comment" || fail "the comment has the mark of an issue that waits"
  [[ ! -s "$folder/out" ]] || fail "a caller could take the issue for one with a state"
  grep -q "changed no label" "$folder/err" || fail "it does not say that it lost the issue"
  gone
  alone status 0
  grep -q "^The last run ended 0 minutes ago: o/r#7, lost" "$folder/out" || fail "status does not show the last run"
done

if command -v jq >/dev/null; then
  # last_comment <second line of the comment that comes after the claim>
  last_comment() {
    session 'ends "kit-alone: built"'
    local own='{"viewerDidAuthor":true,"body":"<!-- agent-kit -->\n'
    printf '%s\n' "{\"data\":{\"repository\":{\"issue\":{\"comments\":{\"nodes\":[
      $own<!-- agent-kit claim machine-1 $WORD kit-ready E1 -->\"},$own$1\\n\\nRun ended: kit-one-1a\"}]}}}}}" >"$HUB/raw-comments"
    run 0
  }
  start "the last comment of the run"
  last_comment "**Built.**"
  wrote "remove kit-working"
  start "another run that lost the issue wrote the last comment"
  last_comment "<!-- agent-kit lost ab -->"
  wrote comment "remove kit-working"
fi

start "GitHub shows the claim only after some seconds, and stop comes in between"
config separate
printf '1\n1\n0\n' >"$HUB/holds"
run 1 & runner=$!
until_there "$state/run"
for _ in {1..100}; do [[ "$(wc -l <"$HUB/holds")" -eq 3 ]] || break; sleep 0.1; done
began="$(date +%s)"
beside stop >"$folder/stop" 2>&1 || fail "stop failed: $(cat "$folder/stop")"
wait "$runner" || fail "the end after stop is wrong"
[[ $(($(date +%s) - began)) -lt 60 ]] || fail "stop took too long"
no_session
wrote comment "${waits[@]}"
comment "no rule of the branch"

start "GitHub does not say if the run still has its issue"
session 'touch -t 202001010000 "$XDG_STATE_HOME/agent-kit/alone/starts"; says end; ends "kit-alone: question"'
echo 1 >"$HUB/holds"
run 1
wrote
stays
[[ -s "$state/run" ]] || fail "the next start does not know about this run"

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
# Another program got the process ID of the old one.
printf '%s\tanother start\n' "$other" | tee "$state/lock.9" >"$state/worker"
touch -t 202001010000 "$state/logs/old.jsonl"
run 0
[[ "$(cd "$state" && echo lock*)" == lock.10 ]] || fail "the old locks are still there"
[[ ! -e "$state/logs/old.jsonl" ]] || fail "an old log is still there"
kill -0 "$other" || fail "it ended the program that has the process ID of an earlier one"
{ kill "$other" && wait "$other"; } 2>/dev/null || true
other=""

start "two starts at once"
touch "$folder/slow"
codes="$(for _ in 1 2 3 4; do
  (NEXT=4 PATH="$folder/bin:$PATH" sh "$kit/skills/alone/scripts/alone.sh" run >/dev/null 2>&1 && echo 0 || echo $?) &
done; wait)"
[[ "$(sort <<<"$codes" | xargs)" == "0 6 6 6" ]] || fail "the exit codes are: $codes"

# ---- Programs that left the tree ----

# alive <file>, dead <file>: the program whose ID is in the file
alive() { kill -0 "$(cat "$folder/$1")" 2>/dev/null || fail "the program in $1 ended"; }
dead() { ! kill -0 "$(cat "$folder/$1")" 2>/dev/null || fail "the program in $1 still runs"; }

start "a program that nobody can prove"
session 'leaves unknown env -u KIT_ALONE_RUN sleep 300; says end; ends "kit-alone: built"'
(cd / && exec sleep 300) & other=$!
run 0
other="$other $(cat "$folder/unknown")"
stays
alive unknown
wrote "remove kit-working"
grep -q "the program $(cat "$folder/unknown") (sleep) works in it: nothing proves" "$folder/err" || fail "it does not name the program"
alone status 0
grep -q "the program $(cat "$folder/unknown") (sleep) still runs" "$folder/out" || fail "status does not name the program"
# shellcheck disable=SC2086
{ kill $other && wait; } 2>/dev/null || true
other=""

# macOS does not show the environment of its own programs, so this needs another one.
server=""
for program in bash node python3; do
  case "$program" in
    bash) words=("$BASH" "$folder/waits") ;;
    node) words=(node -e 'setInterval(()=>{},999)') ;;
    python3) words=(python3 -c 'import time; time.sleep(300)') ;;
  esac
  command -v "${words[0]}" >/dev/null || continue
  KIT_ALONE_RUN=probe "${words[@]}" & probe=$!
  sleep 0.5
  if grep -qa KIT_ALONE_RUN=probe "/proc/$probe/environ" 2>/dev/null ||
    { [[ ! -d /proc/self ]] && grep -q KIT_ALONE_RUN=probe <<<"$(ps -E -ww -o args= -p "$probe")"; }; then
    server="$program"
  fi
  { kill "$probe" && wait "$probe"; } 2>/dev/null || true
  [[ -z "$server" ]] || break
done
if [[ -n "$server" ]]; then
  start "a server of the run"
  session "cd /; leaves server $(printf '%q ' "${words[@]}"); cd - >/dev/null; says end; ends 'kit-alone: built'"
  # Another run has another word.
  KIT_ALONE_RUN=${WORD}4 "${words[@]}" & other=$!
  run 0
  dead server
  gone
  kill -0 "$other" || fail "it ended a program of another run"
  { kill "$other" && wait "$other"; } 2>/dev/null || true
  other=""

  start "a claude with the word of the run"
  session "cd /; leaves other-claude bash -c 'exec -a claude \"\$@\"' - $(printf '%q ' "${words[@]}"); runs_as other-claude claude; cd - >/dev/null; says end; ends 'kit-alone: built'"
  run 0
  [[ -e "$folder/other-claude.ran" ]] || fail "the test could not start a program with the name claude"
  other="$(cat "$folder/other-claude")"
  alive other-claude
  gone
  grep -q "the run started the program $other (.*), and it still runs: it can be another session of Claude Code" "$folder/err" ||
    fail "it does not name the other claude"
  kill "$other"
  other=""
else
  [[ ! -d /proc/self ]] || fail "this Linux does not show the environment of a program"
  echo "alone-run: NOT TESTED: no program here shows its environment, so nothing checks the end of a server of the run, and that a claude stays" >&2
fi

start "a commit while the script cleans up"
session 'effort kit-one-1a "$PWD"; touch "$FOLDER/hold"
  leaves unknown env -u KIT_ALONE_RUN bash -c "until grep -q remove \"$HUB/writes\"; do sleep 0.1; done
    git commit -q --allow-empty -m late; touch \"$FOLDER/committed\""
  says end; ends "kit-alone: built"'
run 0
[[ -e "$folder/committed" ]] || fail "the commit came too late for this test"
stays
grep -q " late$" "$folder/err" || fail "it does not name the commit"

# ---- A hard kill, stop and start ----

# killed <commands of the session> [<a process ID to kill too>]: a run whose script gets a KILL in the middle
killed() {
  session "$1"
  (run 137) 2>/dev/null & runner=$!
  until_there "$folder/started"
  # The script notes the session right after its start.
  until_there "$state/session"
  # shellcheck disable=SC2046
  kill -KILL $(cut -f 1 "$state"/lock.*) $([[ -z "${2:-}" ]] || cut -f 1 "$state/$2")
  wait "$runner" 2>/dev/null || true
  rm -rf "$folder/tmp" && mkdir "$folder/tmp"
  kill -0 "$(cut -d ' ' -f 1 "$folder/hang")" || fail "the session did not go on alone"
}
crash='effort kit-one-1a "$PWD"; work feat/a; git push -q origin feat/a; hang started'

for also in "" worker; do
  start "a hard kill of the script${also:+ and of its $also}"
  echo "1 feat/a" >"$HUB/pulls"
  killed "$crash" "$also"
  echo 9 >"$state/ended"
  alone status 0
  grep -q "^CRASHED: the last run, of o/r#7," "$folder/out" || fail "status does not show the crash"
  grep -q "programs still work" "$folder/out" || fail "status does not show the programs"
  run 1 NEXT=1
  ended
  wrote "review o/r 1"
  gone
  has_status kit-one-1a finished
  [[ "$(sed -n '1p;$p' "$state/crashed")" == "$WORD"$'\nRun ended: kit-one-1a' ]] ||
    fail "next.sh does not get the text for the comment"
  # next.sh did not answer. The same review does not start again.
  run 0 NEXT=4
  wrote "review o/r 1"
  [[ ! -e "$state/run" && ! -e "$state/crashed" ]] || fail "the crash is not over"
done

start "a hard kill with work that is not pushed"
killed 'work feat/a; hang started'
run 0 NEXT=4
ended
stays
alone status 0
for text in "o/r#7, from 2026" " feat/a$" "rm -rf '$state/runs/$WORD'$"; do
  grep -q "$text" "$folder/out" || fail "status does not show what stayed: $text"
done
[[ ! -e "$state/crashed" ]] || fail "this test must show that status needs no file crashed"

start "status during the recovery"
killed "$crash"
touch "$folder/hold"
run 0 NEXT=4 & runner=$!
until_there "$state/crashed"
beside status >"$folder/status" 2>&1 || fail "status failed"
touch "$folder/committed"
wait "$runner" || fail "the recovery failed"
grep -q "^RUNS: alone.sh cleans up after the run of o/r#7, which crashed" "$folder/status" || fail "status does not show the recovery"
! grep -q -e "rm -rf" -e "kit:cleanup" "$folder/status" || fail "status offers the run for deletion"

# damaged <content of the file run>
damaged() {
  start "a damaged file: $1"
  session 'work feat/a; says end; ends "kit-alone: built"'
  run 0
  printf '%b' "$1" >"$state/run"
  printf '%b' "$1" >"$state/ended"
  alone status 0
  grep -q "^CRASHED" "$folder/out" || fail "status does not show the crash"
  alone "${2:-run}" 0 NEXT=4
  grep -q "$state/run: its first line is not clear" "$folder/err" || fail "it does not name the file"
  [[ ! -e "$state/run" ]] || fail "the file is still there"
  stays
}
damaged '\0\0\0\0'
damaged 'o/r\t7\t'
damaged 'o/r\t7\t../x\t1\t1\n' stop

start "GitHub did not take the state, and then a start"
session 'says end; ends "kit-alone: question"'
touch "$HUB/down"
run 1
rm "$HUB/down"
run 0 NEXT=4
wrote
gone

start "stop in the middle of a run"
session 'effort kit-one-1a "$PWD"; hang started'
run 1 & runner=$!
until_there "$folder/started"
until_there "$state/session"
sleep 300 & other=$!
cp "$folder/out" "$folder/out-of-run"
beside status >"$folder/status" 2>&1 || fail "status failed"
grep -q "^RUNS: o/r#7, for 0 minutes. It builds for at most 6 h," "$folder/status" || fail "status does not show the run"
beside stop >"$folder/stop" 2>&1 || fail "stop failed: $(cat "$folder/stop")"
wait "$runner" || fail "the end after stop is wrong"
ended
kill -0 "$other" || fail "it ended a program of somebody else"
wrote comment "${waits[@]}"
gone
has_status kit-one-1a finished
[[ "$(cat "$HUB/next")" == "called " ]] || fail "stop looked for claims, but the run set the state"
: >"$HUB/next"
nothing 6
alone status 0
grep -q "^STOPPED since " "$folder/out" || fail "status does not show the stop"
grep -q "^The last run ended 0 minutes ago: o/r#7, waits" "$folder/out" || fail "status does not show the last run"
alone start 0
echo $(($(date +%s) - 57)) >"$state/ended"
run 0 NEXT=4
grep -q "The next one waits [123] seconds" "$folder/err" || fail "it did not wait for the labels"
{ kill "$other" && wait "$other"; } 2>/dev/null || true
other=""

start "stop after a hard kill"
echo "1 feat/a" >"$HUB/pulls"
killed "$crash"
touch "$HUB/down"
alone stop 1
ended
gone
rm "$HUB/down"
alone stop 0
wrote
[[ "$(tail -n 1 "$HUB/next")" == "called clear" && ! -e "$state/crashed" ]] || fail "stop did not set the state"
[[ ! -e "$folder/slept" ]] || [[ "$(wc -l <"$folder/slept")" -le 2 ]] || fail "it waited too often"
nothing_new="$(cat "$HUB/next")"
alone stop 0
[[ "$(cat "$HUB/next")" == "$nothing_new" ]] || fail "a second stop asked GitHub again"

start "stop while next.sh works"
touch "$folder/slow"
run 1 NEXT=1 & runner=$!
until_there "$state/run"
beside stop >"$folder/stop" 2>&1 || fail "stop failed: $(cat "$folder/stop")"
wait "$runner" || fail "the end after stop is wrong"
[[ "$(cat "$folder/slept")" =~ ^(5[0-9]|60)$ ]] || fail "it did not wait until GitHub shows the claim"

start "stop long after a start without an answer"
mkdir -p "$state"
touch -t 202001010000 "$state/run"
alone status 0
grep -q "^NOT CLEAR: the last start got no clear answer" "$folder/out" || fail "status does not show that a claim can be open"
! grep -q "CRASHED" "$folder/out" || fail "status shows a crash"
alone stop 0
[[ ! -e "$folder/slept" ]] || fail "it waited for an old claim"
[[ "$(cat "$HUB/next")" == "called clear" && ! -e "$state/run" ]] || fail "it did not look for the claim"

start "a claim that is not clear"
mkdir -p "$state"
touch -t 202001010000 "$state/run"
touch "$HUB/down"
alone stop 1
[[ -e "$state/run" ]] || fail "stop forgot that a claim can be open"

start "a crash in a repo that is not in the config any more"
mkdir -p "$state"
printf '2026-12-29T00:00:00Z\tx/y\t8\t%s\n' "$WORD" >"$state/starts"
echo "$WORD" >"$state/crashed"
echo kit-working >"$HUB/labels-8"
for command in stop start run; do
  code=1
  [[ "$command" != start ]] || code=0
  alone "$command" "$code" NEXT=4
  [[ -e "$state/crashed" ]] || fail "$command forgot the crash"
  [[ "$command" == start ]] || grep -q "x/y#8: its run died.*Remove the label kit-working" "$folder/err" || fail "$command does not say what to do"
done
echo kit-ready >"$HUB/labels-8"
alone stop 0
[[ ! -e "$state/crashed" ]] || fail "the crash is not over"
rm "$HUB/labels-8"
echo "$WORD" >"$state/crashed"
alone stop 1
grep -qF "If the repo or the issue is gone, delete the file '$state/crashed'" "$folder/err" || fail "stop does not name the way out"
[[ -e "$state/crashed" ]] || fail "stop took no answer for a clear one"
rm "$state/crashed"
alone stop 0

# ---- status ----

start "a pull request of the present run"
echo "1 feat/a" >"$HUB/pulls"
session 'work feat/a; hang started'
run 1 & runner=$!
until_there "$folder/started"
until_there "$state/session"
printf 'pulls\t%s\tu\tTitle\t%s\t%s\t%s\t%s\n' 1 - - old feat/a 2 low ready old feat/a 3 low ready new feat/a \
  4 - - old feat/b 5 - - old - >"$HUB/status"
# reviews_of <text for each of the five pull requests>...
reviews_of() {
  beside status >"$folder/status" 2>&1 || fail "status failed"
  [[ "$(grep -A 1 "^  o/r#[1-5]  Title" "$folder/status" | grep "^    " | cut -c 5-)" == "$(printf '%s\n' "$@")" ]] ||
    fail "wrong reviews: $(cat "$folder/status")"
}
later="its review comes at the end of the run that works now"
none="no review of the kit. For one: review.sh o/r"
old="risk level low, ready, but for an older commit. For the newest one: review.sh o/r"
reviews_of "$later" "$later" "risk level low, ready" "$none 4" "$none 5"
# The reviews are over.
cp "$state/run" "$folder/run-before"
printf 'unreviewed\t\n' >>"$state/run"
reviews_of "$none 1" "$old 2" "risk level low, ready" "$none 4" "$none 5"
mv "$folder/run-before" "$state/run"
beside stop >"$folder/stop" 2>&1 || fail "stop failed: $(cat "$folder/stop")"
wait "$runner" || fail "the end after stop is wrong"
beside status >"$folder/status" 2>&1 || fail "status failed"
! grep -q "$later" "$folder/status" || fail "status promises a review after the run"

# during <commands>: alone.sh works, and does this while GitHub answers status
during() {
  mkdir -p "$state/runs"
  echo machine-1 >"$state/machine"
  printf '2026-12-29T00:00:00Z\to/r\t7\t%s\n' "$WORD" >"$state/starts"
  sleep 300 & other=$!
  other_program >"$state/lock.4"
  printf 'cd "%s"\n%s\n' "$state" "$1" >"$HUB/during"
  printf 'working\t7\tu7\tTitle\tmachine-1\t%s\t0\n' "$WORD" >"$HUB/status"
  alone status 0
  { kill "$other" && wait "$other"; } 2>/dev/null || true
  other=""
  for text in "rm -rf" "kill " "no run of it is left" "All its work"; do
    ! grep -q "$text" "$folder/out" || fail "status says about a run that works: $text"
  done
}
clone='git clone -q "file://$FOLDER/origin" runs/$WORD/r'
start "a run gets its issue while status asks GitHub"
during "printf 'o/r\\t7\\t$WORD\\t%s\\t6\\n' \$(date +%s) >run; $clone"
grep -q "^RUNS: o/r#7, for 0 minutes" "$folder/out" || fail "status does not show the new run"
! grep -q "OTHER ISSUES" "$folder/out" || fail "status shows the issue of the run twice"
start "a run cleans up while status asks GitHub"
during "effort=\"$state/../kit-one-1a\"; $clone; printf 'status\\trunning\\nproject\\t$state/runs/$WORD/r\\n' >\"\$effort\""
grep -q "can still need this folder" "$folder/out" || fail "status does not say that the folder can be in use"
grep -q "it can be its issue" "$folder/out" || fail "status does not say that the issue can be in use"
! grep -q "kit:cleanup" "$folder/out" || fail "status offers the effort for deletion"

start "status and stop on a new machine"
for command in status stop; do
  alone "$command" 0
  ! grep -q "unbound\|not set\|No such file" "$folder/err" || fail "$command has an error of the shell"
done

start "a folder without a clone"
mkdir -p "$state"/runs/{"$WORD"/notes,"${WORD}5"}
alone status 0
grep -q "it has no clone, so its content is unknown" "$folder/out" || fail "status does not say that the content is unknown"
grep -q "It is empty" "$folder/out" || fail "status does not show the empty folder"
! grep -q "All its work is pushed" "$folder/out" || fail "status says that the content is pushed"

start "a repo whose name begins with a dot"
mkdir -p "$state/runs/$WORD"
git clone -q "file://$folder/origin" "$state/runs/$WORD/.github"
alone status 0
grep -q "All its work is pushed" "$folder/out" || fail "status does not check the clone"

start "status without a run"
alone status 0
[[ ! -e "$state" ]] || fail "status made the state folder"
[[ "$(cat "$folder/out")" == $'Nothing runs now. The next start can take an issue.\n\nToday, in UTC: 0 of 3 starts used' ]] || fail "wrong output"

start "status with the answer of GitHub"
mkdir -p "$state"
echo machine-1 >"$state/machine"
printf '%sT00:00:00Z\to/r\t%s\t'"$WORD"'\n' "$(date -u +%Y-%m-%d)" 1 2026-01-01 2 >"$state/starts"
tr ' ' '\t' >"$HUB/status" <<'END'
waits 3 u3 Title Question
working 4 u4 Title machine-1 aaaa 1
working 5 u5 Title machine-2 bbbb 2
working 6 u6 Title machine-2 cccc 7
working 8 u8 Title - - 0
pulls 9 u9 Title low ready new
pulls 10 u10 Title high not-ready old
pulls 11 u11 Title - - old
more pulls 60
END
alone status 1
for text in "WAITS FOR YOU" "o/r#3" "The kit says: Question" "no run of it is left" "it can still run there" "does not come back" \
  "No comment says which machine" "risk level low, ready$" "but for an older commit" "no review of the kit" \
  "1 of 3 starts used: o/r#1$" "o/r has 60 of \"pulls\""; do
  grep -q -- "$text" "$folder/out" || fail "status does not say: $text"
done

if command -v jq >/dev/null; then
  start "status with a raw answer of GitHub"
  own='"viewerDidAuthor":true,"createdAt":"2026-01-01T00:00:00Z","body":"<!-- agent-kit -->\n'
  cat >"$HUB/raw" <<END
{"data":{"repository":{
  "waits":{"totalCount":1,"nodes":[{"number":3,"title":"a\u001b[31m\tb","url":"u3","comments":{"nodes":[
    {$own**Question 1: which color?**"},{$own<!-- agent-kit claim m9 ab kit-ready E1 -->\n**no**"},{$own<!-- agent-kit lost ab -->\n**no**"},
    {"viewerDidAuthor":false,"createdAt":"2026-01-01T00:00:00Z","body":"<!-- agent-kit -->\n**false**"}]}}]},
  "working":{"totalCount":1,"nodes":[{"number":4,"title":"t","url":"u4","comments":{"nodes":[
    {$own<!-- agent-kit claim m9 ab kit-ready E1 -->\nx"}]}}]},
  "pulls":{"totalCount":60,"nodes":[
    {"number":9,"title":"t","url":"u9","headRefOid":"aa","headRefName":"feat/a","isCrossRepository":false,"viewerDidAuthor":true,"comments":{"nodes":[
      {$own<!-- agent-kit review aa -->\n**Review of aa**\n\n- **Verdict:** ready\n- **Risk level:** low\n"}]}},
    {"number":10,"title":"t","url":"u10","headRefOid":"aa","viewerDidAuthor":false,"comments":{"nodes":[]}}]}}}}
END
  alone status 1
  for text in "o/r#3  a \[31m b$" "The kit says: Question 1: which color?" "The machine m9 took it [0-9]* h ago" \
    "risk level low, ready$" "60 of \"pulls\""; do
    grep -q -- "$text" "$folder/out" || fail "status does not say: $text"
  done
  ! grep -q "o/r#10" "$folder/out" || fail "status shows a pull request of somebody else"
fi

start "status without network"
touch "$HUB/down"
alone status 1
grep -q "o/r: no network" "$folder/out" || fail "status does not say what is missing"
config nobody
alone status 3
grep -q "^NO RUN CAN START" "$folder/out" || fail "status does not show the wrong config"

code=0
sh "$kit/skills/alone/scripts/alone.sh" status now 2>/dev/null || code=$?
[[ "$code" == 2 ]] || fail "a wrong argument has the exit code $code"

echo "alone-run: ok"
