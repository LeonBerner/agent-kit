#!/bin/sh
# Builds the next issue or epic without a person. It runs on macOS and Linux, and needs git, gh and claude.
#
#   alone.sh run      builds at most one issue
#   alone.sh status   says what runs, what waits for the owner, which pull requests are open, what stayed on this machine,
#                     and how many starts of the day are used. It changes nothing
#   alone.sh stop     ends the present run, sets the state of its issue, and prevents new runs
#   alone.sh start    allows runs again, and starts none
#
# The steps of a run:
#   1. Check the config and the login of claude, and take the lock of this machine.
#   2. Let next.sh choose and claim an issue.
#   3. Check that the default branch is protected on GitHub, or that the global file names the repo as unprotected.
#   4. Make a new clone, and start Claude Code with /kit:lead in it. The end of start.hours ends steps 2 to 4.
#   5. Let review.sh review each open pull request whose branch is in the clone, also after a failure.
#   6. Comment on the issue if the run did not, set kit-waits if something is left for the owner, and remove kit-working
#      last. If the claim of the run is not the present one any more, only comment, and change no label.
#   7. Remove what the efforts of the run left, and the clone if all work in it is pushed.
#
# If the script gets a signal such as TERM, it stops the build and the reviews, and goes on with step 6. If it dies in
# the middle, such as after a power cut, the next "run" or "stop" does what is left: it ends the programs of that run,
# does steps 5 and 7, and next.sh sets kit-waits. "stop" leaves out the reviews.
#
# A program can leave the tree of processes, such as a server in the background. The script ends one only if its
# environment has KIT_ALONE_RUN=<word>, which only the programs of this run get. macOS does not show the environment of
# its own programs, such as /bin/sleep. If such a program works in the folder of the run, the script only names it, and
# the folder stays. There is one more rule, the one of "effort.sh remove": it also ends a program without this variable
# if it has no terminal and no parent, and works in a worktree or a folder that an effort of the run made. No script ends
# a program with a terminal, one that other sessions share, or one with the name claude that is not the session of the
# run itself.
#
# stdout of "run" has the line "<owner/name> TAB <number> TAB <built|waits>" if an issue was claimed and its state is
# set. The messages go to stderr.
#
# Exit codes: 0 done, also with a question, or nothing to do. 1 an error, also if the run failed and its issue has
# kit-waits, if the run lost its issue, if the file of a repo is wrong, or if status could not read a part. 2 wrong
# arguments. 3 the global config is wrong. 6 another run has the lock, or "stop" prevents runs.
#
# The state folder is ${XDG_STATE_HOME:-~/.local/state}/agent-kit/alone. next.sh describes its files machine and starts.
# This script adds:
#   lock.<n>      <process ID> TAB <start> of the script that has the lock. The highest number counts, and it is free if
#                 that program ended.
#   worker        the same for the part of the script that works now, with all its programs below it
#   session       the same for the session of Claude Code that builds
#   run           it is there from the claim to the end: <owner/name> TAB <number> TAB <word of the claim> TAB <start in
#                 seconds since 1970> TAB <hours>. It is empty while next.sh works. After the reviews, a second line has
#                 "unreviewed TAB <text>". The line "recovers" says that a later start cleans up after a crash
#   crashed       the word of a run that died, and then the text about it for the comment of next.sh
#   ended         <seconds since 1970> TAB <owner/name> TAB <number> TAB <built|waits|lost> of the last end
#   stopped       it is there after "stop", and holds the time
#   runs/<word>/  the clone of the run with this word in its claim, and beside it the worktrees of the run
#   logs/<word>.jsonl and .err  what Claude Code printed, for 30 days
# shellcheck disable=SC2329,SC2154 # limited and trap call functions by their names. common.sh sets some variables.
set -eu

export LC_ALL=C
umask 077
unset CDPATH

here="$(cd "$(dirname "$0")" && pwd -P)"
kit="$(cd "$here/../../.." && pwd -P)"
# shellcheck disable=SC2034 # common.sh puts it in the messages.
script=alone
# shellcheck source=skills/cleanup/scripts/common.sh disable=SC1091
. "$kit/skills/cleanup/scripts/common.sh"

# Usage: save <file of the state folder>, with the content on stdin. After a power cut, the file is the old or the new one.
save() {
  cat >"${state:?}/${1:?}.new" && mv "$state/$1.new" "$state/$1"
}

# Usage: forget <file of the state folder>...
forget() {
  for name in "$@"; do
    rm -f "${state:?}/${name:?}"
  done
}

# ---- Programs ----

# Usage: note_program <process ID>. Prints the line that is_running reads.
note_program() {
  printf '%s\t%s\n' "$1" "$(program_start "$1")"
}

# Says if the program in a file of note_program still runs.
is_running() {
  noted="$(cat "$1" 2>/dev/null)" || return 1
  still_runs "$noted"
}

# Usage: still_runs <line of note_program>. Another program can have the process ID now, and then the start differs.
still_runs() {
  noted="$1"
  [ -n "${noted#*"$tab"}" ] && [ "$(note_program "${noted%%"$tab"*}")" = "$noted" ]
}

# Each lock file is complete from its first moment, and only one program can make the next number. A script that saw an
# old number can still make a file after somebody else went on, so it looks again. Then it finds the higher one.
take_lock() {
  newest="$(newest_lock)"
  if ! is_running "$state/lock.$newest"; then
    own_lock=$((newest + 1))
    note_program "$$" >"$state/lock-$$"
    if ln "$state/lock-$$" "$state/lock.$own_lock" 2>/dev/null; then
      rm "$state/lock-$$"
      if [ "$(newest_lock)" = "$own_lock" ]; then
        for file in "$state"/lock.*; do
          [ "${file##*.}" -ge "$own_lock" ] || rm -f "$file"
        done
        return 0
      fi
      rm -f "$state/lock.$own_lock"
    fi
    rm -f "$state/lock-$$"
  fi
  die 6 "another run has the lock of this machine"
}

newest_lock() {
  for file in "$state"/lock.*; do
    echo "${file##*.}"
  done | awk '/^[0-9]+$/ && $0 + 0 > most { most = $0 + 0 } END { print most + 0 }'
}

# Prints a process ID and the IDs of all processes below it.
family() {
  ps -A -o pid= -o ppid= | awk -v root="$1" '
    { parent[$1] = $2 }
    END {
      member[root] = 1
      do {
        more = 0
        for (id in parent) if (!(id in member) && parent[id] in member) more = member[id] = 1
      } while (more)
      for (id in member) print id
    }'
}

stop_family() {
  # shellcheck disable=SC2046
  stop_programs $(family "$1")
}

# Usage: stop_programs <process ID>...
stop_programs() {
  ids="$*"
  starts="$(for id in $ids; do note_program "$id"; done)"
  # shellcheck disable=SC2086
  kill -TERM $ids 2>/dev/null || true
  tries=0
  while [ "$tries" -lt 25 ]; do
    left=""
    for id in $ids; do
      ! is_alive "$id" || left="$left $id"
    done
    [ -n "$left" ] || return 0
    sleep 0.2
    tries=$((tries + 1))
  done
  while IFS= read -r line; do
    ! still_runs "$line" || kill -KILL "${line%%"$tab"*}" 2>/dev/null || true
  done <<EOF
$starts
EOF
}

# Prints a line for each program of a run that left the tree of processes, and for each other one in its folder:
#   stop TAB <process ID> TAB <name>              the environment has the word of the run
#   works|stays TAB <process ID> TAB <name> TAB <reason>  one that nobody may end, and if it works in the folder or not
# Usage: find_programs <folder> <word>. It fails if the programs cannot be listed.
find_programs() {
  read_programs || return 1
  {
    print_programs
    printf 'F%s\n' "$(seen_path "$1")"
    # Only these two show the environment. It can hold a password, so nothing of it is printed.
    if [ -r /proc/self/environ ]; then
      grep -lazxF "KIT_ALONE_RUN=$2" /proc/[0-9]*/environ 2>/dev/null | sed 's|^/proc/\([0-9]*\).*|M\1|' || true
    else
      ps -A -E -ww -o pid= -o args= | sed 's/^/E/'
    fi
  } | awk -v self="$$" -v shared_names="$shared_programs" -v mark=" KIT_ALONE_RUN=$2 " "$program_rules"'
    # A session of the owner can be below a shared program that the run started, such as tmux.
    function reason(pid,    above) {
      for (above = pid; (above in parent) && !is_init(above); above = parent[above]) {
        if (above in own) return "it belongs to the command that looks for it"
        if (never_ends(above) != "") return never_ends(above)
      }
      return ""
    }
    function is_of_run(pid) {
      for (; (pid in parent) && !is_init(pid); pid = parent[pid]) if (pid in marked) return 1
      return 0
    }
    function is_below_self(pid) {
      for (; (pid in parent) && !is_init(pid); pid = parent[pid]) if (pid == self) return 1
      return 0
    }
    kind == "F" { folder = $0 }
    kind == "M" { marked[$1] = 1 }
    kind == "E" {
      pid = $1
      sub(/^ *[0-9]+ /, "")
      gsub(/[[:cntrl:]]/, " ")
      # An argument of a program can have the word too, such as in "grep". The environment comes after the arguments.
      if ((pid in args) && index($0, args[pid]) == 1 && index(substr($0, length(args[pid]) + 1) " ", mark)) marked[pid] = 1
    }
    END {
      if (!(self in parent)) exit 1
      # A program of the run can have the process group of this script, so mark_own would hide it.
      for (pid = self; (pid in parent) && !is_init(pid); pid = parent[pid]) own[pid] = 1
      for (pid in parent) {
        if (pid in own || is_below_self(pid)) continue
        works = (pid in cwd) && inside(cwd[pid], folder)
        if (is_of_run(pid)) {
          why = reason(pid)
          if (why == "") { print "stop\t" pid "\t" comm[pid]; continue }
        } else if (works) why = "nothing proves that the run started it"
        else continue
        print (works ? "works" : "stays") "\t" pid "\t" comm[pid] "\t" why
      }
    }'
}

# Ends the programs of the run that left the tree. Writes a line for each program that works in the folder of the run to
# $tmp/busy, and names each other one.
stop_strays() {
  rounds=0
  while :; do
    find_programs "$run" "$word" >"$tmp/programs" || {
      echo "the programs that work in it are unknown" >"$tmp/busy"
      return 0
    }
    ids="$(sed -n "s/^stop$tab\([0-9]*\).*/\1/p" "$tmp/programs")"
    # A program can start another one before it ends.
    [ -n "$ids" ] && [ "$rounds" -lt 3 ] || break
    # shellcheck disable=SC2086
    stop_programs $ids
    rounds=$((rounds + 1))
  done
  awk -F "$tab" '$1 != "stays" { print "the program " $2 " (" $3 ") works in it: " ($4 == "" ? "it did not end" : $4) }' \
    "$tmp/programs" >"$tmp/busy"
  while IFS="$tab" read -r kind id name reason; do
    [ "$kind" != stays ] || say "the run started the program $id ($name), and it still runs: $reason"
  done <"$tmp/programs"
}

# Usage: limited <time in seconds since 1970> <command> [<argument>...]
# Runs a command or a function, and returns its exit code, 124 if the time is over, or 143 if a signal came. Then all
# programs of the command are stopped. macOS has no command timeout. Because the caller takes the code, "set -e" does
# not work in such a function.
limited() {
  limit="$1"
  shift
  [ -z "$signal" ] || return 143
  "$@" </dev/null &
  worker=$!
  note_program "$worker" >"$worker_file"
  naps=0
  early=""
  while kill -0 "$worker" 2>/dev/null; do
    if [ -n "$signal" ]; then
      early=143
    elif [ "$(date +%s)" -ge "$limit" ]; then
      early=124
    fi
    if [ -n "$early" ]; then
      stop_family "$worker"
      break
    fi
    # A short call must not cost a second.
    naps=$((naps + 1))
    if [ "$naps" -le 20 ]; then sleep 0.05; else sleep 1; fi
  done
  limited_code=0
  wait "$worker" 2>/dev/null || limited_code=$?
  worker=""
  rm -f "${worker_file:?}"
  return "${early:-$limited_code}"
}

clean_up() {
  if [ -n "$worker" ]; then
    stop_family "$worker"
    rm -f "${worker_file:?}"
  fi
  rm -rf "$tmp"
}

# ---- Before the build ----

setting() {
  awk -F "$tab" -v key="$1" '$1 == key { print $2 }' "$tmp/config"
}

# Usage: refuse <reason>. The reason goes into the comment on the issue.
refuse() {
  printf '%s\n' "$1" >"$tmp/why"
  return 1
}

# Checks R8: GitHub takes a change of the default branch only with an approval, or the owner accepted that it does not.
# The own account can go past each rule, so there a rule protects nothing.
check_protection() {
  # GitHub ignores the case of a name.
  ! setting start.unprotected-repo | grep -qixF -- "$repo" || return 0
  if [ "$account" = separate ]; then
    if gh api --paginate "repos/$repo/rules/branches/$branch?per_page=100" --jq \
      '.[] | select(.type == "pull_request") | .parameters.required_approving_review_count' \
      >"$tmp/approvals" 2>"$tmp/error"; then
      ! grep -q '^[1-9]' "$tmp/approvals" || return 0
    elif ! grep -q '(HTTP 403)' "$tmp/error"; then
      cat "$tmp/error" >&2
      refuse "GitHub does not say if the default branch is protected."
      return
    fi
    refuse "On GitHub, no rule of the branch \`$branch\` asks for a pull request with an approval, so GitHub does not stop a merge by the kit. Add such a rule. Or add the line \`unprotected-repo = $repo\` below \`[start]\` in the file \`alone.conf\` of that machine, and then only the machine stops a merge."
    return
  fi
  refuse "The kit uses the account of the owner, who can go past each rule on GitHub, so GitHub does not stop a merge by the kit. To accept that only the machine stops it, add the line \`unprotected-repo = $repo\` below \`[start]\` in the file \`alone.conf\` of that machine."
}

read_config() {
  sh "$here/config.sh" "$repo" >"$tmp/repo-config" || refuse "The config of the repo is wrong, or GitHub did not give it."
}

prepare() {
  gh api "repos/$repo" --jq .default_branch >"$tmp/branch" || refuse "GitHub does not say what the default branch is." ||
    return
  branch="$(cat "$tmp/branch")"
  # The name goes into the rules for Claude Code.
  case "$branch" in
    '' | *[!A-Za-z0-9._/-]*)
      refuse "The name of the default branch can have only letters, digits, dots, \`-\`, \`_\` and \`/\`."
      return
      ;;
  esac
  check_protection || return

  # The first empty helper turns off the ones of the user. gh also has the newest token of an app, for each push.
  git clone --quiet -c credential.https://github.com.helper= \
    -c credential.https://github.com.helper='!gh auth git-credential' \
    "https://github.com/$repo.git" "$clone" || refuse "The clone of the repo failed."
}

# ---- The build ----

# Reads events of Claude Code, one JSON object in each line. For each complete one of the type, it prints the fields
# with a tab between them, each as it stands in the JSON. Text of an issue can be anywhere in an event, so only a field
# of the object itself counts.
# Usage: events <type> <field>...
events() {
  awk -v type="$1" -v wanted="$(shift && echo "$*")" '
    index($0, "\"type\":\"" type "\"") {
      split("", value)
      s = $0
      depth = colon = 0
      while (s != "") {
        if (!match(s, /^"([^"\\]|\\.)*"/) && !match(s, /^[^][{}:,"]+/)) RLENGTH = 1
        token = substr(s, 1, RLENGTH)
        s = substr(s, RLENGTH + 1)
        if (token ~ /^[[{]$/) depth++
        else if (token ~ /^[]}]$/) depth--
        else if (depth != 1) continue
        else if (token == ":") colon = 1
        else if (token == ",") colon = 0
        else if (colon) value[key] = token
        else key = token
      }
      if (depth || value["\"type\""] != "\"" type "\"") next
      count = split(wanted, field, " ")
      line = ""
      for (i = 1; i <= count; i++) line = line (i > 1 ? "\t" : "") value["\"" field[i] "\""]
      print line
    }'
}

# Prints the permission mode of the session, or nothing if it did not start yet.
session_mode() {
  sed -n '/"subtype":"init"/{p;q;}' "$log.jsonl" 2>/dev/null | events system permissionMode
}

# Prints what no run may do, one deny rule of Claude Code in each line: merge, push to the default branch or move it,
# force a push, delete or archive something on GitHub, read a file with environment secrets, or start itself again, such
# as with a start label. The kit needs none of this in a run: alone.md allows comments, but no change of an issue. The
# rules read only the text of a command, so this is one protection of several: they miss a
# usual command that does not name the default branch, such as "git push" on it, and also a command in an unusual form.
never() {
  echo ScheduleWakeup
  echo CronCreate
  for thing in repo release issue label run cache secret variable gist ssh-key gpg-key project codespace cs; do
    echo "Bash(gh $thing delete*)"
    echo "Bash(gh -* $thing delete*)"
    # For an issue, this form also refuses a comment with the word "delete".
    [ "$thing" = issue ] || echo "Bash(gh $thing -* delete*)"
  done
  # gh takes the method also in lowercase, and has a second name for two of the commands above.
  cat <<EOF
Bash(gh secret remove*)
Bash(gh variable remove*)
Bash(gh project item-delete*)
Bash(gh project field-delete*)
Bash(gh project item-archive*)
Bash(gh repo archive*)
Bash(gh repo * delete*)
Bash(gh pr close -d*)
Bash(gh pr close * -d*)
Bash(gh * --delete-*)
Bash(gh api *DELETE*)
Bash(gh api *-X*delete*)
Bash(gh api *--method*delete*)
Bash(gh api *mutation*delete*)
Bash(gh api *mutation*archive*)
Bash(gh api *archived=*)
Bash(gh pr merge*)
Bash(gh -* pr merge*)
Bash(gh api */merge*)
Bash(gh api *mergePullRequest*)
Bash(gh api *enablePullRequestAutoMerge*)
Bash(gh api *refs/heads/$branch*)
Bash(gh api *PUT*/contents/*)
Bash(gh api */contents/*PUT*)
Bash(gh api *createCommitOnBranch*)
Bash(gh api *mutation*updateRef*)
Bash(gh issue edit*)
Bash(gh -* issue edit*)
Bash(gh issue create*)
Bash(gh -* issue create*)
Bash(gh issue new*)
Bash(gh -* issue new*)
Bash(gh label edit*)
Bash(gh -* label edit*)
Bash(gh api *issues/*/labels)
Bash(gh api *issues/*/labels *)
Bash(gh api *labels[]=*)
Bash(gh api *Labelable*)
Bash(gh api *labelIds*)
EOF
  # The second form is one with an option before the command, such as "git -C <worktree> push". It also matches such a
  # word in the message of "git -C <worktree> commit -m", so alone.md asks for a file with the message.
  for git in "git" "git -*"; do
    cat <<EOF
Bash($git push * $branch*)
Bash($git push *:$branch*)
Bash($git push *refs/heads/$branch*)
Bash($git push *--force*)
Bash($git push -f*)
Bash($git push * -f*)
Bash($git push * +*)
Bash($git push *--delete*)
Bash($git push -d*)
Bash($git push * -d*)
Bash($git push *--mirror*)
Bash($git push *--all*)
Bash($git push *--branches*)
Bash($git update-ref *refs/heads/$branch*)
Bash($git branch $branch *)
EOF
    for option in -f -d -D -m -M -C --force --delete --move; do
      echo "Bash($git branch $option* $branch)"
      echo "Bash($git branch $option* $branch *)"
    done
  done
  # A rule that denies wins over one that allows, and here neither "!" nor "[^e]" makes an exception. So these name each
  # character that can follow. .env.example stays readable, and so does a rare name that starts like it: .env.exact.
  cat <<'EOF'
Read(//**/.env)
Read(//**/.env.[A-DF-Za-df-z0-9._~-]*)
Read(//**/.env.e[A-WYZa-wyz0-9._~-]*)
Read(//**/.env.ex[B-Zb-z0-9._~-]*)
Read(//**/.env.example?*)
EOF
}

build() {
  prompt="/kit:lead $number

You may comment on this issue, its sub-issues and your pull requests, commit and push on task branches, and open pull requests in this repo. You may not merge, or push to the default branch."
  [ "$label" = kit-ready ] || prompt="$prompt The start label is \`$label\`."
  cp "$here/../alone.md" "$tmp/system" || return
  # alone.md trusts this sentence only as the last line.
  [ "$account" != own ] || printf '\n%s\n' "This run uses the owner's own account." >>"$tmp/system" || return
  cd "$clone" || return

  # - Without the ceiling, Claude Code stops its agents 10 minutes after the last turn.
  # - The settings of the user stay out. They are for sessions with a person: here, a rule that asks is a rule that
  #   denies, and one that allows "git" lets a push go past auto mode. The deny rules and the hooks of the user do not
  #   apply either, and the list of never replaces them.
  # - The settings of the project apply. A rule there that allows a command also goes past auto mode, but not past a
  #   rule that denies.
  # - --settings wins over the project, which could turn off the hooks against a merge and a commit on the default
  #   branch.
  # - No MCP server runs, because no rule above covers its tools. The login of claude alone can bring some, such as one
  #   that deploys. This also turns off the .mcp.json of the project.
  set --
  while IFS= read -r rule; do
    set -- "$@" "$rule"
  done <<EOF
$(never)
EOF
  KIT_ALONE_RUN="$word" GIT_TERMINAL_PROMPT=0 CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=$((hours * 3600000)) \
    claude -p "$prompt" --plugin-dir "$kit" --append-system-prompt-file "$tmp/system" \
    --setting-sources project --strict-mcp-config --no-chrome --permission-mode auto --permission-prompts none \
    --output-format stream-json --verbose \
    --settings '{"disableAllHooks":false,"env":{"KIT_ALLOW_MERGE":"","KIT_ALLOW_DEFAULT_BRANCH":""}}' \
    --disallowedTools "$@" >"$log.jsonl" 2>"$log.err" &
  session=$!
  note_program "$session" >"$state/session"
  # If auto mode is not there, the session starts in another mode without an error.
  while kill -0 "$session" 2>/dev/null; do
    mode="$(session_mode)"
    if [ -n "$mode" ]; then
      [ "$mode" = '"auto"' ] || stop_family "$session"
      break
    fi
    sleep 0.1
  done
  wait "$session" 2>/dev/null
}

# Usage: judge <exit code of the build>. Sets outcome, and why if the run did not come to an end of its own.
judge() {
  outcome=failed
  why="$(cat "$tmp/why" 2>/dev/null)" || why=""
  [ -z "$why" ] || return 0
  mode="$(session_mode)"
  if [ -n "$mode" ] && [ "$mode" != '"auto"' ]; then
    # This script stopped it, so the exit code says nothing.
    why="Claude Code has no auto mode there, so nothing was built."
  else
    case "$1" in
      0) ;;
      124) why="It took longer than the limit of $hours hours." ;;
      143) why="Somebody stopped it on that machine, or the machine went off." ;;
      *) why="Claude Code ended with an error." ;;
    esac
  fi
  [ -z "$why" ] || return 0
  # A run with subagents gives more than one result, and the last one counts.
  events result subtype is_error result <"$log.jsonl" | tail -n 1 >"$tmp/result"
  IFS="$tab" read -r subtype is_error text <"$tmp/result" || true
  last_line="$(printf '%s\n' "${text:-}" | sed -e 's/^"//' -e 's/"$//' -e 's/\\\\/ /g' -e 's/\(\\n\)*$//' -e 's/.*\\n//')"
  case "${subtype:-} ${is_error:-} $last_line" in
    '"success" false kit-alone: built') outcome=built ;;
    '"success" false kit-alone: question') outcome=question ;;
    '"success" false kit-alone: failed') ;;
    *) why="It did not say how it ended." ;;
  esac
}

# ---- After the build ----

# Writes the numbers of the open pull requests whose branch is in the clone to $tmp/pulls.
list_pulls() {
  gh api --paginate "repos/$repo/pulls?state=open&per_page=100" --jq \
    '.[] | select(.head.repo.full_name == .base.repo.full_name) | "\(.number) \(.head.ref)"' >"$tmp/open" || return
  while read -r pull ref; do
    [ "$ref" != "$branch" ] || continue
    ! git_in "$clone" show-ref --verify --quiet "refs/heads/$ref" || echo "$pull"
  done <"$tmp/open" >"$tmp/pulls"
}

no_reviews="If the run has open pull requests, their review is missing. Run \`review.sh\` of the kit for each one."

# Sets unreviewed to a sentence if a pull request has no review.
review_all() {
  unreviewed=""
  [ -e "$clone/.git" ] || return 0
  if ! limited "$(($(date +%s) + 300))" list_pulls; then
    unreviewed="$no_reviews"
    return 0
  fi
  while read -r pull <&3; do
    # review.sh has a limit of 30 minutes. This one is only for the case that it does not end.
    if ! limited "$(($(date +%s) + 2100))" sh "$here/review.sh" "$repo" "$pull" >"$tmp/review"; then
      unreviewed="${unreviewed:+$unreviewed }Pull request #$pull has no complete review. Run \`review.sh\` of the kit for it."
      continue
    fi
    say "$repo#$number: pull request $pull has the review $(tr '\t' ' ' <"$tmp/review")"
  done 3<"$tmp/pulls"
}

# Prints a line for each thing in the folder of the run that would get lost with it.
unpushed() {
  if ! git_in "$clone" worktree list --porcelain >"$tmp/worktrees"; then
    echo "git cannot read the clone"
    return
  fi
  sed -n 's/^worktree //p' "$tmp/worktrees" >"$tmp/trees"
  while IFS= read -r tree; do
    [ -e "$tree" ] || continue
    case "$tree" in "$run"/*) ;; *) echo "$tree: it is a worktree in another folder" ;; esac
    unsaved_files "$tree" | sed "/^!! /d"
    lost_commits "$tree"
  done <"$tmp/trees"
  for path in "$run"/* "$run"/.[!.]*; do
    [ ! -e "$path" ] || grep -qxF -- "$path" "$tmp/trees" || echo "$path: it is not from git"
  done
  git_in "$clone" for-each-ref --format='%(refname)' refs/heads refs/stash >"$tmp/refs" || echo "git cannot list the branches"
  while read -r ref; do
    case "$ref" in
      *-combined)
        # lead merges the branches of an epic on a branch that nobody pushes. Such a merge is no work, but a commit is,
        # and so is a conflict that somebody solved: --cc prints only the places where a merge differs from each parent.
        # Without -U0, two close changes count as one place, also if they had no conflict.
        git_in "$clone" log --no-color --oneline --no-merges "$ref" --not --remotes || echo "git log failed"
        git_in "$clone" log --no-color --merges --cc -U0 --format= "$ref" --not --remotes || echo "git log failed"
        ;;
      *) git_in "$clone" log --no-color --oneline "$ref" --not --remotes || echo "git log failed" ;;
    esac
  done <"$tmp/refs"
}

# Writes to $tmp/unpushed what would get lost with the folder of the run.
note_unpushed() {
  : >"$tmp/unpushed"
  if [ -e "$clone/.git" ]; then
    unpushed >"$tmp/unpushed" 2>&1
  elif [ -n "$(ls -A "$run" 2>/dev/null)" ]; then
    echo "it has no clone, so its content is unknown" >"$tmp/unpushed"
  fi
}

# Says if the run wrote its last comment, which alone.md asks for: one with the mark and a line "Run ended:" after the
# claim. The comment of another run that lost the issue does not count. Returns 2 if GitHub does not answer.
has_last_comment() {
  # shellcheck disable=SC2016
  gh api graphql --paginate -f owner="${repo%/*}" -f name="${repo#*/}" -F number="$number" -f query='
    query Comments($owner: String!, $name: String!, $number: Int!, $endCursor: String) {
      repository(owner: $owner, name: $name) {
        issue(number: $number) {
          comments(first: 100, after: $endCursor) {
            nodes { viewerDidAuthor body }
            pageInfo { hasNextPage endCursor }
          }
        }
      }
    }' --jq ".data.repository.issue.comments.nodes[] | select(.viewerDidAuthor) | .body |
      if test(\"^<!-- agent-kit -->\\r?\\n<!-- agent-kit claim [^ ]+ $word \") then \"claim\"
      elif test(\"^<!-- agent-kit -->\\r?\\n<!-- agent-kit lost \") then empty
      elif test(\"^<!-- agent-kit -->\") and test(\"\\nRun ended: \") then \"end\" else empty end" >"$tmp/comments" ||
    return 2
  awk '$1 == "claim" { claimed = 1 } $1 == "end" && claimed { found = 1 } END { exit !found }' "$tmp/comments"
}

# Prints the comment on the issue. In a public repo everybody can read it, so it names no path of this machine.
write_comment() {
  echo '<!-- agent-kit -->'
  if [ "$result" = lost ]; then
    echo "<!-- agent-kit lost $word -->"
    echo "**The run on the machine \`$machine\` does not have this issue any more.** The issue has another claim, or somebody removed \`kit-working\`. So this run changed no label.${why:+ $why}"
    what_is_left
    printf '\n%s\n' "Look at the open pull requests that name this issue, because two runs can have built the same thing. If the issue has \`kit-waits\`, the earlier comment with the question or the reason still counts. If no other machine builds it and work is left, remove \`kit-working\` if it is there, and set the label \`$label\` again."
    ended_efforts
    return
  fi
  [ "$result" = built ] || echo "<!-- agent-kit waits $word -->"
  again="Then set the label \`$label\` again."
  if [ -n "$why" ]; then
    echo "**The run on the machine \`$machine\` stopped.** $why"
    todo="Look at what is there, and correct the cause. $again"
  elif [ "$said" -eq 0 ]; then
    echo "**A review is missing.** The last comment of the run, above this one, still counts."
    todo="You can also review it yourself."
    [ "$outcome" != built ] || todo="$todo Then remove the label \`kit-waits\`."
  else
    case "$outcome" in
      built)
        echo "**The run built this issue, but its last comment is not here.**"
        todo="Look at the open pull requests that name this issue."
        ;;
      question)
        echo "**The run has a question for you, but its comment is not here.**"
        todo="Write the question and your answer in a comment. $again"
        ;;
      *)
        echo "**The run failed, and its last comment is not here.**"
        todo="Read there what is left to do. $again"
        ;;
    esac
    echo "Claude Code probably refused the comment. Its text waits in the log."
  fi
  what_is_left
  printf '\n%s\n' "$todo"
  ended_efforts
}

what_is_left() {
  [ -z "$unreviewed" ] || printf '\n%s\n' "$unreviewed"
  [ ! -e "$log.jsonl" ] ||
    printf '\n%s\n' "The log is \`logs/$word.jsonl\` in the state folder of the kit on the machine \`$machine\`."
  [ ! -s "$tmp/unpushed" ] ||
    printf '\n%s\n' "Work that is not pushed is on the machine \`$machine\`, in \`runs/$word\` in the state folder of the kit."
}

# A later run asks if this one still runs, unless it finds these lines.
ended_efforts() {
  list_efforts "$run" | awk '{ print (NR == 1 ? "\n" : "") "Run ended: " $1 }'
}

# Usage: list_efforts <folder>. Prints the ID and the status of each effort whose project is below it.
list_efforts() {
  sh "$kit/skills/cleanup/scripts/effort.sh" list | awk -F "$tab" -v folder="$1/" '
    index($4 "/", folder) == 1 { print $1, $2 }'
}

# Writes the state of the issue on GitHub.
settle() {
  said=0
  has_last_comment || said=$?
  [ "$said" -ne 2 ] || return 1
  if [ "$result" = lost ] || [ "$said" -ne 0 ] || [ -n "$why" ] || [ -n "$unreviewed" ]; then
    write_comment >"$tmp/comment"
    gh api "repos/$repo/issues/$number/comments" -F body="@$tmp/comment" >/dev/null || return
  fi
  [ "$result" != lost ] || return 0
  if [ "$result" = waits ]; then
    gh api "repos/$repo/issues/$number/labels" -f "labels[]=kit-waits" >/dev/null || return
  fi
  # The owner can have removed it already.
  gh api -X DELETE "repos/$repo/issues/$number/labels/kit-working" >/dev/null 2>"$tmp/error" ||
    grep -q 'Label does not exist' "$tmp/error" || {
    cat "$tmp/error" >&2
    return 1
  }
}

# Removes the things of each effort that did not finish, and writes what stays to $tmp/kept.
remove_efforts() {
  : >"$tmp/kept"
  list_efforts "$run" >"$tmp/efforts"
  while read -r effort status; do
    [ "$status" != finished ] || continue
    if sh "$kit/skills/cleanup/scripts/effort.sh" remove "$effort" >"$tmp/removed" 2>"$tmp/error" </dev/null; then
      # stop_strays names the programs in the clone.
      sed -n -e "/${tab}it works in the project folder/d" -e "s/^kept$tab/$effort: /p" "$tmp/removed" | tr '\t' ' ' >>"$tmp/kept"
    else
      echo "$effort: $(tail -n 1 "$tmp/error")" >>"$tmp/kept"
    fi
  done <"$tmp/efforts"
}

# Removes the folder of the run and the things of its efforts, but nothing that holds work.
clear_run() {
  limited "$(($(date +%s) + 600))" remove_efforts || echo "The things of its efforts are not all removed" >>"$tmp/kept"
  stop_strays
  # Since the last look, a program can have made a commit.
  note_unpushed
  if [ -s "$tmp/unpushed" ]; then
    say "$run stays, because it has work that is not pushed:"
    sed -n '1,50s/^/  /p' "$tmp/unpushed" >&2
  fi
  if [ -s "$tmp/busy" ]; then
    say "$run stays:"
    sed 's/^/  /' "$tmp/busy" >&2
  fi
  if [ ! -s "$tmp/unpushed" ] && [ ! -s "$tmp/busy" ]; then
    rm -rf "${state:?}/runs/${word:?}"
    # An effort keeps a worktree for its ignored files. Now that is gone too.
    [ ! -s "$tmp/kept" ] || limited "$(($(date +%s) + 600))" remove_efforts || true
  fi
  if [ -s "$tmp/kept" ]; then
    say "these things of its efforts stay. To remove them, use /kit:cleanup:"
    sed 's/^/  /' "$tmp/kept" >&2
  fi
}

# Usage: read_run <repo> <number> <word>. It fails if one of them is not clear.
read_run() {
  repo="$1"
  number="$2"
  word="$3"
  # The path of the clone, which the end deletes, comes from these values.
  case "$repo" in
    *[!A-Za-z0-9._/-]* | [./]* | */*/* | */ | */. | */..) return 1 ;;
    */*) ;;
    *) return 1 ;;
  esac
  case "$number" in '' | *[!0-9]*) return 1 ;; esac
  case "$word" in '' | *[!0-9a-f]*) return 1 ;; esac
  run="$state/runs/$word"
  clone="$run/${repo#*/}"
  log="$state/logs/$word"
}

# The same for the first line of the file run. Also sets began and hours.
read_run_file() {
  repo="" number="" word="" began="" hours=""
  IFS="$tab" read -r repo number word began hours 2>/dev/null <"$state/run" || true
  read_run "$repo" "$number" "$word" || return 1
  case "$began" in '' | 0* | *[!0-9]*) return 1 ;; esac
  case "$hours" in '' | 0* | *[!0-9]*) return 1 ;; esac
}

write_run_file() {
  printf '%s\t%s\t%s\t%s\t%s\n' "$repo" "$number" "$word" "$began" "$hours" | save run
}

# Usage: add_to_run_file <line>
add_to_run_file() {
  { cat "$state/run" && printf '%s\n' "$1"; } | save run
}

# Does what is left of a run whose script died. next.sh sets the state of the issue later, because only it can tell if
# the issue still belongs to this run.
# Usage: recover [<why no review starts>]
recover() {
  for file in "$state/worker" "$state/session"; do
    if is_running "$file"; then
      say "an earlier run died, but its programs still work below the process $(cut -f 1 "$file"). They end now"
      stop_family "$(cut -f 1 "$file")"
      ! is_running "$file" || die 6 "the process $(cut -f 1 "$file") does not end"
    fi
  done
  forget worker session
  [ -s "$state/run" ] || return 0

  if ! read_run_file; then
    say "$state/run: its first line is not clear, such as after a power cut, so nobody knows which run died. If it left a folder in $state/runs, the folder stays, and alone.sh status shows it"
    save run </dev/null
    return 0
  fi
  add_to_run_file recovers
  machine="$(cat "$state/machine")"
  say "$repo#$number: the run $word did not come to its end"
  stop_strays
  if grep -q "^unreviewed$tab" "$state/run"; then
    unreviewed="$(sed -n "s/^unreviewed$tab//p" "$state/run")"
  elif [ -n "${1:-}" ]; then
    unreviewed="$1"
  else
    branch="$(git_in "$clone" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null)" || branch=""
    branch="${branch#origin/}"
    review_all
    [ -z "$signal" ] || exit 1
    add_to_run_file "unreviewed$tab$unreviewed"
  fi
  note_unpushed
  {
    echo "$word"
    what_is_left
    ended_efforts
  } | save crashed
  clear_run
  # With an empty file, the claim still has to be cleared.
  save run </dev/null
}

# Says if next.sh could see the issue of the crashed run, because it looks only in the repos of the config. If not, it
# still succeeds if the issue has no kit-working, such as after the owner removed it.
# Usage: crashed_issue_is_clear. It needs the global config in $tmp/config.
crashed_issue_is_clear() {
  lost="$(awk -F "$tab" 'NR == FNR { if (FNR == 1) word = $1; next } $4 == word { found = $2 "/issues/" $3 } END { print found }' \
    "$state/crashed" "$state/starts" 2>/dev/null)" || lost=""
  [ -n "$lost" ] || return 0
  ! setting start.repo | grep -qixF -- "${lost%/issues/*}" || return 0
  died="${lost%/issues/*}#${lost##*/}: its run died, and the repo is not in the config any more, so its state is not set"
  if ! limited "$(($(date +%s) + 60))" gh api "repos/$lost/labels" --jq '.[].name' >"$tmp/labels" 2>/dev/null; then
    # GitHub answers 404 for a deleted repo, but also for one that this account cannot read any more.
    say "$died. GitHub did not give its labels. If the network or the access is the problem, use this command again later. If the repo or the issue is gone, delete the file $(quote "$state/crashed"). Then use this command again"
    return 1
  fi
  grep -qx kit-working "$tmp/labels" || return 0
  say "$died. Remove the label kit-working there, or add the repo to the config again. Then use this command again"
  return 1
}

# ---- run ----

# It exits and never returns, so the shell reads nothing more of this file, which an update of the kit can change during
# the run.
run() {
  for tool in git gh claude; do
    command -v "$tool" >/dev/null || die 1 "the command $tool is not in the PATH of this program"
  done
  code=0
  sh "$here/config.sh" >"$tmp/config" || code=$?
  [ "$code" -eq 0 ] || exit "$code"
  account="$(setting machine.account)"
  # On macOS, claude finds its login by the name of the user, and not each timer sets it.
  USER="${USER:-$(id -un)}"
  export USER
  claude auth status >/dev/null 2>&1 </dev/null || die 1 "claude has no login here. Start claude as this user, and log in"

  mkdir -p "$state/runs" "$state/logs" || die 1 "$state: it cannot be made"
  state="$(cd "$state" && pwd -P)"
  take_lock
  # Only after the lock: stop writes this file first, and then looks at the lock.
  [ ! -e "$state/stopped" ] || die 6 "it was stopped at $(cat "$state/stopped"). To allow runs again, use: alone.sh start"
  recover
  find "$state/logs" -type f -mtime +30 -exec rm -f {} +

  # Until GitHub shows the new labels, next.sh would take the last issue for one without a run.
  last_end="$(cut -f 1 "$state/ended" 2>/dev/null)" || last_end=0
  case "$last_end" in '' | 0* | *[!0-9]*) last_end=0 ;; esac
  past="$(($(date +%s) - last_end))"
  if [ "$past" -ge 0 ] && [ "$past" -lt 60 ]; then
    say "the last run ended a moment ago. The next one waits $((60 - past)) seconds, until GitHub shows the new labels"
    limited "$(($(date +%s) + 120))" sleep "$((60 - past))" || exit 1
  fi

  began="$(date +%s)"
  save run </dev/null
  hours="$(setting start.hours)"
  limited "$((began + hours * 3600))" sh "$here/next.sh" >"$tmp/next" || code=$?
  case "$code" in
    0) ;;
    4 | 5)
      crashed_issue_is_clear || exit 1
      forget run crashed
      exit 0
      ;;
    124) die 1 "GitHub gave no answer in $hours hours" ;;
    *) exit 1 ;;
  esac
  crashed_issue_is_clear || true
  forget crashed
  IFS="$tab" read -r repo number _ <"$tmp/next"
  read_run "$repo" "$number" "$(tail -n 1 "$state/starts" | cut -f 4)" || die 1 "next.sh gave no clear answer"
  machine="$(cat "$state/machine")"
  # The file comes first, because status takes a folder for an old one if this file names another run.
  write_run_file
  mkdir "$run"
  say "$repo#$number: the run $word starts"

  limited "$((began + hours * 3600))" read_config || code=$?
  [ "$code" -ne 0 ] || mv "$tmp/repo-config" "$tmp/config"
  hours="$(setting start.hours)"
  label="$(setting start.label)"
  write_run_file
  end="$((began + hours * 3600))"
  [ "$code" -ne 0 ] || limited "$end" prepare || code=$?
  if [ "$code" -eq 0 ]; then
    branch="$(cat "$tmp/branch")"
    limited "$end" build || code=$?
  fi
  forget session
  judge "$code"
  [ -z "$why" ] || say "$repo#$number: $why"

  stop_strays
  review_all
  add_to_run_file "unreviewed$tab$unreviewed"
  [ -z "$unreviewed" ] || say "$repo#$number: $unreviewed"
  note_unpushed

  # From here on, a signal would leave a wrong state on GitHub.
  trap '' HUP INT TERM
  signal=""
  if [ "$outcome" = built ] && [ -z "$unreviewed" ]; then result=built; else result=waits; fi
  # A run can end before GitHub shows its claim.
  shown="$(($(date +%s) + $(claim_needs "")))"
  while :; do
    code=0
    limited "$(($(date +%s) + 300))" sh "$here/next.sh" holds "$repo" "$number" "$word" || code=$?
    [ "$code" -eq 1 ] && [ "$(date +%s)" -lt "$shown" ] || break
    sleep 3
  done
  case "$code" in
    0) ;;
    4) result=lost ;;
    *) die 1 "$repo#$number: GitHub does not say if this run still has the issue, so its labels stay. If it does, the next start sets kit-waits. The clone stays in $run" ;;
  esac
  limited "$(($(date +%s) + 300))" settle ||
    die 1 "$repo#$number: GitHub did not take the state. The next start sets kit-waits. The clone stays in $run"
  forget run
  printf '%s\t%s\t%s\t%s\n' "$(date +%s)" "$repo" "$number" "$result" | save ended
  if [ "$result" = lost ]; then
    say "$repo#$number: this run does not have the issue any more, so it changed no label"
  else
    printf '%s\t%s\t%s\n' "$repo" "$number" "$result"
  fi
  clear_run
  [ "$outcome" != failed ] && [ "$result" != lost ] || exit 1
  exit 0
}

# ---- stop and start ----

# Prints how many seconds GitHub can still need until it shows the last claim, at most 60. The file starts changes right
# after a claim. While the file run is empty, nobody knows when the claim came.
# Usage: claim_needs <the program that stop ended, or nothing>
claim_needs() {
  age=60
  if [ -s "$state/run" ]; then
    [ ! -e "$state/starts" ] || age="$(($(date +%s) - $(date -r "$state/starts" +%s)))"
  elif [ -e "$state/run" ]; then
    age="$(($(date +%s) - $(date -r "$state/run" +%s)))"
    if [ -n "$1" ] || is_running "$state/worker" || [ "$age" -lt 600 ]; then age=0; fi
  fi
  [ "$age" -ge 0 ] || age=0
  [ "$age" -le 60 ] || age=60
  echo "$((60 - age))"
}

stop() {
  mkdir -p "$state" || die 1 "$state: it cannot be made"
  state="$(cd "$state" && pwd -P)"
  date -u +%Y-%m-%dT%H:%M:%SZ >"$state/stopped"
  present="$(read_run_file && echo "$repo#$number")" || present=""
  told=""
  naps=0
  until (take_lock 2>/dev/null); do
    lock="$state/lock.$(newest_lock)"
    if is_running "$lock" && [ "$(cat "$lock")" != "$told" ]; then
      told="$(cat "$lock")"
      say "the run${present:+ of $present} ends now. It also sets the state of its issue, so this can take some minutes"
      kill -TERM "${told%%"$tab"*}" 2>/dev/null || true
    fi
    naps=$((naps + 1))
    [ "$naps" -lt 1800 ] ||
      die 1 "the process ${told%%"$tab"*} did not end in 30 minutes. End it with: kill -KILL ${told%%"$tab"*}. Then use alone.sh stop again"
    sleep 1
  done

  shown="$(($(date +%s) + $(claim_needs "$told")))"
  recover "$no_reviews"
  code=0
  if [ -e "$state/run" ] || [ -e "$state/crashed" ]; then
    needs="$((shown - $(date +%s)))"
    if [ "$needs" -gt 0 ]; then
      say "it waits $needs seconds, until GitHub shows the last claim"
      sleep "$needs"
    fi
    limited "$(($(date +%s) + 300))" sh "$here/next.sh" clear || code=$?
    if [ "$code" -eq 4 ] && sh "$here/config.sh" >"$tmp/config" && crashed_issue_is_clear; then
      code=0
      forget run crashed
    else
      say "the state of the issue${present:+ $present} is not set, or it is not clear. Read the messages above. Then use alone.sh stop again"
      code=1
    fi
  fi
  echo "Stopped. No run starts on this machine until you use: alone.sh start"
  for run in "$state"/runs/*; do
    [ -d "$run" ] || continue
    word="${run##*/}"
    if ! find_programs "$run" "$word" >"$tmp/programs"; then
      say "the programs of this machine cannot be listed, so one can still work in $run"
      code=1
    fi
    while IFS="$tab" read -r _ id name reason; do
      say "the program $id ($name) still works for the run $word or in its folder: ${reason:-it did not end}. If you do not need it, end it with: kill $id"
    done <"$tmp/programs"
  done
  exit "$code"
}

start() {
  forget stopped
  echo "Runs can start again on this machine. The timer starts the next one, or you with: alone.sh run"
  exit 0
}

case "$*" in
  run | status | stop | start) ;;
  *)
    say "Usage: alone.sh run|status|stop|start"
    exit 2
    ;;
esac
forget_git_environment
state="$states/alone"
worker=""
signal=""
tmp="$(mktemp -d)"
trap clean_up EXIT
worker_file="$state/worker"
case "$1" in
  run) trap 'signal=1' HUP INT TERM ;;
  *) trap 'exit 1' HUP INT TERM ;;
esac
# shellcheck source=skills/alone/scripts/status.sh disable=SC1091
[ "$1" != status ] || . "$here/status.sh"
"$1"
