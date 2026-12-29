#!/bin/sh
# Builds the next issue or epic without a person. It runs on macOS and Linux, and needs git, gh and claude.
#
#   alone.sh run
#
# A run takes at most one issue:
#   1. Check the config and the login of claude, and take the lock of this machine.
#   2. Let next.sh choose and claim an issue.
#   3. Check that the default branch is protected on GitHub, or that the global file names the repo as unprotected.
#   4. Make a new clone, and start Claude Code with /kit:lead in it. The end of start.hours ends steps 2 to 4.
#   5. Let review.sh review each open pull request whose branch is in the clone, also after a failure.
#   6. Comment on the issue if the run did not, set kit-waits if something is left for the owner, and remove kit-working
#      last. If the script dies before that, next.sh finds the claim at the next start, and sets kit-waits.
#   7. Remove the clone if all work in it is pushed.
#
# If the script gets a signal such as TERM, it stops the build and the reviews, and goes on with step 6.
#
# stdout has the line "<owner/name> TAB <number> TAB <built|waits>" if an issue was claimed and its state is set. The
# messages go to stderr.
#
# Exit codes: 0 done, also with a question, or nothing to do. 1 an error, also if the run failed and its issue has
# kit-waits. 2 wrong arguments. 3 the config is wrong. 6 another run has the lock.
#
# The state folder is ${XDG_STATE_HOME:-~/.local/state}/agent-kit/alone. next.sh describes its files machine and starts.
# This script adds:
#   lock.<n>      <process ID> TAB <start> of the script that has the lock. The highest number counts, and it is free if
#                 that program ended.
#   worker        the same for the part of the script that works now, with all its programs below it
#   runs/<word>/  the clone of the run with this word in its claim, and beside it the worktrees of the run
#   logs/<word>.jsonl and .err  what Claude Code printed, for 30 days
# shellcheck disable=SC2329 # limited and trap call functions by their names.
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

# ---- Programs ----

# Usage: note_program <process ID>. Prints the line that is_running reads.
note_program() {
  printf '%s\t%s\n' "$1" "$(program_start "$1")"
}

# Says if the program in a file of note_program still runs.
is_running() {
  noted="$(cat "$1" 2>/dev/null)" || return 1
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
  ids="$(family "$1")"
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
  # shellcheck disable=SC2086
  kill -KILL $left 2>/dev/null || true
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
  note_program "$worker" >"$state/worker"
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
  rm -f "$state/worker"
  return "${early:-$limited_code}"
}

clean_up() {
  if [ -n "$worker" ]; then
    stop_family "$worker"
    rm -f "$state/worker"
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
# force a push, delete or archive something on GitHub, read a file with environment secrets, or start itself again. The
# kit needs none of this in a run. The rules read only the text of a command, so this is one protection of several: they miss a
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
  GIT_TERMINAL_PROMPT=0 CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=$((hours * 3600000)) \
    claude -p "$prompt" --plugin-dir "$kit" --append-system-prompt-file "$tmp/system" \
    --setting-sources project --strict-mcp-config --no-chrome --permission-mode auto --permission-prompts none \
    --output-format stream-json --verbose \
    --settings '{"disableAllHooks":false,"env":{"KIT_ALLOW_MERGE":"","KIT_ALLOW_DEFAULT_BRANCH":""}}' \
    --disallowedTools "$@" >"$log.jsonl" 2>"$log.err" &
  session=$!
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

# Sets unreviewed to a sentence if a pull request has no review.
review_all() {
  unreviewed=""
  [ -e "$clone/.git" ] || return 0
  if ! limited "$(($(date +%s) + 300))" list_pulls; then
    unreviewed="If the run has open pull requests, their review is missing. Run \`review.sh\` of the kit for each one."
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

# Says if the run wrote its last comment, which alone.md asks for: one with the mark and a line "Run ended:" after the
# claim. Returns 2 if GitHub does not answer.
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
      elif test(\"^<!-- agent-kit -->\") and test(\"\\nRun ended: \") then \"end\" else empty end" >"$tmp/comments" ||
    return 2
  awk '$1 == "claim" { claimed = 1 } $1 == "end" && claimed { found = 1 } END { exit !found }' "$tmp/comments"
}

# Prints the comment on the issue. In a public repo everybody can read it, so it names no path of this machine.
write_comment() {
  echo '<!-- agent-kit -->'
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
  [ -z "$unreviewed" ] || printf '\n%s\n' "$unreviewed"
  [ ! -e "$log.jsonl" ] ||
    printf '\n%s\n' "The log is \`logs/$word.jsonl\` in the state folder of the kit on the machine \`$machine\`."
  [ ! -s "$tmp/unpushed" ] ||
    echo "Work that is not pushed is on the same machine, in \`runs/$word\` beside the logs."
  printf '\n%s\n' "$todo"
  # A later run asks if this one still runs, unless it finds this line.
  sh "$kit/skills/cleanup/scripts/effort.sh" list | awk -F "$tab" -v run="$run/" '
    index($4 "/", run) == 1 { print (count++ ? "" : "\n") "Run ended: " $1 }'
}

# Writes the state of the issue on GitHub.
settle() {
  said=0
  has_last_comment || said=$?
  [ "$said" -ne 2 ] || return 1
  if [ "$said" -ne 0 ] || [ -n "$why" ] || [ -n "$unreviewed" ]; then
    write_comment >"$tmp/comment"
    gh api "repos/$repo/issues/$number/comments" -F body="@$tmp/comment" >/dev/null || return
  fi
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
  # After a crash of the script, its session can go on alone, and next.sh must not run beside it.
  ! is_running "$state/worker" ||
    die 6 "an earlier run ended, but its programs still run below the process $(cut -f 1 "$state/worker")"
  find "$state/logs" -type f -mtime +30 -exec rm -f {} +

  began="$(date +%s)"
  hours="$(setting start.hours)"
  limited "$((began + hours * 3600))" sh "$here/next.sh" >"$tmp/next" || code=$?
  case "$code" in
    0) ;;
    4 | 5) exit 0 ;;
    124) die 1 "GitHub gave no answer in $hours hours" ;;
    *) exit 1 ;;
  esac
  IFS="$tab" read -r repo number _ <"$tmp/next"
  word="$(tail -n 1 "$state/starts" | cut -f 4)"
  # The path of the clone, which the end deletes, comes from these values.
  case "$repo $number $word" in
    *[!A-Za-z0-9._/\ -]* | */../* | *" ") die 1 "next.sh gave no clear answer" ;;
  esac
  machine="$(cat "$state/machine")"
  run="$state/runs/$word"
  clone="$run/${repo#*/}"
  log="$state/logs/$word"
  mkdir "$run"
  say "$repo#$number: the run $word starts"

  limited "$((began + hours * 3600))" read_config || code=$?
  [ "$code" -ne 0 ] || mv "$tmp/repo-config" "$tmp/config"
  hours="$(setting start.hours)"
  label="$(setting start.label)"
  end="$((began + hours * 3600))"
  [ "$code" -ne 0 ] || limited "$end" prepare || code=$?
  if [ "$code" -eq 0 ]; then
    branch="$(cat "$tmp/branch")"
    limited "$end" build || code=$?
  fi
  judge "$code"
  [ -z "$why" ] || say "$repo#$number: $why"

  review_all
  [ -z "$unreviewed" ] || say "$repo#$number: $unreviewed"
  : >"$tmp/unpushed"
  [ ! -e "$clone" ] || unpushed >"$tmp/unpushed" 2>&1

  # From here on, a signal would leave a wrong state on GitHub.
  trap '' HUP INT TERM
  signal=""
  if [ "$outcome" = built ] && [ -z "$unreviewed" ]; then result=built; else result=waits; fi
  limited "$(($(date +%s) + 300))" settle ||
    die 1 "$repo#$number: GitHub did not take the state. The next start sets kit-waits. The clone stays in $run"
  printf '%s\t%s\t%s\n' "$repo" "$number" "$result"

  if [ -s "$tmp/unpushed" ]; then
    say "$run stays, because it has work that is not pushed:"
    sed -n '1,50s/^/  /p' "$tmp/unpushed" >&2
  else
    rm -rf "$run"
  fi
  [ "$outcome" != failed ] || exit 1
  exit 0
}

if [ "$*" != run ]; then
  say "Usage: alone.sh run"
  exit 2
fi
forget_git_environment
# shellcheck disable=SC2154 # common.sh sets it.
state="$states/alone"
worker=""
signal=""
tmp="$(mktemp -d)"
trap clean_up EXIT
trap 'signal=1' HUP INT TERM
run
