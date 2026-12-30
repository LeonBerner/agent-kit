# alone.sh reads this file for "alone.sh status". It prints a few lines for a person: what runs, what waits for the
# owner, the open pull requests, what stayed on this machine, and the starts of the day. It changes nothing.
# shellcheck shell=sh disable=SC2154,SC2034

# Usage: ago <seconds since 1970>
ago() {
  minutes="$((($(date +%s) - $1) / 60))"
  if [ "$minutes" -lt 120 ]; then echo "$minutes minutes"; else echo "$((minutes / 60)) hours"; fi
}

# Usage: issue_of <word>. Prints the issue of a run and the time of its start.
issue_of() {
  awk -F "$tab" -v word="$1" '$4 == word { found = $2 "#" $3 ", from " $1 } END { print (found == "" ? "an unknown issue" : found) }' \
    "$state/starts" 2>/dev/null || echo "an unknown issue"
}

# Reads what alone.sh does at this moment. A run can start or end while this command waits for GitHub.
look() {
  alive=""
  ! is_running "$state/lock.$(newest_lock)" || alive=1
  present="$(read_run_file && printf '%s\n' "$repo#$number$tab$word$tab$began$tab$hours")" || present=""
  IFS="$tab" read -r present_issue present_word present_began present_hours <<EOF
$present
EOF
}

# Says if alone.sh can still use a thing of the run with this word. Only a thing that the caller saw before this call
# counts: alone.sh writes the word to the file run before it makes something, so a thing without that word is older.
# Usage: can_be_in_use <word>
can_be_in_use() {
  look
  [ -n "$alive" ] && { [ -z "$present_word" ] || [ "$present_word" = "$1" ]; }
}

# Says if the present run still reviews a pull request of its own at its end. As in alone.sh, that is one whose branch is
# in its clone. After "stop", it starts no review.
# Usage: gets_review <owner/name> <branch>
gets_review() {
  look
  [ -n "$alive" ] && [ -n "$present_word" ] && [ "${present_issue%#*}" = "$1" ] && [ ! -e "$state/stopped" ] || return 1
  ! grep -q "^unreviewed$tab" "$state/run" 2>/dev/null || return 1
  git_in "$state/runs/$present_word/${1#*/}" show-ref --verify --quiet "refs/heads/$2" 2>/dev/null
}

show_run() {
  look
  if [ -e "$state/stopped" ]; then
    echo "STOPPED since $(cat "$state/stopped"). No run starts here until you use: alone.sh start"
  fi
  if [ -n "$alive" ] && [ -n "$present_word" ]; then
    if grep -qx recovers "$state/run" 2>/dev/null; then
      echo "RUNS: alone.sh cleans up after the run of $present_issue, which crashed. It can also review the pull requests of that run."
    elif grep -q "^unreviewed$tab" "$state/run" 2>/dev/null; then
      echo "RUNS: $present_issue, for $(ago "$present_began"). It is at its end."
    else
      echo "RUNS: $present_issue, for $(ago "$present_began"). It builds for at most $present_hours h, and then reviews its pull requests."
    fi
    echo "  To end it: alone.sh stop"
  elif [ -n "$alive" ]; then
    echo "RUNS: alone.sh looks for an issue now, or it cleans up."
  elif [ -s "$state/run" ] || [ -s "$state/crashed" ] || is_running "$state/worker" || is_running "$state/session"; then
    [ -n "$present_issue" ] || [ ! -s "$state/crashed" ] || present_issue="$(issue_of "$(sed -n 1p "$state/crashed")")"
    echo "CRASHED: the last run${present_issue:+, of $present_issue,} did not come to its end, such as after a power cut."
    ! is_running "$state/worker" && ! is_running "$state/session" || echo "  Its programs still work."
    echo "  To end its programs and to set kit-waits on its issue: alone.sh stop. The next run does this too."
  elif [ -e "$state/run" ]; then
    echo "NOT CLEAR: the last start got no clear answer from GitHub, or it died, so a claim of this machine can be open."
    echo "  The next run checks this. To check it now, and to prevent runs: alone.sh stop"
  elif [ ! -e "$state/stopped" ]; then
    echo "Nothing runs now. The next start can take an issue."
  fi
}

# Prints a line for each issue and pull request, with a tab between the fields.
# Usage: ask_github <owner/name>
ask_github() {
  # shellcheck disable=SC2016
  gh api graphql -f owner="${1%/*}" -f name="${1#*/}" -f query='
    query Status($owner: String!, $name: String!) {
      repository(owner: $owner, name: $name) {
        waits: issues(first: 50, states: OPEN, labels: ["kit-waits"], orderBy: {field: UPDATED_AT, direction: DESC}) {
          totalCount nodes { number title url comments(last: 50) { nodes { viewerDidAuthor createdAt body } } } }
        working: issues(first: 50, labels: ["kit-working"], orderBy: {field: UPDATED_AT, direction: DESC}) {
          totalCount nodes { number title url comments(last: 100) { nodes { viewerDidAuthor createdAt body } } } }
        pulls: pullRequests(first: 50, states: OPEN, orderBy: {field: CREATED_AT, direction: ASC}) {
          totalCount nodes { number title url headRefOid headRefName isCrossRepository viewerDidAuthor
            comments(last: 100) { nodes { viewerDidAuthor createdAt body } } } }
      }
    }' --jq '
    def clean($most): gsub("[\\p{C}\\s]+"; " ") | if length > $most then .[:$most - 3] + "..." else . end;
    def own: [.comments.nodes[] | select(.viewerDidAuthor and (.body | test("^<!-- agent-kit -->")))];
    .data.repository |
    (.waits.nodes[] | . as $issue |
      ([own[] | select(.body | test("^[^\n]*\n<!-- agent-kit (claim|skip|lost) ") | not) | .body |
        capture("\\*\\*(?<why>[^*]+\\*\\*[^\n]*)").why] | last // "" | gsub("\\*\\*"; "")) as $why |
      ["waits", $issue.number, $issue.url, ($issue.title | clean(90)), ($why | clean(200))]),
    (.working.nodes[] | . as $issue |
      ([own[] | . as $comment | .body | capture("^[^\n]*\n<!-- agent-kit claim (?<machine>[A-Za-z0-9._-]+) (?<word>[0-9a-f]+) ") |
        . + {hours: ((now - ($comment.createdAt | fromdateiso8601)) / 3600 | floor)}] | last // {}) as $claim |
      ["working", $issue.number, $issue.url, ($issue.title | clean(90)), $claim.machine // "-", $claim.word // "-", $claim.hours // 0]),
    (.pulls.nodes[] | select(.viewerDidAuthor) | . as $pull |
      ([own[] | .body | capture("^[^\n]*\n<!-- agent-kit review (?<commit>[0-9a-f]+) -->(.|\n)*?\\*\\*Verdict:\\*\\* (?<verdict>[a-z-]+)(.|\n)*?\\*\\*Risk level:\\*\\* (?<level>[a-z]+)")] |
        last // {}) as $review |
      ["pulls", $pull.number, $pull.url, ($pull.title | clean(90)), $review.level // "-", $review.verdict // "-",
        (if $review.commit == $pull.headRefOid then "new" else "old" end),
        (if .isCrossRepository then "-" else .headRefName end)]),
    (to_entries[] | select(.value.totalCount > 50) | ["more", .key, .value.totalCount]) | @tsv'
}

# Reads each repo of the config, and writes the parts of the output to $tmp/waits, $tmp/working and $tmp/pulls.
read_github() {
  : | tee "$tmp/waits" "$tmp/working" "$tmp/pulls" >"$tmp/unread"
  machine="$(cat "$state/machine" 2>/dev/null)" || machine=""
  while read -r repo <&3; do
    if ! limited "$(($(date +%s) + 60))" ask_github "$repo" >"$tmp/answer" 2>"$tmp/error"; then
      echo "$repo: $(head -c 300 "$tmp/error" | tr '\n' ' ')" >>"$tmp/unread"
      continue
    fi
    label=kit-ready
    hours=6
    if limited "$(($(date +%s) + 60))" sh "$here/config.sh" "$repo" >"$tmp/config" 2>"$tmp/error"; then
      label="$(setting start.label)"
      hours="$(setting start.hours)"
    else
      echo "The config of $repo stops each start: $(head -c 300 "$tmp/error" | tr '\n' ' ')" >>"$tmp/unread"
    fi
    while IFS="$tab" read -r kind number url title a b c ref; do
      case "$kind" in
        waits)
          printf '  %s#%s  %s\n' "$repo" "$number" "$title"
          [ -z "$a" ] || echo "    The kit says: $a"
          echo "    Read the last comment: $url. To start it again, set the label $label."
          ;;
        working)
          busy=""
          if [ "$a" = "$machine" ] && can_be_in_use "$b"; then
            [ "$b" != "$present_word" ] || continue
            busy=1
          fi
          printf '  %s#%s  %s\n    %s\n' "$repo" "$number" "$title" "$url"
          if [ "$a" = - ]; then
            echo "    No comment says which machine took it. If no machine builds it, remove the label kit-working. Then set $label if work is left."
          elif [ -n "$busy" ]; then
            echo "    This machine took it, and alone.sh works now, so it can be its issue. Use alone.sh status again later."
          elif [ "$a" = "$machine" ]; then
            echo "    This machine took it, but no run of it is left. The next run sets kit-waits. If its run ended a moment ago, GitHub can still show the old label."
          elif [ "$c" -lt "$hours" ]; then
            echo "    The machine $a took it $c h ago. A build has at most $hours h, so it can still run there."
          else
            echo "    The machine $a took it $c h ago, and a build has at most $hours h. Use alone.sh status there. If no run is left and that machine does not come back, remove the label kit-working, and set $label again."
          fi
          ;;
        pulls)
          review="risk level $a, $b"
          [ "$c" = new ] || review="risk level $a, $b, but for an older commit. For the newest one: review.sh $repo $number"
          [ "$a" != - ] || review="no review of the kit. For one: review.sh $repo $number"
          [ "$c" = new ] && [ "$a" != - ] || ! gets_review "$repo" "$ref" ||
            review="its review comes at the end of the run that works now"
          printf '  %s#%s  %s\n    %s\n    %s\n' "$repo" "$number" "$title" "$review" "$url"
          ;;
        more) echo "$repo has $url of \"$number\", and only 50 are above." >>"$tmp/unread" ;;
      esac >>"$tmp/$kind"
    done <"$tmp/answer"
  done 3<"$tmp/repos"
}

# Prints what an earlier run left in the folder of the kit.
show_left() {
  for run in "$state"/runs/*; do
    [ -d "$run" ] || continue
    word="${run##*/}"
    busy=""
    ! can_be_in_use "$word" || busy=1
    [ "$word" != "$present_word" ] || continue
    echo "  $run"
    echo "    The run of $(issue_of "$word")"
    if [ -n "$busy" ]; then
      echo "    alone.sh works now, and can still need this folder. Use alone.sh status again later."
      continue
    fi
    : >"$tmp/left"
    checked=""
    for clone in "$run"/* "$run"/.[!.]*; do
      # The other folders are worktrees of the clone, and have a file with this name.
      [ -d "$clone/.git" ] || continue
      checked=1
      unpushed >>"$tmp/left" 2>&1
    done
    [ -n "$checked" ] || [ -z "$(ls -A "$run")" ] || echo "it has no clone, so its content is unknown" >>"$tmp/left"
    find_programs "$run" "$word" >"$tmp/programs" || echo "the programs that work in it are unknown" >>"$tmp/left"
    awk -F "$tab" '{ print "the program " $2 " (" $3 ") still runs" ($4 == "" ? "" : ": " $4) }' "$tmp/programs" >>"$tmp/left"
    if [ -s "$tmp/left" ]; then
      echo "    This is not pushed, not known or still runs:"
      sed -n '1,5s/^/      /p' "$tmp/left"
      count="$(($(wc -l <"$tmp/left")))"
      [ "$count" -le 5 ] || echo "      and $((count - 5)) more"
      [ ! -s "$tmp/programs" ] || echo "    End a program that you do not need: kill <its number>"
      echo "    Save what you need. Then delete the folder: rm -rf $(quote "$run")"
    elif [ -z "$checked" ]; then
      echo "    It is empty. You can delete the folder: rm -rf $(quote "$run")"
    else
      echo "    All its work is pushed. You can delete the folder: rm -rf $(quote "$run")"
    fi
  done
  sh "$kit/skills/cleanup/scripts/effort.sh" list | awk -F "$tab" -v runs="$state/runs/" '
    index($4, runs) == 1 && $2 != "finished" {
      word = substr($4, length(runs) + 1)
      sub(/\/.*/, "", word)
      print $1, word
    }' >"$tmp/efforts"
  while read -r effort word; do
    ! can_be_in_use "$word" && [ "$word" != "$present_word" ] || continue
    echo "  The effort $effort has things that stayed, such as containers. To remove them, use /kit:cleanup"
  done <"$tmp/efforts"
}

# Usage: part <title> <file>
part() {
  [ -s "$2" ] || return 0
  printf '\n%s\n' "$1"
  cat "$2"
}

status() {
  # The files of a run that works at the same time stay as they are.
  worker_file="$tmp/worker"
  # Without this, git status writes to the index of a clone.
  export GIT_OPTIONAL_LOCKS=0
  [ ! -d "$state" ] || state="$(cd "$state" && pwd -P)"
  code=0
  sh "$here/config.sh" >"$tmp/config" 2>"$tmp/config-error" || code=$?
  if [ "$code" -eq 0 ]; then
    per_day="$(setting start.per-day)"
    awk -F "$tab" '$1 == "start.repo" && !seen[tolower($2)]++ { print $2 }' "$tmp/config" >"$tmp/repos"
    read_github
  fi
  # The name of a file can have characters that change the terminal.
  show_left | tr '\001-\011\013-\037\177' ' ' >"$tmp/stayed"

  # The answer of GitHub can take a minute, so this comes after it.
  show_run
  if [ "$code" -ne 0 ]; then
    printf '\n%s\n' "NO RUN CAN START, because the config is wrong:"
    sed 's/^/  /' "$tmp/config-error"
  else
    part "WAITS FOR YOU:" "$tmp/waits"
    part "OTHER ISSUES WITH kit-working:" "$tmp/working"
    part "OPEN PULL REQUESTS of the account of the kit. You review and merge them:" "$tmp/pulls"
  fi
  part "STAYED ON THIS MACHINE:" "$tmp/stayed"

  today="$(awk -F "$tab" -v day="$(date -u +%Y-%m-%d)" 'index($1, day) == 1 { print $2 "#" $3 }' "$state/starts" 2>/dev/null)" ||
    today=""
  count="$(printf '%s' "$today" | awk 'END { print NR }')"
  printf '\n%s\n' "Today, in UTC: $count$([ "${per_day:-0}" -eq 0 ] || echo " of $per_day") starts used${today:+: $(printf '%s' "$today" | tr '\n' ' ')}"
  if [ -s "$state/ended" ]; then
    IFS="$tab" read -r time repo number result <"$state/ended" || true
    # After a power cut, the file can be damaged.
    case "$time" in
      '' | 0* | *[!0-9]*) ;;
      *) echo "The last run ended $(ago "$time") ago: $repo#$number, $result." ;;
    esac
  fi
  if [ "$code" -eq 0 ] && [ -s "$tmp/unread" ]; then
    code=1
    part "NOT COMPLETE:" "$tmp/unread"
  fi
  exit "$code"
}
