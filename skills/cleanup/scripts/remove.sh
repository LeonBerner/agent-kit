#!/bin/sh
# Removes one leftover that find.sh listed. It refuses if the leftover is not the same any more, because somebody can use
# it again after the list. The last argument is what find.sh saw, so take the whole command from the list.
#
# What it compares:
#   worktree, session  all files, and for a worktree also what git would lose
#   effort             its state file, the files in its folder, and its containers, volumes, networks and images. It cannot
#                      see new data in a volume or in a container that ran all the time, a new program, or a change in a
#                      worktree. "effort.sh remove" has its own rules for programs and worktrees. If Docker does not
#                      answer, the effort stays.
#   program            when it started
#   volume             that it is the same one and that no container uses it, but not the data in it
#   image              that its name still belongs to the same image
# It cannot see a change that comes between its check and the removal.
#
#   remove.sh worktree <path> <losses and files>        removes a worktree, and keeps its branch
#   remove.sh session <path> <files>                    deletes the temporary folder of a session
#   remove.sh effort <ID> <state, things and files>     runs "effort.sh remove", which can still keep a part
#   remove.sh program <process ID> <start>              tells a program to end
#   remove.sh volume <name> <creation>                  removes a Docker volume that no container uses
#   remove.sh image <name> <ID>                         removes a Docker image that no container uses
#
# Exit codes: 0 it is removed, or "effort.sh remove" ran. 1 it is not, and stderr says why. 2 wrong arguments. 5 nothing
# changed, because another session of the effort still runs, or because this is unknown.
set -eu

export LC_ALL=C
unset CDPATH

scripts="$(cd "$(dirname "$0")" && pwd)"
script=remove
# shellcheck source=skills/cleanup/scripts/common.sh
. "$scripts/common.sh"

refuse_changed() {
  die 1 "$1 stays, because it changed after the list. Run find.sh again"
}

# Usage: refuse_busy <folder>
refuse_busy() {
  read_working_folders || die 1 "$1 stays, because the programs that work in it are unknown"
  seen="$(seen_line "$1")"
  [ -n "$seen" ] || die 1 "$1 stays, because it cannot be opened"
  user_of_folder="$(printf '%s\n%s\n' "$seen" "$cwds" | program_below)"
  [ -z "$user_of_folder" ] || die 1 "$1 stays, because the program $user_of_folder works in it"
}

# Usage: refuse_other_files <folder> <start of the stamp> <stamp of find.sh>
refuse_other_files() {
  measure "$1"
  [ -n "$complete" ] || die 1 "$1 stays, because a part of it could not be read"
  [ "$2$files_stamp" = "$3" ] || refuse_changed "$1"
}

worktree() {
  forget_git_environment
  if [ -L "$1" ] || [ ! -f "$1/.git" ] || ! find_git_dirs "$1" || [ "$git_dir" = "$common_dir" ]; then
    die 1 "$1 is not a git worktree"
  fi
  refuse_busy "$1"
  reasons=
  check_work "$1"
  refuse_other_files "$1" "$(losses_stamp)-" "$2"
  git_in "$common_dir" worktree remove "$1"
}

session() {
  project="${1%/*}"
  case "$1" in
    */../* | */./* | *//*) die 2 "$1 is not the temporary folder of a session" ;;
  esac
  case "${project%/*}" in
    /*"/claude-$(id -u)") ;;
    *) die 2 "$1 is not the temporary folder of a session" ;;
  esac
  is_session_folder "${project##*/}/${1##*/}" || die 2 "$1 is not the temporary folder of a session"
  if [ -L "$1" ] || [ ! -d "$1" ]; then
    die 1 "there is no folder $1"
  fi
  refuse_busy "$1"
  refuse_other_files "$1" "" "$2"
  rm -rf "$1"
}

effort() {
  case "$1" in
    *[!a-z0-9-]*) die 2 "'$1' is not the ID of an effort" ;;
    kit-*) ;;
    *) die 2 "'$1' is not the ID of an effort" ;;
  esac
  id="$1"
  state="$states/$id"
  [ -f "$state" ] || die 1 "no effort has the ID '$id'"
  find_docker
  stamp_effort
  [ -z "$unknown" ] || die 1 "the effort $id stays, because $unknown"
  [ "$effort_stamp" = "$2" ] || refuse_changed "the effort $id"
  sh "$scripts/effort.sh" remove "$id"
}

program() {
  case "$1" in
    '' | *[!0-9]*) die 2 "'$1' is not a process ID" ;;
  esac
  [ "$(program_start "$1")" = "$2" ] || die 1 "the program $1 ended, and nothing was stopped"
  kill -TERM "$1"
}

volume() {
  [ "$(docker volume inspect --format '{{.CreatedAt}}' "$1")" = "$2" ] || refuse_changed "the volume $1"
  docker volume rm "$1"
}

image() {
  [ "$(docker image inspect --format '{{.Id}}' "$1")" = "$2" ] || refuse_changed "the image $1"
  # An image without a name can have got one.
  [ "$1" != "$2" ] || [ "$(docker image inspect --format '{{len .RepoTags}}' "$1")" = 0 ] ||
    refuse_changed "the image $1"
  docker image rm "$1"
}

case "${1:-} $#" in
  "worktree 3" | "session 3" | "effort 3" | "program 3" | "volume 3" | "image 3")
    if [ -z "$2" ] || [ -z "$3" ]; then die 2 "an argument is empty"; fi
    # This script must not count as a program that works in the folder.
    cd /
    "$@"
    ;;
  *)
    sed -n 's/^#   \(remove\.sh\)/\1/p' "$0" >&2
    exit 2
    ;;
esac
