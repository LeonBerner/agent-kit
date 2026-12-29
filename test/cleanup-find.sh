#!/usr/bin/env bash
# Runs on macOS, or on Linux with bubblewrap, as the current user. It uses the Docker of DOCKER_HOST or of the current
# context, and skips that part if Docker does not run. It needs internet if Docker does not have the image below.
#
# The script under test only reads, but the test also runs commands that it prints. So the test runs itself again in a
# sandbox that can stop only its own programs and can write only in its own folder. Docker is outside of the sandbox,
# so the test uses a docker command that changes only the things of this test.
set -euo pipefail

cd "$(dirname "$0")/.."

base="busybox:1.37"
tab=$'\t'

fail() {
  echo "cleanup-find: $*" >&2
  exit 1
}

# --- The sandbox, as in effort.sh ---

if [[ "${1:-}" != --in-sandbox ]]; then
  work="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/cleanup-find.XXXXXX")" && pwd -P)"
  if [[ "$(uname)" == Darwin ]]; then
    # ps has the setuid bit, and macOS starts such a program only without a sandbox. The shell of macOS keeps a
    # here-document in /var/tmp, and first checks if it can write to that folder.
    sandbox=(sandbox-exec -D "work=$work" -p '(version 1)
      (allow default)
      (deny file-write*)
      (allow file-write* (subpath (param "work")) (subpath "/dev")
        (literal "/private/var/tmp") (regex #"^/private/var/tmp/sh-thd"))
      (deny signal)
      (allow signal (target same-sandbox))
      (allow process-exec (literal "/bin/ps") (with no-sandbox))')
  else
    sandbox=(bwrap --ro-bind / / --dev /dev --proc /proc --bind "$work" "$work" --unshare-pid --die-with-parent)
  fi
  if ! "${sandbox[@]}" true; then
    rm -rf "$work"
    fail "this test needs sandbox-exec on macOS or bwrap on Linux, and cannot run inside another sandbox"
  fi
  exec "${sandbox[@]}" "$BASH" "$PWD/test/cleanup-find.sh" --in-sandbox "$work" "$PPID"
fi

root="$2"
[[ -d "$root" ]] || fail "start this test without arguments"
! kill -0 "$3" 2>/dev/null || fail "the sandbox does not protect other programs"
[[ ! -w "$PWD" ]] || fail "the sandbox does not protect other files"

# --- The end ---

docker=""
jobs=()
docker_runs=""
pulls_base=""
tag="t$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')"

# Prints the containers, volumes and images that this test made.
docker_things() {
  "$docker" ps -aq --filter "label=kit.test=$tag"
  "$docker" volume ls -q --filter "label=kit.test=$tag"
  "$docker" image ls -aq --filter "label=kit.test=$tag"
}

remove_docker_things() {
  local id
  for id in $("$docker" ps -aq --filter "label=kit.test=$tag"); do "$docker" rm -fv "$id"; done
  for id in $("$docker" volume ls -q --filter "label=kit.test=$tag"); do "$docker" volume rm "$id"; done
  for id in $("$docker" image ls -q --filter "label=kit.test=$tag" | sort -u); do "$docker" image rm -f "$id"; done
  [[ -z "$pulls_base" ]] || "$docker" image rm "$base"
}

cleanup() {
  local result=$? file left job
  trap '' INT TERM
  trap - EXIT
  set +e
  for job in ${jobs[@]+"${jobs[@]}"}; do kill -KILL -- "-$job"; done 2>/dev/null
  wait 2>/dev/null
  for file in "$root"/*/programs/*.pid; do
    [[ ! -s "$file" ]] || kill -KILL "$(cat "$file")" 2>/dev/null
  done
  if [[ -n "$docker_runs" ]]; then
    remove_docker_things >/dev/null 2>&1
    left="$(docker_things 2>&1)"
    if [[ -n "$left" ]]; then
      echo "cleanup-find: these things of the test are still in Docker, with the label kit.test=$tag:" >&2
      echo "$left" >&2
      result=1
    fi
  fi
  chmod 700 "$root"/*/all/unreadable 2>/dev/null
  rm -rf "$root"
  exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# --- The surroundings of the script ---

mkdir "$root/home" "$root/docker" "$root/tools" "$root/guard" "$root/no-docker" "$root/half-docker" "$root/no-lsof"

# This only reads the settings of the Docker command, so it must come before HOME changes.
docker="$(command -v docker || true)"
if [[ -n "$docker" ]]; then
  DOCKER_HOST="${DOCKER_HOST:-$("$docker" context inspect --format '{{.Endpoints.docker.Host}}')}"
  export DOCKER_HOST
fi

export HOME="$root/home" DOCKER_CONFIG="$root/docker"
export GIT_CONFIG_NOSYSTEM=1
unset DOCKER_CONTEXT XDG_CONFIG_HOME GIT_CONFIG_GLOBAL GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
# The test sets the ID of a session itself, where it needs one.
unset CLAUDE_CODE_SESSION_ID

# All the standard tools without Docker, because on Linux they are in the same folder.
# The git of macOS in /usr/bin only finds the real one, and writes a cache outside of the sandbox each time.
git="$(command -v git)"
[[ "$git" != /usr/bin/git || "$(uname)" != Darwin ]] || git="$(xcrun -f git 2>/dev/null)"
printf '#!/bin/sh\nexec "%s" "$@"\n' "$git" >"$root/tools/git"
chmod +x "$root/tools/git"
for folder in /usr/bin /bin /usr/sbin /sbin; do
  ln -s "$folder"/* "$root/tools/" 2>/dev/null || true
done
rm -f "$root/tools"/docker*
export PATH="$root/tools"

# Refuses a change of a thing that does not carry the random tag of this test.
cat >"$root/guard/docker" <<END
#!$BASH
real="$docker" tag="$tag" refused="$root/refused"
END
cat >>"$root/guard/docker" <<'END'
all="$*"
refuse() {
  echo "docker $all" >>"$refused"
  echo "the test refused: docker $all" >&2
  exit 1
}
call=("$@")
case "${1:-}" in container | volume | network | image) shift ;; esac
verb="${1:-}"
[[ $# == 0 ]] || shift
case "$verb" in
  "" | --version | version | info | ps | ls | list | images | inspect) ;;
  context | system) [[ "${1:-}" =~ ^(show|ls|inspect|df|info)$ ]] || refuse ;;
  rm | remove | rmi | stop | kill)
    while [[ $# -gt 0 ]]; do
      case "$1" in
        -t | --time | --timeout | -s | --signal) shift ;;
        -*) ;;
        *)
          if thing="$("$real" inspect "$1" 2>/dev/null)"; then
            [[ "$thing" == *"$tag"* ]] || refuse
          fi
          ;;
      esac
      [[ $# == 0 ]] || shift
    done
    ;;
  *) refuse ;;
esac
# Docker can print a warning although it succeeds.
echo "WARNING: this is a warning of the test" >&2
exec "$real" "${call[@]}"
END

# A Docker that does not run, and one that runs but cannot list its volumes.
cat >"$root/no-docker/docker" <<'END'
#!/bin/sh
echo "Cannot connect to the Docker daemon at unix:///nonexistent. Is the docker daemon running?" >&2
exit 1
END
cat >"$root/half-docker/docker" <<'END'
#!/bin/sh
case "$*" in
  *volume* | "system df"*) echo "Error response from daemon: a failure of the test" >&2; exit 1 ;;
  version* | info*) echo 29.0.0 ;;
esac
END
printf '#!/bin/sh\nexit 1\n' >"$root/no-lsof/lsof"
chmod +x "$root/guard/docker" "$root/no-docker/docker" "$root/half-docker/docker" "$root/no-lsof/lsof"

# The scripts run from a folder with a quote in its name, because the command for an effort has their path. The stand-in
# for caches.sh gives known sizes, and keeps the test away from the real caches.
kit="$root/the user's kit"
scripts="$kit/skills/cleanup/scripts"
mkdir -p "$kit/skills"
cp -R skills/cleanup "$kit/skills/"
cat >"$scripts/caches.sh" <<'END'
#!/bin/sh
printf 'go-build\t/caches/go build\t1234\tgo clean -cache\tThis frees all of it.\n'
printf "maven\t/caches/m2\t56\trm -rf '/caches/m2'\tBuilds that are not released get lost.\n"
printf 'docker-build\t-\t78\tdocker builder prune -af\tThis frees all of it.\n'
END
chmod +x "$scripts/caches.sh"

git init -q -b main "$root/project"
git -C "$root/project" config user.name Test
git -C "$root/project" config user.email test@example.com
# With this setting, git itself does not see an untracked file.
git -C "$root/project" config status.showUntrackedFiles no
printf '%s\n' node_modules/ dist/ settings.local rebuild/ >"$root/project/.gitignore"
echo one | tee "$root/project/README" >"$root/project/assumed.conf"
git -C "$root/project" add -A
git -C "$root/project" commit -qm one

# A name with all that a shell, printf, awk and read can change. Without its last space, it is another name.
nasty=$'it\'s "a"  $(touch pwned) `touch pwned` ; \\n \\t * & end '

# --- Helpers ---

wrong() {
  echo "cleanup-find: $test: $*" >&2
  failures=$((failures + 1))
}

# Prints each file of the sample with its mode, size and date.
snapshot() {
  local paths=("$work/trees" "$work/elsewhere" "$XDG_STATE_HOME" "$CLAUDE_CODE_TMPDIR/")
  [[ ! -d "$project" ]] || paths+=("$project")
  [[ ! -d "$work/all" ]] || paths+=("$work/all")
  perl -MFile::Find -e 'find({ no_chdir => 1, wanted => sub {
    my @stat = lstat;
    print join(" ", -d _ ? "folder" : @stat[2, 7, 9], $_), "\n";
  } }, @ARGV)' "${paths[@]}" 2>/dev/null | sort
}

# Runs find.sh from the folder $from. Sets code. The output is in the files out and err. The shell that calls find.sh
# stays in that folder, as the one of a session does.
run_find() {
  code=0
  (
    cd "${from:-$work/elsewhere}"
    sh "$scripts/find.sh" "$@"
    exit $?
  ) >"$work/out" 2>"$work/err" </dev/null || code=$?
}

# Checks what must be true for each line, whatever the test is about.
check_lines() {
  awk -F '\t' '
    NF != 6 { print "it does not have 6 fields: " $0; next }
    $1 !~ /^(old|data|maybe-in-use|age-unknown|cache)$/ { print "unknown group: " $0 }
    $2 == "" || $5 == "" || $6 == "" { print "an empty field: " $0 }
    $3 !~ /^(0|[1-9][0-9]*|-)$/ || $4 !~ /^(0|[1-9][0-9]*|-)$/ { print "the size or the age is not a number: " $0 }
    $1 == "old" && $2 !~ /^(effort|worktree)$/ { print "only an effort or a worktree can be old: " $0 }
    $6 ~ /worktree remove .*(--force|-f )/ { print "the command deletes work: " $0 }' "$work/out" >"$work/lines"
  [[ ! -s "$work/lines" ]] || wrong "a line is wrong: $(cat "$work/lines")"
}

find_leftovers() {
  local before
  before="$(snapshot)"
  run_find "$@"
  [[ "$code" == 0 ]] || wrong "exit code $code, not 0: $(tail -n 3 "$work/err")"
  [[ "$(snapshot)" == "$before" ]] ||
    wrong "find.sh changed something: $(diff <(echo "$before") <(snapshot) | head -n 5)"
  check_lines
}

# Prints the lines for a name. The name of a program is its process ID, maybe with more text.
lines_for() {
  name="$1" awk -F '\t' '
    BEGIN { name = ENVIRON["name"]; pid = name ~ /^[0-9]+$/ }
    pid && $2 == "program" && $5 ~ ("(^|[^0-9A-Za-z.])" name "([^0-9A-Za-z.]|$)") { print }
    !pid && $5 == name { print }' "$work/out"
}

field() {
  lines_for "$2" | head -n 1 | cut -f "$1"
}

# Usage: expect <group> <name> [<age in days>]
expect() {
  local groups
  groups="$(lines_for "$2" | cut -f 1 | sort -u)"
  if [[ "$groups" != "$1" ]]; then
    wrong "the group of '$2' is '${groups:-missing}', not $1"
    return 0
  fi
  [[ -z "${3:-}" || "$(field 4 "$2")" == "$3" ]] || wrong "the age of '$2' is '$(field 4 "$2")', not $3"
}

# Usage: expect_size <name> <smallest size> <largest size>
expect_size() {
  local size
  size="$(field 3 "$1")"
  [[ "$size" =~ ^[0-9]+$ && "$size" -ge "$2" && "$size" -le "$3" ]] || wrong "the size of '$1' is '$size', not $2 to $3"
}

never_old() {
  [[ "$(lines_for "$1" | cut -f 1)" != *old* ]] || wrong "'$1' has the group old: $2"
}

expect_missing() {
  [[ -z "$(lines_for "$1")" ]] || wrong "there is a line for '$1': $2"
}

expect_no_command() {
  [[ "$(lines_for "$1" | cut -f 6 | sort -u)" == - ]] || wrong "the command for '$1' is not '-': $(field 6 "$1")"
}

# No line can be about the folder, a part of it, or a folder that holds it.
expect_left_out() {
  local lines
  lines="$(path="$1" awk -F '\t' '
    BEGIN { path = ENVIRON["path"] }
    $5 == path || index($5, path "/") == 1 || ($5 != "/" && index(path, $5 "/") == 1) { print }' "$work/out")"
  [[ -z "$lines" ]] || wrong "the folder $1 is in the list: $lines"
}

# Usage: expect_named <text>...
expect_named() {
  local text
  for text in "$@"; do
    grep -qF -- "$text" "$work/err" || wrong "stderr does not name '$text'"
  done
}

# Runs the command for a name from another folder, as a user does it later. Sets code.
run_command() {
  local command
  command="$(field 6 "$1")"
  code=1
  if [[ -z "$command" || "$command" == - ]]; then
    wrong "there is no command for '$1'"
    return 0
  fi
  code=0
  (cd "$work/elsewhere" && exec sh -c "$command") >"$work/run" 2>&1 </dev/null || code=$?
  [[ ! -e "$work/elsewhere/pwned" ]] || wrong "the command for '$1' ran a part of the name: $command"
}

# Usage: aged <days> <path>... Makes all that is in the paths as old as that, and one hour more.
aged() {
  local stamp
  stamp="$(perl -MPOSIX -e 'print strftime("%Y%m%d%H%M.%S", localtime(time - $ARGV[0] * 86400 - 3600))' "$1")"
  shift
  find "$@" -exec touch -h -t "$stamp" {} +
}

# Usage: add_tree <path> [<option of git worktree add>...]. Without options, it makes a branch.
add_tree() {
  local path="$1"
  shift
  branches=$((branches + 1))
  [[ $# -gt 0 ]] || set -- -b "work-$branches"
  git -C "$project" worktree add -q "$@" "$path"
}

effort() {
  sh "$scripts/effort.sh" "$@" >"$work/effort" 2>&1 </dev/null || fail "effort.sh $1 failed: $(cat "$work/effort")"
}

# Usage: begin <name>. Sets id, state and folder.
begin() {
  effort begin "$1" "$project"
  read_effort
}

# Usage: begin_in_session <name>. The same, but a pretend session starts the effort. It is a shell with the name claude
# that goes on as the program "session", and no real session is above it.
begin_in_session() {
  ln -s "$BASH" "$work/names/claude"
  # shellcheck disable=SC2016
  in_session "$work/elsewhere" claude -c 'sh "$1" begin "$2" "$3" >"$4" 2>&1; . "$5" session' claude \
    "$scripts/effort.sh" "$1" "$project" "$work/effort" "$root/program"
  expect_started session
  read_effort
  [[ -f "$state" ]] || fail "effort.sh begin failed: $(cat "$work/effort")"
}

read_effort() {
  id="$(sed -n "s/^id$tab//p" "$work/effort")"
  state="$(sed -n "s/^state$tab//p" "$work/effort")"
  folder="$(sed -n "s/^folder$tab//p" "$work/effort")"
}

add_effort_tree() {
  effort worktree "$id" "$1"
  add_tree "$1"
  effort made "$id" "$1"
}

# Usage: wait_until <command>...
wait_until() {
  local tries=0
  until "$@"; do
    tries=$((tries + 1))
    [[ "$tries" -lt 400 ]] || return 1
    sleep 0.05
  done
}

# Each program answers each line in its pipe, and ends after five minutes without one.
cat >"$root/program" <<'END'
programs="$PROGRAMS"
mkfifo "$programs/$1.in"
echo "$$" >"$programs/$1.pid"
while read -r -t 300 line; do echo "$line" >"$programs/$1.answer"; done <>"$programs/$1.in"
END

# Usage: in_session <folder> <command>... Runs it without a terminal and without a parent.
in_session() {
  PATH="$work/names:$PATH" perl -MPOSIX -e '
    chdir shift @ARGV or die;
    fork and exit;
    POSIX::setsid();
    exec @ARGV or die' "$@" </dev/null >/dev/null 2>&1
}

# Usage: start <folder> <name> [<argument>...]. Sets pid.
start() {
  ln -s "$BASH" "$work/names/$2"
  in_session "$1" "$2" "$root/program" "${@:2}"
  expect_started "$2"
}

expect_started() {
  wait_until test -s "$work/programs/$1.pid" || fail "the program $1 of the test did not start"
  pid="$(cat "$work/programs/$1.pid")"
}

# Usage: start_in_terminal <folder> <name>. Sets pid.
start_in_terminal() {
  # macOS and Linux have different options for a command in a new terminal.
  if [[ "$(uname)" == Darwin ]]; then
    (cd "$1" && exec script -q /dev/null "$BASH" "$root/program" "$2") </dev/null >/dev/null 2>&1 &
  else
    (cd "$1" && exec script -qec "$(printf '%q ' "$BASH" "$root/program" "$2")" /dev/null) </dev/null >/dev/null 2>&1 &
  fi
  expect_started "$2"
}

# A program that got a signal to end can still exist for a moment, but it does not answer.
expect_runs() {
  rm -f "$work/programs/$1.answer"
  echo ping 1<>"$work/programs/$1.in"
  wait_until answered_or_gone "$1" || true
  [[ -s "$work/programs/$1.answer" ]] || wrong "the program $1 does not run any more"
}

answered_or_gone() {
  [[ -s "$work/programs/$1.answer" ]] || is_gone "$1"
}

is_gone() {
  ! kill -0 "$(cat "$work/programs/$1.pid")" 2>/dev/null
}

# --- The tests ---

wrong_arguments_are_refused() {
  find_leftovers "$work/elsewhere"
  touch "$work/a file"
  expect_refused "$work/no such folder"
  expect_refused "$work/a file"
  expect_refused ""
  expect_refused "$work/elsewhere" "$work/trees"
  expect_refused --all
  expect_refused --session
  # A mistake in this folder would put the present session in the list.
  expect_refused --session "$work/no such folder" "$work/elsewhere"
}

expect_refused() {
  run_find "$@"
  [[ "$code" == 2 ]] || wrong "find.sh $*: exit code $code, not 2"
  [[ ! -s "$work/out" && -s "$work/err" ]] || wrong "find.sh $*: it prints a list, or no message"
}

worktrees_are_grouped_by_what_gets_lost() {
  local trees="$work/trees" name commit
  add_tree "$trees/clean"
  mkdir -p "$trees/clean/node_modules" "$trees/clean/packages/one/dist"
  head -c 300000 /dev/urandom >"$trees/clean/node_modules/file"
  touch "$trees/clean/packages/one/dist/file"
  add_tree "$trees/detached" --detach
  add_tree "$trees/newer"
  add_tree "$trees/built today"
  mkdir -p "$trees/built today/node_modules/.cache"
  add_tree "$trees/untracked"
  mkdir "$trees/untracked/new"
  echo text >"$trees/untracked/new/draft.txt"
  add_tree "$trees/untracked today"
  add_tree "$trees/changed"
  echo changed >"$trees/changed/README"
  add_tree "$trees/ignored"
  mkdir "$trees/ignored/node_modules"
  echo secret >"$trees/ignored/settings.local"
  add_tree "$trees/similar"
  mkdir "$trees/similar/rebuild"
  echo text >"$trees/similar/rebuild/result.txt"
  add_tree "$trees/commit" --detach
  git -C "$trees/commit" commit -q --allow-empty -m lost-commit
  commit="$(git -C "$trees/commit" rev-parse --short HEAD)"
  add_tree "$trees/assumed"
  git -C "$trees/assumed" update-index --assume-unchanged assumed.conf
  echo changed >"$trees/assumed/assumed.conf"
  # This merge changes no file, so git status lists nothing.
  add_tree "$trees/merge"
  git -C "$project" update-ref refs/heads/side "$(git -C "$project" commit-tree -p main -m side 'main^{tree}')"
  git -C "$trees/merge" merge -q --no-ff --no-commit side >/dev/null 2>&1
  add_tree "$trees/locked"
  git -C "$project" worktree lock "$trees/locked"
  add_tree "$trees/broken"
  echo broken >"$(git -C "$trees/broken" rev-parse --absolute-git-dir)/index"
  add_tree "$trees/removed by hand"
  rm -rf "$trees/removed by hand"
  aged 9 "$project" "$trees"
  aged 6 "$trees/newer"
  touch "$trees/built today/node_modules/.cache/file" "$trees/untracked today/draft-of-today.txt"

  find_leftovers "$project"
  expect old "$trees/clean" 9
  expect_size "$trees/clean" 293 400
  expect old "$trees/detached" 9
  expect maybe-in-use "$trees/newer" 6
  expect maybe-in-use "$trees/built today" 0
  expect maybe-in-use "$trees/locked"
  for name in untracked "untracked today" changed ignored similar commit assumed merge; do
    expect data "$trees/$name"
    expect_named "$trees/$name"
  done
  expect_named draft.txt draft-of-today.txt README settings.local rebuild assumed.conf
  grep -qe lost-commit -e "$commit" "$work/err" || wrong "stderr does not name the commit that gets lost"
  for name in untracked "untracked today" changed locked; do expect_no_command "$trees/$name"; done
  never_old "$trees/broken" "git cannot say what gets lost"
  expect_missing "$project" "it is the project itself"
}

the_command_for_a_worktree_removes_only_that_one() {
  local tree="$work/trees/$nasty" other="$work/trees/${nasty% }" refs
  mv "$project" "$work/project $nasty"
  project="$work/project $nasty"
  add_tree "$tree"
  add_tree "$other"
  aged 9 "$project" "$work/trees"
  refs="$(git -C "$project" for-each-ref)"
  find_leftovers "$project"
  expect old "$tree"
  expect old "$other"

  # The user can work there again before the command runs.
  echo text >"$tree/draft.txt"
  run_command "$tree"
  [[ -f "$tree/draft.txt" ]] || wrong "the command deleted a file that is newer than the list"
  rm -f "$tree/draft.txt"
  run_command "$tree"
  [[ "$code" == 0 && ! -e "$tree" ]] || wrong "the command did not remove the worktree: $(cat "$work/run")"
  [[ -f "$other/README" ]] || wrong "the command removed another worktree"
  [[ -f "$project/README" ]] || wrong "the command removed the project"
  [[ "$(git -C "$project" for-each-ref)" == "$refs" ]] || wrong "the command changed the branches"
}

the_command_for_a_worktree_refuses_newer_ignored_files() {
  local trees="$work/trees" name before
  for name in unchanged added added-deeper changed changed-in-folder; do
    add_tree "$trees/$name"
    mkdir -p "$trees/$name/rebuild/deep"
    echo one >"$trees/$name/settings.local"
    echo one | tee "$trees/$name/rebuild/result.txt" >"$trees/$name/rebuild/deep/result.txt"
  done
  aged 9 "$project" "$trees"
  find_leftovers "$project"
  # These have the same size as before.
  echo two >"$trees/changed/settings.local"
  echo two >"$trees/changed-in-folder/rebuild/result.txt"
  echo two >"$trees/added/rebuild/second.txt"
  echo two >"$trees/added-deeper/rebuild/deep/second.txt"
  for name in added added-deeper changed changed-in-folder; do
    expect data "$trees/$name"
    before="$(contents "$trees/$name")"
    run_command "$trees/$name"
    [[ "$code" != 0 ]] || wrong "the command for '$name' did not refuse"
    [[ "$(contents "$trees/$name")" == "$before" ]] || wrong "the command for '$name' deleted files"
  done
  run_command "$trees/unchanged"
  [[ "$code" == 0 && ! -e "$trees/unchanged" ]] ||
    wrong "the command did not remove the worktree that did not change: $(cat "$work/run")"
}

# Usage: contents <path>...
contents() {
  find "$@" -type f -exec cksum {} + 2>/dev/null | sort || true
}

a_worktree_in_which_a_program_runs_is_not_old() {
  local trees="$work/trees"
  add_tree "$trees/here"
  # lsof writes this letter in another way.
  add_tree "$trees/prøve"
  add_tree "$trees/prøve-2"
  mkdir -p "$trees/prøve/node_modules/tool"
  start "$trees/prøve/node_modules/tool" tree-server
  aged 9 "$project" "$trees"
  from="$trees/here" find_leftovers
  never_old "$trees/here" "the session works there"
  never_old "$trees/prøve" "a program works there"
  expect old "$trees/prøve-2"
}

all_projects_below_the_folder_are_searched() {
  local first="$work/all/one project" second="$work/all/deep/er/two" outside="$work/all-2" name
  mkdir -p "$work/all/deep/er" "$work/all/unreadable"
  for name in "$first" "$second" "$outside"; do
    cp -R "$project" "$name"
    git -C "$name" worktree add -q --detach "$work/trees/of ${name##*/}"
  done
  aged 9 "$work/all" "$outside" "$work/trees"
  chmod 000 "$work/all/unreadable"
  from="$work" find_leftovers all
  chmod 700 "$work/all/unreadable"
  expect old "$work/trees/of one project"
  expect old "$work/trees/of two"
  expect_missing "$work/trees/of all-2" "its project is not below the folder"
  run_command "$work/trees/of two"
  [[ ! -e "$work/trees/of two" ]] || wrong "the command did not remove the worktree: $(cat "$work/run")"
  [[ -f "$work/trees/of one project/README" ]] || wrong "the command removed the worktree of another project"
}

a_tab_or_a_new_line_gives_no_command() {
  local trees="$work/trees"
  add_tree "$trees/tab${tab}name"
  add_tree "$trees/line"$'\n'"old${tab}worktree${tab}1${tab}99${tab}forged${tab}touch pwned"
  # Without its second line, this name is the project of a session that runs.
  mkdir -p "$claude/-runs/$session_a/tasks" "$claude/-runs"$'\n'"no more/$session_b/tasks"
  start "$claude/-runs/$session_a/tasks" session-server
  aged 9 "$project" "$trees" "$claude"
  find_leftovers "$project"
  expect_only_without_command "$trees/tab"
  expect_only_without_command "$trees/line"
  expect_only_without_command "$claude/-runs"
  ! grep -qF "${tab}touch pwned" "$work/out" || wrong "a name made a line of its own"
}

# There must be a line for a name that starts like this, and no such line can have a command.
expect_only_without_command() {
  start="$1" awk -F '\t' '
    index($5, ENVIRON["start"]) == 1 { if ($6 == "-") found = 1; else bad = 1 }
    END { exit bad || !found }' "$work/out" || wrong "the line for '$1...' is missing, or it has a command"
}

efforts_are_grouped_by_age_and_work() {
  local trees="$work/trees" old old_folder kept active recent work_id finished
  begin old
  old="$id" old_folder="$folder"
  add_effort_tree "$trees/of old"
  effort worktree "$id" "$trees/never made"
  begin kept
  kept="$id"
  add_effort_tree "$trees/of kept"
  touch "$trees/of kept/draft.txt"
  effort remove "$id"
  rm "$trees/of kept/draft.txt"
  begin active
  active="$id"
  add_effort_tree "$trees/of active"
  mkdir "$trees/of active/node_modules"
  begin work
  work_id="$id"
  add_effort_tree "$trees/of work"
  echo secret >"$trees/of work/settings.local"
  begin finished
  finished="$id"
  effort remove "$id"
  begin recent
  recent="$id"
  add_effort_tree "$trees/of recent"
  aged 9 "$project" "$trees" "$XDG_STATE_HOME" "$TMPDIR"
  touch "$trees/of active/node_modules/file" "$state"

  # An effort is in the list wherever its project is.
  find_leftovers "$work/elsewhere"
  expect old "$old" 9
  expect old "$kept" 9
  expect maybe-in-use "$active" 0
  expect maybe-in-use "$recent" 0
  expect data "$work_id"
  expect_named settings.local
  expect_missing "$finished" "nothing of it is left"

  run_command "$old"
  grep -qxF "status${tab}finished" "$work/run" || wrong "the command did not finish the effort: $(cat "$work/run")"
  [[ ! -e "$trees/of old" && ! -e "$old_folder" ]] || wrong "the command did not remove the things of the effort"
  for id in kept active work recent; do
    [[ -f "$trees/of $id/README" ]] || wrong "the command removed the worktree of the effort $id"
  done
}

an_effort_of_another_running_session_has_no_command() {
  begin_in_session owned
  aged 9 "$XDG_STATE_HOME" "$TMPDIR"
  find_leftovers "$work/elsewhere"
  expect maybe-in-use "$id" 9
  expect_no_command "$id"

  kill -KILL "$pid"
  wait_until is_gone session || fail "the session of the test did not end"
  find_leftovers "$work/elsewhere"
  expect old "$id" 9
  run_command "$id"
  grep -qxF "status${tab}finished" "$work/run" || wrong "the command did not finish the effort: $(cat "$work/run")"
}

a_worktree_of_another_running_session_is_not_old() {
  local tree="$work/trees/of a session"
  begin_in_session owned
  add_effort_tree "$tree"
  aged 9 "$project" "$work/trees" "$XDG_STATE_HOME" "$TMPDIR"
  find_leftovers "$project"
  expect maybe-in-use "$tree" 9
  grep -qF "$tree: an effort" "$work/err" || wrong "stderr does not say that an effort uses the worktree"

  kill -KILL "$pid"
  wait_until is_gone session || fail "the session of the test did not end"
  find_leftovers "$project"
  expect old "$tree" 9
}

the_command_for_an_effort_refuses_newer_files() {
  local trees="$work/trees" name before ids=() things i
  local names=(added added-deeper changed unchanged)
  for name in "${names[@]}"; do
    begin "$name"
    ids+=("$id")
    add_effort_tree "$trees/of $name"
    mkdir "$folder/logs"
    echo one | tee "$folder/notes" >"$folder/logs/notes"
  done
  aged 9 "$project" "$trees" "$XDG_STATE_HOME" "$TMPDIR"
  find_leftovers "$work/elsewhere"
  for id in "${ids[@]}"; do expect old "$id"; done
  echo two >"$TMPDIR/${ids[0]}/second"
  echo two >"$TMPDIR/${ids[1]}/logs/second"
  # This has the same size as before.
  echo two >"$TMPDIR/${ids[2]}/notes"
  for i in 0 1 2; do
    things=("$TMPDIR/${ids[$i]}" "$trees/of ${names[$i]}" "$XDG_STATE_HOME/agent-kit/${ids[$i]}")
    before="$(contents "${things[@]}")"
    run_command "${ids[$i]}"
    [[ "$code" != 0 ]] || wrong "the command for '${names[$i]}' did not refuse"
    [[ "$(contents "${things[@]}")" == "$before" ]] ||
      wrong "the command for '${names[$i]}' removed or changed something"
  done
  run_command "${ids[3]}"
  [[ "$code" == 0 && ! -e "$TMPDIR/${ids[3]}" && ! -e "$trees/of unchanged" ]] ||
    wrong "the command did not remove the effort that did not change: $(cat "$work/run")"
}

a_worktree_of_an_active_effort_is_not_old() {
  local trees="$work/trees"
  begin past
  add_effort_tree "$trees/of past"
  begin active
  add_effort_tree "$trees/of active"
  # The effort notes the path as it got it, and git lists the real one.
  ln -s "$trees" "$work/link"
  add_effort_tree "$work/link/by a link"
  # Another worktree of the effort shows the change.
  begin builds
  add_effort_tree "$trees/of builds"
  add_effort_tree "$trees/built today"
  mkdir "$trees/built today/node_modules"
  add_tree "$trees/of active-2"
  aged 9 "$project" "$trees" "$XDG_STATE_HOME" "$TMPDIR"
  aged 6 "$XDG_STATE_HOME/agent-kit/"kit-active-*
  touch "$trees/built today/node_modules/file"
  find_leftovers "$project"
  expect maybe-in-use "$trees/of active"
  expect maybe-in-use "$trees/by a link"
  expect maybe-in-use "$trees/of builds"
  expect old "$trees/of past"
  expect old "$trees/of active-2"
}

the_list_names_the_worktrees_that_go_with_an_effort() {
  local trees="$work/trees" named
  begin named
  add_effort_tree "$trees/goes"
  add_effort_tree "$trees/used"
  add_effort_tree "$trees/stays"
  touch "$trees/stays/draft.txt"
  add_effort_tree "$trees/locked"
  git -C "$project" worktree lock "$trees/locked"
  start "$trees/used" tree-server
  aged 9 "$project" "$trees" "$XDG_STATE_HOME" "$TMPDIR"
  # The worktrees have no line, because their project is not in this folder.
  find_leftovers "$work/elsewhere"
  expect data "$id"
  expect_missing "$trees/goes" "its project is not below the folder"
  named="$(awk -v start="find: the effort $id has these worktrees" '
    /^  / { if (found) print; next }
    { found = index($0, start) == 1 }' "$work/err")"
  [[ "$named" == "  $trees/goes"$'\n'"  $trees/used" ]] || wrong "the list names these worktrees of the effort: '$named'"
  expect_named "find: the effort $id: its command also stops the programs" "deletes its temporary folder $folder"
  run_command "$id"
  [[ ! -e "$trees/goes" && ! -e "$trees/used" ]] || wrong "a named worktree is still there: $(cat "$work/run")"
  [[ -f "$trees/stays/draft.txt" && -e "$trees/locked" ]] || wrong "a worktree that the list did not name is gone"
}

a_program_of_an_effort_has_its_own_line() {
  local in_folder
  begin logs
  add_effort_tree "$work/trees/logs"
  start "$folder" log-server
  in_folder="$pid"
  start "$work/trees/logs" tree-server
  aged 9 "$project" "$work/trees" "$XDG_STATE_HOME" "$TMPDIR"
  find_leftovers "$work/elsewhere"
  expect maybe-in-use "$in_folder"
  expect maybe-in-use "$pid"
  expect maybe-in-use "$id"
  # As if the server wrote it, so the effort needs a new list.
  echo line >"$folder/log"
  run_command "$id"
  [[ "$code" != 0 && -s "$folder/log" ]] || wrong "the command did not refuse a new line in the log"
  expect_runs log-server
  run_command "$in_folder"
  wait_until is_gone log-server || wrong "the command did not stop the program: $(cat "$work/run")"
  expect_runs tree-server
  find_leftovers "$work/elsewhere"
  run_command "$id"
  [[ "$code" == 0 && ! -e "$folder" ]] || wrong "the command did not remove the effort: $(cat "$work/run")"
}

an_effort_has_no_command_while_docker_is_silent() {
  begin silent
  PATH="$root/no-docker:$PATH" find_leftovers "$work/elsewhere"
  expect_no_command "$id"
  expect_named "the effort $id: it has no command, because Docker does not answer" \
    "the effort $id: Start Docker, and then run /kit:cleanup"
  ! grep -qF "is left" "$work/err" || wrong "stderr says that only the state file is left, but the folder exists"

  rmdir "$folder"
  add_effort_tree "$work/trees/silent"
  PATH="$root/no-docker:$PATH" find_leftovers "$work/elsewhere"
  ! grep -qF "is left" "$work/err" || wrong "stderr says that only the state file is left, but a worktree exists"

  git -C "$project" worktree remove "$work/trees/silent"
  PATH="$root/no-docker:$PATH" find_leftovers "$work/elsewhere"
  expect_no_command "$id"
  expect_named "Start Docker, and then run /kit:cleanup" "only its state file $state is left"

  # Now Docker answers and holds nothing, so the list has a command that finishes the effort.
  mkdir "$work/fake"
  printf '#!/bin/sh\ncase "$*" in version*) echo 29.0.0 ;; esac\n' >"$work/fake/docker"
  chmod +x "$work/fake/docker"
  PATH="$work/fake:$PATH" find_leftovers "$work/elsewhere"
  expect maybe-in-use "$id"
  PATH="$work/fake:$PATH" run_command "$id"
  grep -q "^status${tab}finished" "$state" || wrong "the command did not finish the effort: $(cat "$work/run")"
}

a_volume_with_the_name_unclear_is_named() {
  mkdir "$work/fake"
  # The script marks a container that it keeps with the same word.
  cat >"$work/fake/docker" <<'END'
#!/bin/sh
case "$*" in
  version*) echo 29.0.0 ;;
  "volume ls --filter label=kit.effort="*) echo "unclear unclear" ;;
  "volume inspect"*) echo 2026-01-01T00:00:00Z ;;
esac
END
  chmod +x "$work/fake/docker"
  begin volume
  PATH="$work/fake:$PATH" find_leftovers "$work/elsewhere"
  expect data "$id"
  expect_named "  volume unclear"
}

# A session has the folder s/<number> with its scratchpad, and -<project>/<session ID> for its background tasks.
session_a=0a1b2c3d-1111-4111-8111-000000000001
session_b=0a1b2c3d-1111-4111-8111-000000000002
session_c=0a1b2c3d-1111-4111-8111-000000000003

# Usage: add_sessions <folder below $claude>...
add_sessions() {
  local name
  for name in "$@"; do
    case "$name" in
      s/*) mkdir -p "$claude/$name/scratchpad" ;;
      *) mkdir -p "$claude/$name/tasks" "$claude/$name/started" ;;
    esac
  done
}

temporary_folders_of_sessions_hold_data() {
  local nasty_session="-$nasty/$session_a" runs="-a-project/$session_b" others name listed
  listed=("$nasty_session" "-${nasty% }/$session_a" "-a-project/$session_c" s/22222 s/3333)
  add_sessions "${listed[@]}" "$runs" "-prøve/$session_a" s/2222
  others="$CLAUDE_CODE_TMPDIR/claude-$(($(id -u) + 1))/s/4444/scratchpad"
  mkdir -p "$others"
  # These belong to Claude Code itself.
  mkdir -p "$claude/bash-edit-diff/$session_a" "$claude/bundled-skills/1.2.3" "$claude/mut/5555"
  touch "$claude/bash-edit-diff/$session_a/file" "$claude/bundled-skills/1.2.3/file" "$claude/mut/5555/file"
  head -c 300000 /dev/urandom >"$claude/$nasty_session/tasks/output"
  start_in_terminal "$claude/-prøve/$session_a/tasks" typed
  start "$claude/$runs/tasks" task-server
  start "$claude/s/2222/scratchpad" session-server
  aged 9 "$CLAUDE_CODE_TMPDIR"
  touch "$claude/s/3333/scratchpad/notes"

  find_leftovers "$work/elsewhere"
  for name in "${listed[@]}"; do expect data "$claude/$name"; done
  expect_size "$claude/$nasty_session" 293 400
  for name in "$runs" "-prøve/$session_a" s/2222 "bash-edit-diff/$session_a" bundled-skills/1.2.3 mut/5555; do
    expect_left_out "$claude/$name"
  done
  expect_left_out "$others"
  expect maybe-in-use "$pid"

  for name in "$nasty_session" s/22222; do
    run_command "$claude/$name"
    [[ "$code" == 0 && ! -e "$claude/$name" ]] || wrong "the command did not remove $name: $(cat "$work/run")"
  done
  for name in "-${nasty% }/$session_a" "$runs" "-prøve/$session_a" "-a-project/$session_c" s/2222 s/3333; do
    [[ -d "$claude/$name" ]] || wrong "the command removed the folder $name"
  done
}

both_folders_of_the_present_session_are_left_out() {
  local tasks="-a-project/$session_a" others=("-a-project/$session_b" "-b-project/$session_c" s/11112 s/3333) name
  add_sessions "$tasks" s/1111 "${others[@]}"
  aged 9 "$claude"
  ln -s "$CLAUDE_CODE_TMPDIR" "$work/link"
  local link="$work/link/${claude##*/}"

  CLAUDE_CODE_SESSION_ID="$session_a" find_leftovers --session "$claude/s/1111/scratchpad" "$work/elsewhere"
  expect_present "with both" "$tasks" s/1111
  # Claude Code can name the folder by a link, such as /tmp on macOS.
  CLAUDE_CODE_SESSION_ID="$session_a" find_leftovers --session "$link/s/1111/" "$work/elsewhere"
  expect_present "with a link for --session" "$tasks" s/1111
  CLAUDE_CODE_TMPDIR="$work/link" CLAUDE_CODE_SESSION_ID="$session_a" \
    find_leftovers --session "$claude/s/1111" "$work/elsewhere"
  expect_present "with a link for CLAUDE_CODE_TMPDIR" "$tasks" s/1111
  expect_left_out "$link/$tasks"
  expect_left_out "$link/s/1111"

  CLAUDE_CODE_SESSION_ID="$session_a" find_leftovers "$work/elsewhere"
  expect_present "without --session" "$tasks"
  CLAUDE_CODE_SESSION_ID="" find_leftovers "$work/elsewhere"
  expect_present "with an empty ID"
  expect data "$claude/$tasks"
  find_leftovers --session "$claude/s/1111" "$work/elsewhere"
  expect_present "without an ID" s/1111
}

# Usage: expect_present <how it was called> <folder that must be left out>... It uses the others of its caller.
expect_present() {
  local before="$failures" how="$1" name
  shift
  for name in "$@"; do expect_left_out "$claude/$name"; done
  for name in "${others[@]}"; do
    # The path can also have the link.
    [[ "$(cut -f 1,5 "$work/out")" == *"data$tab"*"/${claude##*/}/$name"$'\n'* ]] || wrong "$name is not in the list"
  done
  [[ "$failures" == "$before" ]] || wrong "this was the call $how"
}

programs_are_maybe_in_use() {
  local api name
  mkdir "$project/api" "$project/src" "$project-2"
  start "$project/api" api-server --password=hunter2
  api="$pid"
  start "$project/src" src-server
  start "$project-2" neighbor
  start "$work/elsewhere" unrelated
  start_in_terminal "$project/api" typed
  # The daemons work in another folder, and their name is only in their arguments.
  start "$work/elsewhere" java org.gradle.launcher.daemon.bootstrap.GradleDaemon 8.5
  in_session "$work/elsewhere" java "$root/program" kotlin org.jetbrains.kotlin.daemon.KotlinCompileDaemon
  expect_started kotlin

  find_leftovers "$project/src"
  for name in api-server src-server java kotlin; do expect maybe-in-use "$(cat "$work/programs/$name.pid")"; done
  for name in neighbor unrelated; do expect_missing "$(cat "$work/programs/$name.pid")" "it works elsewhere"; done
  expect_missing "$(cat "$work/programs/typed.pid")" "it has a terminal"
  ! grep -qF hunter2 "$work/out" "$work/err" || wrong "the list shows the arguments of a program"
  expect_named "$(cat "$work/programs/java.pid")" "$(cat "$work/programs/kotlin.pid")" "other sessions"

  run_command "$api"
  if [[ "$code" != 0 ]] || ! wait_until is_gone api-server; then
    wrong "the command did not stop the program: $(cat "$work/run")"
  fi
  for name in src-server neighbor unrelated typed java kotlin; do expect_runs "$name"; done
}

the_age_of_a_program_has_no_leading_zero() {
  local days
  start "$project" old-server
  # A test cannot start a program some days ago, so this ps gives all programs another age.
  mkdir "$work/ps"
  cat >"$work/ps/ps" <<'END'
#!/bin/sh
case "$*" in
  *etime*) /bin/ps "$@" | sed -E "s/([0-9]+-)?([0-9]+:)?[0-9][0-9]:[0-9][0-9]( |\$)/$DAYS-03:04:05\3/" ;;
  *) exec /bin/ps "$@" ;;
esac
END
  chmod +x "$work/ps/ps"
  # A shell can also read 08 as a wrong octal number.
  for days in 08 10; do
    DAYS="$days" PATH="$work/ps:$PATH" find_leftovers "$project"
    expect maybe-in-use "$pid" "${days#0}"
  done
}

the_session_that_asks_is_not_a_leftover() {
  local own
  cat >"$work/session" <<'END'
code=0
echo "$PPID $$" >"$2/session.pids"
sh "$1" "$PWD" >"$2/out" 2>"$2/err" || code=$?
echo "$code" >"$2/session.code"
END
  # shellcheck disable=SC2016
  in_session "$project" "$BASH" -c '"$BASH" "$@"; true' - "$work/session" "$scripts/find.sh" "$work"
  wait_until test -s "$work/session.code" || wrong "the session did not end"
  [[ "$(cat "$work/session.code")" == 0 ]] || wrong "exit code $(cat "$work/session.code"), not 0"
  check_lines
  for own in $(<"$work/session.pids"); do
    [[ "$(field 6 "$own")" =~ ^-?$ ]] || wrong "a command stops the session that asks: $(field 6 "$own")"
  done
}

# On Linux, the script can find the programs without lsof, and then this only repeats what other tests show.
unknown_programs_make_nothing_old() {
  add_tree "$work/trees/busy"
  add_sessions s/2222
  start "$work/trees/busy" tree-server
  start "$claude/s/2222/scratchpad" session-server
  aged 9 "$project" "$work/trees" "$claude"
  PATH="$root/no-lsof:$PATH" find_leftovers "$project"
  [[ -s "$work/err" || "$(uname)" != Darwin ]] || wrong "stderr does not say that the programs are unknown"
  never_old "$work/trees/busy" "a program works there"
  expect_left_out "$claude/s/2222"
}

without_an_answer_of_docker_no_effort_is_old() {
  add_tree "$work/trees/clean"
  begin docker
  aged 9 "$project" "$work/trees" "$XDG_STATE_HOME" "$TMPDIR"
  local kind
  for kind in no-docker half-docker; do
    PATH="$root/$kind:$PATH" find_leftovers "$project"
    [[ -n "$(lines_for "$id")" ]] || wrong "$kind: the effort is not in the list"
    never_old "$id" "$kind: it can have a volume"
    expect old "$work/trees/clean"
    grep -qi volume "$work/err" || wrong "$kind: stderr does not say that volumes are not in the list"
    if [[ "$kind" == no-docker ]]; then
      grep -qi container "$work/err" || wrong "stderr does not say that containers are not in the list"
      grep -qi image "$work/err" || wrong "stderr does not say that images are not in the list"
    fi
  done
}

caches_come_from_the_other_script() {
  find_leftovers "$work/elsewhere"
  expect_cache go-build 1234 "go clean -cache"
  expect_cache maven 56 "rm -rf '/caches/m2'"
  expect_cache docker-build 78 "docker builder prune -af"
  grep -qF "Builds that are not released get lost" "$work/out" "$work/err" || wrong "the warning for Maven is missing"
}

# Usage: expect_cache <name> <size> <command>
expect_cache() {
  awk -F '\t' -v name="$1" -v size="$2" -v command="$3" '
    $1 == "cache" && index($2 " " $5, name) && $3 == size && $4 == "-" && $6 == command { found = 1 }
    END { exit !found }' "$work/out" || wrong "no line for the cache $1 with its size and its command"
}

# --- Docker ---

docker_exists() {
  "$docker" "$1" inspect "$2" >/dev/null 2>&1
}

docker_runs() {
  [[ "$("$docker" container inspect --format '{{.State.Running}}' "$1" 2>/dev/null)" == true ]]
}

# Usage: sample <argument of docker>...
sample() {
  "$docker" "$@" >"$work/setup" 2>&1 || fail "Docker could not make the sample: $(tail -n 5 "$work/setup")"
}

need_base() {
  if ! docker_exists image "$base"; then
    pulls_base=1
    sample pull -q "$base"
  fi
}

things_in_docker_are_never_old() {
  local label=(--label "kit.test=$tag") image running="running-$tag" stopped="stopped-$tag" volume="volume-$tag"
  local spring="pack-cache-${tag#t}.build" plain with_volume with_container with_compose name
  need_base
  sample create "${label[@]}" --name "$stopped-source" "$base" true
  for image in "used-$tag:test" "unused-$tag:test"; do
    # Without a change of its own, both names would belong to one image.
    sample commit --change "LABEL kit.test=$tag" --change "LABEL kit.name=$image" "$stopped-source" "$image"
  done
  sample rm "$stopped-source"
  sample run -d "${label[@]}" --name "$running" "$base" sleep 600
  sample run -d "${label[@]}" --name "$stopped" "used-$tag:test" sleep 600
  sample kill "$stopped"
  sample volume create "${label[@]}" "$volume"
  sample volume create "${label[@]}" "$spring"
  begin "$tag-plain"
  plain="$id"
  begin "$tag-volume"
  with_volume="$id"
  sample volume create "${label[@]}" --label "kit.effort=$id" "$id-volume"
  begin "$tag-container"
  with_container="$id"
  sample create "${label[@]}" --label "kit.effort=$id" --name "$id-container" "$base" true
  # Compose marks its things only with the name of the project.
  begin "$tag-compose"
  with_compose="$id"
  sample volume create "${label[@]}" --label "com.docker.compose.project=$id-web" "$id-web_data"
  aged 9 "$XDG_STATE_HOME" "$TMPDIR"

  PATH="$root/guard:$PATH" find_leftovers "$work/elsewhere"
  expect old "$plain" 9
  for name in "$with_volume" "$with_container" "$with_compose" "$stopped" "$volume" "$spring"; do
    expect data "$name"
  done
  expect maybe-in-use "$running"
  expect age-unknown "unused-$tag:test" -
  expect_missing "used-$tag:test" "a stopped container uses it"
  [[ "$(grep -hF "$spring" "$work/out" "$work/err")" =~ [Ss]pring ]] ||
    wrong "nothing says that $spring is a cache of Spring"

  # Somebody can start the container again before the command runs.
  sample start "$stopped"
  PATH="$root/guard:$PATH" run_command "$stopped"
  docker_runs "$stopped" || wrong "the command for a stopped container removed or stopped one that runs"
  "$docker" kill "$stopped" >/dev/null 2>&1 || true
  PATH="$root/guard:$PATH" run_command "$stopped"
  ! docker_exists container "$stopped" || wrong "the command did not remove the container: $(cat "$work/run")"
  PATH="$root/guard:$PATH" run_command "$volume"
  ! docker_exists volume "$volume" || wrong "the command did not remove the volume: $(cat "$work/run")"
  PATH="$root/guard:$PATH" run_command "unused-$tag:test"
  ! docker_exists image "unused-$tag:test" || wrong "the command did not remove the image: $(cat "$work/run")"
  docker_runs "$running" || wrong "the commands for other things stopped the container that runs"
  PATH="$root/guard:$PATH" run_command "$running"
  ! docker_runs "$running" || wrong "the command did not stop the container: $(cat "$work/run")"

  docker_exists image "used-$tag:test" || wrong "a command removed another image"
  for name in "$spring" "$with_volume-volume" "$with_compose-web_data"; do
    docker_exists volume "$name" || wrong "a command removed the volume $name"
  done
  docker_exists container "$with_container-container" || wrong "a command removed the container of an effort"
}

the_command_for_an_effort_refuses_a_change_in_docker() {
  local label=(--label "kit.test=$tag") new_volume new_compose restarted unchanged before
  need_base
  begin "$tag-new-volume"
  new_volume="$id"
  begin "$tag-new-compose"
  new_compose="$id"
  begin "$tag-restarted"
  restarted="$id"
  sample run -d "${label[@]}" --label "kit.effort=$id" --name "$id-container" "$base" sleep 600
  sample kill "$id-container"
  begin "$tag-unchanged"
  unchanged="$id"
  sample create "${label[@]}" --label "kit.effort=$id" --name "$id-container" "$base" true
  sample volume create "${label[@]}" --label "kit.effort=$id" "$id-volume"
  for id in "$new_volume" "$new_compose" "$restarted" "$unchanged"; do echo one >"$TMPDIR/$id/notes"; done
  aged 9 "$XDG_STATE_HOME" "$TMPDIR"
  PATH="$root/guard:$PATH" find_leftovers "$work/elsewhere"
  expect old "$new_volume"
  expect old "$new_compose"
  expect data "$restarted"
  expect data "$unchanged"

  sample volume create "${label[@]}" --label "kit.effort=$new_volume" "$new_volume-volume"
  sample volume create "${label[@]}" --label "com.docker.compose.project=$new_compose-web" "$new_compose-web_data"
  sample start "$restarted-container"
  for id in "$new_volume" "$new_compose" "$restarted"; do
    before="$(contents "$TMPDIR/$id" "$XDG_STATE_HOME/agent-kit/$id")"
    PATH="$root/guard:$PATH" run_command "$id"
    [[ "$code" != 0 ]] || wrong "the command for $id did not refuse"
    [[ "$(contents "$TMPDIR/$id" "$XDG_STATE_HOME/agent-kit/$id")" == "$before" ]] ||
      wrong "the command for $id removed or changed its files"
  done
  docker_exists volume "$new_volume-volume" || wrong "the new volume of the effort is gone"
  docker_exists volume "$new_compose-web_data" || wrong "the new volume of Compose is gone"
  docker_runs "$restarted-container" || wrong "the container that runs again was stopped or removed"

  PATH="$root/guard:$PATH" run_command "$unchanged"
  [[ "$code" == 0 && ! -e "$TMPDIR/$unchanged" ]] ||
    wrong "the command did not remove the effort that did not change: $(cat "$work/run")"
  ! docker_exists volume "$unchanged-volume" || wrong "the volume of the effort that did not change is still there"
}

containers_that_no_effort_shows_have_a_line() {
  local label=(--label "kit.test=$tag") image own="own-$tag" name
  need_base
  begin "$tag-image"
  image="$id-app:test"
  sample create "${label[@]}" --name "source-$tag" "$base" true
  sample commit --change "LABEL kit.test=$tag kit.effort=$id" "source-$tag" "$image"
  sample rm "source-$tag"
  sample run -d "${label[@]}" --name "$id-server" "$image" sleep 600
  sample run -d "${label[@]}" --name "$own" "$image" sleep 600
  PATH="$root/guard:$PATH" find_leftovers "$work/elsewhere"
  expect maybe-in-use "$own"
  expect_missing "$id-server" "the notes on the effort show it"
  expect_named "  container $id-server ("
  ! grep -qF "  container $own" "$work/err" || wrong "the notes on the effort name a container that it keeps"

  # Docker fails only for the networks, so the things of the effort are unknown.
  mkdir "$work/no-networks"
  cat >"$work/no-networks/docker" <<END
#!/bin/sh
[ "\$1" != network ] || exit 1
exec "$root/guard/docker" "\$@"
END
  chmod +x "$work/no-networks/docker"
  PATH="$work/no-networks:$PATH" find_leftovers "$work/elsewhere"
  for name in "$own" "$id-server"; do expect maybe-in-use "$name"; done
  expect data "$id"
  expect_no_command "$id"
}

# --- Run ---

# Usage: run <test>. Gives the test its own folder, project, efforts and temporary folder of sessions.
run() {
  test="$1" failures=0 branches=0
  work="$(mktemp -d "$root/case.XXXXXX")"
  project="$work/a project"
  export XDG_STATE_HOME="$work/a state" TMPDIR="$work/tmp" CLAUDE_CODE_TMPDIR="$work/claude tmp"
  export PROGRAMS="$work/programs"
  claude="$CLAUDE_CODE_TMPDIR/claude-$(id -u)"
  mkdir -p "$XDG_STATE_HOME" "$TMPDIR" "$claude" "$PROGRAMS" "$work/names" "$work/elsewhere" "$work/trees"
  cp -R "$root/project" "$project"
  touch "$work/out" "$work/err" "$work/run"
  "$1"
  if [[ -s "$root/refused" ]]; then
    wrong "a command tried to change things of the user: $(cat "$root/refused")"
    rm -f "$root/refused"
  fi
  if [[ "$failures" == 0 ]]; then
    echo "ok: ${1//_/ }"
  else
    echo "failed: ${1//_/ }"
    echo "cleanup-find: $test: the last output of the script:"
    tail -n 40 "$work/out" "$work/err"
    touch "$root/failed"
  fi
}

tests=(
  wrong_arguments_are_refused
  worktrees_are_grouped_by_what_gets_lost
  the_command_for_a_worktree_removes_only_that_one
  the_command_for_a_worktree_refuses_newer_ignored_files
  a_worktree_in_which_a_program_runs_is_not_old
  all_projects_below_the_folder_are_searched
  a_tab_or_a_new_line_gives_no_command
  efforts_are_grouped_by_age_and_work
  an_effort_of_another_running_session_has_no_command
  a_worktree_of_another_running_session_is_not_old
  the_command_for_an_effort_refuses_newer_files
  a_worktree_of_an_active_effort_is_not_old
  the_list_names_the_worktrees_that_go_with_an_effort
  a_program_of_an_effort_has_its_own_line
  an_effort_has_no_command_while_docker_is_silent
  a_volume_with_the_name_unclear_is_named
  temporary_folders_of_sessions_hold_data
  both_folders_of_the_present_session_are_left_out
  programs_are_maybe_in_use
  the_age_of_a_program_has_no_leading_zero
  the_session_that_asks_is_not_a_leftover
  unknown_programs_make_nothing_old
  without_an_answer_of_docker_no_effort_is_old
  caches_come_from_the_other_script
)

# These run at the same time. Each one has a process group of its own, so that the end can stop all of it.
for name in "${tests[@]}"; do
  set -m
  run "$name" >"$root/$name.log" 2>&1 </dev/null &
  set +m
  jobs+=("$!")
done
for i in "${!tests[@]}"; do
  code=0
  wait "${jobs[$i]}" || code=$?
  cat "$root/${tests[$i]}.log"
  [[ "$code" == 0 ]] || { echo "failed: ${tests[$i]//_/ }, which stopped early"; touch "$root/failed"; }
done
jobs=()

if [[ -z "$docker" ]]; then
  echo "not tested: Docker, because the docker command is missing"
elif "$docker" version --format '{{.Server.Version}}' >/dev/null 2>&1; then
  docker_runs=1
  run things_in_docker_are_never_old
  run the_command_for_an_effort_refuses_a_change_in_docker
  run containers_that_no_effort_shows_have_a_line
else
  echo "not tested: the things in Docker, because Docker does not run"
fi

[[ ! -e "$root/failed" ]] || exit 1
echo "cleanup-find: ok"
