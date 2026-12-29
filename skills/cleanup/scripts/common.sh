# The rules that the scripts of this folder share, such as which worktree holds work, and which program works where. Each
# rule is only here, because a script with another copy could delete work. A script sets the variable "script" to its
# name for messages, and then reads this file. It must run with "set -eu" and LC_ALL=C.
# shellcheck shell=sh disable=SC2034,SC2154

states="${XDG_STATE_HOME:-$HOME/.local/state}/agent-kit"
tab="$(printf '\t')"
known_folders="node_modules dist build target .next .turbo .venv .gradle .kotlin __pycache__ coverage"

say() {
  printf '%s: %s\n' "$script" "$*" >&2
}

die() {
  die_code="$1"
  shift
  say "$*"
  exit "$die_code"
}

quote() {
  printf "'%s'" "$(printf %s "$1" | sed "s/'/'\\\\''/g")"
}

# --- The state of an effort ---

# Usage: values <key> <state file>
values() {
  sed -n "s/^$1$tab//p" "$2"
}

has_line() {
  grep -qxF -- "$1$tab$2" "$state"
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
  { seen_path "$1" && printf '%s\n' "$cwds"; } | program_below
}

# The same, for a folder in the first line of the input and cwds in the others.
program_below() {
  awk '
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
  sccache distccd ollama* mutagen* pueued dbus-daemon
  colima lima* qemu* podman* conmon gvproxy vfkit krunkit hyperkit virtiofsd vbox*
  rootlesskit slirp4netns pasta rootlessport aardvark-dns
  com.docker* dockerd* docker-proxy containerd* orbstack*
  emacs* code code-insiders codium vscodium cursor zed zed-editor zeditor
  idea* pycharm* webstorm* goland* clion* rider* phpstorm* rubymine* rustrover* datagrip* dataspell* jetbrains*"

# awk takes no value with a new line.
shared_programs="$(printf %s "$shared_programs" | tr '\n' ' ')"

# The awk code that reads the lines of print_programs, and the rules about programs. It needs the variables self and
# shared_names. It takes the letter off each line, so that the script after it can read lines with other letters.
# shellcheck disable=SC2016
program_rules='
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
  function is_build_daemon(pid) {
    return args[pid] ~ /org\.gradle\.launcher\.daemon|GradleDaemon|gradle-daemon-main|KotlinCompileDaemon|mvndaemon/
  }
  function is_shared_daemon(pid) {
    return is_shared_name(base(comm[pid])) || is_shared_name(base(first_word(args[pid]))) ||
      index(args[pid], "/Applications/") == 1 || index(args[pid], ENVIRON["HOME"] "/Applications/") == 1 ||
      is_build_daemon(pid) ||
      args[pid] ~ /com\.intellij\.idea\.Main|-Didea\.|\.(vscode|cursor)[a-z-]*-server\// ||
      args[pid] ~ /^ssh: .*\[mux\]|credential-cache--daemon/
  }
  function has_terminal(pid) {
    return tty[pid] !~ /^[?-]*$/
  }
  # A background session can have its version as the name. npm installs claude.exe on each system, and its older versions
  # and its replacement for a missing binary run in node.
  function is_claude(pid) {
    return (" " base(comm[pid]) " " base(first_word(args[pid])) " ") ~ / claude([.]exe)? / ||
      first_word(args[pid]) ~ /\/claude\/versions\// ||
      args[pid] ~ /^[^ ]*(node|bun)( -[^ ]*)* [^ ]*(bin\/claude|\/@anthropic-ai\/claude-code\/[^\/ ]*js)( |$)/
  }
  # Prints why no script may end a program, also if it works in a folder of the script. Without a reason, it is empty.
  function never_ends(pid) {
    if (user[pid] != user[self]) return "it runs as another user"
    if (has_terminal(pid)) return "it has a terminal"
    if (is_shared_daemon(pid)) return "other sessions can use it"
    if (is_claude(pid)) return "it can be another session of Claude Code"
    return ""
  }
  # Some Linux systems give a program without a parent to the systemd of the user, and not to process 1.
  function is_init(pid) {
    return pid <= 1 || base(comm[pid]) == "systemd"
  }
  function inside(cwd, folder) {
    return cwd == folder || index(cwd, folder "/") == 1
  }
  # Sets own to the programs of the command that runs this script, and session to the ones of its session.
  function mark_own(    in_session, pid) {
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
  }

  BEGIN { shared_count = split(shared_names, shared, " ") }
  { kind = substr($0, 1, 1); $0 = substr($0, 2) }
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
'

# Sets cwds and the other lists that print_programs prints.
read_programs() {
  read_working_folders || return 1
  # The working folders come first, so that each program in them that still runs is in the other lists too.
  program_table="$(ps -A -o pid= -o ppid= -o pgid= -o uid= -o tty=)" || return 1
  # The name from the system, because a program can write its arguments into the other one.
  program_names="$(ps -A -ww -o pid= -o ucomm=)" || return 1
  program_args="$(ps -A -ww -o pid= -o args=)" || return 1
}

# Prints the lists with a letter at the start of each line that names its kind.
print_programs() {
  printf '%s\n' "$cwds" | sed 's/^/W/'
  printf '%s\n' "$program_table" | sed 's/^/S/'
  printf '%s\n' "$program_names" | sed 's/^/C/'
  printf '%s\n' "$program_args" | sed 's/^/A/'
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

# Sets docker_prefix to the settings with which a command reaches the same Docker later, also from another shell.
find_docker_prefix() {
  if [ -n "${DOCKER_HOST:-}" ]; then
    docker_prefix="DOCKER_HOST=$(quote "$DOCKER_HOST") "
    return 0
  fi
  # An older docker command does not have "context show".
  context="$(docker context show 2>/dev/null </dev/null)" ||
    context="$(docker context inspect --format '{{.Name}}' 2>/dev/null </dev/null)" ||
    context="${DOCKER_CONTEXT:-}"
  docker_prefix="${context:+DOCKER_HOST= DOCKER_CONTEXT=$(quote "$context") }"
}

# Usage: list_docker <kind> <label>. Prints what Docker calls the thing, a space and its name for a person. After a
# container that can be the user's comes the word "unclear". It needs id.
list_docker() {
  case "$1" in
    container) list_containers "$2" ;;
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

# Usage: list_containers <label>. A container takes over the labels of its image, so one that the user started from an
# image of the effort has the label too. Then only a name that starts with the ID shows that the effort made it.
list_containers() {
  labeled_containers="$(docker ps -a --no-trunc --filter "label=$1" --format '{{.ID}} {{.Names}}')" || return 1
  printf '%s\n' "$labeled_containers" | while read -r container container_name; do
    [ -n "$container" ] || continue
    doubt=
    case "$container_name" in
      "$id"*) ;;
      *)
        if ! image="$(docker container inspect --format '{{.Image}}' "$container" </dev/null)"; then
          # A container with --rm can go between the two commands.
          still_there="$(docker ps -aq --filter "id=$container" </dev/null)" && [ -z "$still_there" ] || exit 1
          continue
        fi
        # The image can be gone, and then nobody knows its labels.
        image_label="$(docker image inspect --format "{{index .Config.Labels \"${1%%=*}\"}}" "$image" </dev/null)" ||
          image_label="${1#*=}"
        [ "$image_label" != "${1#*=}" ] || doubt=" unclear"
        ;;
    esac
    printf '%s %s%s\n' "$container" "$container_name" "$doubt"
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

# Prints the images whose name starts with the ID. The old builder of Docker can leave out the label of Compose, but the
# name of the image starts with the project.
list_named_images() {
  named_images="$(docker image ls --format '{{.Repository}}:{{.Tag}}')" || return 1
  printf '%s\n' "$named_images" | awk -v id="$id" 'index($0, id) == 1 && !/<none>/'
}

# --- Git ---

# A hook of git sets variables that would send each git command to another repo.
forget_git_environment() {
  # shellcheck disable=SC2046
  unset $(git rev-parse --local-env-vars 2>/dev/null) || true
}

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
  losses="$losses$1: $2
"
  say "$tree: $1:"
  printf '%s\n' "$2" | sed -n '1,50s/^/  /p' >&2
  detail_count="$(printf '%s\n' "$2" | wc -l)"
  [ "$detail_count" -le 50 ] || say "  and $((detail_count - 50)) more"
}

# Usage: check_work <worktree>. Adds why a worktree holds work to reasons, and sets losses to all that would get lost.
# It needs git_dir.
check_work() {
  tree="$1"
  losses=
  files="$(unsaved_files "$tree")"
  add_reason "changes that are not committed, or untracked files" "$(printf '%s\n' "$files" | sed '/^!! /d')"
  add_reason "ignored files outside of the known folders" "$(printf '%s\n' "$files" | sed -n 's/^!! //p')"
  add_reason "files that git was told not to watch" "$(unwatched_files "$tree")"
  add_reason "commits that are on no branch and no remote" "$(lost_commits "$tree")"
  add_reason "a merge or a rebase that did not end" "$(open_operation "$git_dir")"
}

# Prints the git repos and worktrees in the folder, also a repo without a worktree.
git_folders_in() {
  find "$1" \( -name .git -print \) -o \( -name HEAD -type f -exec sh -c '
    for head; do
      if [ -d "${head%/*}/objects" ] && [ -d "${head%/*}/refs" ]; then printf "%s\n" "${head%/*}"; fi
    done' sh {} + \)
}

# --- What find.sh lists and remove.sh checks again ---

# Prints a folder on one line, as it is in cwds. Prints nothing if it cannot be opened.
seen_line() {
  printf '%s\n' "$(printf %s "$(seen_path "$1" 2>/dev/null)" | tr '[:cntrl:]' '?')"
}

# Prints a value that changes if a worktree can lose something else than before. It needs losses.
losses_stamp() {
  printf %s "$losses" | cksum | tr -cs '0-9\n' -
}

# Reads all of a folder once. Sets size in KB, newest to the time of the newest file, count to the number of files and
# git_count to the number of git repos and worktrees. Sets complete to nothing if a part of it could not be read. Sets
# files_stamp to a value that changes if somebody adds, deletes or changes a file. It cannot see a new folder without a
# file, and it is only as exact as the times of the file system.
measure() {
  # The first field starts with a 4 only for a folder. The stat of macOS needs 100 times as long if it also prints the
  # device.
  if stat -c %Y / >/dev/null 2>&1; then
    stat_options="-c %f,%Y,%b,%h,%i,%s,%.9Y,%.9Z"
  else
    stat_options="-f %p,%m,%b,%l,%i,%z,%Fm,%Fc"
  fi
  # shellcheck disable=SC2086
  measured="$({
    find "$1" -exec stat $stat_options {} + -name .git -exec echo git \; 2>/dev/null || echo incomplete
  } | awk -F , '
    BEGIN { complete = 1; stamp = "sort | cksum"; print "" | stamp }
    $1 == "git" { git_count++; next }
    $1 == "incomplete" { complete = ""; next }
    {
      # A file with more names than one uses its space only once.
      if ($4 < 2 || $1 ~ /^4/ || !seen[$5]++) blocks += $3
      if ($1 ~ /^4/) next
      count++
      if ($2 > newest) newest = $2
      # The last time also shows a change that kept the size and the date. But for a file with more names, it changes
      # with each new name, for example when pnpm installs the same package in another project.
      print $1, $5, $6, $7, ($4 < 2 ? $8 : "") | stamp
    }
    END { close(stamp); printf "%.0f %.0f %d %d %s\n", blocks / 2, newest, count, git_count, complete }')"
  {
    read -r files_stamp files_stamp_size
    read -r size newest count git_count complete
  } <<X
$measured
X
  files_stamp="$files_stamp-$files_stamp_size"
}

# Usage: is_session_folder <the last two parts of a path below claude-<uid>>. Claude Code gives a session s/<number> for
# its scratchpad and -<project>/<session ID> for its background tasks. The other folders there are its own.
is_session_folder() {
  hex4='[0-9a-f][0-9a-f][0-9a-f][0-9a-f]'
  # shellcheck disable=SC2254
  case "$1" in
    */*/*) return 1 ;;
    s/*[!0-9]* | s/) return 1 ;;
    s/*) return 0 ;;
    -*/$hex4$hex4-$hex4-$hex4-$hex4-$hex4$hex4$hex4) return 0 ;;
  esac
  return 1
}

# Sets docker_is to none without the docker command, to silent if Docker does not answer, or to running.
find_docker() {
  docker_is=none
  command -v docker >/dev/null || return 0
  docker_is=silent
  ! docker_answers || docker_is=running
}

# Prints the kind and the name of each thing in Docker that "effort.sh remove" would delete, and what changes if the
# thing is another one or a container ran again. Fails if one of them is unknown.
effort_docker_things() {
  effort_projects="$(list_compose_projects)" || return 1
  effort_things=
  for effort_label in $effort_projects; do
    add_effort_things "com.docker.compose.project=$effort_label" || return 1
  done
  add_effort_things "kit.effort=$id" || return 1
  named_things="$(list_named_images)" || return 1
  effort_things="$effort_things$(printf '%s\n' "$named_things" | sed '/^$/d; s/.*/image & &/')"
  printf '%s\n' "$effort_things" | sed '/^$/d' | sort -u | while read -r thing_kind thing thing_name; do
    case "$thing_kind" in
      container) thing_format='{{.Id}} {{.State.Status}} {{.State.StartedAt}} {{.State.FinishedAt}}' ;;
      volume) thing_format='{{.CreatedAt}}' ;;
      *) thing_format='{{.Id}}' ;;
    esac
    thing_state="$(docker "$thing_kind" inspect --format "$thing_format" "$thing" </dev/null)" || exit 1
    printf '%s %s %s\n' "$thing_kind" "$thing_name" "$thing_state"
  done
}

# Usage: add_effort_things <label>
add_effort_things() {
  for thing_kind in container network volume image; do
    labeled_things="$(list_docker "$thing_kind" "$1")" || return 1
    effort_things="$effort_things$(printf '%s\n' "$labeled_things" | sed "/^\$/d; /^[^ ]* [^ ]* unclear\$/d; s/^/$thing_kind /")
"
  done
}

# Sets effort_stamp to a value that changes with the state file, the files in the folder of the effort and its things in
# Docker. Also sets docker_things, state_newest, and folder_exists with the values of measure for the folder. It needs
# id, state and docker_is. If a part is unknown, it sets effort_stamp to nothing and unknown to the reason. Then
# docker_unknown is set if Docker runs but did not list the things.
stamp_effort() {
  effort_stamp='' docker_things='' docker_unknown='' folder_exists='' unknown=''
  docker_stamp="$docker_is"
  if [ "$docker_is" = running ]; then
    if docker_things="$(effort_docker_things 2>/dev/null </dev/null)"; then
      docker_stamp="$(printf %s "$docker_things" | cksum | tr ' ' -)"
    else
      docker_things='' docker_unknown=1
      unknown="Docker could not list the things of the effort"
    fi
  elif [ "$docker_is" = silent ]; then
    # Docker can answer again before the removal, and would then delete things that nobody saw.
    unknown="Docker does not answer"
  fi
  measure "$state"
  state_stamp="$files_stamp" state_newest="$newest"
  folder="$(values folder "$state")"
  folder_stamp=gone
  case "$folder" in
    /*"/$id")
      if [ -d "$folder" ] && [ ! -L "$folder" ]; then
        folder_exists=1
        measure "$folder"
        folder_stamp="$files_stamp"
        [ -n "$complete" ] || unknown="${unknown:+$unknown, }a part of $folder could not be read"
      elif [ -e "$folder" ] || [ -L "$folder" ]; then
        folder_stamp=other
      fi
      ;;
    *) unknown="${unknown:+$unknown, }the state file does not have the right folder" ;;
  esac
  [ -n "$unknown" ] || effort_stamp="$state_stamp.$docker_stamp.$folder_stamp"
}

# Prints a value for the start of a program, because the system can give its process ID to another one later. Prints
# nothing if the program ended, also if its parent did not ask for the result yet.
program_start() {
  if [ -r /proc/self/stat ]; then
    # On Linux, the date that ps prints can change when somebody sets the clock. This is the time since the boot. The
    # name of the program is in brackets, and can hold spaces, brackets and new lines.
    cat "/proc/$1/stat" 2>/dev/null | tr '\n' ' ' | sed 's/.*) //' |
      awk -v boot="$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)" '$1 !~ /[ZX]/ && $20 != "" { print $20, boot }'
  else
    TZ=UTC0 ps -o stat= -o lstart= -p "$1" 2>/dev/null |
      awk '$1 !~ /Z/ { sub(/^ *[^ ]+ +/, ""); sub(/ +$/, ""); print }'
  fi
}

# --- The session of an effort ---

# Prints the process ID of this script and of each program above it, the nearest first. Fails if ps does not work.
programs_above() {
  ps -A -o pid= -o ppid= 2>/dev/null | awk -v pid="$$" '
    { parent[$1] = $2 }
    END {
      if (!(pid in parent)) exit 1
      for (; (pid in parent) && !seen[pid]++; pid = parent[pid]) print pid
    }'
}

# Prints the process ID and the start of the session of Claude Code that runs this script, with a tab between them.
# Fails if there is none.
own_session() {
  for above in $(programs_above); do
    # Each of the two names can be another one, such as the version of Claude Code.
    program_name="$(ps -ww -o ucomm= -p "$above" | sed 's/ *$//')"
    program_command="$(ps -ww -o args= -p "$above")"
    program_command="${program_command%% *}"
    [ "$program_name" = claude ] || [ "${program_command##*/}" = claude ] || continue
    above_start="$(program_start "$above")"
    [ -n "$above_start" ] || return 1
    printf '%s\t%s\n' "$above" "$above_start"
    return 0
  done
  return 1
}

# Sets other_session to why another session can still use the effort and what to do, or to nothing. It needs state. It
# sends no signal to test the program, because a sandbox can refuse that for one that runs.
check_session() {
  other_session=
  noted_session="$(values owner "$state")"
  [ -n "$noted_session" ] || return 0
  session_pid="${noted_session%%"$tab"*}"
  if ! own_programs="$(programs_above)"; then
    other_session="ps does not work here, so it is unknown if its session of Claude Code still runs, the program \
$session_pid. Try again where ps works, such as outside of a sandbox"
    return 0
  fi
  session_start="$(program_start "$session_pid")"
  if [ -n "$session_start" ] && [ "$session_pid$tab$session_start" = "$noted_session" ] &&
    ! printf '%s\n' "$own_programs" | grep -qxF -- "$session_pid"; then
    other_session="its session of Claude Code still runs, the program $session_pid. To go on, continue there or \
close that session"
  fi
}
