#!/bin/sh
# Chooses the next issue or epic that the kit builds alone, and claims it on GitHub. It starts no run. It runs on macOS
# and Linux, and needs git and gh.
#
#   next.sh [clear]
#   next.sh holds <owner/name> <number> <word of the claim>
#
# With "clear", it only sets "waits" for the claims of this machine that have no run, and claims nothing.
#
# With "holds", it only says if kit-working on the issue still belongs to this claim. It changes nothing.
#
# It prints one line, <owner/name> TAB <number> TAB <issue|epic>, and only if the claim is complete. stderr names each
# issue that it skips, with the reason.
#
# Exit codes: 0 claimed. 1 an error, a wrong config or an answer of GitHub that is not clear. With "clear", also an issue
# with kit-working whose claim is not clear. 4 nothing to do, also after "clear". 5 the limit of the day.
# With "holds": 0 yes. 4 no: another claim has the issue, or somebody removed kit-working after this claim. 1 GitHub gives
# no clear answer, such as in the first seconds after the claim.
#
# Except with "holds", call it only while no run of this machine is alive, and never two times at once with one state
# folder. It takes each claim of this machine that is still open for one without a run, such as after a power cut, and
# sets "waits".
#
# No call of GitHub has a time limit here. The caller must limit the time of the whole script.
#
# The state folder is ${XDG_STATE_HOME:-~/.local/state}/agent-kit/alone:
#   machine  the name of this machine in each claim, "machine-<random>". It is made at the first start, and the owner can
#            change it. It does not hold the host name, because a claim can be public and a host name often holds the
#            name of a person. Each machine needs another name.
#   starts   a line for each start: <time of the claim> TAB <owner/name> TAB <number> TAB <word of the claim>. The time
#            is from GitHub, in UTC. The limit counts the lines of the present day in UTC.
#   crashed  alone.sh writes it: the word of a claim, and then text that the comment for "waits" of this claim gets.
#
# Each comment of the kit starts with the line "<!-- agent-kit -->". The second line of a comment of this script is:
#   <!-- agent-kit claim <machine> <word> <start label> <ID of the event that set the label> -->
#   <!-- agent-kit waits <word of the claim> -->
#   <!-- agent-kit skip <reason> -->
#
# A claim counts only for the event that it names, so an old claim never counts for a label that was set again. It is
# open while the issue has that label. The oldest open claim wins, also if two machines have different start labels, by
# the time of GitHub and then the ID of the comment. A run belongs to the claim that won when kit-working was set. If
# GitHub does not show that moment, the script only names the issue on stderr and leaves it alone.
#
# The steps, where each one leaves a state that never starts twice:
#   1. Check all rules. An open claim on the issue, its epics or its sub-issues at each level stops it.
#   2. Write the claim, and wait. A machine that claims at the same moment does the same.
#   3. Check all rules again. An older claim on one of these issues wins, and this machine takes its claim back.
#   4. Set kit-working.
#   5. Check all rules again, for a claim that GitHub showed too late.
#   6. Count the start, and remove kit-waits. Remove all other labels that begin with kit-, because each can be the
#      start label of another machine, and the own one last. Print the line.
set -eu

export LC_ALL=C
umask 077
unset CDPATH

say() {
  printf 'next.sh: %s\n' "$*" >&2
}

die() {
  say "$1"
  exit 1
}

case "$#:${1:-}" in
  0: | 1:clear | 4:holds) ;;
  *) die "wrong arguments. Usage: next.sh [clear], or next.sh holds <owner/name> <number> <word>" ;;
esac

here="$(cd "$(dirname "$0")" && pwd)"
state="${XDG_STATE_HOME:-${HOME:-}/.local/state}/agent-kit/alone"
# Only a test sets a shorter wait.
wait="${KIT_ALONE_WAIT:-10}"
case "$wait" in '' | *[!0-9]*) die "KIT_ALONE_WAIT must be a number of seconds" ;; esac

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM

# shellcheck source=skills/alone/scripts/github.sh disable=SC1091
. "$here/github.sh"

# ---- GitHub. Each filter checks the form of what it prints, so no text of somebody else reaches the shell. ----

# shellcheck disable=SC2016
{
  filter='
    def unclear: error("the answer of GitHub misses a part");
    def must($form): if type == "string" and test($form) then . else unclear end;
    def number: if type == "number" then tostring else unclear end;
    def id: must("^[A-Za-z0-9_=-]+$");
    def time: must("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$");
    def user: "user:" + (.login | must("^[A-Za-z0-9_-]+$"));
    def kit_label: ascii_downcase | select(test("^kit-[a-z0-9._-]+$"));
    def labels:
      if .labels.totalCount > 100 then unclear else "," + ([.labels.nodes[].name | kit_label + ","] | add // "") end;
    def issue: [
      (.id | id),
      (.repository.nameWithOwner | must("^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$")) + "#" + (.number | number),
      (.state | must("^(OPEN|CLOSED)$")),
      (if .viewerDidAuthor == true then "kit" elif .author.__typename? == "User" then (.author | user) else "other" end),
      (.subIssuesSummary.total | number),
      labels,
      ((.issueDependenciesSummary.blockedBy | number | tonumber) +
        ([.blockedBy.nodes[] | select(.state != "CLOSED")] | length) | number),
      (if has("parent") | not then unclear elif .parent == null then "-" else .parent.id | id end)
    ] | join(" ");'
  fields='id number state viewerDidAuthor author { login __typename } repository { nameWithOwner }
    subIssuesSummary { total } labels(first: 100) { totalCount nodes { name } }
    issueDependenciesSummary { blockedBy } blockedBy(first: 100) { nodes { state } } parent { id }'
  issue_query="query Issue(\$owner: String!, \$name: String!, \$number: Int!) {
    repository(owner: \$owner, name: \$name, followRenames: false) { issue(number: \$number) { $fields } } }"
  parent_query="query Parent(\$id: ID!) { node(id: \$id) { ... on Issue { $fields } } }"
  children_query="query Children(\$id: ID!, \$endCursor: String) { node(id: \$id) { ... on Issue {
    subIssues(first: 100, after: \$endCursor) { pageInfo { hasNextPage endCursor } nodes { $fields } } } } }"
  labeled_query='query Labeled($owner: String!, $name: String!, $label: String!, $states: [IssueState!],
      $endCursor: String) {
    repository(owner: $owner, name: $name, followRenames: false) {
      issues(first: 100, after: $endCursor, labels: [$label], states: $states) {
        pageInfo { hasNextPage endCursor }
        nodes { id number labels(first: 100) { totalCount nodes { name } } } } } }'
  timeline_query='query Timeline($id: ID!, $endCursor: String) {
    viewer { id login }
    node(id: $id) { ... on Issue {
      timelineItems(first: 100, after: $endCursor, itemTypes: [LABELED_EVENT, UNLABELED_EVENT, ISSUE_COMMENT]) {
        pageInfo { hasNextPage endCursor }
        nodes {
          __typename
          ... on LabeledEvent { id createdAt label { name } actor { login __typename ... on User { id } ... on Bot { id } } }
          ... on UnlabeledEvent { id createdAt label { name } }
          ... on IssueComment { databaseId createdAt viewerDidAuthor body }
        } } } } }'
  # GitHub names an app "name[bot]" as the viewer, but "name" as the actor.
  timeline_filter='
    .data.viewer as $viewer | ($viewer.id | id) as $check |
    def setter:
      if . == null then "other"
      elif .id == $viewer.id or .login + (if .__typename == "Bot" then "[bot]" else "" end) == $viewer.login then "kit"
      elif .__typename == "User" then user
      else "other" end;
    .data.node.timelineItems.nodes[] |
    if .__typename == "LabeledEvent" then
      select(.label != null) | (.label.name | kit_label) as $name |
      "on \($name) \(.id | id) \(.createdAt | time) \(.actor | setter)"
    elif .__typename == "UnlabeledEvent" then
      select(.label != null) | (.label.name | kit_label) as $name | "off \($name) \(.id | id) \(.createdAt | time)"
    elif .__typename == "IssueComment" and (.viewerDidAuthor | type) == "boolean" then
      select(.viewerDidAuthor) | . as $comment | .body |
      ((capture("^<!-- agent-kit -->\r?\n<!-- agent-kit claim (?<machine>[A-Za-z0-9._-]+) (?<word>[0-9a-f]+) (?<label>kit-[a-z0-9._-]+) (?<event>[A-Za-z0-9_=-]+) -->") |
        "claim \($comment.databaseId | number) \($comment.createdAt | time) \(.machine) \(.word) \(.label) \(.event)"),
      (capture("^<!-- agent-kit -->\r?\n<!-- agent-kit (?<mark>(waits|skip) [a-z0-9-]+) -->") | .mark))
    else unclear end'
}

# Usage: read_timeline <ID of the issue> <file>
# Writes the lines "on|off <label> <event> <time> [<who>]", "claim <comment> <time> <machine> <word> <label> <event>",
# "waits <word>" and "skip <reason>", the oldest first.
read_timeline() {
  github "$2" graphql --paginate -f query="$timeline_query" -f id="$1" --jq "$filter $timeline_filter"
}

# Writes a line "<number> <ID> <labels>" for each issue with the label.
# Usage: read_labeled <label> <file> [<state>]
read_labeled() {
  github "$2" graphql --paginate -f query="$labeled_query" -f owner="${repo%%/*}" -f name="${repo#*/}" -f label="$1" \
    ${3:+-f "states[]=$3"} --jq "$filter"' .data.repository.issues.nodes[] | "\(.number | number) \(.id | id) \(labels)"'
}

read_labels() {
  github "$tmp/labels" --paginate "repos/$repo/labels?per_page=100" --jq "$filter .[].name | kit_label"
}

add_label() {
  github "$tmp/ignored" "repos/$repo/issues/$1/labels" -f "labels[]=$2"
}

remove_label() {
  github "$tmp/ignored" -X DELETE "repos/$repo/issues/$1/labels/$2"
}

# The label can be gone already, such as after a crash between two steps.
remove_label_if_there() {
  remove_label "$1" "$2" 2>"$tmp/said" || grep -q 'Label does not exist' "$tmp/error" || {
    cat "$tmp/said" >&2
    return 1
  }
}

# Usage: comment <number> <mark> <text>
# Writes "<ID of the comment> <time>" to $tmp/comment.
comment() {
  github "$tmp/comment" "repos/$repo/issues/$1/comments" -f body="<!-- agent-kit -->
<!-- agent-kit $2 -->
$3" --jq "$filter"' "\(.id | number) \(.created_at | time)"'
}

# ---- Claims ----

# Prints "<time> <comment> <machine> <word> <label>" of a claim, or nothing if there is none.
# Usage: open_claim <timeline> <labels>   the claim that wins on an issue with these labels
#        run_claim <timeline>             the claim that kit-working belongs to, or nothing if that is not clear
open_claim() {
  find_claim 0 "$2" "$1"
}

run_claim() {
  find_claim 1 "" "$1"
}

find_claim() {
  awk -v run="$1" -v labels="$2" '
    function show(line) {
      split(line, part, " ")
      return part[3] " " part[2] " " part[4] " " part[5] " " part[6]
    }
    function oldest(   i, best, time, id) {
      for (i = 1; i <= count; i++) {
        split(claim[i], part, " ")
        if (event[part[6]] != part[7] || !(run || index(labels, "," part[6] ","))) continue
        if (best == "" || part[3] < time || (part[3] == time && part[2] + 0 < id + 0)) {
          best = claim[i]
          time = part[3]
          id = part[2]
        }
      }
      return best
    }
    $1 == "on" || $1 == "off" { event[$2] = $1 == "on" ? $3 : "" }
    $1 == "claim" { claim[++count] = $0 }
    # The labels can change during the run, so the ones of this moment count. After "off", GitHub does not show the event
    # of the present run yet, and the claim before it is of an older run.
    run && $2 == "kit-working" { winner = $1 == "on" ? oldest() : "" }
    END {
      if (!run) winner = oldest()
      if (winner != "") print show(winner)
    }' "$3"
}

# GitHub can show a label before its event. Then an open claim for it can be missing, or an old one can look open. This
# fails if a label of the issue has no event. kit-working and kit-waits have no claims.
# Usage: has_events <timeline> <labels>
has_events() {
  awk -v labels="$2" '
    $1 == "on" || $1 == "off" { state[$2] = $1 }
    END {
      count = split(labels, name, ",")
      for (i = 1; i <= count; i++) {
        if (name[i] == "" || name[i] == "kit-working" || name[i] == "kit-waits") continue
        if (state[name[i]] != "on") exit 1
      }
    }' "$1"
}

# Usage: is_older <time> <comment> <time> <comment>
is_older() {
  awk -v a="$1" -v b="$2" -v c="$3" -v d="$4" 'BEGIN { exit !(a "" < c "" || (a "" == c "" && b + 0 < d + 0)) }'
}

# Removes each label that can be a start label, but not the given one.
# Usage: remove_other_labels <number> <label>
remove_other_labels() {
  github "$tmp/present" --paginate "repos/$repo/issues/$1/labels?per_page=100" --jq "$filter .[].name | kit_label" ||
    return 1
  while read -r other <&3; do
    case "$other" in kit-working | kit-waits | "$2") continue ;; esac
    remove_label_if_there "$1" "$other" || return 1
  done 3<"$tmp/present"
}

# Sets "waits" for a claim of this machine without a run. The label of the claim and kit-working go last, so the next
# start continues here after a crash. It removes kit-working only if that belongs to this claim.
# Usage: set_waits <number> <timeline> <word> <label> <1 if kit-working belongs to the claim, or 0>
set_waits() {
  if ! grep -q "^waits $3$" "$2"; then
    left="
Work that was not pushed can still be on that machine."
    [ "$(sed -n 1p "$state/crashed" 2>/dev/null)" != "$3" ] || left="$(sed 1d "$state/crashed")"
    comment "$1" "waits $3" "**The kit stopped on this issue.** The machine \`$machine\` claimed it, but no run is left there, such as after a crash or a power cut.
$left

To start it again, set the label \`$4\` again." || return 1
  fi
  add_label "$1" kit-waits && remove_other_labels "$1" "$4" && remove_label_if_there "$1" "$4" || return 1
  [ "$5" -eq 0 ] || remove_label_if_there "$1" kit-working || return 1
  say "$repo#$1: this machine claimed it, but no run is left. It has kit-waits now"
}

# ---- The rules ----

# Each sets why it skips the issue, and returns 2. The kind and the detail tell one reason from another. Without a kind,
# the issue gets no comment, because its labels and comments show the reason already. The detail is empty or the name of
# another issue, and the reason has it too.
skip() {
  kind="$1"
  detail="$2"
  reason="$3"
  return 2
}

# Usage: check_writer <kit|user:login|other> <text for "cannot write"> <kind> <detail>
check_writer() {
  case "$1" in
    kit) return 0 ;;
    user:*)
      can=0
      can_write "${1#user:}" || can=$?
      [ $can -ne 0 ] || return 0
      [ $can -eq 1 ] || return 1
      ;;
  esac
  skip "$3" "$4" "$2"
}

# Skips the issue if a run or a claim has this epic or sub-issue. Before the own claim, each claim counts. After it,
# only an older one, so that one of two machines goes on.
# Usage: check_relative <ID> <name> <labels>
check_relative() {
  case "$3" in *,kit-working,*)
    skip relative "$2" "The kit works on $2, which is its epic or its sub-issue. It can start when that is done."
    return
    ;;
  esac
  # Without a label of the kit there is no open claim.
  case "${3%,kit-waits,}" in '' | ,) return 0 ;; esac
  read_timeline "$1" "$tmp/relative" || return 1
  has_events "$tmp/relative" "$3" || {
    say "$2: GitHub does not say who set each label. If this stays, remove the label and set it again"
    return 1
  }
  open_claim "$tmp/relative" "$3" >"$tmp/claim" || return 1
  [ -s "$tmp/claim" ] || return 0
  read -r their_time their_id _ <"$tmp/claim"
  # shellcheck disable=SC2086
  if [ -z "$mine" ] || is_older "$their_time" "$their_id" $mine; then
    skip relative "$2" "A machine claimed $2, which is its epic or its sub-issue. It can start when that is done."
  fi
}

# Checks all rules for the issue $number of $repo, with new answers from GitHub.
# Returns 0 if it can start, 1 if an answer is not clear, and 2 if it skips it. $mine is "<time> <comment>" of the own
# claim, or empty before it. $working is 1 if this script has set kit-working.
check() {
  github "$tmp/issue" graphql -f query="$issue_query" -f owner="${repo%%/*}" -f name="${repo#*/}" -F number="$number" \
    --jq "$filter .data.repository.issue | issue" || return 1
  read -r id self status writer children labels blockers parent <"$tmp/issue" || return 1
  read_timeline "$id" "$tmp/timeline" || return 1

  [ "$status" = OPEN ] || { skip "" "" "it is closed" || return; }
  case "$labels" in *",$start,"*) ;; *) skip "" "" "the label $start is gone" || return ;; esac
  if [ "$working" -eq 0 ]; then
    case "$labels" in *,kit-working,*) skip "" "" "it has kit-working" || return ;; esac
  fi

  has_events "$tmp/timeline" "$labels" || {
    say "$self: GitHub does not say who set each label. If this stays, remove the label and set it again"
    return 1
  }
  awk -v label="$start" '$1 == "on" && $2 == label { last = $0 } END { print last }' "$tmp/timeline" >"$tmp/event"
  read -r _ _ event _ setter <"$tmp/event" || return 1

  # Another machine can have another start label, so the claims for each label count.
  open_claim "$tmp/timeline" "$labels" >"$tmp/claim" || return 1
  if [ -s "$tmp/claim" ]; then
    read -r time comment owner _ <"$tmp/claim"
    if [ -z "$mine" ]; then
      skip "" "" "the machine $owner claimed it" || return
    elif [ "$time $comment" != "$mine" ]; then
      skip "" "" "the machine $owner claimed it first" || return
    fi
  elif [ -n "$mine" ]; then
    skip "" "" "the label $start changed after the claim" || return
  fi

  if [ "$setter" = kit ]; then
    if [ "$account" != own ]; then
      skip label-kit "" "The account of the kit set the label \`$start\`. Somebody else who can write to this repo must set it." || return
    fi
    case "$viewer" in *'[bot]') setter=other ;; *) setter="user:$viewer" ;; esac
  fi
  check_writer "$setter" "Somebody who cannot write to this repo set the label \`$start\`. Somebody who can write must remove it and set it again." \
    label-writer "" || return
  if [ "$children" -gt 0 ] && [ "$epics" != true ]; then
    skip epics "" "It has sub-issues, and the config does not allow the kit to start an epic." || return
  fi
  if [ "$blockers" -gt 0 ]; then
    skip blocked "" "It has an open blocker. It can start when each blocker is closed." || return
  fi
  check_writer "$writer" "Somebody who cannot write to this repo wrote it. Write an issue of your own with the same content, and set the label there." \
    writer "" || return

  # The sub-issues at each level. GitHub allows 8 levels.
  echo "$id $children" >"$tmp/level"
  depth=0
  while [ -s "$tmp/level" ]; do
    depth=$((depth + 1))
    [ $depth -le 10 ] || return 1
    true >"$tmp/below" || return 1
    while read -r id children <&3; do
      [ "$children" -gt 0 ] || continue
      github "$tmp/children" graphql --paginate -f query="$children_query" -f id="$id" \
        --jq "$filter .data.node.subIssues.nodes[] | issue" || return 1
      if [ "$(($(wc -l <"$tmp/children")))" -ne "$children" ]; then
        say "$self: GitHub does not show each sub-issue"
        return 1
      fi
      cat "$tmp/children" >>"$tmp/below"
    done 3<"$tmp/level"
    true >"$tmp/level" || return 1
    while read -r id name status writer children labels _ <&3; do
      check_relative "$id" "$name" "$labels" || return
      if [ "$status" = OPEN ]; then
        if [ "${name%#*}" != "${self%#*}" ]; then
          skip other-repo "$name" "A run works in only one repo, but this epic has a sub-issue that is not in it: $name." || return
        fi
        check_writer "$writer" "Somebody who cannot write to this repo wrote the sub-issue $name. Replace it with an issue of your own." \
          child-writer "$name" || return
      fi
      echo "$id $children" >>"$tmp/level"
    done 3<"$tmp/below"
  done

  # The epics above it.
  depth=0
  while [ "$parent" != - ]; do
    depth=$((depth + 1))
    [ $depth -le 10 ] || return 1
    github "$tmp/parent" graphql -f query="$parent_query" -f id="$parent" --jq "$filter .data.node | issue" || return 1
    read -r id name _ _ _ labels _ parent <"$tmp/parent" || return 1
    check_relative "$id" "$name" "$labels" || return
  done
}

# Writes the reason on the issue, but the same reason only once. The issue can be public and the repo of another one
# private, so the comment does not name it.
report_skip() {
  say "$repo#$number: skipped. $reason"
  [ -n "$kind" ] || return 0
  mark="skip $kind"
  case "$detail" in
    '') ;;
    "${self%#*}#"*) mark="$mark-$(printf '%s' "$detail" | cksum | cut -d ' ' -f 1)" ;;
    *)
      mark="$mark-other"
      reason="${reason%%"$detail"*}an issue in another repo${reason#*"$detail"}"
      ;;
  esac
  grep -q "^$mark$" "$tmp/timeline" || comment "$number" "$mark" "**The kit does not start this issue now.** $reason"
}

# Says if kit-working can belong to another claim: one that came after the label of the own claim was set, or one that
# is open. Claims of older runs do not count.
is_of_another() {
  read -r _ _ _ _ _ labels _ <"$tmp/issue"
  awk -v id="${mine#* }" '!($1 == "claim" && $2 == id)' "$tmp/timeline" >"$tmp/others"
  open_claim "$tmp/others" "$labels" >"$tmp/claim" || return 0
  [ ! -s "$tmp/claim" ] || return 0
  awk -v own="$claim_event" '
    $1 == "on" && $3 == own { since = $4 }
    $1 == "claim" { times[++count] = $3 }
    END {
      for (i = 1; i <= count; i++) if (times[i] >= since) exit 0
      exit 1
    }' "$tmp/others"
}

# Takes the own claim back. kit-working goes before the claim, because without a claim nobody knows whose it is.
withdraw() {
  if [ "$working" -eq 1 ] && ! is_of_another; then
    remove_label_if_there "$number" kit-working || return 1
  fi
  github "$tmp/ignored" -X DELETE "repos/$repo/issues/comments/${mine#* }"
}

# Returns 0 if the issue is claimed, 1 if an answer is not clear, and 2 if another one was first or a rule changed.
claim() {
  claiming=1
  claim_word="$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
  claim_event="$event"
  comment "$number" "claim $machine $claim_word $start $event" "The machine \`$machine\` claims this issue." || return 1
  read -r id time <"$tmp/comment" || return 1
  mine="$time $id"
  sleep "$wait"

  result=0
  check || result=$?
  if [ $result -ne 0 ]; then
    withdraw || return 1
    return $result
  fi

  add_label "$number" kit-working || return 1
  working=1
  check || result=$?
  if [ $result -eq 2 ]; then
    withdraw || return 1
  fi
  [ $result -eq 0 ] || return $result
  printf '%s\t%s\t%s\t%s\n' "${mine% *}" "$repo" "$number" "$claim_word" >>"$state/starts" || return 1
  read -r _ _ _ _ _ labels _ <"$tmp/issue"
  case "$labels" in *,kit-waits,*) remove_label "$number" kit-waits || return 1 ;; esac
  remove_other_labels "$number" "$start" || return 1
  # This fails if the owner took the label away in this moment. Then the next start sets "waits".
  remove_label "$number" "$start"
}

# ---- holds ----

# Usage: holds <number> <word>. It ends the script.
holds() {
  github "$tmp/issue" graphql -f query="$issue_query" -f owner="${repo%%/*}" -f name="${repo#*/}" -F number="$1" \
    --jq "$filter .data.repository.issue | issue" || exit 1
  read -r id _ <"$tmp/issue" || exit 1
  read_timeline "$id" "$tmp/timeline" || exit 1
  run_claim "$tmp/timeline" >"$tmp/claim" || exit 1
  read -r _ _ _ found _ <"$tmp/claim" || found=""
  [ "$found" != "$2" ] || exit 0
  # GitHub can show an old state for some seconds. Only what comes after the own claim says that the issue is lost.
  ! awk -v word="$2" -v found="$found" '
    $1 == "claim" && $5 == word { claimed = 1 }
    claimed && $1 == "on" && $2 == "kit-working" { set = 1 }
    claimed && $1 == "off" && $2 == "kit-working" { removed = 1 }
    END { exit !(claimed && ((found != "" && set) || removed)) }' "$tmp/timeline" || exit 4
  say "$repo#$1: GitHub does not show clearly which claim has the run"
  exit 1
}

if [ "${1:-}" = holds ]; then
  repo="$2"
  holds "$3" "$4"
fi

# ---- The start ----

sh "$here/config.sh" >"$tmp/config" || exit 1
account="$(awk -F '\t' '$1 == "machine.account" { print $2 }' "$tmp/config")"
limit="$(awk -F '\t' '$1 == "start.per-day" { print $2 }' "$tmp/config")"
# GitHub ignores the case of a name.
awk -F '\t' '$1 == "start.repo" && !seen[tolower($2)]++ { print $2 }' "$tmp/config" >"$tmp/repos"

mkdir -p "$state" || die "$state: it cannot be made"
if [ ! -e "$state/machine" ]; then
  printf 'machine-%s\n' "$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')" >"$state/machine" ||
    die "$state/machine: it cannot be written"
  say "this machine has the name $(cat "$state/machine") in its comments on GitHub. To change it, edit $state/machine"
fi
machine="$(cat "$state/machine")"
case "$machine" in
  '' | *[!A-Za-z0-9._-]*) die "$state/machine: it must have one name, with only letters, digits, dots, - and _" ;;
esac
{ true >>"$state/starts"; } 2>/dev/null || die "$state/starts: it cannot be written"

# The day comes from GitHub too, because the clock of a machine can be wrong after a power cut.
github "$tmp/viewer" --include graphql -f query='query Viewer { viewer { login } }' \
  --jq "$filter"' "viewer " + (.data.viewer.login | must("^[A-Za-z0-9_-]+(\\[bot\\])?$"))' || exit 1
viewer="$(sed -n 's/^viewer //p' "$tmp/viewer")"
today="$(tr -d '\r' <"$tmp/viewer" | awk 'tolower($1) == "date:" {
  month = index("JanFebMarAprMayJunJulAugSepOctNovDec", $4)
  if (month && $3 ~ /^[0-9][0-9]$/ && $5 ~ /^[0-9][0-9][0-9][0-9]$/) printf "%s-%02d-%s\n", $5, (month + 2) / 3, $3
  exit
}')"
[ -n "$viewer" ] && [ -n "$today" ] || die "GitHub does not say which account this is, or which day"

unclear=0
true >"$tmp/all"
while read -r repo <&4; do
  sh "$here/config.sh" "$repo" >"$tmp/config" || exit 1
  written="$(awk -F '\t' '$1 == "start.label" { print $2 }' "$tmp/config")"
  start="$(printf '%s' "$written" | tr '[:upper:]' '[:lower:]')"
  epics="$(awk -F '\t' '$1 == "start.epics" { print $2 }' "$tmp/config")"

  read_labels || exit 1
  while IFS='|' read -r label color text <&3; do
    ! grep -qxF "$(printf '%s' "$label" | tr '[:upper:]' '[:lower:]')" "$tmp/labels" || continue
    # Another machine can make it in the same moment.
    github "$tmp/ignored" "repos/$repo/labels" -f name="$label" -f color="$color" -f description="$text" \
      2>"$tmp/said" || grep -q already_exists "$tmp/ignored" || {
      cat "$tmp/said" >&2
      die "$repo: the label $label cannot be made"
    }
  done 3<<EOF
$written|0e8a16|The kit can build this alone
kit-working|fbca04|The kit works on this now
kit-waits|d93f0b|The kit waits for the owner. The last comment says why
EOF

  read_labeled kit-working "$tmp/working" || exit 1
  while read -r number id _ <&3; do
    read_timeline "$id" "$tmp/timeline" || exit 1
    run_claim "$tmp/timeline" >"$tmp/claim" || exit 1
    if [ ! -s "$tmp/claim" ]; then
      say "$repo#$number: it has kit-working, but it is not clear which machine has the run. If this stays and no machine builds it, remove kit-working. Set the label $start again only if the work is not done"
      unclear=1
      continue
    fi
    read -r _ _ owner word label <"$tmp/claim"
    [ "$owner" != "$machine" ] || set_waits "$number" "$tmp/timeline" "$word" "$label" 1 || exit 1
  done 3<"$tmp/working"

  read_labeled "$start" "$tmp/ready" OPEN || exit 1
  while read -r number id labels <&3; do
    read_timeline "$id" "$tmp/timeline" || exit 1
    # A crash before kit-working leaves only the claim. If kit-working is there, the loop above has handled it.
    case "$labels" in
      *,kit-working,*) ;;
      *)
        open_claim "$tmp/timeline" "$labels" >"$tmp/claim" || exit 1
        read -r _ _ owner word label <"$tmp/claim" || owner=""
        if [ "$owner" = "$machine" ]; then
          set_waits "$number" "$tmp/timeline" "$word" "$label" 0 || exit 1
          continue
        fi
        ;;
    esac
    time="$(awk -v label="$start" '$1 == "on" && $2 == label { time = $4 } END { print time }' "$tmp/timeline")"
    echo "${time:--} $number $repo $start $epics" >>"$tmp/all"
  done 3<"$tmp/ready"
done 4<"$tmp/repos"
if [ "$*" = clear ]; then
  [ $unclear -eq 0 ] || exit 1
  exit 4
fi

count="$(grep -c "^$today" "$state/starts" || true)"
if [ "$limit" -gt 0 ] && [ "$count" -ge "$limit" ]; then
  say "$count of $limit starts of this day are used"
  exit 5
fi

unclear=0
sort "$tmp/all" >"$tmp/candidates"
while read -r _ number repo start epics <&4; do
  mine=""
  claiming=0
  working=0
  code=0
  check || code=$?
  if [ $code -eq 0 ]; then
    claim || code=$?
  fi
  case $code in
    0)
      if [ "$(cut -d ' ' -f 5 "$tmp/issue")" -gt 0 ]; then type=epic; else type=issue; fi
      printf '%s\t%s\t%s\n' "$repo" "$number" "$type"
      exit 0
      ;;
    2) report_skip || unclear=1 ;;
    *)
      say "$repo#$number: not started, because an answer of GitHub is not clear"
      unclear=1
      # The own claim can be there, also if its answer got lost. The next start clears it first.
      [ $claiming -eq 0 ] || exit 1
      ;;
  esac
done 4<"$tmp/candidates"
[ $unclear -eq 0 ] || exit 1
say "there is nothing to start"
exit 4
