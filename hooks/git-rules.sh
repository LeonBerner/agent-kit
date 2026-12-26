#!/bin/sh
# Claude Code runs this around each Bash command, as the current user. It needs only sh and git.
#   git-rules.sh branch   before the command: block a commit on the default branch
#   git-rules.sh title    after the command: report a title that is not a Conventional Commit
#   git-rules.sh link     after the command: report a commit that holds a link to a Claude artifact
set -u

input="$(cat)"
case "$input" in
  *git*commit* | *gh*pr*) ;;
  *) exit 0 ;;
esac

# Take the command from the JSON, and drop each heredoc, because its text is not a command.
command="$(printf '%s\n' "$input" |
  sed -nE 's/.*"command": *"(([^"\\]|\\.)*)".*/\1/p' | sed -e 's/\\n/;/g' -e 's/<<.*//')"

runs() {
  printf '%s\n' "$command" | grep -Eq "(^|[;&|(]) *([A-Za-z_]+=[^ ]* +)*$1( |\$|[;&|)])"
}

block() {
  printf '%s\n' "$1" "If the user wants an exception, ask them. Do not work around this check." >&2
  exit 2
}

git_command='git( +-[cC] +[^ ]+)* +'
folder="$(printf '%s\n' "$command" | sed -nE 's/.*git +-C +([^ ;&|]+).*/\1/p')"
[ -n "$folder" ] || folder="$(printf '%s\n' "$command" | sed -nE 's/^ *cd +([^ ;&|]+) *[;&].*/\1/p')"
case "$folder" in
  "~"*) folder="$HOME${folder#\~}" ;;
esac
if [ -n "$folder" ]; then
  # After the command, Claude Code can already be in the folder.
  cd "$folder" 2>/dev/null || [ "$1" != branch ] || exit 0
fi

check_branch() {
  [ -z "${KIT_ALLOW_DEFAULT_BRANCH:-}" ] || return 0
  runs "${git_command}commit" || return 0
  ! runs "${git_command}(switch +(-c|-C|--create)|checkout +(-b|-B))" || return 0
  git rev-parse -q --verify HEAD >/dev/null 2>&1 || return 0
  branch="$(git branch --show-current)"
  default="$(git symbolic-ref -q --short refs/remotes/origin/HEAD)"
  case "${default#origin/}:$branch" in
    :main | :master) ;;
    *) [ -n "$branch" ] && [ "${default#origin/}" = "$branch" ] || return 0 ;;
  esac
  block "'$branch' is the default branch. Run 'git switch -c <name>' first, then commit."
}

made_commit() {
  case "$(git log -g -1 --format=%gs 2>/dev/null)" in
    commit*) ;;
    *) return 1 ;;
  esac
  # An old commit means that this command made none.
  [ $(($(date +%s) - $(git log -1 --format=%ct))) -lt 60 ]
}

check_link() {
  [ -z "${KIT_ALLOW_ARTIFACT_LINKS:-}" ] || return 0
  runs "${git_command}commit" && made_commit || return 0
  # Look at the message and the added lines only, so that a commit can remove a link.
  git show --format='+%B' --no-color --no-ext-diff HEAD | sed -n -e '/^diff /,$!p' -e '/^+/p' |
    grep -Eq 'claude\.ai/(code/|public/)?artifacts?/[A-Za-z0-9]' || return 0
  block "The last commit holds a link to a Claude artifact, and the link must not be in version control. \
Remove it from the files and the message, then run 'git commit --amend'. Name the prototype branch instead. \
If the commit is already pushed, tell the user before you change anything."
}

check_title() {
  [ -z "${KIT_ANY_TITLE:-}" ] || return 0
  if runs "${git_command}commit"; then
    made_commit || return 0
    require_title "$(git log -1 --format=%s)" "git commit --amend"
  fi
  if runs "gh +pr +(create|edit)"; then
    require_title "$(gh pr view --json title --jq .title 2>/dev/null)" "gh pr edit --title"
  fi
}

require_title() {
  types='feat|fix|docs|style|refactor|perf|test|build|ci|chore|revert'
  [ -n "$1" ] || return 0
  ! printf '%s\n' "$1" |
    grep -Eq "^(($types)(\([^()]+\))?!?: [^ ]|(fixup|squash|amend)! |Merge |Revert )" || return 0
  block "The title '$1' is not a Conventional Commit. Change it with '$2' to 'type(scope): summary'. \
The types are $(printf '%s' "$types" | sed 's/|/, /g')."
}

"check_$1"
