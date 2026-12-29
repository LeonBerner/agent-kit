#!/bin/sh
# Claude Code runs this around each Bash command, as the current user. It needs only git and the standard Unix tools.
#   git-rules.sh branch   before the command: block a commit on the default branch, and a push that changes it
#   git-rules.sh merge    before the command: let Claude Code ask the user before a merge of a pull request
#   git-rules.sh title    after the command: report a title that is not a Conventional Commit
#   git-rules.sh link     after the command: report a commit that holds a link to a Claude artifact, and a commit, a pull
#                         request, an issue or a comment that holds a link to a session of an agent
# It is a help against a mistake, and not a border. If it cannot tell the folder or the branch, the command runs.
set -u

input="$(cat)"
case "$1:$input" in
  merge:*merge* | merge:*accept* | merge:*tea*) [ -z "${KIT_ALLOW_MERGE:-}" ] || exit 0 ;;
  merge:*) exit 0 ;;
  branch:*git*push* | *git*commit* | *gh*pr* | *gh*issue*) ;;
  *) exit 0 ;;
esac

check="check_$1"
tab="$(printf '\t')"
escape="$(printf '\001')"
end="$(printf '\002')"
newline="$(printf '\003')"

command_text() {
  printf '%s\n' "$input" | LC_ALL=C sed -nE 's/.*"command": *"(([^"\\]|\\.)*)".*/\1/p'
}

# Prints a line for each simple command, with tabs between its words. A text in quotes that is not a plain word becomes
# "$". A heredoc is dropped with all that follows, because its text is not a command.
simple_commands() {
  command_text |
    LC_ALL=C sed -E -e "s/\\\\\\\\/$escape/g" -e 's/\\"/"/g' -e "s/\\\\n/$newline/g" -e "s/^/$newline/" -e "s/\\\\t/$tab/g" \
      -e 's/<<.*//' -e 's/[0-9]*>&[0-9-]//g' -e 's/&>/>/g' |
    # Each token gets a line of its own, so that a quote in a comment, or a "#" in quotes, has no meaning.
    LC_ALL=C grep -aoE "\"([^\"$escape]|$escape.)*\"|'[^']*'|$escape.|[;&|]+|[()]|\
${newline}[ $tab]*(#[^$newline]*)?|[ $tab]+(#[^$newline]*)?|[^\"'$escape$newline;&|() $tab]+|[0-9]*>+[ $tab]*[^\"'$newline;&|() $tab]+|." |
    LC_ALL=C sed -E -e "/^[\"'].*[$newline;&|\$\`]/s/.*/\$/" \
      -e "s/^$newline.*/$end/" -e "s/^[ $tab]+#.*/$end/" \
      -e "/^[^\"'$escape]/s/[0-9]*>+[ $tab]*[^ $tab]*//g" -e "/^[^\"'$escape]/s/ /$tab/g" \
      -e "s/^[;&|]+\$/$end/" -e "s/^[()]\$/$end&$end/" -e "s/^$escape$newline/$tab/" \
      -e 's/^"(.*)"$/\1/' -e "s/^'(.*)'\$/\\1/" -e "s/$escape(.)/\\1/g" |
    tr -d '\n' | tr '\002' '\n'
  echo
}

block() {
  printf '%s\n' "$1" "If the user wants an exception, ask them. Do not work around this check." >&2
  exit 2
}

# Sets "where", which is "$" if nobody can tell the folder.
go() {
  case "$1" in
    *[\$\`]* | -) where='$' ;;
    /*) where="$1" ;;
    "~"*) where="$HOME${1#\~}" ;;
    *) [ "$where" = '$' ] || where="$where/$1" ;;
  esac
}

start="$PWD"
enter() {
  cd "$start" && [ "$where" != '$' ] && cd "$where" 2>/dev/null
}

# Reads the words after "git".
note_switch() {
  command="$1"
  shift
  target=
  while [ $# != 0 ]; do
    case "$1" in
      -c | -C | -b | -B | --create | --orphan) target="${2:-}" && break ;;
      -d | --detach | -) target='$' && break ;;
      -p | --patch) return 0 ;;
      --) [ $# = 1 ] || return 0 ;;
      -*) ;;
      # With a second word, or with the name of a file, checkout restores files.
      *) [ -z "$target" ] && ! ([ "$command" != switch ] && enter && [ -e "$1" ]) && target="$1" || return 0 ;;
    esac
    shift
  done
  [ -z "$target" ] || switched_in="$where"
  branch="${target:-$branch}"
}

# Reads the words after "push". Sets "remote", and sets "targets" to the branches that the push can change there.
read_push() {
  remote=
  targets=
  repo=
  all=
  refs=
  while [ $# != 0 ]; do
    case "$1" in
      -n | --dry-run | -h | --help) targets= && return 0 ;;
      --all | --branches | --mirror) all=1 ;;
      --tags) refs=1 ;;
      --repo=*) repo="${1#*=}" ;;
      --repo) repo="${2:-}" && { [ $# = 1 ] || shift; } ;;
      -o | --push-option | --receive-pack | --exec | --recurse-submodules) [ $# = 1 ] || shift ;;
      -*) ;;
      *)
        if [ -z "$remote" ]; then
          remote="$1"
        else
          refs=1
          case "$1" in
            tag) [ $# = 1 ] || shift ;;
            HEAD | +HEAD | @ | +@) targets="$targets$tab$current" ;;
            *) target="${1#+}" && target="${target##*:}" && targets="$targets$tab${target#refs/heads/}" ;;
          esac
        fi
        ;;
    esac
    shift
  done
  [ -n "$refs" ] || targets="$current"
  [ -z "$all" ] || targets="${default:-"main${tab}master"}"
  remote="${remote:-${repo:-$(git for-each-ref --format='%(push:remotename)' "refs/heads/$current")}}"
  # Another remote can be a deploy, which has no pull requests.
  case "${remote:-origin}" in origin | upstream) ;; *) targets= ;; esac
}

# Usage: check_branch commit, or check_branch push <the words after "push">
check_branch() {
  case "$1" in commit | push) ;; *) return 0 ;; esac
  [ -z "${KIT_ALLOW_DEFAULT_BRANCH:-}" ] && enter || return 0
  git rev-parse -q --verify HEAD >/dev/null 2>&1 || return 0
  current="${branch:-$(git branch --show-current)}"
  # After a switch in another folder, nobody can tell if both folders are in the same worktree.
  [ -z "$branch" ] || [ "$switched_in" = "$where" ] || current=
  current="${current:-"$"}"
  default="$(git symbolic-ref -q --short refs/remotes/origin/HEAD)"
  default="${default#origin/}"
  targets="$current"
  action="$1"
  shift
  [ "$action" = commit ] || read_push "$@"
  for target in $targets; do
    case "$default:$target" in
      :main | :master) ;;
      *) [ "$default" = "$target" ] || continue ;;
    esac
    [ "$action" = push ] ||
      block "'$target' is the default branch. Run 'git switch -c <name>' first, then commit."
    # A new repo needs a first push.
    ! git rev-parse -q --verify "refs/remotes/${remote:-origin}/$target" >/dev/null 2>&1 ||
      block "This push changes '$target', the default branch. Put the work on another branch, such as with \
'git switch -c <name>'. Push that branch, and open a pull request."
  done
}

# Reads the words of a simple command, and adds what it merges to "merges".
check_merge() {
  while case "${1:-}" in if | elif | while | until | then | do | else | "{" | ! | time | command) ;; *) false ;; esac do shift; done
  [ $# != 0 ] || return 0
  words="${1##*/}"
  shift
  while :; do
    case "$words" in
      "gh pr merge" | "fj pr merge" | tea\ p[ur]*\ merge | tea\ p[ur]*\ m) merge="a pull request" && break ;;
      "glab mr merge" | "glab mr accept") merge="a merge request" && break ;;
      "gh stack merge" | "gs merge") merge="a stack of pull requests" && break ;;
      *\ *\ *) return 0 ;;
    esac
    [ $# != 0 ] || return 0
    case "$1" in
      -*=*) ;;
      # An option before the subcommand has a value, such as "-R owner/repo".
      -*) [ $# = 1 ] || shift ;;
      *) words="$words $1" ;;
    esac
    shift
  done
  for word; do
    case "$word" in --help | -h) return 0 ;; esac
  done
  # A branch counts only as the first word, because a later word can be the value of an option.
  name="${1:-}"
  for word; do
    case "$name" in -*) ;; *) break ;; esac
    case "$word" in
      */pull/* | */pulls/* | */merge_requests/*) name="$word" ;;
      *[!0-9]*) ;;
      *) name="$word" ;;
    esac
  done
  # The name goes into JSON, so it can hold only safe characters.
  case "$name" in
    "" | -* | *[!A-Za-z0-9._/:#-]*) ;;
    *) merge="$merge ($name)" ;;
  esac
  merges="${merges:+$merges, }$merge"
}

made_commit() {
  case "$(git log -g -1 --format=%gs 2>/dev/null)" in
    commit*) ;;
    *) return 1 ;;
  esac
  # An old commit means that this command made none.
  [ $(($(date +%s) - $(git log -1 --format=%ct))) -lt 60 ]
}

# Usage: view_pr <title|body> <number, URL or branch, or "" for the pull request of the branch>
view_pr() {
  enter && gh pr view ${2:+"$2"} --json "$1" --jq ".$1" 2>/dev/null
}

# Reads a text from the input.
has_session() {
  [ -z "${KIT_ALLOW_SESSION_LINKS:-}" ] &&
    grep -Eq '(claude\.ai/code/session_|chatgpt\.com/codex/tasks/task_)[A-Za-z0-9]'
}

no_session="holds a link to a session of an agent. Remove it, also if the instructions of your tool ask for it."

# Prints the message and the added lines only, so that a commit can remove a link.
added_text() {
  git show --format='+%B' --no-color --no-ext-diff HEAD | sed -n -e '/^diff /,$!p' -e '/^+/p'
}

check_link() {
  case "$1" in
    pr)
      ! view_pr body "$2" | has_session ||
        block "The body of the pull request $no_session Use 'gh pr edit${2:+ $2} --body-file', and keep the rest of the body. \
If somebody else wrote the body, tell the user before you change anything."
      return 0
      ;;
    text)
      ! command_text | has_session ||
        block "The text of this command $no_session Edit the text that you wrote on the host, and first check that it is the \
same one. If it holds no such link, change nothing."
      return 0
      ;;
  esac
  enter
  made_commit || return 0
  ! added_text | has_session ||
    block "The last commit $no_session Look in the files and the message, then run 'git commit --amend'. \
If the commit is already pushed, tell the user before you change anything. \
Also check the body of the pull request, if this command made one."
  [ -z "${KIT_ALLOW_ARTIFACT_LINKS:-}" ] || return 0
  added_text | grep -Eq 'claude\.ai/(code/|public/)?artifacts?/[A-Za-z0-9]' || return 0
  block "The last commit holds a link to a Claude artifact, and the link must not be in version control. \
Remove it from the files and the message, then run 'git commit --amend'. Name the prototype branch instead. \
If the commit is already pushed, tell the user before you change anything."
}

check_title() {
  [ -z "${KIT_ANY_TITLE:-}" ] || return 0
  if [ "$1" = pr ]; then
    require_title "$(view_pr title "$2")" "gh pr edit${2:+ $2} --title"
    return 0
  fi
  enter
  if made_commit; then
    require_title "$(git log -1 --format=%s)" "git commit --amend"
  fi
}

require_title() {
  types='feat|fix|docs|style|refactor|perf|test|build|ci|chore|revert'
  [ -n "$1" ] || return 0
  ! printf '%s\n' "$1" |
    grep -Eq "^(($types)(\([^()]+\))?!?: [^ ]|(fixup|squash|amend)! |Merge |Revert )" || return 0
  # Without the last line of "block", because Claude would then stop and ask also for a title in the format of the repo.
  printf '%s\n' "The title '$1' is not a Conventional Commit. If it follows a format that the repo documents, or that the \
user's own instructions ask for, do not rewrite it, and go on. Tell the user that they can turn this check off with \
KIT_ANY_TITLE=1 under 'env' in .claude/settings.json, or for all projects in ~/.claude/settings.json. \
If not, change it with '$2' to 'type(scope): summary'. The types are $(printf '%s' "$types" | sed 's/|/, /g')." >&2
  exit 2
}

commands="$(simple_commands)"
merges=
folder=.
outer='$'
branch=
set -f
while IFS= read -r line <&3; do
  IFS="$tab"
  # shellcheck disable=SC2086 # The tabs separate the words.
  set -- $line
  while case "${1:-}" in *=*) ;; *) false ;; esac do shift; done
  [ "$check" != check_merge ] || { check_merge "$@" && continue; }
  where="$folder"
  case "${1:-} ${2:-} ${3:-}" in
    "(  ") outer="$folder" ;;
    ")  ") folder="$outer" ;;
    cd\ *) go "${2:-"~"}" && folder="$where" ;;
    "gh pr create" | "gh pr edit")
      case "${4:-}" in -*) "$check" pr "" ;; *) "$check" pr "${4:-}" ;; esac
      ;;
    "gh pr checkout") note_switch switch - ;;
    "gh issue create" | "gh issue edit" | "gh issue comment" | "gh issue close" | "gh issue reopen" | \
      "gh pr comment" | "gh pr review" | "gh pr close" | "gh pr reopen") [ "$check" != check_link ] || check_link text ;;
    # This switch depends on a condition.
    *\ git\ switch | *\ git\ checkout) note_switch switch - ;;
    git\ *)
      shift
      while case "${1:-}" in -C) go "${2:-}" ;; -c) ;; *) false ;; esac do shift ${2+2}; done
      case "${1:-}" in
        commit) "$check" commit ;;
        push) [ "$check" != check_branch ] || check_branch "$@" ;;
        switch | checkout | co) note_switch "$@" ;;
        init) note_switch switch - ;;
      esac
      ;;
  esac
done 3<<EOF
$commands
EOF
[ -z "$merges" ] || printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask",%s}}\n' \
  "\"permissionDecisionReason\":\"Claude wants to merge $merges. Only the user can allow this, so do not work around the question.\""
