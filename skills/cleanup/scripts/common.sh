# The rules that effort.sh, find.sh and remove.sh share: which worktree holds work, and which program works where. Each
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

# Prints when a program started, because the system can give its process ID to another one later.
program_start() {
  ps -o lstart= -p "$1" | sed 's/^ *//; s/ *$//'
}
