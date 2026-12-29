#!/usr/bin/env bash
# Runs on macOS, or on Linux with bubblewrap, as the current user. It uses the Docker of DOCKER_HOST or of the current
# context, and skips that part if Docker does not run. It needs internet if Docker does not have the image below.
#
# The script under test stops programs and deletes folders. So the test runs itself again in a sandbox that can stop
# only its own programs and can write only in its own folder. Docker is outside of the sandbox, so the script gets a
# docker command that changes only the things of this test.
set -euo pipefail

cd "$(dirname "$0")/.."

script="$PWD/skills/cleanup/scripts/effort.sh"
base="busybox:1.37"
tab=$'\t'

fail() {
  echo "effort: $*" >&2
  exit 1
}

# --- The sandbox ---

if [[ "${1:-}" != --in-sandbox ]]; then
  work="$(cd "$(mktemp -d)" && pwd -P)"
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
  exec "${sandbox[@]}" "$BASH" "$PWD/test/effort.sh" --in-sandbox "$work" "$PPID"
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

# Prints the containers, networks, volumes and images that this test made.
docker_things() {
  "$docker" ps -aq --filter "label=kit.test=$tag"
  "$docker" network ls -q --filter "label=kit.test=$tag"
  "$docker" volume ls -q --filter "label=kit.test=$tag"
  "$docker" image ls -aq --filter "label=kit.test=$tag"
}

remove_docker_things() {
  local id
  for id in $("$docker" ps -aq --filter "label=kit.test=$tag"); do "$docker" rm -fv "$id"; done
  for id in $("$docker" network ls -q --filter "label=kit.test=$tag"); do "$docker" network rm "$id"; done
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
      echo "effort: these things of the test are still in Docker, with the label kit.test=$tag:" >&2
      echo "$left" >&2
      result=1
    fi
  fi
  rm -rf "$root"
  exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# --- The surroundings of the script ---

mkdir "$root/home" "$root/docker" "$root/docker/cli-plugins" "$root/tools" "$root/guard" "$root/pretend"

# These two only read the settings of the Docker command, so they must come before HOME changes.
docker="$(command -v docker || true)"
if [[ -n "$docker" ]]; then
  DOCKER_HOST="${DOCKER_HOST:-$("$docker" context inspect --format '{{.Endpoints.docker.Host}}')}"
  export DOCKER_HOST
  compose="$("$docker" info --format '{{range .ClientInfo.Plugins}}{{.Name}} {{.Path}}{{"\n"}}{{end}}' 2>/dev/null |
    sed -n 's/^compose //p' || true)"
  [[ -z "$compose" ]] || ln -s "$compose" "$root/docker/cli-plugins/docker-compose"
fi

export HOME="$root/home" DOCKER_CONFIG="$root/docker"
export GIT_CONFIG_NOSYSTEM=1
unset DOCKER_CONTEXT XDG_CONFIG_HOME GIT_CONFIG_GLOBAL GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE COMPOSE_PROJECT_NAME

# The caches of the user are big, so each cache is an empty folder. Maven has its own below the home folder.
mkdir -p "$root/caches/gradle/caches" "$root/home/.m2/repository"
for name in go-build go-modules npm pnpm kotlin-native; do mkdir "$root/caches/$name"; done
export GOCACHE="$root/caches/go-build" GOMODCACHE="$root/caches/go-modules" GOENV=off
export npm_config_cache="$root/caches/npm" pnpm_config_store_dir="$root/caches/pnpm"
export GRADLE_USER_HOME="$root/caches/gradle" KONAN_DATA_DIR="$root/caches/kotlin-native"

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
  compose) [[ "$* ${COMPOSE_PROJECT_NAME:-}" == *"$tag"* || "${1:-}" =~ ^(ls|version)$ ]] || refuse ;;
  rm | remove | rmi | stop | kill | disconnect)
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

# A Docker that runs and holds nothing, for a test without the real one.
cat >"$root/pretend/docker" <<'END'
#!/bin/sh
echo "WARNING: this is a warning of the test" >&2
case "$*" in version* | info* | "compose version"*) echo 29.0.0 ;; esac
END
chmod +x "$root/guard/docker" "$root/pretend/docker"

project="$root/project"
known=(node_modules dist build target .next .turbo .venv .gradle .kotlin __pycache__ coverage)
git init -q -b main "$project"
git -C "$project" config user.name Test
git -C "$project" config user.email test@example.com
printf '%s/\n' "${known[@]}" >"$project/.gitignore"
printf '%s\n' settings.local 'rebuild/' >>"$project/.gitignore"
echo one | tee "$project/README" "$project/assumed.conf" >"$project/skipped.conf"
git -C "$project" add -A
git -C "$project" commit -qm one

# --- Helpers ---

wrong() {
  echo "effort: $test: $*" >&2
  failures=$((failures + 1))
}

# Sets code and out. The messages for a person are in the file err.
effort() {
  code=0
  sh "$script" "$@" >"$work/out" 2>"$work/err" </dev/null || code=$?
  out="$(cat "$work/out")"
}

effort_with_docker() {
  PATH="$root/guard:$PATH" effort "$@"
}

expect_code() {
  [[ "$code" == "$1" ]] || wrong "$2: exit code $code, not $1: $(tail -n 3 "$work/err")"
}

expect_line() {
  grep -qxF -- "$1" <<<"$out" || wrong "$2: no line '$1' in: $out"
}

expect_last() {
  [[ "${out##*$'\n'}" == "status$tab$1" ]] || wrong "the last line is not 'status $1'"
  grep -qE "^status[[:space:]]+$1\$" "$state" || wrong "the state file does not have the status $1"
}

# Usage: expect_report <removed|kept> <kind> <name> [<another name for it>]
expect_report() {
  awk -F '\t' -v result="$1" -v kind="$2" -v name="$3" -v other="${4:-$3}" '
    { sub(/^sha256:/, "", $3) }
    $1 == result && $2 == kind && (index($3, name) || (length($3) > 11 && index(other, $3) == 1)) &&
      (result == "removed" || $4 != "") { found = 1 }
    END { exit !found }' "$work/out" || wrong "no line '$1 $2 $3'"
}

expect_stopped_program() {
  wait_until is_gone "$1" || wrong "the program $1 still runs"
  grep -qxF "removed${tab}program$tab$(cat "$work/programs/$1.pid")" "$work/out" || wrong "no line for the program $1"
}

# Each program of the test is a shell with another name, and a system shows the one or the other.
# Usage: expect_kept_program <name> <folder> [<command>]
expect_kept_program() {
  expect_runs "$1"
  awk -F '\t' -v pid="$(cat "$work/programs/$1.pid")" -v folder="$2" -v command="${3:-$1}" -v shell="${BASH##*/}" '
    $1 == "kept" && $2 == "program" && $3 == pid && index($4, folder) &&
      (index($4, command) || index($4, shell)) { found = 1 }
    END { exit !found }' "$work/out" || wrong "no line that keeps the program $1, with its name and its folder"
}

# Usage: begin <name>. Sets id, state and folder, or returns 1.
begin() {
  effort begin "$1" "$project"
  read_effort
}

# Usage: begin_in <session or shell> <name>. The same, but the session or the shell runs it.
begin_in() {
  effort_in "$1" begin "$2" "$project"
  read_effort
}

read_effort() {
  id="$(sed -n "s/^id$tab//p" "$work/out")"
  state="$(sed -n "s/^state$tab//p" "$work/out")"
  folder="$(sed -n "s/^folder$tab//p" "$work/out")"
  if [[ "$code" != 0 || -z "$id" || ! -f "$state" || ! -d "$folder" ]]; then
    wrong "begin did not start an effort: exit code $code, output '$out': $(tail -n 3 "$work/err")"
    return 1
  fi
}

# Usage: add_tree <path> [<option of git worktree add>...]. Without options, it makes a branch.
add_tree() {
  local path="$1" name="${1##*/}"
  shift
  [[ $# -gt 0 ]] || set -- -b "work-${name// /-}-$id"
  effort worktree "$id" "$path"
  [[ "$code" == 0 && -z "$out" ]] || wrong "worktree: exit code $code, output '$out'"
  git -C "$project" worktree add -q "$@" "$path"
  effort made "$id" "$path"
  [[ "$code" == 0 && -z "$out" ]] || wrong "made: exit code $code, output '$out': $(tail -n 3 "$work/err")"
}

# Usage: add_old_tree <path in the folder of the effort>. An older effort can have such a worktree, but "worktree" refuses
# it now.
add_old_tree() {
  printf 'worktree\t%s\n' "$1" >>"$state"
  git -C "$project" worktree add -q --detach "$1"
  effort made "$id" "$1"
  [[ "$code" == 0 && -z "$out" ]] || wrong "made: exit code $code, output '$out': $(tail -n 3 "$work/err")"
}

expect_kept_tree() {
  expect_report kept worktree "$1"
  [[ -e "$1/.git" ]] || wrong "the worktree is gone: $1"
}

expect_removed_tree() {
  expect_report removed worktree "$1"
  [[ ! -e "$1" ]] || wrong "the worktree is still there: $1"
}

expect_named() {
  grep -qF -- "$1" "$work/err" || wrong "stderr does not name $1"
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

# Each program answers each line in its pipe, and ends after five minutes without one. After its name can come the
# folder and the name of a child, which can have a child too.
cat >"$root/program" <<'END'
name="$1"
[[ "$name" != stubborn ]] || trap '' TERM
programs="$PROGRAMS"
mkfifo "$programs/$name.in"
case "${2:-}" in
  /*) (cd "$2" && exec "$3" "$0" "${@:3}") & ;;
esac
echo "$$" >"$programs/$name.pid"
while read -r -t 300 line; do echo "$line" >"$programs/$name.answer"; done <>"$programs/$name.in"
END

# Usage: prepare_program <name>... Each name becomes a command.
prepare_program() {
  local name
  for name in "$@"; do ln -s "$BASH" "$work/names/$name"; done
}

expect_started() {
  local name
  for name in "$@"; do
    wait_until test -s "$work/programs/$name.pid" || fail "the program $name of the test did not start"
  done
}

# Usage: in_session <orphan|child> <folder> <command>... Runs it in a session of its own, so without a terminal.
in_session() {
  PATH="$work/names:$PATH" perl -MPOSIX -e '
    my ($kind, $folder) = splice @ARGV, 0, 2;
    chdir $folder or die;
    if ($kind eq "orphan") { fork and exit }
    POSIX::setsid();
    exec @ARGV or die' "$@" </dev/null >/dev/null 2>&1
}

# Usage: orphan <folder> <name> [<folder of the child> <name of the child>]... The parent of the first one is gone.
orphan() {
  in_session orphan "$1" "$2" "$root/program" "${@:2}"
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

# Runs each line in its pipe as a command, and ends after five minutes without one.
cat >"$root/session" <<'END'
mkfifo "$PROGRAMS/$1.in"
echo "$$" >"$PROGRAMS/$1.pid"
while read -r -t 300 line; do eval "$line"; done <>"$PROGRAMS/$1.in"
END

# A real session can run this test, or none, as on GitHub. The parent of a pretend session and of a shell is gone, so the
# result is the same in both cases.
# Usage: start_session <name>. It is a shell with the name claude. On macOS, ps shows this name only in args.
start_session() {
  [[ -e "$work/names/claude" ]] || prepare_program claude
  in_session orphan "$work/elsewhere" claude "$root/session" "$1"
  expect_started "$1"
}

# Usage: start_shell <name>. No session is above it.
start_shell() {
  in_session orphan "$work/elsewhere" "$BASH" "$root/session" "$1"
  expect_started "$1"
}

end_session() {
  kill -KILL "$(cat "$work/programs/$1.pid")"
  wait_until is_gone "$1" || fail "the session $1 of the test did not end"
}

# Usage: effort_in <session or shell> <argument>... As effort, but the session or the shell runs it.
effort_in() {
  local runner="$1"
  shift
  rm -f "$work/code"
  printf 'sh %s >%q 2>%q </dev/null; echo $? >%q\n' "$(printf '%q ' "$script" "$@")" "$work/out" "$work/err" \
    "$work/code" 1<>"$work/programs/$runner.in"
  wait_until test -s "$work/code" || fail "effort.sh $1 did not end in $runner"
  code="$(cat "$work/code")"
  out="$(cat "$work/out")"
}

expect_owner() {
  awk -F '\t' -v pid="$(cat "$work/programs/$1.pid")" '
    $1 == "owner" { count++; if ($2 == pid && $3 != "") found = 1 }
    END { exit !(found && count == 1) }' "$state" || wrong "the state file does not have the session $1 as its only owner"
}

# --- The tests ---

begin_starts_an_effort() {
  begin login-2 || return 0
  [[ "$id" =~ ^kit-login-2-[a-z0-9]+$ ]] || wrong "the ID is $id"
  [[ "$state" == "$XDG_STATE_HOME/agent-kit/"* ]] || wrong "the state file is $state"
  [[ "$folder" == "$TMPDIR/$id" ]] || wrong "the folder is $folder"
  [[ -z "$(ls -A "$folder")" ]] || wrong "the folder is not empty"
  local line
  for line in "id$tab$id" "status${tab}running" "project$tab$project" "folder$tab$folder"; do
    grep -qxF -- "${line/$tab/ }" <<<"$(sed "s/$tab/ /" "$state")" || wrong "the state file has no line '$line'"
  done
  local first="$id"
  begin login-2 || return 0
  [[ "$id" != "$first" ]] || wrong "two efforts have the same ID"
  begin "$(printf 'a%.0s' {1..30})" || return 0
  (
    unset XDG_STATE_HOME
    effort begin home "$project"
    grep -q "^state$tab$HOME/.local/state/agent-kit/" "$work/out"
  ) || wrong "without XDG_STATE_HOME, the state file is not below the home folder"
}

wrong_arguments_change_nothing() {
  begin arguments || return 0
  local before name
  before="$(cd "$work" && ls -R "$XDG_STATE_HOME" "$TMPDIR" && cat "$state")"
  effort
  expect_code 2 "no command"
  effort destroy "$id"
  expect_code 2 "an unknown command"
  for name in "" Login a_b "a b" a/b ../a $'a\nb' "$(printf 'a%.0s' {1..31})"; do
    effort begin "$name" "$project"
    expect_code 2 "begin '$name'"
  done
  # Their IDs would start with this ID, and so would the names of their Compose projects.
  for name in "${id#kit-}" "${id#kit-}-2"; do
    effort begin "$name" "$project"
    expect_code 2 "begin '$name', beside $id"
  done
  effort begin name
  expect_code 2 "begin without a project"
  effort resume
  expect_code 2 "resume without an ID"
  effort remove
  expect_code 2 "remove without an ID"
  effort worktree "$id"
  expect_code 2 "worktree without a path"
  effort worktree "$id" trees/relative
  expect_code 2 "worktree with a relative path"
  effort made "$id"
  expect_code 2 "made without a path"
  [[ "$(cd "$work" && ls -R "$XDG_STATE_HOME" "$TMPDIR" && cat "$state")" == "$before" ]] ||
    wrong "a call with wrong arguments changed something"
}

an_unknown_id_is_refused() {
  begin unknown || return 0
  local other
  for other in kit-unknown-0 "${id}0" "${id%?}" 'kit-*'; do
    effort resume "$other"
    expect_code 3 "resume $other"
    effort worktree "$other" "$work/trees/unknown"
    expect_code 3 "worktree $other"
    effort made "$other" "$work/trees/unknown"
    expect_code 3 "made $other"
    effort remove "$other"
    expect_code 3 "remove $other"
    effort note "$other" plan value
    expect_code 3 "note $other"
    effort notes "$other"
    expect_code 3 "notes $other"
  done
  [[ -d "$folder" ]] || wrong "the folder of another effort is gone"
}

resume_continues_an_effort() {
  begin resume || return 0
  local first="$out"
  touch "$folder/notes"
  effort resume "$id"
  expect_code 0 "resume"
  [[ "$out" == "$first" ]] || wrong "resume prints '$out', not '$first'"
  [[ -f "$folder/notes" ]] || wrong "resume emptied the folder"
  rm -rf "$folder"
  effort resume "$id"
  expect_code 0 "resume without the folder"
  [[ -d "$folder" ]] || wrong "resume did not make the folder again"
}

# Usage: expect_notes <what> [<line>]... The lines can come in each order.
expect_notes() {
  local what="$1" expected=""
  shift
  expect_code 0 "$what"
  [[ $# == 0 ]] || expected="$(printf '%s\n' "$@" | LC_ALL=C sort)"
  [[ "$(LC_ALL=C sort <<<"$out")" == "$expected" ]] || wrong "$what: the notes are '$out', not '$expected'"
}

resume_refuses_a_folder_of_somebody_else() {
  begin foreign || return 0
  local before
  rmdir "$folder"
  ln -s "$work/elsewhere" "$folder"
  before="$(cat "$state")"
  effort resume "$id"
  expect_code 1 "resume with a link at the path of the folder"
  expect_named "$folder"
  [[ "$(cat "$state")" == "$before" && -L "$folder" ]] || wrong "resume with a link changed something"
  # The test cannot make a folder of another user, so the state file names one of root.
  [[ "$(id -u)" != 0 ]] || return 0
  sed "s#^folder$tab.*#folder$tab/usr#" "$state" >"$work/state"
  cat "$work/state" >"$state"
  before="$(cat "$state")"
  effort resume "$id"
  expect_code 1 "resume with the folder of another user"
  expect_named /usr
  [[ "$(cat "$state")" == "$before" ]] || wrong "resume with the folder of another user changed the state file"
}

a_note_replaces_only_the_one_with_the_same_key() {
  begin notes || return 0
  local value='  a\tb & c/d  "e" %s * é '
  effort notes "$id"
  expect_notes "without a note"
  effort note "$id" task-1.status open
  expect_code 0 "the first note"
  # As a pattern, the first key would also match the second one.
  effort note "$id" task-1-status other
  effort note "$id" task-1.status.2 longer
  effort note "$id" plan "$value"
  effort note "$id" task-1.status "$value"
  expect_code 0 "a note with the same key"
  effort notes "$id"
  expect_notes "after a change" "task-1.status$tab$value" "task-1-status${tab}other" "task-1.status.2${tab}longer" \
    "plan$tab$value"
}

a_note_with_a_wrong_key_or_value_is_refused() {
  begin wrong-notes || return 0
  local before text
  effort note "$id" plan first
  expect_code 0 "a right note"
  before="$(cat "$state")"
  for text in Plan a_b "a b" a/b "a${tab}b" $'a\nb' é; do
    effort note "$id" "$text" value
    expect_code 2 "the key '$text'"
  done
  for text in "a${tab}b" $'a\nb' $'a\rb' $'a\eb' $'a\177b'; do
    effort note "$id" plan "$text"
    expect_code 2 "the value $(printf %q "$text")"
  done
  [[ "$(cat "$state")" == "$before" ]] || wrong "a wrong note changed the state file"
}

notes_change_nothing_of_the_effort_and_stay_after_it() {
  start_session first
  start_session second
  begin_in first own-lines || return 0
  local first="$out" key value="$work/elsewhere" lines=()
  for key in id status project folder owner worktree made cache note; do
    effort_in second note "$id" "$key" "$value"
    expect_code 0 "the note $key from another session"
    lines+=("$key$tab$value")
  done
  expect_owner first
  effort list
  grep -q "^$id${tab}running$tab.*$tab$project\$" "$work/out" || wrong "list shows another effort: $out"
  effort_in first resume "$id"
  expect_code 0 resume
  [[ "$out" == "$first" ]] || wrong "resume prints '$out', not '$first'"
  effort_in second notes "$id"
  expect_notes "from another session, after resume" "${lines[@]}"
  effort_in first remove "$id"
  expect_code 0 remove
  expect_last finished
  [[ ! -e "$folder" ]] || wrong "the folder of the effort is still there"
  [[ -d "$value" ]] || wrong "the folder in the notes is gone"
  effort note "$id" status open
  expect_code 4 "a note for a finished effort"
  effort notes "$id"
  expect_notes "after the end" "${lines[@]}"
}

list_shows_each_effort() {
  (
    export XDG_STATE_HOME="$work/empty state"
    effort list
    [[ "$code" == 0 && -z "$out" ]]
  ) || wrong "without an effort, list does not print an empty list"
  begin list-one || return 0
  local first="$id" first_state="$state"
  begin list-two || return 0
  export TZ=JST-9
  local old="2020-01-02T03:04:05Z" file command
  for file in "$first_state" "$state"; do TZ=UTC0 touch -t 202001020304.05 "$file"; done
  effort list
  expect_code 0 list
  expect_line "$first${tab}running$tab$old$tab$project" "the first effort"
  effort list
  expect_line "$id${tab}running$tab$old$tab$project" "the second effort, after another list"
  effort note "$id" planned "not the plan"
  effort note "$id" plan "$work/a plan.md"
  TZ=UTC0 touch -t 202001020304.05 "$state"
  effort list
  expect_line "$id${tab}running$tab$old$tab$project$tab$work/a plan.md" "an effort with the note plan"
  expect_line "$first${tab}running$tab$old$tab$project" "an effort without the note plan"
  for command in resume worktree remove; do
    TZ=UTC0 touch -t 202001020304.05 "$state"
    if [[ "$command" == worktree ]]; then
      effort worktree "$id" "$work/trees/list"
    else
      effort "$command" "$id"
    fi
    effort list
    grep -qE "^$id${tab}[a-z]+$tab$(date -u +%Y)-[0-9-]+T[0-9:]+Z$tab" "$work/out" ||
      wrong "$command did not change the date of the effort: $out"
  done
  unset TZ
}

worktree_refuses_a_path_that_exists() {
  begin exists || return 0
  mkdir "$work/trees/exists"
  effort worktree "$id" "$work/trees/exists"
  expect_code 5 "worktree with a path that exists"
  ! grep -qF "$work/trees/exists" "$state" || wrong "the state file has the refused path"
  effort worktree "$id" "$work/trees/not yet"
  expect_code 0 "worktree"
  grep -qE "^worktree[[:space:]]$work/trees/not yet\$" "$state" || wrong "the state file does not have the worktree"
}

a_worktree_with_the_mark_of_another_effort_stays() {
  begin noted-only || return 0
  local tree="$work/trees/of-another-effort" first="$id" first_state="$state" second
  effort worktree "$id" "$tree"
  begin maker || return 0
  second="$id"
  add_tree "$tree"
  prepare_program makers-server
  orphan "$tree" makers-server
  expect_started makers-server

  id="$first" state="$first_state"
  effort made "$id" "$tree"
  expect_code 5 "made for a worktree of another effort"
  [[ "$(cat "$(git -C "$tree" rev-parse --absolute-git-dir)/kit-effort")" == "$second" ]] ||
    wrong "made replaced the mark of another effort"
  ! grep -q '^made' "$state" || wrong "the refused path has the line 'made' in the state file"
  effort remove "$id"
  expect_code 0 remove
  [[ -e "$tree/.git" ]] || wrong "the worktree of another effort is gone"
  expect_named "$tree"
  ! grep -qF "${tab}worktree$tab$tree" "$work/out" || wrong "stdout has a line for the worktree of another effort"
  expect_runs makers-server
  expect_last finished
}

remove_takes_all_that_is_safe() {
  begin complete || return 0
  local tree="$work/trees/complete tree" name branches
  mkdir "$TMPDIR/kit-of-the-user"
  add_tree "$tree"
  for name in "${known[@]}"; do
    mkdir -p "$tree/$name" "$tree/packages/one/$name"
    touch "$tree/$name/file" "$tree/packages/one/$name/file"
  done
  echo two >"$tree/README"
  git -C "$tree" commit -qam two
  add_old_tree "$folder/inside"
  add_tree "$work/trees/removed by hand"
  git -C "$project" worktree remove "$work/trees/removed by hand"
  # A session can end after it notes a worktree and before it makes it.
  effort worktree "$id" "$work/trees/never made"
  # A commit that only a remote has is safe too.
  add_tree "$work/trees/pushed" --detach
  git -C "$work/trees/pushed" commit -q --allow-empty -m pushed
  git -C "$project" update-ref "refs/remotes/origin/$id" "$(git -C "$work/trees/pushed" rev-parse HEAD)"
  mkdir "$folder/logs"
  touch "$folder/logs/.hidden"
  branches="$(git -C "$project" for-each-ref)"

  effort remove "$id"
  expect_code 0 remove
  expect_removed_tree "$tree"
  expect_removed_tree "$folder/inside"
  expect_removed_tree "$work/trees/pushed"
  expect_report removed folder "$folder"
  [[ ! -e "$folder" ]] || wrong "the folder is still there"
  expect_last finished
  [[ "$(git -C "$project" for-each-ref)" == "$branches" ]] || wrong "the branches changed"
  [[ -d "$TMPDIR/kit-of-the-user" ]] || wrong "a folder without the ID is gone"
  [[ -f "$project/README" ]] || wrong "the project is gone"

  effort remove "$id"
  expect_code 0 "remove again"
  [[ "$out" == "status${tab}finished" ]] || wrong "remove of a finished effort prints: $out"
  effort resume "$id"
  expect_code 4 "resume of a finished effort"
  effort worktree "$id" "$work/trees/late"
  expect_code 4 "worktree of a finished effort"
  effort made "$id" "$tree"
  expect_code 4 "made of a finished effort"
}

worktree_refuses_a_path_in_the_folder_of_the_effort() {
  begin inside || return 0
  local path before
  ln -s "$TMPDIR" "$work/link"
  mkdir "$folder/deep"
  before="$(cat "$state")"
  for path in "$folder" "$folder/tree" "$folder/deep/new/tree/" "$work/link/$id/tree"; do
    effort worktree "$id" "$path"
    expect_code 2 "worktree $path"
    expect_named "beside the project folder"
    [[ "$(cat "$state")" == "$before" ]] || wrong "the state file changed for $path"
  done
  # In a real path, ".." after a link goes to the folder above its target. After a missing folder, it goes nowhere yet.
  mkdir "$TMPDIR/deep"
  ln -s "$TMPDIR/deep" "$work/deep-link"
  for path in "$work/elsewhere/../tmp/$id/tree" "$work/missing/../tmp/$id/tree" "$work/deep-link/../$id/tree" \
    "$work/trees/.."; do
    effort worktree "$id" "$path"
    expect_code 2 "worktree $path"
    expect_named "without '..'"
    [[ "$(cat "$state")" == "$before" ]] || wrong "the state file changed for $path"
  done
  for path in "$folder-tree" "$work/link/tree" "$work/trees/a..b/..c" "$work/trees/new/$id/tree"; do
    effort worktree "$id" "$path"
    expect_code 0 "worktree $path"
    grep -qxF "worktree$tab$path" "$state" || wrong "the state file does not have $path as it was given"
  done
}

made_marks_a_noted_worktree() {
  begin made || return 0
  local tree="$work/trees/a tree" before
  git -C "$project" worktree add -q --detach "$work/trees/not-noted"
  effort made "$id" "$work/trees/not-noted"
  expect_code 2 "made with a path that is not noted"
  effort worktree "$id" "$tree"
  effort made "$id" "$tree"
  expect_code 2 "made before the worktree exists"
  mkdir "$tree"
  effort made "$id" "$tree"
  expect_code 2 "made with a folder that is not a worktree"
  ! grep -q '^made' "$state" || wrong "a refused path has the line 'made' in the state file"
  rmdir "$tree"

  git -C "$project" worktree add -q --detach "$tree"
  effort made "$id" "$tree"
  [[ "$code" == 0 && -z "$out" ]] || wrong "made: exit code $code, output '$out'"
  [[ "$(cat "$(git -C "$tree" rev-parse --absolute-git-dir)/kit-effort")" == "$id" ]] || wrong "the worktree has no mark"
  grep -qE "^made[[:space:]]$tree\$" "$state" || wrong "the state file does not have the line 'made'"
  before="$(cat "$state")"
  effort made "$id" "$tree"
  expect_code 0 "made again"
  [[ "$(cat "$state")" == "$before" ]] || wrong "a second made changed the state file"
}

a_worktree_without_a_mark_stays() {
  begin unmarked || return 0
  local tree="$work/trees/unmarked"
  prepare_program unmarked-server
  effort worktree "$id" "$tree"
  git -C "$project" worktree add -q --detach "$tree"
  orphan "$tree" unmarked-server
  expect_started unmarked-server
  effort remove "$id"
  expect_code 0 remove
  expect_kept_tree "$tree"
  expect_runs unmarked-server
  expect_last kept
}

a_newer_worktree_at_the_same_path_stays() {
  begin older || return 0
  local users="$work/trees/of-the-user" others="$work/trees/of-another-effort" older="$id" older_state="$state"
  add_tree "$users"
  add_tree "$others"
  rm -rf "$users"
  git -C "$project" worktree add -qf --detach "$users"
  git -C "$project" worktree remove "$others"
  begin newer || return 0
  add_tree "$others"
  prepare_program users-server others-server
  orphan "$users" users-server
  orphan "$others" others-server
  expect_started users-server others-server

  effort made "$older" "$users"
  expect_code 5 "made for a newer worktree"
  local newer="$id" newer_state="$state" tree
  id="$older" state="$older_state"
  effort remove "$id"
  expect_code 0 "remove of the older effort"
  for tree in "$users" "$others"; do
    [[ -e "$tree/.git" ]] || wrong "the newer worktree is gone: $tree"
    expect_named "$tree"
    ! grep -qF "${tab}worktree$tab$tree" "$work/out" || wrong "stdout has a line for the newer worktree $tree"
  done
  expect_runs users-server
  expect_runs others-server
  expect_last finished

  id="$newer" state="$newer_state"
  effort remove "$id"
  expect_stopped_program others-server
  expect_removed_tree "$others"
  expect_last finished
}

a_folder_that_is_gone_is_no_error() {
  begin gone || return 0
  rm -rf "$folder"
  effort remove "$id"
  expect_code 0 remove
  expect_last finished
}

a_worktree_with_work_stays() {
  begin work || return 0
  local trees="$work/trees/work" commit
  mkdir "$trees"
  git -C "$project" config status.showUntrackedFiles no
  add_tree "$trees/untracked"
  mkdir "$trees/untracked/new"
  echo text >"$trees/untracked/new/draft.txt"
  add_tree "$trees/changed"
  echo changed >"$trees/changed/README"
  add_tree "$trees/ignored"
  mkdir "$trees/ignored/node_modules"
  echo secret >"$trees/ignored/settings.local"
  add_tree "$trees/similar"
  mkdir "$trees/similar/rebuild"
  echo text >"$trees/similar/rebuild/result.txt"
  add_tree "$trees/commit" --detach
  git -C "$trees/commit" commit -q --allow-empty -m lost
  commit="$(git -C "$trees/commit" rev-parse HEAD)"
  add_tree "$trees/assumed"
  git -C "$trees/assumed" update-index --assume-unchanged assumed.conf
  echo changed >"$trees/assumed/assumed.conf"
  add_tree "$trees/skipped"
  git -C "$trees/skipped" update-index --skip-worktree skipped.conf
  echo changed >"$trees/skipped/skipped.conf"
  # This merge changes no file, so git status lists nothing.
  add_tree "$trees/merge"
  git -C "$project" update-ref refs/heads/side "$(git -C "$project" commit-tree -p main -m side 'main^{tree}')"
  git -C "$trees/merge" merge -q --no-ff --no-commit side >/dev/null 2>&1
  add_tree "$trees/clean"
  effort worktree "$id" "$trees/plain"
  mkdir "$trees/plain"
  echo text >"$trees/plain/file"

  effort remove "$id"
  expect_code 0 remove
  expect_kept_tree "$trees/untracked"
  expect_named draft.txt
  [[ -f "$trees/untracked/new/draft.txt" ]] || wrong "the untracked file is gone"
  expect_kept_tree "$trees/changed"
  expect_named README
  [[ "$(cat "$trees/changed/README" 2>/dev/null)" == changed ]] || wrong "the change is gone"
  expect_kept_tree "$trees/ignored"
  expect_named settings.local
  [[ -f "$trees/ignored/settings.local" ]] || wrong "the ignored file is gone"
  expect_kept_tree "$trees/similar"
  expect_named rebuild
  [[ -f "$trees/similar/rebuild/result.txt" ]] || wrong "the file in a folder with a similar name is gone"
  expect_kept_tree "$trees/commit"
  [[ "$(git -C "$trees/commit" rev-parse HEAD 2>/dev/null)" == "$commit" ]] || wrong "the commit is gone"
  expect_kept_tree "$trees/assumed"
  expect_named assumed.conf
  expect_kept_tree "$trees/skipped"
  expect_named skipped.conf
  expect_kept_tree "$trees/merge"
  git -C "$trees/merge" rev-parse -q --verify MERGE_HEAD >/dev/null || wrong "the open merge is gone"
  expect_report kept worktree "$trees/plain"
  [[ -f "$trees/plain/file" ]] || wrong "a folder that is not a worktree is gone"
  expect_removed_tree "$trees/clean"
  expect_last kept
}

remove_finishes_when_the_reason_is_gone() {
  begin later || return 0
  local tree="$work/trees/later"
  add_tree "$tree"
  touch "$tree/draft.txt"
  effort remove "$id"
  expect_kept_tree "$tree"
  expect_last kept
  effort resume "$id"
  expect_code 0 "resume of a kept effort"
  grep -qE "^status[[:space:]]+running\$" "$state" || wrong "resume did not set the status to running"
  effort list
  grep -q "^$id${tab}running$tab" "$work/out" || wrong "after resume, list does not show the status running"
  rm -f "$tree/draft.txt"
  effort remove "$id"
  expect_code 0 "remove again"
  expect_removed_tree "$tree"
  expect_last finished
}

a_folder_with_git_work_stays() {
  begin folder || return 0
  add_old_tree "$folder/tree"
  touch "$folder/tree/draft.txt"
  effort remove "$id"
  expect_code 0 "remove with a kept worktree"
  expect_kept_tree "$folder/tree"
  expect_report kept folder "$folder"
  [[ -f "$folder/tree/draft.txt" ]] || wrong "the file in the kept worktree is gone"
  expect_last kept

  begin repository || return 0
  git init -q "$folder/deep/repository"
  effort remove "$id"
  expect_report kept folder "$folder"
  [[ -d "$folder/deep/repository/.git" ]] || wrong "the repository in the folder is gone"
  expect_last kept

  begin not-noted || return 0
  git -C "$project" worktree add -q --detach "$folder/tree"
  effort remove "$id"
  expect_report kept folder "$folder"
  [[ -f "$folder/tree/.git" ]] || wrong "the worktree that nobody noted is gone"
  expect_last kept
}

programs_of_the_effort_stop() {
  begin stop || return 0
  local tree="$work/trees/stop" name
  add_tree "$tree"
  # The name of the child only starts like the name of a shared program.
  prepare_program server screenshots in-folder agent-server
  orphan "$tree" server "$tree" screenshots
  orphan "$folder" in-folder
  # The parent of this one is the session that runs remove.
  in_session child "$tree" agent-server "$root/program" agent-server 2>/dev/null &
  expect_started server screenshots in-folder agent-server
  effort remove "$id"
  expect_code 0 remove
  for name in server screenshots in-folder agent-server; do expect_stopped_program "$name"; done
  expect_removed_tree "$tree"
  expect_last finished
}

# macOS and Linux have different options for a command in a new terminal.
in_terminal() {
  if [[ "$(uname)" == Darwin ]]; then
    script -q /dev/null "$@"
  else
    script -qec "$(printf '%q ' "$@")" /dev/null
  fi
}

other_programs_stay() {
  begin stay || return 0
  local tree="$work/trees/stay" name
  add_tree "$tree"
  mkdir "$tree-2"
  prepare_program editor edit-shell edit-task neighbor unrelated typed
  orphan "$work/elsewhere" editor "$tree" edit-shell "$tree" edit-task
  orphan "$tree-2" neighbor
  orphan "$work/elsewhere" unrelated
  # Its parent is gone too, so only the terminal shows that it is the user's.
  (
    cd "$work/elsewhere"
    PATH="$work/names:$PATH" in_terminal "$BASH" -c \
      '( (cd "$1" && exec typed "$2" typed) & ); exec "$BASH" "$2" terminal' - "$tree" "$root/program" \
      </dev/null >/dev/null 2>&1 &
  )
  expect_started editor edit-shell edit-task neighbor unrelated typed terminal
  effort remove "$id"
  expect_code 0 remove
  for name in editor neighbor unrelated typed; do expect_runs "$name"; done
  for name in edit-shell edit-task; do expect_kept_program "$name" "$tree"; done
  expect_kept_tree "$tree"
  expect_last kept
}

shared_programs_stay() {
  begin shared || return 0
  local tree="$work/trees/shared" app="$HOME/Applications/Some Tool.app/Contents/MacOS" name
  local names=(tmux screen ssh-agent limactl qemu-system-arm emacs code sccache ollama)
  add_tree "$tree"
  prepare_program "${names[@]}" java gpg-agent
  mkdir -p "$app"
  ln -s "$BASH" "$app/some-tool"
  for name in "${names[@]}"; do orphan "$tree" "$name" --password=hunter2; done
  in_session orphan "$tree" java "$root/program" gradle org.gradle.launcher.daemon.bootstrap.GradleDaemon 8.5
  in_session orphan "$tree" java "$root/program" kotlin org.jetbrains.kotlin.daemon.KotlinCompileDaemon
  in_session orphan "$tree" "$app/some-tool" "$root/program" some-tool
  orphan "$folder" gpg-agent
  expect_started "${names[@]}" gradle kotlin some-tool gpg-agent
  effort remove "$id"
  expect_code 0 remove
  for name in "${names[@]}" some-tool; do expect_kept_program "$name" "$tree"; done
  for name in gradle kotlin; do expect_kept_program "$name" "$tree" java; done
  expect_kept_program gpg-agent "$folder"
  ! grep -qF hunter2 "$work/out" "$work/err" || wrong "the report shows the arguments of a program"
  expect_kept_tree "$tree"
  expect_report kept folder "$folder"
  [[ -d "$folder" ]] || wrong "the folder is gone, but a program works in it"
  expect_last kept
}

another_claude_stays() {
  begin claude || return 0
  local tree="$work/trees/claude"
  add_tree "$tree"
  [[ -e "$work/names/claude" ]] || prepare_program claude
  prepare_program of-claude
  local versions="$work/share/claude/versions"
  mkdir -p "$versions"
  ln -s "$BASH" "$versions/2.1.352"
  # The forms of an npm install: the binary, the script that node runs, and the link to that script.
  local npm="$work/npm"
  local package="$npm/lib/node_modules/@anthropic-ai/claude-code"
  mkdir -p "$npm/bin" "$package/bin"
  ln -s "$BASH" "$npm/bin/node"
  ln -s "$BASH" "$package/bin/claude.exe"
  ln -s "$root/program" "$package/cli.js"
  ln -s "$package/cli.js" "$npm/bin/claude"
  in_session orphan "$tree" claude "$root/program" other-claude "$tree" of-claude
  in_session orphan "$tree" "$versions/2.1.352" "$root/program" background-claude
  in_session orphan "$tree" "$package/bin/claude.exe" "$root/program" npm-claude
  in_session orphan "$tree" "$npm/bin/node" "$package/cli.js" script-claude
  in_session orphan "$tree" "$npm/bin/node" --posix "$npm/bin/claude" link-claude
  # This one is only a program that node runs.
  in_session orphan "$tree" "$npm/bin/node" "$root/program" of-node
  expect_started other-claude of-claude background-claude npm-claude script-claude link-claude of-node
  effort remove "$id"
  expect_code 0 remove
  expect_kept_program other-claude "$tree" claude
  expect_kept_program of-claude "$tree"
  expect_kept_program background-claude "$tree" 2.1.352
  expect_kept_program npm-claude "$tree" claude.exe
  expect_kept_program script-claude "$tree" node
  expect_kept_program link-claude "$tree" node
  expect_stopped_program of-node
  expect_kept_tree "$tree"
  expect_last kept
}

a_program_that_does_not_end_stays() {
  begin stubborn || return 0
  local tree="$work/trees/stubborn"
  add_tree "$tree"
  prepare_program stubborn
  orphan "$tree" stubborn
  expect_started stubborn
  effort remove "$id"
  expect_code 0 remove
  expect_kept_program stubborn "$tree"
  expect_kept_tree "$tree"
  expect_last kept
}

a_program_in_the_project_does_not_keep_the_effort() {
  begin project || return 0
  prepare_program shop-server
  orphan "$project" shop-server --password=hunter2
  expect_started shop-server
  effort remove "$id"
  expect_code 0 remove
  expect_kept_program shop-server "$project"
  ! grep -qF hunter2 "$work/out" "$work/err" || wrong "the report shows the arguments of a program"
  expect_last finished
}

remove_does_not_stop_its_own_session() {
  # The shell below has no session above it, so it could not remove the effort of one that runs.
  start_shell starter
  begin_in starter session || return 0
  local tree="$work/trees/session"
  add_tree "$tree"
  # The other program is in the process group of remove, as in a pipe.
  prepare_program group-mate
  cat >"$work/session" <<'END'
group-mate "$4" group-mate &
code=0
until [ -s "$3/programs/group-mate.pid" ]; do sleep 0.05; done
sh "$1" remove "$2" >"$3/session.out" 2>"$3/session.err" || code=$?
echo "$code" >"$3/session.code"
END
  in_session orphan "$tree" "$BASH" "$work/session" "$script" "$id" "$work" "$root/program"
  wait_until test -s "$work/session.code" || wrong "the shell in the worktree did not survive remove"
  out="$(cat "$work/session.out")"
  code="$(cat "$work/session.code" 2>/dev/null || true)"
  cp "$work/session.err" "$work/err"
  expect_code 0 "remove from a shell in the worktree"
  [[ "${out##*$'\n'}" =~ ^status$tab(finished|kept)$ ]] || wrong "remove did not run to its end"
  expect_runs group-mate
}

an_effort_of_another_running_session_is_refused() {
  start_session first
  # The same start looks different in another time zone.
  TZ=JST-9 start_session second
  begin_in first owned || return 0
  local tree="$work/trees/owned" before command
  add_tree "$tree"
  prepare_program owned-server
  orphan "$folder" owned-server
  expect_started owned-server
  before="$(cat "$state" && ls -lAR "$XDG_STATE_HOME" "$TMPDIR" "$tree")"
  for command in resume remove; do
    effort_in second "$command" "$id"
    expect_code 5 "$command from another session"
    expect_named close
    expect_named continue
    [[ "$(cat "$state" && ls -lAR "$XDG_STATE_HOME" "$TMPDIR" "$tree" 2>&1)" == "$before" ]] ||
      wrong "$command from another session changed something"
    expect_runs owned-server
  done
}

a_session_can_resume_and_remove_its_own_effort() {
  start_session first
  begin_in first own || return 0
  expect_owner first
  effort_in first resume "$id"
  expect_code 0 resume
  expect_owner first
  effort_in first remove "$id"
  expect_code 0 remove
  expect_last finished
}

the_effort_of_a_session_that_ended_gets_a_new_owner() {
  start_session first
  start_session second
  start_session third
  begin_in first ended || return 0
  end_session first
  effort_in second resume "$id"
  expect_code 0 "resume after the first session ended"
  expect_owner second
  effort_in third remove "$id"
  expect_code 5 "remove while the second session runs"
  end_session second
  effort_in third remove "$id"
  expect_code 0 "remove after the second session ended"
  expect_last finished
}

a_process_id_that_another_program_got_does_not_keep_the_effort() {
  start_session first
  start_session second
  begin_in first reused || return 0
  expect_owner first
  # The program with this process ID started at another time than the noted one.
  awk 'BEGIN { FS = OFS = "\t" } $1 == "owner" { $3 = "Thu Jan  1 00:00:00 2026" } { print }' "$state" >"$work/state"
  cat "$work/state" >"$state"
  effort_in second remove "$id"
  expect_code 0 remove
  expect_last finished
}

without_ps_the_effort_of_a_session_is_refused() {
  local before command
  start_session first
  begin_in first no-ps || return 0
  # The session is gone, so only the missing list of programs can be the reason.
  end_session first
  mkdir "$work/no-ps"
  printf '#!/bin/sh\nexit 1\n' >"$work/no-ps/ps"
  chmod +x "$work/no-ps/ps"
  before="$(cat "$state" && ls -lAR "$XDG_STATE_HOME" "$TMPDIR")"
  for command in resume remove; do
    PATH="$work/no-ps:$PATH" effort "$command" "$id"
    expect_code 5 "$command without ps"
    [[ "$(cat "$state" && ls -lAR "$XDG_STATE_HOME" "$TMPDIR" 2>&1)" == "$before" ]] ||
      wrong "$command without ps changed something"
  done
}

an_effort_without_a_session_has_no_owner() {
  start_shell shell
  start_session session
  begin_in shell no-owner || return 0
  ! grep -q '^owner' "$state" || wrong "the state file has an owner"
  # The path of the test can have the word too.
  grep -qi claude <<<"$(sed "s#$root##g" "$work/err")" ||
    wrong "stderr does not say that there is no session to note"
  effort_in session remove "$id"
  expect_code 0 remove
  expect_last finished
}

without_docker_running_the_effort_is_kept() {
  begin "$tag" || return 0
  local tree="$work/trees/no-docker"
  add_tree "$tree"
  DOCKER_HOST=unix:///nonexistent effort_with_docker remove "$id"
  expect_code 0 remove
  grep -qE "^kept$tab(compose|container|volume|network|image)${tab}[^$tab]*$tab." "$work/out" ||
    wrong "the report does not name what it could not check"
  grep -q "^kept$tab.*Start Docker, and then run /kit:cleanup" "$work/out" || wrong "the report does not say what to do"
  expect_removed_tree "$tree"
  expect_last kept
  expect_named "only its state file $state is left"

  # Nothing is left to remove now, and the answer must be the same.
  DOCKER_HOST=unix:///nonexistent effort_with_docker remove "$id"
  expect_last kept
  expect_named "only its state file $state is left"

  begin "$tag" || return 0
  add_tree "$work/trees/no-docker-2"
  touch "$work/trees/no-docker-2/draft.txt"
  DOCKER_HOST=unix:///nonexistent effort_with_docker remove "$id"
  expect_last kept
  ! grep -qF "is left" "$work/err" || wrong "stderr says that only the state file is left, but a worktree stays"
}

a_warning_of_docker_is_not_a_thing() {
  begin warning || return 0
  PATH="$root/pretend:$PATH" effort remove "$id"
  expect_code 0 remove
  ! grep -qE "$tab(compose|container|volume|network|image)$tab" "$work/out" || wrong "the report names a thing in Docker"
  expect_last finished
}

# Usage: write_mb <file> <MB>
write_mb() {
  mkdir -p "${1%/*}"
  dd if=/dev/zero of="$1" bs=1048576 count="$2" 2>/dev/null
}

# Usage: expect_cache <name> <least KB before> <least growth in KB> <command>. A folder also has a size of a few KB.
expect_cache() {
  command="$4" awk -F '\t' -v name="$1" -v before="$2" -v growth="$3" '
    $1 == "cache" && $2 == name && $3 >= before && $3 < before + 100 &&
      $4 - $3 >= growth && $4 - $3 < growth + 100 && $5 == ENVIRON["command"] { found = 1 }
    END { exit !found }' "$work/out" || wrong "no line for the cache $1 that grew by $3 KB: $out"
}

remove_reports_the_growth_of_the_caches() {
  export HOME="$work/home" GRADLE_USER_HOME="$work/it's gradle" KONAN_DATA_DIR="$work/konan"
  local gradle="$GRADLE_USER_HOME/caches/one" maven="$HOME/.m2/repository/one" konan="$KONAN_DATA_DIR/one"
  mkdir -p "$HOME/.m2" "$work/disk/maven"
  ln -s "$work/disk/maven" "$HOME/.m2/repository"
  write_mb "$gradle" 1
  write_mb "$maven" 1
  begin caches || return 0
  grep -qE "^cache${tab}gradle${tab}[0-9]+$" "$state" || wrong "the state file has no size of the cache gradle"
  ! grep -q "^cache${tab}kotlin-native" "$state" || wrong "the state file has a cache that does not exist"
  write_mb "$gradle-more" 2
  write_mb "$konan" 3
  effort resume "$id"
  effort remove "$id"
  expect_code 0 remove
  expect_cache gradle 1024 2048 "rm -rf '$work/it'\\''s gradle/caches'"
  expect_cache maven 1024 0 "rm -rf '$work/disk/maven' && mkdir -p '$work/disk/maven'"
  expect_cache kotlin-native 0 3072 "rm -rf '$KONAN_DATA_DIR'"
  expect_named "not released"
  expect_last finished
  [[ -s "$gradle" && -s "$gradle-more" && -s "$maven" && -s "$konan" ]] || wrong "a file in a cache is gone"
}

a_cache_that_its_tool_does_not_name_is_unknown() {
  mkdir "$work/fake"
  cat >"$work/fake/npm" <<'END'
#!/bin/sh
echo "$npm_config_logs_dir" >"$SETTING"
[ -z "${BROKEN:-}" ] || exit 1
echo "$npm_config_cache"
END
  chmod +x "$work/fake/npm"
  export SETTING="$work/logs-dir"
  BROKEN=1 PATH="$work/fake:$PATH" begin npm || return 0
  expect_named "cache npm"
  PATH="$work/fake:$PATH" effort remove "$id"
  grep -q "^cache${tab}npm${tab}-${tab}[0-9]" "$work/out" || wrong "the size before is not unknown: $out"
  # npm deletes old logs in this folder, also when it writes none.
  [[ "$(cat "$SETTING")" == /dev/null ]] || wrong "npm can delete the logs of the user"
}

the_build_cache_of_docker_is_reported() {
  mkdir "$work/fake"
  cat >"$work/fake/docker" <<'END'
#!/bin/sh
case "$*" in
  version*) echo 29.0.0 ;;
  "system df"*) cat "$SIZES" ;;
esac
END
  chmod +x "$work/fake/docker"
  export SIZES="$work/sizes" DOCKER_HOST=unix:///pretend
  local command="DOCKER_HOST='unix:///pretend' DOCKER_BUILDKIT=0 docker builder prune --all --force"
  printf 'Images\t9GB\nBuild Cache\t1.024GB\n' >"$SIZES"
  PATH="$work/fake:$PATH" begin build-cache || return 0
  printf 'Images\t9GB\nBuild Cache\t1.536GB\n' >"$SIZES"
  PATH="$work/fake:$PATH" effort remove "$id"
  expect_line "cache${tab}docker-build${tab}1000000${tab}1500000$tab$command" "the growth"

  : >"$SIZES"
  PATH="$work/fake:$PATH" begin no-answer || return 0
  printf 'Build Cache\t512kB\n' >"$SIZES"
  PATH="$work/fake:$PATH" effort remove "$id"
  expect_line "cache${tab}docker-build${tab}-${tab}500$tab$command" "a size that begin did not know"
}

the_build_cache_command_names_the_docker_context() {
  mkdir "$work/fake"
  cat >"$work/fake/docker" <<'END'
#!/bin/sh
case "$*" in
  version*) echo 29.0.0 ;;
  "context show") [ -z "${OLD:-}" ] && echo "it's mine" ;;
  "context inspect"*) [ "$OLD" = inspect ] && echo "it's mine" ;;
  "system df"*) printf 'Build Cache\t512kB\n' ;;
esac
END
  chmod +x "$work/fake/docker"
  unset DOCKER_HOST
  local command="DOCKER_HOST= DOCKER_CONTEXT='it'\\''s mine' DOCKER_BUILDKIT=0 docker builder prune --all --force"
  PATH="$work/fake:$PATH" begin context || return 0
  PATH="$work/fake:$PATH" effort remove "$id"
  expect_line "cache${tab}docker-build${tab}500${tab}500$tab$command" "the context"
  # An older Docker does not know the first command, or both.
  for OLD in inspect none; do
    export OLD
    DOCKER_CONTEXT="it's mine" PATH="$work/fake:$PATH" begin context || return 0
    DOCKER_CONTEXT="it's mine" PATH="$work/fake:$PATH" effort remove "$id"
    expect_line "cache${tab}docker-build${tab}500${tab}500$tab$command" "an older Docker, $OLD"
  done
}

docker_exists() {
  "$docker" "$1" inspect "$2" >/dev/null 2>&1
}

# Usage: compose_up <project> [<name for the image that it builds>]
compose_up() {
  mkdir "$work/compose"
  # BuildKit, the default builder, sets the label of the project itself.
  printf 'FROM %s\nLABEL kit.test=%s com.docker.compose.project=%s\n' "$base" "$tag" "$1" >"$work/compose/Dockerfile"
  cat >"$work/compose/compose.yaml" <<END
services:
  built:
    build: .
    image: ${2:-$1-built}
    command: sleep 600
    volumes: ["data:/data"]
    labels: {kit.test: $tag}
  downloaded:
    image: $base
    command: sleep 600
    labels: {kit.test: $tag}
volumes: {data: {labels: {kit.test: $tag}}}
networks: {default: {labels: {kit.test: $tag}}}
END
  # The old builder leaves no build cache, which the test could not remove.
  DOCKER_BUILDKIT=0 "$docker" compose -p "$1" --project-directory "$work/compose" up -d --build \
    >"$work/setup" 2>&1 || fail "Compose could not start the sample: $(tail -n 5 "$work/setup")"
  rm -rf "$work/compose"
}

# Usage: docker_set <name> [<label>]. Makes a container that runs, one that never ran, a volume, a network and an image.
docker_set() {
  local name="$1" labels=(--label "kit.test=$tag") change=(--change "LABEL kit.test=$tag")
  if [[ -n "${2:-}" ]]; then
    labels+=(--label "$2")
    change+=(--change "LABEL $2")
  fi
  {
    "$docker" volume create "${labels[@]}" "$name-volume"
    "$docker" network create "${labels[@]}" "$name-network"
    "$docker" create "${labels[@]}" --name "$name-stopped" "$base" true
    "$docker" commit "${change[@]}" "$name-stopped" "$name-image:test"
    "$docker" run -d "${labels[@]}" --name "$name-running" --network "$name-network" -v "$name-volume:/data" \
      "$name-image:test" sleep 600
  } >"$work/setup" 2>&1 || fail "Docker could not make the sample: $(tail -n 5 "$work/setup")"
}

remove_takes_the_docker_things_of_the_effort() {
  begin "$tag" || return 0
  local other="other-$id" kind name container_id image_id
  if ! docker_exists image "$base"; then
    pulls_base=1
    "$docker" pull -q "$base" >"$work/setup" 2>&1 || fail "Docker could not download $base: $(cat "$work/setup")"
  fi
  docker_set "$id" "kit.effort=$id"
  docker_set "$other" "kit.effort=$other"
  docker_set "user-$tag"
  if [[ -n "$compose" ]]; then
    compose_up "$id-web"
    compose_up "$other-web"
    compose_up "$id-down" "app-$tag"
    "$docker" compose -p "$id-down" down -v >"$work/setup" 2>&1 || fail "Compose could not stop: $(cat "$work/setup")"
    docker_exists image "app-$tag" || fail "Compose removed the image that must be left"
  else
    echo "not tested: Compose, because this Docker command does not have it"
  fi

  container_id="$("$docker" container inspect --format '{{.Id}}' "$id-running")"
  image_id="$("$docker" image inspect --format '{{.Id}}' "$id-image:test")"
  effort_with_docker remove "$id"
  expect_code 0 remove
  expect_report removed container "$id-running" "$container_id"
  expect_report removed image "$id-image" "${image_id#sha256:}"
  expect_report removed volume "$id-volume"
  for name in running stopped; do
    ! docker_exists container "$id-$name" || wrong "the container $id-$name is still there"
  done
  for kind in volume network; do
    ! docker_exists "$kind" "$id-$kind" || wrong "the $kind of the effort is still there"
  done
  ! docker_exists image "$id-image:test" || wrong "the image of the effort is still there"
  if [[ -n "$compose" ]]; then
    expect_report removed compose "$id-web"
    [[ -z "$("$docker" ps -aq --filter "label=com.docker.compose.project=$id-web")" ]] ||
      wrong "a container of the Compose project is still there"
    ! docker_exists volume "$id-web_data" || wrong "the volume of the Compose project is still there"
    ! docker_exists network "$id-web_default" || wrong "the network of the Compose project is still there"
    ! docker_exists image "$id-web-built" || wrong "the image that Compose built is still there"
    ! docker_exists image "app-$tag" || wrong "the image of a Compose project without containers is still there"
    docker_exists volume "$other-web_data" || wrong "the volume of another Compose project is gone"
    docker_exists image "$other-web-built" || wrong "the image of another Compose project is gone"
    [[ "$("$docker" ps -q --filter "label=com.docker.compose.project=$other-web" | wc -l)" -eq 2 ]] ||
      wrong "the containers of another Compose project do not run any more"
  fi
  docker_exists image "$base" || wrong "the downloaded image is gone"
  for name in "$other" "user-$tag"; do
    [[ "$("$docker" container inspect --format '{{.State.Running}}' "$name-running" 2>/dev/null)" == true ]] ||
      wrong "the container $name-running does not run any more"
    docker_exists container "$name-stopped" || wrong "the container $name-stopped is gone"
    docker_exists volume "$name-volume" || wrong "the volume $name-volume is gone"
    docker_exists network "$name-network" || wrong "the network $name-network is gone"
    docker_exists image "$name-image:test" || wrong "the image $name-image is gone"
  done
  expect_last finished
}

a_container_with_the_label_from_its_image_stays() {
  begin "$tag-image" || return 0
  local label="kit.test=$tag" name image="$id-app:test" project="$id-web"
  {
    "$docker" create --label "$label" --name "source-$tag" "$base" true
    "$docker" commit --change "LABEL $label kit.effort=$id" "source-$tag" "$image"
    "$docker" commit --change "LABEL $label com.docker.compose.project=$project" "source-$tag" "$project-app:test"
    "$docker" rm "source-$tag"
    "$docker" run -d --name "$id-server" "$image" sleep 600
    "$docker" run -d --name "own-$tag" -v /data "$image" sleep 600
    "$docker" create --name "own-web-$tag" "$project-app:test" true
    # Here the label is not from the image.
    "$docker" create --label "$label" --label "kit.effort=$id" --name "labeled-$tag" "$base" true
  } >"$work/setup" 2>&1 || fail "Docker could not make the sample: $(tail -n 5 "$work/setup")"
  effort_with_docker remove "$id"
  expect_code 0 remove
  for name in "$id-server" "labeled-$tag"; do
    expect_report removed container "$name"
    ! docker_exists container "$name" || wrong "the container $name is still there"
  done
  for name in "own-$tag" "own-web-$tag"; do
    expect_report kept container "$name"
    docker_exists container "$name" || wrong "the container $name is gone"
  done
  expect_report kept compose "$project"
  expect_last kept
}

# --- Run ---

# Usage: run <test>. Gives the test its own folder, project and efforts.
run() {
  test="$1" failures=0
  work="$(mktemp -d "$root/case.XXXXXX")"
  project="$work/a project"
  export XDG_STATE_HOME="$work/a state" TMPDIR="$work/tmp" PROGRAMS="$work/programs"
  mkdir "$TMPDIR" "$PROGRAMS" "$work/names" "$work/elsewhere" "$work/trees"
  cp -R "$root/project" "$project"
  "$1"
  if [[ -s "$root/refused" ]]; then
    wrong "the script tried to change things of the user: $(cat "$root/refused")"
    rm -f "$root/refused"
  fi
  if [[ "$failures" == 0 ]]; then
    echo "ok: ${1//_/ }"
  else
    echo "failed: ${1//_/ }"
    echo "effort: $test: the last output of the script:"
    tail -n 40 "$work/out" "$work/err"
    touch "$root/failed"
  fi
}

tests=(
  begin_starts_an_effort
  wrong_arguments_change_nothing
  an_unknown_id_is_refused
  resume_continues_an_effort
  resume_refuses_a_folder_of_somebody_else
  a_note_replaces_only_the_one_with_the_same_key
  a_note_with_a_wrong_key_or_value_is_refused
  notes_change_nothing_of_the_effort_and_stay_after_it
  list_shows_each_effort
  worktree_refuses_a_path_that_exists
  worktree_refuses_a_path_in_the_folder_of_the_effort
  made_marks_a_noted_worktree
  a_worktree_without_a_mark_stays
  a_newer_worktree_at_the_same_path_stays
  a_worktree_with_the_mark_of_another_effort_stays
  remove_takes_all_that_is_safe
  a_folder_that_is_gone_is_no_error
  a_worktree_with_work_stays
  remove_finishes_when_the_reason_is_gone
  a_folder_with_git_work_stays
  programs_of_the_effort_stop
  other_programs_stay
  shared_programs_stay
  another_claude_stays
  a_program_that_does_not_end_stays
  a_program_in_the_project_does_not_keep_the_effort
  remove_does_not_stop_its_own_session
  an_effort_of_another_running_session_is_refused
  a_session_can_resume_and_remove_its_own_effort
  the_effort_of_a_session_that_ended_gets_a_new_owner
  a_process_id_that_another_program_got_does_not_keep_the_effort
  without_ps_the_effort_of_a_session_is_refused
  an_effort_without_a_session_has_no_owner
  a_warning_of_docker_is_not_a_thing
  remove_reports_the_growth_of_the_caches
  a_cache_that_its_tool_does_not_name_is_unknown
  the_build_cache_of_docker_is_reported
  the_build_cache_command_names_the_docker_context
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
else
  run without_docker_running_the_effort_is_kept
  if "$docker" version --format '{{.Server.Version}}' >/dev/null 2>&1; then
    docker_runs=1
    run remove_takes_the_docker_things_of_the_effort
    run a_container_with_the_label_from_its_image_stays
  else
    echo "not tested: the things in Docker, because Docker does not run"
  fi
fi

[[ ! -e "$root/failed" ]] || exit 1
echo "effort: ok"
