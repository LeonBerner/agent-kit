#!/bin/sh
# Marks what an effort makes on this machine, and removes it at the end. It runs on macOS and Linux and needs git. It
# also cleans up in Docker if this machine has the docker command.
#
#   effort.sh begin <name> <project folder>    starts an effort, and prints its ID, its state file and its folder
#   effort.sh resume <ID>                      prints the same again, and makes the folder again if it is gone
#   effort.sh list                             prints the ID, the status, the last change and the project of each effort,
#                                              and then its note "plan" if it has one
#   effort.sh worktree <ID> <absolute path>    notes a worktree before it is made
#   effort.sh made <ID> <absolute path>        marks a noted worktree right after "git worktree add"
#   effort.sh note <ID> <key> <value>          keeps a value of the caller, and replaces an older one with this key
#   effort.sh notes <ID>                       prints the key and the value of each note
#   effort.sh remove <ID>                      removes the things of the effort, and keeps all that can hold work
#
# An effort marks its things in Docker with the label kit.effort=<ID>, or with a Compose project whose name starts with
# the ID. All other things belong in the folder of the effort or in a worktree that it noted and marked. The mark is the
# file kit-effort in the git folder of the worktree, because somebody else can use the same path later. A new worktree
# cannot be in the folder of the effort, because a permission rule can allow each edit there. An older effort can still
# have one there, so made and remove take it.
#
# A container takes over the labels of its image. If the image has the same label, remove takes the container only if
# its name starts with the ID, and otherwise names it as kept. An image takes over the labels of the image in its FROM
# line too, and remove cannot see this. So it also removes an image that somebody built from one of the effort, if no
# container uses it.
#
# begin and resume note the session of Claude Code that runs them in the state file, as "owner <process ID> <start>".
# The session is the nearest program above the script with the name claude. While it runs, resume and remove refuse the
# effort from everywhere else. If there is no such program, such as in CI, begin and resume note nothing and say so, and
# then this check refuses nobody. worktree and made do not check the session. The check cannot see everything:
# - If a sandbox hides the other session, the script takes it for ended.
# - There is no lock. If two sessions run resume at the same moment, or one runs resume during the remove of another,
# both can go on.
# - All background sessions of Claude Code have the same supervisor above them. If the program of such a session has
# another name than claude, such as its version, and the supervisor has this name, the script notes the supervisor.
# Then it takes all background sessions for the same one, and refuses none of them.
#
# A note is for a person or an agent that continues the effort later. A key has only a-z, 0-9, "-" and ".", and a value
# has no control character. A note changes nothing of the effort itself, also if its key is "status" or "owner". note and
# notes do not check the session. The notes stay after remove.
#
# Run the commands that change the same effort one after the other. note writes the whole state file again, and worktree
# and made add a line. So at the same moment, a line can get lost, and remove then never sees that worktree.
#
# stdout has a tab between the fields of a line, and messages for a person go to stderr. The state file has a line for
# each value, also with a tab, and keeps the lines that this script does not know.
#
# remove prints "removed <kind> <name>" and "kept <kind> <name> <reason>", and then "status finished" or "status kept".
# A program in the project folder can be the user's, so remove names it as kept, but it does not change the status.
# remove never ends another session of Claude Code, or a program below it. It knows one by the name claude or claude.exe,
# by a path below claude/versions, or by the script of the npm package in node.
# If Docker does not answer, the effort stays, also if only its state file is left, because Docker can hold more of it.
#
# begin notes the size of each shared cache that caches.sh knows. Before the status, remove prints
# "cache <name> <KB before> <KB after> <command>", and the notes for these commands go to stderr. It never runs a
# command. KB before is "-" if begin could not measure the cache.
#
# Exit codes: 0 it worked, also if something stayed. 1 an error. 2 wrong arguments, or a path that worktree refuses. 3
# no effort has this ID. 4 the effort is finished. 5 from worktree and made: the path exists already, or it has a
# worktree that is not of this effort. 5 from resume and remove: another session of the effort still runs, or ps does
# not work, so this is unknown. Then nothing changed.
set -eu

# In other locales, [a-z] can match uppercase letters.
export LC_ALL=C
umask 077
unset CDPATH

scripts="$(cd "$(dirname "$0")" && pwd)"
script=effort
# shellcheck source=skills/cleanup/scripts/common.sh
. "$scripts/common.sh"

# --- The state of an effort ---

# Sets id and state.
find_effort() {
  case "$1" in
    *[!a-z0-9-]*) die 3 "no effort has the ID '$1'" ;;
    kit-*) ;;
    *) die 3 "no effort has the ID '$1'" ;;
  esac
  id="$1"
  state="$states/$id"
  [ -f "$state" ] || die 3 "no effort has the ID '$id'"
}

set_status() {
  # The rename changes the file in one step, so an interrupted run does not leave half of it.
  sed "s/^status$tab.*/status$tab$1/" "$state" >"$states/.$id.$$"
  mv "$states/.$id.$$" "$state"
}

refuse_finished() {
  [ "$(values status "$state")" != finished ] || die 4 "the effort $id is finished. Start a new one with 'begin'"
}

refuse_other_session() {
  check_session
  [ -z "$other_session" ] || die 5 "nothing changed in the effort $id, because $other_session"
}

# Notes the session that runs this script as the only owner of the effort.
note_session() {
  {
    sed "/^owner$tab/d" "$state"
    if present_session="$(own_session)"; then
      printf 'owner\t%s\n' "$present_session"
    else
      say "found no program with the name claude above this one, so nothing protects the effort $id from another session"
    fi
  } >"$states/.$id.$$"
  mv "$states/.$id.$$" "$state"
}

print_effort() {
  printf 'id\t%s\nstate\t%s\nfolder\t%s\n' "$id" "$state" "$folder"
}

# --- The report of remove ---

stays=
docker_silent=

removed() {
  printf 'removed\t%s\t%s\n' "$1" "$2"
}

# Usage: kept <kind> <name> <reason>
kept() {
  stays=1
  printf 'kept\t%s\t%s\t%s\n' "$1" "$2" "$(printf %s "$3" | tr '[:cntrl:]' ' ')"
}

# --- Programs ---

# Prints "stop <pid> <program>" or "keep <pid> <reason>" for each program that works in a folder of the effort, and
# "name <pid> <reason>" for one that works in the project folder. It prints "gone <pid> <program>" for one that works in
# a noted worktree that is gone. The input has a letter at the start of each line that names its kind. The output never
# has the arguments of a program, because they can hold a password.
decide_programs() {
  awk -v self="$$" -v shared_names="$shared_programs" "$program_rules"'
    function in_gone_worktree(pid,    i) {
      for (i = 1; i <= gone_count; i++) if (inside(cwd[pid], gone[i])) return 1
      return 0
    }
    function reason(pid) {
      if (!(pid in reasons)) reasons[pid] = find_reason(pid)
      return reasons[pid]
    }
    # A shell that the session started belongs to the session, because agents start their programs through one.
    function is_of_session(pid) {
      return (pid in session) || (is_shell(pid) && !(pid in of_effort) && is_of_session(parent[pid]))
    }
    # A program stops only if all programs above it stop too, up to the session or to the first process.
    function find_reason(pid) {
      if (pid in own) return "it belongs to the command that runs this cleanup"
      if (never_ends(pid) != "") return never_ends(pid)
      if (is_init(parent[pid]) || is_of_session(parent[pid])) return ""
      if (!(parent[pid] in of_effort)) return "a program outside of the effort started it"
      if (reason(parent[pid]) != "") return "a program that stays started it"
      return ""
    }

    kind == "F" { folders[++folder_count] = $0 }
    kind == "X" { foreign[++foreign_count] = $0 }
    kind == "G" { gone[++gone_count] = $0 }
    kind == "P" { project = $0 }

    END {
      if (!(self in parent)) exit 1
      mark_own()

      for (pid in cwd) {
        # The folder that is nearest to the program decides.
        nearest = 0
        for (i = 1; i <= folder_count; i++) {
          if (inside(cwd[pid], folders[i]) && length(folders[i]) > nearest) nearest = length(folders[i])
        }
        if (!nearest) continue
        for (i = 1; i <= foreign_count; i++) {
          if (inside(cwd[pid], foreign[i]) && length(foreign[i]) > nearest) nearest = 0
        }
        if (nearest) of_effort[pid] = 1
      }
      for (pid in cwd) {
        # A program that is in one list only has ended.
        if (!(pid in parent)) continue
        program = comm[pid] " in " cwd[pid]
        if (pid in of_effort) {
          if (reason(pid) == "") print "stop\t" pid "\t" program
          else print "keep\t" pid "\t" reason(pid) ": " program
        } else if (in_gone_worktree(pid)) {
          if (!(pid in own)) print "gone\t" pid "\t" program
        } else if (inside(cwd[pid], project) && !(pid in own) && !has_terminal(pid)) {
          print "name\t" pid "\tit works in the project folder, so it can be yours: " program
        }
      }
    }'
}

list_programs() {
  read_programs || return 1
  {
    seen_path "$folder" | sed 's/^/F/'
    values worktree "$state" | while IFS= read -r path; do
      find_owner "$path"
      case "$owner" in
        nobody) seen_path "$path" | sed 's/^/G/' ;;
        this) seen_path "$path" | sed 's/^/F/' ;;
        *) seen_path "$path" | sed 's/^/X/' ;;
      esac
    done
    seen_path "$(values project "$state")" | sed 's/^/P/'
    print_programs
  } | decide_programs
}

remove_programs() {
  if ! programs="$(list_programs)"; then
    kept program unknown "the programs of this machine could not be listed"
    return 0
  fi
  stopping="$(printf '%s\n' "$programs" | awk '$1 == "stop" { print $2 }')"
  for pid in $stopping; do
    kill -TERM "$pid" 2>/dev/null || true
  done
  tries=0
  for pid in $stopping; do
    while [ "$tries" -lt 25 ] && is_alive "$pid"; do
      sleep 0.2
      tries=$((tries + 1))
    done
  done
  while IFS="$tab" read -r decision pid text; do
    case "$decision" in
      keep) kept program "$pid" "$text" ;;
      name) printf 'kept\tprogram\t%s\t%s\n' "$pid" "$text" ;;
      gone) say "the program $pid still runs in a worktree that is gone, so it is unclear whose it is: $text" ;;
      stop)
        if is_alive "$pid"; then
          kept program "$pid" "it did not end within 5 seconds: $text"
        else
          removed program "$pid"
        fi
        ;;
    esac
  done <<END
$programs
END
}

# --- Docker ---

# Usage: remove_docker_thing <kind> <what Docker calls it> <name>
remove_docker_thing() {
  case "$1" in
    container) set -- "$@" rm -fv ;;
    *) set -- "$@" rm ;;
  esac
  thing_kind="$1" thing="$2" thing_name="$3"
  shift 3
  if thing_error="$(docker "$thing_kind" "$@" "$thing" 2>&1 </dev/null)"; then
    removed "$thing_kind" "$thing_name"
    return 0
  fi
  # A container with --rm removes itself at the same time, and then Docker gives an error.
  sleep 1
  if docker_answers && ! docker "$thing_kind" inspect "$thing" >/dev/null 2>&1 </dev/null; then
    removed "$thing_kind" "$thing_name"
  else
    kept "$thing_kind" "$thing_name" "$thing_error"
    kept_things="$kept_things $thing"
  fi
}

# Usage: remove_docker_list <kind>, with the lines of list_docker on stdin
remove_docker_list() {
  while read -r list_thing list_name list_doubt; do
    if [ -n "$list_doubt" ]; then
      kept "$1" "$list_name" "its image has the label of the effort too, or is gone, so it is unclear who made it"
    elif [ -n "$list_thing" ]; then
      remove_docker_thing "$1" "$list_thing" "$list_name"
    fi
  done
}

remove_labeled() {
  for kind in container network volume image; do
    # Docker can print a warning and still succeed, so the errors stay apart from the list.
    if things="$(list_docker "$kind" "$1" 2>/dev/null </dev/null)"; then
      remove_docker_list "$kind" <<END
$things
END
    else
      kept "$kind" "$1" "Docker could not list it: $(list_docker "$kind" "$1" 2>&1 >/dev/null </dev/null || true)"
    fi
  done
}

remove_docker_things() {
  command -v docker >/dev/null || return 0
  if ! docker_answers; then
    # This does not set stays, so that remove can tell if something else stays too.
    docker_silent=1
    printf 'kept\tcontainer\t%s\t%s\n' "kit.effort=$id" \
      "Docker does not answer, so containers, volumes, networks and images of the effort can still exist. Start Docker, and then run /kit:cleanup"
    return 0
  fi

  kept_things=
  # The labels are enough to find all parts of a project, so this also works without the Compose plugin.
  if compose_projects="$(list_compose_projects 2>/dev/null </dev/null)"; then
    for compose_project in $compose_projects; do
      stayed_before="$stays"
      stays=
      remove_labeled "com.docker.compose.project=$compose_project"
      if [ -n "$stays" ]; then
        kept compose "$compose_project" "a part of it stays"
      else
        removed compose "$compose_project"
        stays="$stayed_before"
      fi
    done
  else
    kept compose "$id" "Docker could not list the Compose projects"
  fi

  remove_labeled "kit.effort=$id"

  if images="$(list_named_images 2>/dev/null </dev/null)"; then
    remove_docker_list image <<END
$(printf '%s\n' "$images" | awk -v kept="$kept_things " 'NF && !index(kept, " " $0 " ") { print $0, $0 }')
END
  else
    kept image "$id" "Docker could not list the images"
  fi
}

# --- Worktrees ---

# Sets reasons to why a worktree of this effort must stay, or to nothing. It needs git_dir.
check_tree() {
  check_busy "$1"
  reasons="$busy"
  check_work "$1"
}

# Sets kept_trees to the paths that stay, one on each line.
remove_worktrees() {
  kept_trees=
  while IFS= read -r noted; do
    find_owner "$noted"
    case "$owner" in
      nobody) continue ;;
      this) check_tree "$noted" ;;
      unclear) reasons="it has no mark of this effort, so it is unclear who made it" ;;
    esac
    if [ "$owner" = this ] && [ -z "$reasons" ]; then
      if tree_error="$(git_in "$common_dir" worktree remove "$noted" 2>&1 </dev/null)" && [ ! -e "$noted" ]; then
        removed worktree "$noted"
        continue
      fi
      reasons="git did not remove it: $tree_error"
    fi
    if [ "$owner" = another ]; then
      say "$noted stays, because it is not the one that this effort made"
    else
      kept worktree "$noted" "$reasons"
    fi
    kept_trees="$kept_trees$(cd "$noted" 2>/dev/null && pwd -P || printf '%s\n' "$noted")
"
  done <<END
$(values worktree "$state")
END
}

# --- The folder of the effort ---

remove_folder() {
  # A wrong line in the state file must not delete another folder.
  case "$folder" in
    /*"/$id") ;;
    *) die 1 "the state file $state does not have the right folder" ;;
  esac
  [ -e "$folder" ] || [ -L "$folder" ] || return 0
  if [ -L "$folder" ] || [ ! -d "$folder" ]; then
    kept folder "$folder" "it is not a folder"
    return 0
  fi
  if ! git_folders="$(git_folders_in "$folder")"; then
    kept folder "$folder" "a part of it cannot be read"
    return 0
  fi
  if [ -n "$git_folders" ]; then
    say "$folder holds git work:"
    printf '%s\n' "$git_folders" | sed 's/^/  /' >&2
    kept folder "$folder" "it holds a git repository or a worktree"
    return 0
  fi
  case "
$kept_trees" in
    *"
$folder/"*)
      kept folder "$folder" "it holds a worktree, or another thing at the path of a worktree"
      return 0
      ;;
  esac
  check_busy "$folder"
  if [ -n "$busy" ]; then
    kept folder "$folder" "$busy"
  elif folder_error="$(rm -rf "$folder" 2>&1)"; then
    removed folder "$folder"
  else
    kept folder "$folder" "a part of it could not be deleted: $folder_error"
  fi
}

# --- The shared caches ---

note_caches() {
  sizes="$(sh "$scripts/caches.sh" | awk -F '\t' '{ print "cache\t" $1 "\t" $3 }')"
  [ -z "$sizes" ] || printf '%s\n' "$sizes" >>"$state"
}

report_caches() {
  sh "$scripts/caches.sh" | while IFS="$tab" read -r name _ after clean note; do
    before="$(values "cache$tab$name" "$state")"
    # These need no tool, so without a size they did not exist, if begin measured the others.
    case "$name" in
      gradle | maven | kotlin-native)
        [ -n "$before" ] || ! grep -q "^cache$tab" "$state" || before=0
        ;;
    esac
    printf 'cache\t%s\t%s\t%s\t%s\n' "$name" "${before:--}" "$after" "$clean"
    say "the command for the cache $name $note"
  done
}

# --- The commands ---

begin() {
  case "$1" in
    '' | *[!a-z0-9-]*) die 2 "the name of an effort has only a-z, 0-9 and '-'" ;;
  esac
  [ "${#1}" -le 30 ] || die 2 "the name of an effort has at most 30 characters"
  project="$([ -n "$2" ] && cd "$2" 2>/dev/null && pwd -P)" || die 2 "there is no folder '$2'"
  case "$project" in
    *[[:cntrl:]]*) die 2 "the path of the project has a control character" ;;
  esac
  # Otherwise the Compose projects of the new effort would also start with the ID of the other one.
  for other in "$states"/kit-*; do
    [ -f "$other" ] || continue
    case "kit-$1-" in
      "${other##*/}"-*) die 2 "the name starts with the ID of another effort. Choose another name" ;;
    esac
  done

  mkdir -p "$states"
  temporary="$(cd "${TMPDIR:-/tmp}" && pwd -P)" || die 1 "there is no temporary folder"
  random="$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')"
  [ "${#random}" = 12 ] || die 1 "this machine gives no random number"
  id="kit-$1-$random"
  state="$states/$id"
  folder="${temporary%/}/$id"
  # The file comes first, so that an interrupted start leaves no folder that nobody knows.
  printf 'id\t%s\nstatus\trunning\nproject\t%s\nfolder\t%s\n' "$id" "$project" "$folder" >"$state"
  note_session
  mkdir "$folder"
  # The ID comes first, because the caches can take some seconds.
  print_effort
  note_caches
}

# In a shared folder such as /tmp, another user can put a folder or a link at this path before.
make_folder_again() {
  if [ -e "$folder" ] || [ -L "$folder" ]; then
    [ -n "$(find "$folder" -prune -type d -user "$(id -u)" 2>/dev/null)" ] ||
      die 1 "nothing changed in the effort $id, because $folder is a link, not a folder, or of another user. Look at it, and begin a new effort"
    return 0
  fi
  mkdir -p "${folder%/*}"
  # Without -p, this fails if somebody made the path since the check.
  mkdir "$folder"
}

resume() {
  find_effort "$1"
  refuse_finished
  refuse_other_session
  folder="$(values folder "$state")"
  make_folder_again
  note_session
  set_status running
  print_effort
}

list() {
  for state in "$states"/kit-*; do
    [ -f "$state" ] || continue
    printf '%s\t%s\t%s\t%s\n' "${state##*/}" "$(values status "$state")" \
      "$(date -u -r "$state" +%Y-%m-%dT%H:%M:%SZ)" "$(values project "$state")$(values "note${tab}plan" "$state" | sed "s/^/$tab/")"
  done
}

check_tree_path() {
  case "$1" in
    *[[:cntrl:]]*) die 2 "the path of the worktree has a control character" ;;
    /*) ;;
    *) die 2 "the path of the worktree must be absolute" ;;
  esac
}

# Prints the real path of a thing that can be missing, with the folders above it that are missing too.
real_path() {
  existing="${1%/}" missing=
  until [ -d "$existing/" ]; do
    missing="/${existing##*/}$missing"
    existing="${existing%/*}"
  done
  printf '%s%s\n' "$(cd -P "$existing/" && pwd -P)" "$missing"
}

worktree() {
  check_tree_path "$2"
  case "$2/" in
    */../*) die 2 "$2 has a part '..', so it is unclear where it leads. Nothing was noted. Write the path without '..'" ;;
  esac
  find_effort "$1"
  refuse_finished
  folder="$(values folder "$state")"
  case "$(real_path "$2")/" in
    "$folder"/*)
      die 2 "$2 is in the temporary folder of the effort, where a permission rule can allow each edit. Nothing was noted. Make the worktree in the place that the project documents, or else beside the project folder"
      ;;
  esac
  if [ -e "$2" ] || [ -L "$2" ]; then
    die 5 "$2 exists already, so it does not belong to this effort"
  fi
  path="${2%/}"
  if has_line worktree "$path"; then
    # The earlier worktree at this path is gone, so its line must not speak for the next one.
    grep -vxF -e "worktree$tab$path" -e "made$tab$path" "$state" >"$states/.$id.$$"
    mv "$states/.$id.$$" "$state"
  fi
  printf 'worktree\t%s\n' "$path" >>"$state"
}

note() {
  case "$2" in
    '' | *[!a-z0-9.-]*) die 2 "the key of a note has only a-z, 0-9, '-' and '.'" ;;
  esac
  case "$3" in
    *[[:cntrl:]]*) die 2 "the value of a note has a control character, such as a new line. Write it on one line" ;;
  esac
  find_effort "$1"
  refuse_finished
  {
    awk -v start="note$tab$2$tab" 'index($0, start) != 1' "$state"
    printf 'note\t%s\t%s\n' "$2" "$3"
  } >"$states/.$id.$$"
  mv "$states/.$id.$$" "$state"
}

notes() {
  find_effort "$1"
  values note "$state"
}

made() {
  check_tree_path "$2"
  find_effort "$1"
  refuse_finished
  path="${2%/}"
  has_line worktree "$path" || die 2 "the effort did not note $path. Run 'worktree' before 'git worktree add'"
  forget_git_environment
  if [ -L "$path" ] || [ ! -f "$path/.git" ] || ! find_git_dirs "$path" || [ "$git_dir" = "$common_dir" ]; then
    die 2 "$path is not a git worktree"
  fi
  find_owner "$path"
  [ "$owner" != another ] || die 5 "$path has a worktree that this effort did not make"
  # The mark comes first. After an interruption, a second call then adds the line.
  [ "$owner" = this ] || printf '%s\n' "$id" >"$git_dir/kit-effort"
  if has_line made "$path"; then
    touch "$state"
  else
    printf 'made\t%s\n' "$path" >>"$state"
  fi
}

remove() {
  find_effort "$1"
  if [ "$(values status "$state")" = finished ]; then
    touch "$state"
    printf 'status\tfinished\n'
    return 0
  fi
  refuse_other_session
  folder="$(values folder "$state")"
  forget_git_environment
  # This script must not count as a program that works in a worktree.
  cd /

  remove_programs
  remove_docker_things
  remove_worktrees
  remove_folder
  report_caches

  if [ -n "$docker_silent" ] && [ -z "$stays" ]; then
    say "Docker can still hold things of the effort $id. Apart from that, only its state file $state is left"
    stays=1
  fi
  if [ -n "$stays" ]; then
    result=kept
  else
    result=finished
  fi
  set_status "$result"
  printf 'status\t%s\n' "$result"
}

case "${1:-} $#" in
  "begin 3" | "resume 2" | "list 1" | "worktree 3" | "made 3" | "note 4" | "notes 2" | "remove 2") "$@" ;;
  *)
    sed -n 's/^#   //p' "$0" >&2
    exit 2
    ;;
esac
