#!/bin/sh
# Lists what earlier work left on this machine: worktrees, efforts, temporary folders of sessions, programs, things in
# Docker and shared caches. It only reads. It runs on macOS and Linux and needs git. It also looks in Docker if this
# machine has the docker command.
#
#   find.sh [--session <temporary folder>] [<folder>]
#
# It looks at the project of the folder and at all projects below it, but not in the known dependency folders. Without a
# folder, it takes the present one. Efforts with their programs, sessions, things in Docker and caches are always those
# of the whole machine.
# A session has a temporary folder for its scratchpad and one for its background tasks. --session names the first one, or
# a folder in it, and leaves it out. Without it, the scratchpad of the present session can be in the list. The second one
# is left out if CLAUDE_CODE_SESSION_ID has the ID of the session.
#
# stdout has a line for each leftover: the group, the kind, the size in KB, the age in days, the name and the command
# that removes it, with a tab between them. The age counts from the last change of a file, the start of a program or of
# a running container, the end of another container, and the creation of a volume. "-" means unknown or none. The groups:
#   old           an effort or a worktree that nobody changed for seven days, and that holds no work
#   data          it can hold work or data
#   maybe-in-use  it is newer, a program can use it, or it is an effort of another session that still runs
#   age-unknown   an image that no container uses
#   cache         a cache that all projects share, from caches.sh
#
# stderr has the reasons and what gets lost. For an effort, it also names the worktrees, the things in Docker and the
# temporary folder that the command removes, and says that it stops programs. An effort has no command if Docker does not
# answer, or if another session of it still runs. The second one can hold work too, and stderr names it.
#
# The commands can run later. Most of them go through remove.sh, which refuses if the leftover changed after the list.
# Its header says what it compares and what it cannot see. For a stopped container, the command only checks that it is
# the same one and does not run. The commands for running containers and for caches check nothing about later changes.
# No command deletes a branch.
#
# Exit codes: 0 it worked, also if Docker does not run. 1 an error, and the list is not complete. 2 wrong arguments, or
# no such folder.
set -eu

export LC_ALL=C
# Otherwise "git status" can write to the index.
export GIT_OPTIONAL_LOCKS=0
umask 077
unset CDPATH

scripts="$(cd "$(dirname "$0")" && pwd)"
script="find"
# shellcheck source=skills/cleanup/scripts/common.sh
. "$scripts/common.sh"

old_days=7
new_line='
'

usage() {
  sed -n 's/^#   \(find\.sh\)/\1/p' "$0" >&2
  exit 2
}

# --- The lines ---

# Usage: emit <group> <kind> <size> <age> <name> <command>
emit() {
  case "$5" in
    *[[:cntrl:]]*) set -- "$1" "$2" "$3" "$4" "$(printf %s "$5" | tr '[:cntrl:]' '?')" - ;;
  esac
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$@"
}

# Usage: remove_command <kind> <name> <what remove.sh compares>
remove_command() {
  printf 'sh %s %s %s %s' "$(quote "$scripts/remove.sh")" "$1" "$(quote "$2")" "$(quote "$3")"
}

# Usage: age_of <time in seconds>
age_of() {
  if [ "$1" = 0 ]; then
    echo -
  elif [ "$1" -gt "$now" ]; then
    echo 0
  else
    echo $(((now - $1) / 86400))
  fi
}

# --- Jobs at the same time ---

job_count=0
batch=
failed=

finish_jobs() {
  for job in $batch; do
    wait "$job" || failed=1
  done
  batch=
}

# Usage: start_job <command>... Each job has files of its own, so that the lines of two jobs do not mix.
start_job() {
  job_count=$((job_count + 1))
  job_file="$tmp/job.$(printf %06d "$job_count")"
  "$@" >"$job_file.out" 2>"$job_file.err" </dev/null &
  batch="$batch $!"
  [ $((job_count % 8)) != 0 ] || finish_jobs
}

# --- Docker ---

# Usage: inspect_all <kind> <format> <command that lists the names or IDs>...
inspect_all() {
  inspect_kind="$1" inspect_format="$2"
  shift 2
  # A thing can go between the two commands, and then Docker gives an error.
  for _ in 1 2 3; do
    ids="$("$@" 2>/dev/null </dev/null)" || return 1
    [ -n "$ids" ] || return 0
    # An image with two names is in the list twice.
    ids="$(printf '%s\n' "$ids" | sort -u)"
    # shellcheck disable=SC2086
    if inspected="$(docker "$inspect_kind" inspect --format "$inspect_format" $ids 2>/dev/null </dev/null)"; then
      printf '%s\n' "$inspected"
      return 0
    fi
  done
  return 1
}

docker_failed() {
  docker_complete=
  say "Docker $1, so $2 not in the list. No effort counts as old, because it can have a container or a volume"
}

# Sets docker_complete if no container and no volume is unknown. A list that failed has no file.
read_docker() {
  docker_complete=1
  docker_prefix=
  find_docker
  [ "$docker_is" != none ] || return 0
  find_docker_prefix
  if [ "$docker_is" = silent ]; then
    docker_failed "does not answer" "containers, volumes and images are"
    return 0
  fi

  container_format="{{.Id}}$tab{{.Name}}$tab{{.State.Status}}$tab{{.Image}}$tab{{.Created}}$tab{{.State.StartedAt}}"
  container_format="$container_format$tab{{.State.FinishedAt}}$tab{{.HostConfig.AutoRemove}}"
  if inspect_all container "$container_format" docker ps -aq --no-trunc >"$tmp/list"; then
    mv "$tmp/list" "$tmp/containers"
  else
    docker_failed "could not list its containers" "they and its images are"
  fi
  if inspect_all volume "{{.Name}}$tab{{.CreatedAt}}" docker volume ls -q >"$tmp/list"; then
    mv "$tmp/list" "$tmp/volumes"
  else
    docker_failed "could not list its volumes" "they are"
  fi
  if inspect_all image "{{.Id}}$tab{{.Size}}" docker image ls -q --no-trunc >"$tmp/list" &&
    docker image ls --no-trunc --format "{{.Repository}}:{{.Tag}}$tab{{.ID}}" >"$tmp/names" 2>/dev/null </dev/null; then
    mv "$tmp/list" "$tmp/image-sizes"
    mv "$tmp/names" "$tmp/images"
  else
    say "Docker could not list its images, so they are not in the list"
  fi

  # Docker has to read all volumes and containers for this, so it runs in the background.
  size_format="{{range .Containers}}container$tab{{.ID}}$tab{{.Size}}{{println}}{{end}}"
  size_format="$size_format{{range .Volumes}}volume$tab{{.Name}}$tab{{.Size}}{{println}}{{end}}"
  docker system df -v --format "$size_format" >"$tmp/docker-sizes" 2>/dev/null </dev/null &
  docker_sizes=$!
}

# Prints a line for each thing in Docker: the group, the kind, the size, the age, the name, a space or an ID, and a note.
decide_docker() {
  {
    cat "$tmp"/*.shown 2>/dev/null | sed 's/^/N/'
    for list in docker-sizes containers volumes image-sizes images; do
      [ -f "$tmp/$list" ] || continue
      case "$list" in
        docker-sizes) letter=D ;;
        containers) letter=C ;;
        volumes) letter=V ;;
        image-sizes) letter=S ;;
        images) letter=I ;;
      esac
      sed "s/^/$letter/" "$tmp/$list"
    done
  } | awk -F '\t' -v now="$now" -v containers_known="$([ -f "$tmp/containers" ] && echo 1)" '
    # The days from a time such as 2026-12-29T02:00:00.5+01:00 until now.
    function age(time,    y, m, d, zone, seconds) {
      if (time !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:/) return "-"
      y = substr(time, 1, 4) + 0; m = substr(time, 6, 2) + 0; d = substr(time, 9, 2) + 0
      if (y < 1970) return "-"
      # The year starts in March, so that a leap day is its last day.
      if (m < 3) { y--; m += 12 }
      d += 365 * y + int(y / 4) - int(y / 100) + int(y / 400) + int((153 * (m - 3) + 2) / 5) - 719469
      seconds = d * 86400 + substr(time, 12, 2) * 3600 + substr(time, 15, 2) * 60
      if (match(time, /[+-][0-9][0-9]:[0-9][0-9]$/)) {
        zone = substr(time, RSTART)
        seconds -= (substr(zone, 1, 1) "1") * (substr(zone, 2, 2) * 3600 + substr(zone, 5, 2) * 60)
      }
      return now < seconds ? 0 : int((now - seconds) / 86400)
    }
    # Docker prints a size such as 44.1GB, with units of 1000.
    function to_kb(text,    unit) {
      if (text !~ /^[0-9.]+[kMGT]?B/) return "-"
      sub(/B.*/, "", text)
      unit = text
      gsub(/[0-9.]/, "", unit)
      return sprintf("%.0f", text * 1000 ^ index("kMGT", unit == "" ? "-" : unit) / 1024)
    }
    # In mawk, a parameter must not have the name of a function, such as "age".
    function line(group, kind, size, days, name, key, note) {
      print group "\t" kind "\t" size "\t" days "\t" name "\t" key "\t" note
    }
    { letter = substr($0, 1, 1); $0 = substr($0, 2) }
    letter == "N" { shown[$1] = 1 }
    letter == "D" { sizes[$1, $1 == "container" ? substr($2, 1, 12) : $2] = to_kb($3) }
    letter == "C" {
      used[$4] = 1
      name = $2
      sub(/^\//, "", name)
      size = ("container", substr($1, 1, 12)) in sizes ? sizes["container", substr($1, 1, 12)] : "-"
      if ($3 ~ /^(running|paused|restarting)$/) {
        # The notes on an effort show its own.
        if ($1 in shown) next
        note = $8 == "true" ? "Docker deletes it with its data as soon as it stops" : "it stops, and its data stays"
        line("maybe-in-use", "container", size, age($6), name, $1, note)
      } else {
        line("data", "container", size, age($7) == "-" ? age($5) : age($7), name, $1, "the files that it wrote get lost")
      }
    }
    letter == "V" {
      size = ("volume", $1) in sizes ? sizes["volume", $1] : "-"
      note = $1 ~ /^pack-cache-/ ? "it is a build cache of Spring, and the next build of the image makes it again" : ""
      line("data", "volume", size, age($2), $1, $2, note)
    }
    letter == "S" { image_size[$1] = sprintf("%.0f", $2 / 1024) }
    letter == "I" && containers_known && !($2 in used) {
      name = $1 ~ /<none>/ ? $2 : $1
      if (!listed[name]++) line("age-unknown", "image", $2 in image_size ? image_size[$2] : "-", "-", name, $2, "")
    }'
}

list_docker_things() {
  decide_docker >"$tmp/docker-lines"
  while IFS="$tab" read -r group kind size age name key note; do
    [ -n "$group" ] || continue
    case "$group $kind" in
      "maybe-in-use container") command="docker stop $(quote "$key")" ;;
      # Without a force, Docker refuses to remove a container that runs again.
      "data container") command="docker rm $(quote "$key")" ;;
      *) command="$(remove_command "$kind" "$name" "$key")" ;;
    esac
    emit "$group" "$kind" "$size" "$age" "$name" "$docker_prefix$command"
    [ -z "$note" ] || say "the $kind $name: $note"
  done <"$tmp/docker-lines"
  ! grep -q "^age-unknown" "$tmp/docker-lines" ||
    say "images share parts, so their sizes together are more than what gets free"
}

# --- Worktrees ---

# Sets seen, and busy to the reason why a program can use a folder, or to nothing.
check_use() {
  busy=
  seen="$(seen_line "$1")"
  if [ -z "$programs_known" ] || [ -z "$seen" ]; then
    busy="the programs that work in it are unknown"
  else
    busy="$(printf '%s\n%s\n' "$seen" "$cwds" | program_below)"
    [ -z "$busy" ] || busy="the program $busy works in it"
  fi
}

# Sets reasons to why the worktree can hold work, in_use to why it can be in use, and removable to nothing if git would
# refuse to remove it. Also sets losses, size and newest. It needs git_dir.
judge_tree() {
  reasons="" in_use="" removable=1
  # This comes first, so that the command refuses a file that somebody adds during the other checks.
  measure "$1"
  if [ -z "$complete" ]; then
    in_use="a part of it could not be read"
    removable=
  fi
  check_work "$1"
  [ -z "$(printf '%s\n' "$files" | sed '/^!! /d')" ] || removable=
  if [ -d "$git_dir/modules" ] || git_in "$1" ls-files -s | grep -q '^160000 '; then
    # The commits and branches of a submodule are in the git folder of the worktree.
    submodules="$(git_in "$1" ls-files -s | sed -n "s/^160000 [^$tab]*$tab//p")"
    add_reason "submodules, so git does not remove it" "${submodules:-only in its git folder}"
    removable=
  fi
  check_use "$1"
  [ -z "$busy" ] || in_use="${in_use:+$in_use, }$busy"
  if [ -e "$git_dir/locked" ]; then
    in_use="${in_use:+$in_use, }it is locked"
    removable=
  fi
}

# Usage: list_worktree <its folder in the git folder of the project>
list_worktree() {
  admin="$(cd "$1" && pwd -P)"
  path="$(cat "$admin/gitdir")"
  path="${path%/.git}"
  case "$path" in
    /*) ;;
    *) path="$(cd "$admin" && cd "$path" 2>/dev/null && pwd -P)" || return 0 ;;
  esac
  # Somebody deleted the folder without git.
  [ -e "$path" ] || return 0
  if [ -L "$path" ] || [ ! -f "$path/.git" ]; then
    say "$path is left out, because it is not the worktree any more that git knows"
    return 0
  fi
  if ! find_git_dirs "$path" 2>/dev/null; then
    say "$path: git cannot read it, so it is unknown what gets lost"
    measure "$path"
    emit data worktree "$size" "$(age_of "$newest")" "$path" -
    return 0
  fi
  if [ "$(cd "$git_dir" && pwd -P)" != "$admin" ]; then
    say "$path is left out, because it is not the worktree any more that git knows"
    return 0
  fi

  judge_tree "$path"
  printf '%s\n' "$seen" >"$job_file.folder"
  if [ -n "$programs_known" ] && cat "$tmp"/*.active 2>/dev/null | grep -qxF -- "$seen"; then
    in_use="${in_use:+$in_use, }an effort uses it that changed in the last $old_days days, or whose session can still run"
  fi
  age="$(age_of "$newest")"
  if [ -n "$reasons" ]; then
    group=data
  elif [ -n "$in_use" ] || [ "$age" = - ] || [ "$age" -lt "$old_days" ]; then
    group=maybe-in-use
  else
    group=old
  fi
  [ -z "$in_use" ] || say "$path: $in_use"
  command=-
  [ -z "$removable" ] || command="$(remove_command worktree "$path" "$(losses_stamp)-$files_stamp")"
  emit "$group" worktree "$size" "$age" "$path" "$command"
}

# Prints the git folder of each project that is below the folder or that holds it.
find_projects() {
  git_in "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true
  # A path with a new line would be two lines.
  {
    find "$1" \( -name node_modules -o -name .venv -o -name __pycache__ -o -name .gradle -o -name .kotlin \
      -o -name .next -o -name .turbo -o -name "*$new_line*" \) -prune -o -name .git -print -prune \
      -o -type d -name worktrees -print 2>/dev/null || say "a part of $1 could not be read, so it was not searched"
  } | while IFS= read -r found; do
    if [ -f "$found" ]; then
      git_in "${found%/.git}" rev-parse --path-format=absolute --git-common-dir 2>/dev/null ||
        say "${found%/.git}: git cannot read it"
    elif [ "${found##*/}" = .git ]; then
      printf '%s\n' "$found"
    # A repo without a worktree of its own.
    elif [ -f "${found%/*}/HEAD" ] && [ -d "${found%/*}/objects" ]; then
      printf '%s\n' "${found%/*}"
    fi
  done
}

list_worktrees() {
  while IFS= read -r project; do
    for tree_admin in "$project"/worktrees/*/; do
      [ ! -f "$tree_admin/gitdir" ] || start_job list_worktree "$tree_admin"
    done
  done <"$tmp/projects"
  finish_jobs
}

# --- Efforts ---

add_use() {
  uses="${uses:+$uses, }$1"
}

# Takes the last measure into the size and the date of the effort.
add_measure() {
  total=$((total + size))
  [ "$newest" -le "$last" ] || last="$newest"
  [ -n "$complete" ] || add_use "a part of it could not be read"
}

# Usage: list_effort <ID>
list_effort() {
  id="$1"
  state="$states/$id"
  status="$(values status "$state")"
  total=0 holds_work='' uses='' going='' takes='' other_session='' has_trees=''
  : >"$job_file.trees"

  if [ "$status" = finished ]; then
    measure "$state"
    last="$newest"
  else
    # This comes first, so that the command refuses a change during the other checks.
    stamp_effort
    check_session
    if [ -n "$other_session" ]; then
      effort_stamp=
      say "the effort $id has no command, because $other_session"
    fi
    last="$state_newest"
    [ -z "$unknown" ] || add_use "it has no command, because $unknown"
    [ -z "$docker_unknown" ] || holds_work=1
    printf '%s\n' "$docker_things" | awk '$1 == "container" { print $3 }' >"$job_file.shown"
    if [ -n "$folder_exists" ]; then
      add_measure
      check_use "$folder"
      [ -z "$busy" ] || add_use "$folder: $busy"
      printf '%s\n' "$seen" >"$job_file.folder"
      if ! git_work="$(git_folders_in "$folder" 2>/dev/null)" || [ -n "$git_work" ]; then
        holds_work=1
        say "the effort $id has git repositories or worktrees in its folder $folder"
      else
        takes=", and deletes its temporary folder $folder"
      fi
    fi
  fi

  values worktree "$state" >"$job_file.noted"
  while IFS= read -r noted; do
    find_owner "$noted" 2>/dev/null
    case "$owner" in this | unclear) ;; *) continue ;; esac
    seen="$(seen_line "$noted")"
    [ -z "$seen" ] || printf '%s\n' "$seen" >>"$job_file.trees"
    [ "$status" != finished ] || continue
    has_trees=1
    if [ "$owner" = unclear ]; then
      holds_work=1
      say "the effort $id: it is unclear who made $noted, so 'effort.sh remove' keeps it"
      continue
    fi
    printf '%s\n' "$seen" >>"$job_file.folder"
    judge_tree "$noted"
    if [ -n "$reasons" ]; then
      holds_work=1
    # A program does not count here, because "effort.sh remove" can stop it first.
    elif [ ! -e "$git_dir/locked" ]; then
      # As git names it in the line of the worktree.
      going="$going  $(printf %s "$(cd "$noted" && pwd -P)" | tr '[:cntrl:]' '?')$new_line"
    fi
    [ -z "$in_use" ] || add_use "$noted: $in_use"
    # A worktree in the folder of the effort counts already.
    case "$noted" in "$folder"/*) size=0 ;; esac
    add_measure
  done <"$job_file.noted"

  age="$(age_of "$last")"
  if [ "$age" = - ] || [ "$age" -lt "$old_days" ] || [ -n "$other_session" ]; then
    mv "$job_file.trees" "$job_file.active"
  fi
  [ "$status" != finished ] || return 0

  if [ -n "$effort_stamp" ]; then
    say "the effort $id: its command also stops the programs in its folder and its worktrees$takes"
    if [ -n "$going" ]; then
      say "the effort $id has these worktrees, and its command removes them:"
      printf %s "$going" >&2
    fi
  fi
  if [ -n "$docker_things" ]; then
    say "the effort $id has these things in Docker${effort_stamp:+, and its command deletes them}:"
    printf '%s\n' "$docker_things" | awk '{ print "  " $1 " " $2 ($1 == "container" ? " (" $4 ")" : "") }' >&2
    case "$new_line$docker_things" in
      *"${new_line}container "* | *"${new_line}volume "*) holds_work=1 ;;
    esac
  fi
  [ -z "$uses" ] || say "the effort $id: $uses"
  if [ "$docker_is" = silent ]; then
    say "the effort $id: Start Docker and run the same command again, because Docker can still hold things of this effort"
    [ -n "$has_trees" ] || [ -e "$folder" ] || [ -L "$folder" ] ||
      say "the effort $id: apart from Docker, only its state file $state is left"
  fi
  if [ -n "$other_session" ]; then
    group=maybe-in-use
  elif [ -n "$holds_work" ]; then
    group=data
  elif [ -n "$uses" ] || [ -z "$programs_known" ] || [ -z "$docker_complete" ] || [ "$age" = - ] ||
    [ "$age" -lt "$old_days" ]; then
    group=maybe-in-use
  else
    group=old
  fi
  command=-
  if [ -n "$effort_stamp" ]; then
    command="$docker_prefix$(remove_command effort "$id" "$effort_stamp")"
    [ -z "${XDG_STATE_HOME:-}" ] || command="XDG_STATE_HOME=$(quote "$XDG_STATE_HOME") $command"
  fi
  case "$states" in *[[:cntrl:]]*) command=- ;; esac
  emit "$group" effort "$total" "$age" "$id" "$command"
}

list_efforts() {
  for effort in "$states"/kit-*; do
    [ -f "$effort" ] || continue
    effort="${effort##*/}"
    case "$effort" in *[!a-z0-9-]*) continue ;; esac
    start_job list_effort "$effort"
  done
  finish_jobs
}

# --- Temporary folders of sessions ---

# Usage: list_session <folder> <the same as in cwds, or nothing if this is unknown>
list_session() {
  seen="$2"
  [ -n "$seen" ] || seen="$(seen_line "$1")"
  if [ -z "$seen" ]; then
    say "$1 is left out, because it cannot be opened"
    return 0
  fi
  [ -z "$(printf '%s\n%s\n' "$seen" "$cwds" | program_below)" ] || return 0
  measure "$1"
  [ "$git_count" = 0 ] || say "$1 has $git_count git repositories or worktrees"
  command=-
  if [ -n "$complete" ]; then
    command="$(remove_command session "$1" "$files_stamp")"
  else
    say "$1 has no command, because a part of it could not be read"
  fi
  emit data folder "$size" "$(age_of "$newest")" "$1" "$command"
}

list_sessions() {
  [ -n "$sessions" ] || return 0
  if [ -z "$programs_known" ]; then
    say "the temporary folders of sessions are not in the list, because a session can run in each one"
    return 0
  fi
  seen_sessions="$(seen_line "$sessions")"
  for session in "$sessions"/s/*/ "$sessions"/-*/*/; do
    session="${session%/}"
    is_session_folder "${session#"$sessions"/}" || continue
    [ -d "$session" ] && [ ! -L "$session" ] && [ ! -L "${session%/*}" ] || continue
    [ "$session" != "$present" ] && [ "${session##*/}" != "${CLAUDE_CODE_SESSION_ID:-}" ] || continue
    # To ask the system for each folder would take most of the time. These letters are the same everywhere.
    case "${session#"$sessions"/}" in
      *[!A-Za-z0-9/._-]*) start_job list_session "$session" "" ;;
      *) start_job list_session "$session" "${seen_sessions:+$seen_sessions/${session#"$sessions"/}}" ;;
    esac
  done
  finish_jobs
  ! grep -q "^data${tab}folder$tab" "$tmp"/job.*.out 2>/dev/null ||
    say "another open session can still use its temporary folder, also if no program works in it"
}

# --- Programs ---

# Prints the process ID of each program that can be a leftover, a note, and its name with its working folder. Never
# prints the arguments of a program, because they can hold a password.
decide_leftover_programs() {
  awk -v self="$$" -v shared_names="$shared_programs" "$program_rules"'
    kind == "F" { folders[++folder_count] = $0 }
    function in_folders(pid,    i) {
      for (i = 1; i <= folder_count; i++) if (inside(cwd[pid], folders[i])) return 1
      return 0
    }
    END {
      if (!(self in parent)) exit 1
      mark_own()
      for (pid in parent) {
        if ((pid in own) || user[pid] != user[self]) continue
        # Another program can have the name of a daemon in its arguments, for example to search for it.
        if (is_build_daemon(pid) && args[pid] ~ /^([^ ]*\/)?java |^\/.*\/java -/) note = "daemon"
        else if (!(pid in cwd) || has_terminal(pid) || !in_folders(pid)) continue
        else note = is_shared_daemon(pid) ? "shared" : "-"
        print pid "\t" note "\t" comm[pid] (pid in cwd ? " in " cwd[pid] : "")
      }
    }' | sort -n
}

list_leftover_programs() {
  [ -n "$programs_known" ] || return 0
  {
    {
      seen_line "$folder"
      while IFS= read -r project_folder; do seen_line "$project_folder"; done <"$tmp/project-folders"
      [ -z "$sessions" ] || seen_line "$sessions"
      cat "$tmp"/*.folder 2>/dev/null || true
    } | sed '/^$/d; s/\/$//; s/^/F/'
    print_programs
  } | decide_leftover_programs >"$tmp/programs"
  while IFS="$tab" read -r pid note text; do
    start="$(program_start "$pid")"
    # It ended after the list.
    [ -n "$start" ] || continue
    age="$(ps -o etime= -p "$pid" | sed 's/ //g; /-/!s/.*/0/; s/-.*//; s/^0*\([0-9]\)/\1/')"
    emit maybe-in-use program - "${age:--}" "$pid" "$(remove_command program "$pid" "$start")"
    case "$note" in
      daemon)
        text="$text. Builds of other sessions can use this daemon. A Gradle daemon stops by itself after 3 hours without work"
        ;;
      shared) text="$text. The other sessions can use it too" ;;
    esac
    say "the program $pid is $text"
  done <"$tmp/programs"
}

# --- Shared caches ---

list_caches() {
  while IFS="$tab" read -r name _ size clean note; do
    emit cache cache "$size" - "$name" "$clean"
    say "the command for the cache $name $note"
  done <"$tmp/caches"
}

# --- The start ---

folder=
session=
while [ $# -gt 0 ]; do
  case "$1" in
    --session)
      if [ $# -lt 2 ] || [ -z "$2" ] || [ -n "$session" ]; then usage; fi
      session="$2"
      shift 2
      ;;
    '' | -*) usage ;;
    *)
      [ -z "$folder" ] || usage
      folder="$1"
      shift
      ;;
  esac
done
folder="$(cd "${folder:-.}" 2>/dev/null && pwd -P)" || die 2 "there is no such folder, or it cannot be opened"

if [ "$(uname)" = Darwin ]; then
  default_temporary=/tmp
else
  default_temporary="${TMPDIR:-/tmp}"
fi
sessions="$(cd "${CLAUDE_CODE_TMPDIR:-$default_temporary}/claude-$(id -u)" 2>/dev/null && pwd -P)" || sessions=
present=
if [ -n "$session" ]; then
  present="$(cd "$session" 2>/dev/null && pwd -P)" || die 2 "there is no folder '$session'"
  session_rest="${present#"$sessions"/*/}"
  present="${present%"$session_rest"}${session_rest%%/*}"
  if [ -z "$sessions" ] || ! is_session_folder "${present#"$sessions"/}"; then
    die 2 "$session is not in the temporary folder of a session below ${sessions:-CLAUDE_CODE_TMPDIR}"
  fi
fi

forget_git_environment
# This script must not count as a program that works in a folder.
cd /
now="$(date +%s)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/kit-find.XXXXXX")" || die 1 "there is no temporary folder"
docker_sizes=
caches=
trap 'rm -rf "$tmp"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# This comes before the search, because the search works in the folders and would count as a program that uses them.
programs_known=1
if ! read_programs; then
  programs_known=
  say "the programs of this machine could not be listed, so nothing that a program could use counts as old"
fi

sh "$scripts/caches.sh" >"$tmp/caches" 2>"$tmp/caches.err" </dev/null &
caches=$!
find_projects "$folder" >"$tmp/found" 2>"$tmp/found.err" &
search=$!
read_docker

list_efforts
wait "$search" || failed=1
cat "$tmp/found.err" >&2
sort -u "$tmp/found" >"$tmp/projects"
{
  git_in "$folder" rev-parse --show-toplevel 2>/dev/null || true
  common="$(git_in "$folder" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || common=
  case "$common" in */.git) printf '%s\n' "${common%/.git}" ;; esac
} >"$tmp/project-folders"
list_worktrees
list_sessions

{
  cat "$tmp"/job.*.out 2>/dev/null || true
  list_leftover_programs
  if [ -n "$docker_sizes" ]; then
    tries=0
    while is_alive "$docker_sizes" && [ "$tries" -lt 150 ]; do
      sleep 0.2
      tries=$((tries + 1))
    done
    if is_alive "$docker_sizes"; then
      kill "$docker_sizes" 2>/dev/null || true
      say "Docker needs more than 30 seconds for the sizes of containers and volumes, so they are unknown"
    fi
  fi
  list_docker_things
  wait "$caches" || say "the caches could not be listed"
  list_caches
} >"$tmp/lines" 2>"$tmp/lines.err"

# The largest ones come first in each group.
awk -F '\t' '
  BEGIN { split("old data maybe-in-use age-unknown cache", names, " "); for (i in names) rank[names[i]] = i }
  { print rank[$1] "\t" ($3 == "-" ? -1 : $3) "\t" $0 }' "$tmp/lines" |
  sort -t "$tab" -k 1,1n -k 2,2nr | cut -f 3-
cat "$tmp"/job.*.err "$tmp/lines.err" "$tmp/caches.err" >&2 2>/dev/null || true
[ -z "$failed" ] || die 1 "a part of the search failed, so the list is not complete"
