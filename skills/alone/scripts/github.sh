# next.sh and review.sh read this file. It holds the call of GitHub and the rule for who can write to a repo. The caller
# has the function say and the folder $tmp, and can_write also needs the variable repo.
# shellcheck shell=sh disable=SC2154

# Usage: github <file for the answer> <argument of gh api>...
github() {
  answer="$1"
  shift
  if gh api "$@" >"$answer" 2>"$tmp/error" </dev/null; then
    return 0
  fi
  say "GitHub: $(tr -c '\040-\176' '[ *]' <"$tmp/error")"
  return 1
}

# Usage: can_write <login>. Says if a user can write to $repo: 0 yes, 1 no, 2 not clear.
can_write() {
  if ! grep -qsxF -e "$repo $1 yes" -e "$repo $1 no" "$tmp/writers"; then
    github "$tmp/permission" "repos/$repo/collaborators/$1/permission" --jq .permission || return 2
    case "$(cat "$tmp/permission")" in
      admin | write) echo "$repo $1 yes" >>"$tmp/writers" ;;
      read | none) echo "$repo $1 no" >>"$tmp/writers" ;;
      *) return 2 ;;
    esac
  fi
  grep -qxF "$repo $1 yes" "$tmp/writers"
}
