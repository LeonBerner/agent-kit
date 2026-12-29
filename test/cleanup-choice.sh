#!/usr/bin/env bash
# Runs on macOS and Linux as the current user. It uses no Docker. It removes only things that it made in its own
# temporary folder, and takes the numbers of these from the list.
set -euo pipefail

cd "$(dirname "$0")/.."

script="$PWD/skills/cleanup/scripts/choice.sh"
tab=$'\t'
work="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/cleanup-choice.XXXXXX")" && pwd -P)"
program=""
trap '[[ -z "$program" ]] || kill "$program" 2>/dev/null || true; rm -rf "$work"' EXIT

fail() {
  echo "cleanup-choice: $*" >&2
  cat "$work/out" "$work/err" >&2 2>/dev/null || true
  exit 1
}

# --- The surroundings of the script ---

export HOME="$work/home" CLAUDE_CODE_TMPDIR="$work/temporary" XDG_STATE_HOME="$work/state"
export DOCKER_HOST=unix:///nonexistent DOCKER_CONFIG="$work/docker"
export GOCACHE="$work/none" GOMODCACHE="$work/none" npm_config_cache="$work/none"
export GRADLE_USER_HOME="$work/gradle" KONAN_DATA_DIR="$work/none"
export GIT_CONFIG_NOSYSTEM=1
unset XDG_CONFIG_HOME GIT_CONFIG_GLOBAL GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE CLAUDE_CODE_SESSION_ID
sessions="$CLAUDE_CODE_TMPDIR/claude-$(id -u)"
own="$sessions/s/100000000000"
session_one="$sessions/-project-one/11111111-1111-4111-8111-111111111111"
session_two="$sessions/-project-two/22222222-2222-4222-8222-222222222222"
session_three="$sessions/s/333333333333"
session_git="$sessions/s/444444444444"
large_one="$sessions/s/555555555555"
large_two="$sessions/s/666666666666"
mkdir -p "$HOME" "$own/scratchpad" "$work/gradle/caches"
git config --global user.name test
git config --global user.email test@example.com

run_list() {
  (cd "$work/repo" && sh "$script" list --session "$own/scratchpad" >"$work/out" 2>"$work/err") || fail "list failed"
  choice="$(sed -n "s/^choice$tab//p" "$work/out")"
  [[ "$choice" == "$own"/scratchpad/kit-cleanup.* ]] || fail "the choice folder is not in the scratchpad"
}

# Usage: number_of <text in the line>. Fails if it is not in exactly one line.
number_of() {
  [[ "$(grep -cF -- "$1" "$work/out")" == 1 ]] || fail "not exactly one line has: $1"
  grep -F -- "$1" "$work/out" | cut -f 1
}

run_choice() {
  sh "$script" run "$choice" "$@" >"$work/out" 2>"$work/err" || fail "run $* failed"
}

expect() {
  grep -q -- "$1" "$work/out" || fail "the output does not have: $1"
}

# --- The leftovers ---

git init -q -b main "$work/repo"
git -C "$work/repo" commit -q --allow-empty -m first
for name in old changed; do
  git -C "$work/repo" worktree add -q -b "$name" "$work/$name"
  echo text >"$work/$name/file"
done
git -C "$work/old" add file
git -C "$work/old" commit -q -m file
touch -t 202001010000 "$work/old/file" "$work/old/.git" "$work/old"

for session in "$session_one" "$session_two" "$session_three"; do
  mkdir -p "$session"
  echo text >"$session/file"
done
for session in "$large_one" "$large_two"; do
  mkdir -p "$session"
  head -c 11000000 /dev/zero >"$session/file"
done
mkdir -p "$session_git"
git init -q "$session_git/repo"
head -c 2000000 /dev/zero >"$work/gradle/caches/file"

# --- The list ---

run_list
expect "^[0-9]*${tab}old${tab}worktree${tab}[^${tab}]*${tab}[0-9]*$tab$work/old$tab-\$"
expect "^[0-9]*${tab}data${tab}worktree$tab.*$tab$work/changed${tab}by hand\$"
expect "${tab}3 temporary folders of sessions of all projects, each one below 10 MB$tab-\$"
expect "$tab$session_git${tab}with git repositories or worktrees\$"
expect "$tab$large_one${tab}of an unknown project\$"
expect "$tab$large_two${tab}of an unknown project\$"
! grep -qF "$own" <(tail -n +2 "$work/out") || fail "the present session is in the list"
grep -q "untracked files" "$work/err" || fail "the reason for the changed worktree is missing"

old="$(number_of "$work/old$tab")"
changed="$(number_of "$work/changed$tab")"
group="$(number_of "3 temporary folders")"

sh "$script" show "$choice" "$group" >"$work/out"
[[ "$(wc -l <"$work/out" | tr -d ' ')" == 3 ]] || fail "the row does not show its 3 folders"
one="$(number_of "$session_one$tab")"
two="$(number_of "$session_two$tab")"
[[ "$one" == "$group".* ]] || fail "the number $one does not belong to the row $group"

# --- A wrong number stops everything ---

for wrong in 0 99 "$group.4" "$old-$changed" all; do
  result=0
  sh "$script" run "$choice" "$old" "$wrong" >"$work/out" 2>"$work/err" || result=$?
  [[ "$result" == 2 && -d "$work/old" ]] || fail "run with the number $wrong gave $result, or removed something"
done

# --- Only what the numbers name goes ---

echo text >"$session_two/new"
run_choice "$old" "$changed" "$one" "$two" "$one"
expect "^removed$tab$old${tab}worktree$tab$work/old$tab"
expect "^skipped$tab$changed${tab}worktree$tab"
expect "^removed$tab$one${tab}folder$tab"
expect "^skipped$tab$two${tab}folder$tab"
[[ "$(wc -l <"$work/out" | tr -d ' ')" == 5 ]] || fail "there is not one line for each number and the total"
grep -q "remove it by hand" "$work/err" || fail "nothing says that the user must remove the worktree"
grep -q "changed after the list" "$work/err" || fail "nothing says that the folder changed"
[[ ! -e "$work/old" && ! -e "$session_one" ]] || fail "a chosen thing is still there"
[[ -f "$work/changed/file" && -f "$session_two/new" ]] || fail "a thing that had to stay is gone"
[[ -d "$session_three" && -d "$session_git/repo" && -f "$work/gradle/caches/file" ]] ||
  fail "a thing that nobody chose is gone"
git -C "$work/repo" rev-parse -q --verify refs/heads/old >/dev/null || fail "the branch is gone"

# --- A cache, a whole row, and a thing that changed its group ---

git -C "$work/changed" add file
git -C "$work/changed" commit -q -m file
run_list
gradle="$(number_of "${tab}gradle$tab")"
group="$(number_of "2 temporary folders")"
changed="$(number_of "$work/changed$tab")"
echo text >"$work/changed/new"
run_choice "$gradle" "$group" "$changed"
expect "^cleaned$tab$gradle${tab}cache${tab}gradle${tab}1.9 MB\$"
expect "^skipped$tab$changed$tab"
grep -q "it is in the group data now" "$work/err" || fail "nothing says that the worktree changed its group"
grep -q "?? new" "$work/err" || fail "nothing names the file that keeps the worktree"
[[ ! -e "$work/gradle/caches" && ! -e "$session_two" && ! -e "$session_three" ]] || fail "a chosen thing is still there"
[[ -f "$work/changed/new" && -d "$session_git/repo" ]] || fail "a thing that had to stay is gone"

# --- A program and the worktree in which it works, which has a lower number ---

make_old() {
  git -C "$work/repo" worktree add -q "$work/old" old
  touch -t 202001010000 "$work/old/file" "$work/old/.git" "$work/old"
}

make_old
# Without a terminal, as a program that an earlier session left.
program="$(perl -MPOSIX -e '
  chdir shift @ARGV or die;
  my $pid = fork;
  if ($pid) { print $pid; exit }
  POSIX::setsid();
  open STDOUT, ">", "/dev/null";
  open STDERR, ">", "/dev/null";
  exec "sleep", "300"' "$work/old" </dev/null)"
run_list
old="$(number_of "$work/old$tab")"
sleeper="$(number_of "${tab}program$tab-${tab}0$tab$program$tab")"
[[ "$old" -lt "$sleeper" ]] || fail "the program comes before the worktree in the list, so this shows nothing"
run_choice "$old" "$sleeper"
expect "^stopped$tab$sleeper${tab}program$tab$program$tab"
expect "^removed$tab$old${tab}worktree$tab$work/old$tab"
program=""

# --- An effort whose session still runs ---

sleep 300 &
program=$!
start="$(LC_ALL=C sh -euc '. "$1"; program_start "$2"' sh "${script%/*}/common.sh" "$program")"
id=kit-test-000000000000
mkdir -p "$XDG_STATE_HOME/agent-kit"
printf '%s\t%s\n' id "$id" status running project "$work/repo" folder "$work/$id" owner "$program$tab$start" \
  >"$XDG_STATE_HOME/agent-kit/$id"
run_list
expect "^[0-9]*${tab}maybe-in-use${tab}effort$tab.*$tab$id${tab}by hand\$"
effort="$(number_of "$id$tab")"
run_choice "$effort"
expect "^skipped$tab$effort${tab}effort$tab$id$tab"
grep -q "still runs, the program $program" "$work/err" || fail "nothing says that the session of the effort still runs"
[[ -f "$XDG_STATE_HOME/agent-kit/$id" ]] || fail "the state file of the effort is gone"
kill "$program"
wait "$program" 2>/dev/null || true
program=""
rm "$XDG_STATE_HOME/agent-kit/$id"

# --- The last search fails, because its folder is gone ---

make_old
(cd "$work/repo" && sh "$script" list --session "$own/scratchpad" "$work/old" >"$work/out" 2>"$work/err")
choice="$(sed -n "s/^choice$tab//p" "$work/out")"
old="$(number_of "$work/old$tab")"
result=0
sh "$script" run "$choice" "$old" >"$work/out" 2>"$work/err" || result=$?
[[ "$result" == 1 && ! -e "$work/old" ]] || fail "run gave $result, or the worktree is still there"
expect "^unknown$tab$old${tab}worktree$tab$work/old$tab-\$"
expect "^total$tab.*${tab}0 KB\$"
[[ -d "$large_one" && -d "$large_two" ]] || fail "a scratchpad that nobody chose is gone"

echo "cleanup-choice: ok"
