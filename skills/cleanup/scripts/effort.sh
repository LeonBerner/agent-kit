#!/bin/sh
# Marks what an effort makes on this machine, and removes it at the end. It runs on macOS and Linux and needs git. It
# also cleans up in Docker if this machine has the docker command.
#
#   effort.sh begin <name> <project folder>    starts an effort, and prints its ID, its state file and its folder
#   effort.sh resume <ID>                      prints the same again, and makes the folder again if it is gone
#   effort.sh list                             prints the ID, the status, the last change and the project of each effort
#   effort.sh worktree <ID> <absolute path>    notes a worktree before it is made
#   effort.sh made <ID> <absolute path>        marks a noted worktree right after "git worktree add"
#   effort.sh remove <ID>                      removes the things of the effort, and keeps all that can hold work
#
# An effort marks its things in Docker with the label kit.effort=<ID>, or with a Compose project whose name starts with
# the ID. All other things belong in the folder of the effort or in a worktree that it noted and marked. The mark is the
# file kit-effort in the git folder of the worktree, because somebody else can use the same path later.
#
# stdout has a tab between the fields of a line, and messages for a person go to stderr. The state file has a line for
# each value, also with a tab, and keeps the lines that this script does not know.
#
# remove prints "removed <kind> <name>" and "kept <kind> <name> <reason>", and then "status finished" or "status kept".
# A program in the project folder can be the user's, so remove names it as kept, but it does not change the status.
#
# begin notes the size of each shared cache that caches.sh knows. Before the status, remove prints
# "cache <name> <KB before> <KB after> <command>", and the notes for these commands go to stderr. It never runs a
# command. KB before is "-" if begin could not measure the cache.
#
# Exit codes: 0 it worked, also if something stayed. 1 an error. 2 wrong arguments. 3 no effort has this ID. 4 the
# effort is finished. 5 the path exists already, or it has a worktree that is not of this effort.
set -eu

# In other locales, [a-z] can match uppercase letters.
export LC_ALL=C
umask 077
unset CDPATH

scripts="$(cd "$(dirname "$0")" && pwd)"

states="${XDG_STATE_HOME:-$HOME/.local/state}/agent-kit"
tab="$(printf '\t')"
known_folders="node_modules dist build target .next .turbo .venv .gradle .kotlin __pycache__ coverage"

say() {
  printf 'effort: %s\n' "$*" >&2
}

die() {
  die_code="$1"
  shift
  say "$*"
  exit "$die_code"
}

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

# Usage: values <key> <state file>
values() {
  sed -n "s/^$1$tab//p" "$2"
}

set_status() {
  # The rename changes the file in one step, so an interrupted run does not leave half of it.
  sed "s/^status$tab.*/status$tab$1/" "$state" >"$states/.$id.$$"
  mv "$states/.$id.$$" "$state"
}

refuse_finished() {
  [ "$(values status "$state")" != finished ] || die 4 "the effort $id is finished. Start a new one with 'begin'"
}

has_line() {
  grep -qxF -- "$1$tab$2" "$state"
}

print_effort() {
  printf 'id\t%s\nstate\t%s\nfolder\t%s\n' "$id" "$state" "$folder"
}

# --- The report of remove ---

stays=

removed() {
  printf 'removed\t%s\t%s\n' "$1" "$2"
}

# Usage: kept <kind> <name> <reason>
kept() {
  stays=1
  printf 'kept\t%s\t%s\t%s\n' "$1" "$2" "$(printf %s "$3" | tr '[:cntrl:]' ' ')"
}

# --- Programs ---

# Prints the process ID and the working folder of each program that this user can see.
working_folders() {
  if [ -d /proc/self/cwd ]; then
    for process in /proc/[0-9]*; do
      cwd="$(readlink "$process/cwd" 2>/dev/null)" || continue
      printf '%s\t%s\n' "${process#/proc/}" "$(printf %s "${cwd% (deleted)}" | tr '[:cntrl:]' '?')"
    done
  else
    lsof -w -a -u "$(id -u)" -d cwd -Fpn | awk '
      /^p/ { pid = substr($0, 2) }
      /^n/ { print pid "\t" substr($0, 2) }'
  fi
}

# Sets cwds. Without the line of this script, the list is not complete.
read_working_folders() {
  cwds="$(working_folders 2>/dev/null)" || cwds=
  case "
$cwds" in
    *"
$$$tab"*) ;;
    *) return 1 ;;
  esac
}

# Prints a folder as working_folders prints it, because lsof writes some characters in another way.
seen_path() {
  if [ ! -d "$1" ]; then
    # The folder above it can be a link, such as /tmp on macOS.
    case "$1" in
      /*/*) printf '%s/%s\n' "$(seen_path "${1%/*}")" "${1##*/}" ;;
      *) printf '%s\n' "$1" ;;
    esac
  elif [ -d /proc/self/cwd ]; then
    (cd "$1" && readlink /proc/self/cwd)
  else
    # shellcheck disable=SC2016
    (cd "$1" && sh -c 'exec lsof -w -a -p $$ -d cwd -Fn') | sed -n 's/^n//p'
  fi
}

# Prints the process ID of a program that works in the folder, if there is one.
program_in() {
  { seen_path "$1" && printf '%s\n' "$cwds"; } | awk '
    NR == 1 { folder = $0; next }
    { cwd = substr($0, index($0, "\t") + 1) }
    cwd == folder || index(cwd, folder "/") == 1 { print $1; exit }'
}

# Sets busy to the reason why a folder must stay, or to nothing.
check_busy() {
  busy=
  if ! read_working_folders; then
    busy="the programs that work in it are unknown"
  elif ! busy="$(program_in "$1")"; then
    busy="the programs that work in it are unknown"
  elif [ -n "$busy" ]; then
    busy="the program $busy works in it"
  fi
}

# A zombie has ended, but its parent did not ask for the result yet.
is_alive() {
  kill -0 "$1" 2>/dev/null || return 1
  case "$(ps -o stat= -p "$1" 2>/dev/null)" in
    '' | *Z*) return 1 ;;
  esac
}

# A "*" stands for any end of the name. The system cuts a name after 15 or 16 characters.
shared_programs="tmux screen zellij watchman adb
  ssh-agent gpg-agent scdaemon keyboxd dirmngr gnome-keyring-d*
  colima lima* qemu* podman* conmon gvproxy vfkit krunkit hyperkit virtiofsd vbox*
  rootlesskit slirp4netns pasta rootlessport aardvark-dns
  com.docker* dockerd* docker-proxy containerd* orbstack*
  emacs* code code-insiders codium vscodium cursor zed zed-editor zeditor
  idea* pycharm* webstorm* goland* clion* rider* phpstorm* rubymine* rustrover* datagrip* dataspell* jetbrains*"

# Prints "stop <pid> <program>" or "keep <pid> <reason>" for each program that works in a folder of the effort, and
# "name <pid> <reason>" for one that works in the project folder. It prints "gone <pid> <program>" for one that works in
# a noted worktree that is gone. The input has a letter at the start of each line that names its kind. The output never
# has the arguments of a program, because they can hold a password.
decide_programs() {
  awk -v self="$$" -v shared_names="$(printf %s "$shared_programs" | tr '\n' ' ')" '
    function base(text) {
      sub(/:.*/, "", text)
      sub(/.*\//, "", text)
      sub(/^-/, "", text)
      return tolower(text)
    }
    function first_word(text) {
      sub(/ .*/, "", text)
      return text
    }
    function is_shell(pid) {
      return (base(comm[pid]) " " base(first_word(args[pid]))) ~ /(^| )(sh|bash|zsh|dash|ash|ksh|fish)( |$)/
    }
    function is_shared_name(name,    i, start) {
      for (i = 1; i <= shared_count; i++) {
        start = shared[i]
        # The other processes of an editor have a longer name, such as "Code Helper".
        if (name == start || index(name, start " ") == 1) return 1
        if (sub(/[*]$/, "", start) && index(name, start) == 1) return 1
      }
      return 0
    }
    function is_shared_daemon(pid) {
      return is_shared_name(base(comm[pid])) || is_shared_name(base(first_word(args[pid]))) ||
        index(args[pid], "/Applications/") == 1 || index(args[pid], ENVIRON["HOME"] "/Applications/") == 1 ||
        args[pid] ~ /org\.gradle\.launcher\.daemon|GradleDaemon|gradle-daemon-main|KotlinCompileDaemon|mvndaemon/ ||
        args[pid] ~ /com\.intellij\.idea\.Main|-Didea\.|\.(vscode|cursor)[a-z-]*-server\// ||
        args[pid] ~ /^ssh: .*\[mux\]|credential-cache--daemon/
    }
    function has_terminal(pid) {
      return tty[pid] !~ /^[?-]*$/
    }
    # Some Linux systems give a program without a parent to the systemd of the user, and not to process 1.
    function is_init(pid) {
      return pid <= 1 || base(comm[pid]) == "systemd"
    }
    function inside(cwd, folder) {
      return cwd == folder || index(cwd, folder "/") == 1
    }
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
      if (user[pid] != user[self]) return "it runs as another user"
      if (has_terminal(pid)) return "it has a terminal"
      if (is_shared_daemon(pid)) return "other sessions can use it"
      if (is_init(parent[pid]) || is_of_session(parent[pid])) return ""
      if (!(parent[pid] in of_effort)) return "a program outside of the effort started it"
      if (reason(parent[pid]) != "") return "a program that stays started it"
      return ""
    }

    BEGIN { shared_count = split(shared_names, shared, " ") }
    { kind = substr($0, 1, 1); $0 = substr($0, 2) }
    kind == "F" { folders[++folder_count] = $0 }
    kind == "X" { foreign[++foreign_count] = $0 }
    kind == "G" { gone[++gone_count] = $0 }
    kind == "P" { project = $0 }
    kind == "W" { cwd[$1] = substr($0, index($0, "\t") + 1) }
    kind == "S" { parent[$1] = $2; group[$1] = $3; user[$1] = $4; tty[$1] = $5 }
    kind == "C" || kind == "A" {
      pid = $1
      sub(/^ *[0-9]+ /, "")
      sub(/ +$/, "")
      gsub(/[[:cntrl:]]/, " ")
      if (kind == "C") comm[pid] = $0
      else args[pid] = $0
    }

    END {
      if (!(self in parent)) exit 1
      # The session is the agent or the terminal that runs this script: the shells above it and the first program that
      # is not a shell. An editor above a shell with a terminal does not belong to it.
      in_session = 1
      for (pid = self; pid > 1 && (pid in parent) && !(pid in own); pid = parent[pid]) {
        own[pid] = 1
        if (in_session) session[pid] = 1
        if (!is_shell(pid) || (has_terminal(pid) && tty[pid] != tty[parent[pid]])) in_session = 0
      }
      # The other programs of the same command line, such as "| tail".
      for (pid in parent) if (group[pid] == group[self]) own[pid] = 1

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
  read_working_folders || return 1
  # The working folders come first, so that each program in them that still runs is in the other lists too.
  program_table="$(ps -A -o pid= -o ppid= -o pgid= -o uid= -o tty=)" || return 1
  # The name from the system, because a program can write its arguments into the other one.
  program_names="$(ps -A -ww -o pid= -o ucomm=)" || return 1
  program_args="$(ps -A -ww -o pid= -o args=)" || return 1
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
    printf '%s\n' "$cwds" | sed 's/^/W/'
    printf '%s\n' "$program_table" | sed 's/^/S/'
    printf '%s\n' "$program_names" | sed 's/^/C/'
    printf '%s\n' "$program_args" | sed 's/^/A/'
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

docker_answers() {
  docker version --format '{{.Server.Version}}' >/dev/null 2>&1 </dev/null &
  probe=$!
  probe_tries=0
  while is_alive "$probe"; do
    if [ "$probe_tries" -ge 50 ]; then
      kill "$probe" 2>/dev/null || true
      return 1
    fi
    sleep 0.2
    probe_tries=$((probe_tries + 1))
  done
  wait "$probe"
}

# Usage: list_docker <kind> <label>. Prints what Docker calls the thing, a space and its name for a person.
list_docker() {
  case "$1" in
    container) docker ps -a --no-trunc --filter "label=$2" --format '{{.ID}} {{.Names}}' ;;
    network) docker network ls --no-trunc --filter "label=$2" --format '{{.ID}} {{.Name}}' ;;
    volume) docker volume ls --filter "label=$2" --format '{{.Name}} {{.Name}}' ;;
    # By its name, because Docker refuses to remove an ID with two names. An image without a name has only its ID.
    image)
      image_lines="$(docker image ls --no-trunc --filter "label=$2" --format '{{.Repository}}:{{.Tag}} {{.ID}}')" ||
        return 1
      printf '%s\n' "$image_lines" | awk 'NF { name = $1 ~ /<none>/ ? $2 : $1; print name, name }'
      ;;
  esac
}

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
  while read -r list_thing list_name; do
    [ -z "$list_thing" ] || remove_docker_thing "$1" "$list_thing" "$list_name"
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

# Prints the Compose projects of the effort. Each kind of thing can be the only one that is left.
list_compose_projects() {
  label=com.docker.compose.project
  format="{{.Label \"$label\"}}"
  projects="$(docker ps -a --filter "label=$label" --format "$format" &&
    docker volume ls --filter "label=$label" --format "$format" &&
    docker network ls --filter "label=$label" --format "$format")" || return 1
  image_ids="$(docker image ls -q --no-trunc --filter "label=$label")" || return 1
  if [ -n "$image_ids" ]; then
    # shellcheck disable=SC2086
    projects="$projects
$(docker image inspect --format "{{index .Config.Labels \"$label\"}}" $image_ids)" || return 1
  fi
  printf '%s\n' "$projects" | awk -v id="$id" 'index($0, id) == 1' | sort -u
}

remove_docker_things() {
  command -v docker >/dev/null || return 0
  if ! docker_answers; then
    kept container "kit.effort=$id" \
      "Docker does not answer, so containers, volumes, networks and images of the effort can still exist"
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

  # The old builder of Docker can leave out the label of Compose, but the name of the image starts with the project.
  if images="$(docker image ls --format '{{.Repository}}:{{.Tag}}' 2>/dev/null </dev/null)"; then
    remove_docker_list image <<END
$(printf '%s\n' "$images" | awk -v id="$id" -v kept="$kept_things " '
  index($0, id) == 1 && !/<none>/ && !index(kept, " " $0 " ") { print $0, $0 }')
END
  else
    kept image "$id" "Docker could not list the images"
  fi
}

# --- Worktrees ---

git_in() {
  git_folder="$1"
  shift
  # The setting for untracked files is also for the check that "git worktree remove" does itself. A file monitor would
  # start a program in the worktree.
  git -C "$git_folder" -c status.showUntrackedFiles=all -c core.fsmonitor=false "$@"
}

# Sets git_dir and common_dir, or returns 1 if git cannot read the worktree.
find_git_dirs() {
  git_dir="$(git_in "$1" rev-parse --path-format=absolute --git-dir)" || return 1
  common_dir="$(git_in "$1" rev-parse --path-format=absolute --git-common-dir)" || return 1
}

# Sets owner to who made the thing at a noted path: this, another, unclear, or nobody if there is nothing.
find_owner() {
  owner=another
  if [ ! -e "$1" ] && [ ! -L "$1" ]; then
    owner=nobody
    return 0
  fi
  if [ ! -L "$1" ] && [ -f "$1/.git" ]; then
    if ! find_git_dirs "$1"; then
      owner=unclear
      return 0
    fi
    if [ "$git_dir" != "$common_dir" ] && [ -e "$git_dir/kit-effort" ]; then
      case "$(cat "$git_dir/kit-effort")" in
        "$id") owner=this ;;
        kit-*) ;;
        *) owner=unclear ;;
      esac
      return 0
    fi
  fi
  has_line made "$1" || owner=unclear
}

# Prints the lines of git status that show work. A failed git status also gives a line.
unsaved_files() {
  {
    git_in "$1" status --porcelain -z --untracked-files=all --ignored=matching --ignore-submodules=none ||
      printf '?? git status failed\0'
  } | tr '\0' '\n' | awk -v known="$known_folders" '
    BEGIN {
      count = split(known, names, " ")
      for (i = 1; i <= count; i++) is_known[names[i]] = 1
    }
    /^!! / {
      # The last part is a file, or empty after the slash of a folder.
      count = split(substr($0, 4), parts, "/")
      for (i = 1; i < count; i++) if (parts[i] in is_known) next
    }
    { print }'
}

# Prints the files for which git status shows no change, because somebody told git not to look at them.
unwatched_files() {
  {
    git_in "$1" ls-files -v -z || printf 'h git ls-files failed\0'
  } | tr '\0' '\n' | sed -n 's/^[a-zS] //p' | while IFS= read -r file; do
    # A sparse checkout marks files that are not there.
    [ ! -e "$1/$file" ] && [ "$file" != "git ls-files failed" ] || printf '%s\n' "$file"
  done
}

# Prints the commits that only this worktree has. A branch without a commit has none.
lost_commits() {
  if git_in "$1" rev-parse --verify --quiet HEAD >/dev/null; then
    git_in "$1" log --no-color --oneline HEAD --not --branches --remotes || echo "git log failed"
  elif ! git_in "$1" symbolic-ref --quiet HEAD >/dev/null; then
    echo "git cannot read HEAD"
  fi
}

# Prints the merge or rebase that did not end. A rebase can hold changes that are in no file and on no branch.
open_operation() {
  for operation in rebase-merge rebase-apply MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD BISECT_LOG; do
    [ ! -e "$1/$operation" ] || printf '%s\n' "$operation"
  done
}

# Usage: add_reason <reason> <details>. Without details, there is no such reason.
add_reason() {
  [ -n "$2" ] || return 0
  reasons="${reasons:+$reasons, }$1"
  say "$tree: $1:"
  printf '%s\n' "$2" | sed -n '1,50s/^/  /p' >&2
  detail_count="$(printf '%s\n' "$2" | wc -l)"
  [ "$detail_count" -le 50 ] || say "  and $((detail_count - 50)) more"
}

# Sets reasons to why a worktree of this effort must stay, or to nothing. It needs git_dir.
check_tree() {
  tree="$1"
  check_busy "$tree"
  reasons="$busy"
  files="$(unsaved_files "$tree")"
  add_reason "changes that are not committed, or untracked files" "$(printf '%s\n' "$files" | sed '/^!! /d')"
  add_reason "ignored files outside of the known folders" "$(printf '%s\n' "$files" | sed -n 's/^!! //p')"
  add_reason "files that git was told not to watch" "$(unwatched_files "$tree")"
  add_reason "commits that are on no branch and no remote" "$(lost_commits "$tree")"
  add_reason "a merge or a rebase that did not end" "$(open_operation "$git_dir")"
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

# Prints the git repos and worktrees in the folder, also a repo without a worktree.
git_folders_in() {
  find "$1" \( -name .git -print \) -o \( -name HEAD -type f -exec sh -c '
    for head; do
      if [ -d "${head%/*}/objects" ] && [ -d "${head%/*}/refs" ]; then printf "%s\n" "${head%/*}"; fi
    done' sh {} + \)
}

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
  mkdir "$folder"
  # The ID comes first, because the caches can take some seconds.
  print_effort
  note_caches
}

resume() {
  find_effort "$1"
  refuse_finished
  folder="$(values folder "$state")"
  mkdir -p "$folder"
  set_status running
  print_effort
}

list() {
  for state in "$states"/kit-*; do
    [ -f "$state" ] || continue
    printf '%s\t%s\t%s\t%s\n' "${state##*/}" "$(values status "$state")" \
      "$(date -u -r "$state" +%Y-%m-%dT%H:%M:%SZ)" "$(values project "$state")"
  done
}

check_tree_path() {
  case "$1" in
    *[[:cntrl:]]*) die 2 "the path of the worktree has a control character" ;;
    /*) ;;
    *) die 2 "the path of the worktree must be absolute" ;;
  esac
}

# A hook of git sets variables that would send each git command to another repo.
forget_git_environment() {
  # shellcheck disable=SC2046
  unset $(git rev-parse --local-env-vars 2>/dev/null) || true
}

worktree() {
  check_tree_path "$2"
  find_effort "$1"
  refuse_finished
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
  folder="$(values folder "$state")"
  forget_git_environment
  # This script must not count as a program that works in a worktree.
  cd /

  remove_programs
  remove_docker_things
  remove_worktrees
  remove_folder
  report_caches

  if [ -n "$stays" ]; then
    result=kept
  else
    result=finished
  fi
  set_status "$result"
  printf 'status\t%s\n' "$result"
}

case "${1:-} $#" in
  "begin 3" | "resume 2" | "list 1" | "worktree 3" | "made 3" | "remove 2") "$@" ;;
  *)
    sed -n 's/^#   //p' "$0" >&2
    exit 2
    ;;
esac
