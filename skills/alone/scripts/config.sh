#!/bin/sh
# Prints what the kit may do alone, from the global file and from the file of one repo. It changes nothing. It runs on
# macOS and Linux, and needs git, and gh for the file of a repo.
#
#   config.sh [<owner/name>]
#
# The global file is ${XDG_CONFIG_HOME:-~/.config}/agent-kit/alone.conf. The file of the repo is .kit/alone.conf, and
# only the one on the default branch on GitHub counts. Without a repo, only the global file counts. The file
# example.conf in the folder above explains each key.
#
# Each line has the key, the value and where the value comes from, with a tab between them: global, repo or default. A
# list has a line for each value, and no line if it is empty. The repo does not have to be in start.repo. The caller
# checks that.
#
# Exit codes: 0 valid. 1 GitHub gives no clear answer. 2 wrong arguments. 3 a file is missing or wrong, and stderr names
# the file, the key and the reason. stdout has text only with code 0.
set -eu

export LC_ALL=C
umask 077
unset CDPATH

say() {
  printf 'config.sh: %s\n' "$*" >&2
}

usage() {
  say "$1. Usage: config.sh [<owner/name>]"
  exit 2
}

# Usage: parse <global|repo> <name for messages>
# Writes the settings of the file $tmp/<global|repo> to $tmp/<global|repo>.lines, as "<key>\001<value>" lines.
parse() {
  # git drops the rest of a value after a NUL without an error.
  if [ "$(tr -d '\011\012\015\040-\176\200-\377' <"$tmp/$1" | wc -c)" -ne 0 ]; then
    say "$2: it has a control character"
    exit 3
  fi
  # git also reads the config of the system, of the user and of the repo where it runs. A wrong line there would stop
  # it, and the message would blame this file.
  if ! (cd "$tmp" && GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null git config -f "$1" --no-includes --null --list) \
    >"$tmp/list" 2>"$tmp/error"; then
    line="$(sed -n 's/.*bad config line \([0-9][0-9]*\).*/\1/p' "$tmp/error")"
    say "$2: ${line:+line $line: }git cannot read it"
    exit 3
  fi
  tr '\000\n' '\n\001' <"$tmp/list" >"$tmp/$1.lines"
}

fetch() {
  if gh api "repos/$repo/contents/.kit/alone.conf" -H 'Accept: application/vnd.github.raw+json' \
    >"$tmp/repo" 2>"$tmp/error" </dev/null; then
    return 0
  fi
  # GitHub also says 404 for a repo that this account cannot read. Only an account that can read the code gets a commit.
  if grep -q '(HTTP 404)' "$tmp/error" &&
    gh api "repos/$repo/commits/HEAD" >/dev/null 2>"$tmp/error" </dev/null; then
    : >"$tmp/repo"
    return 0
  fi
  say "GitHub does not say if $repo has a .kit/alone.conf: $(tr -c '\040-\176' '[ *]' <"$tmp/error")"
  exit 1
}

# Checks each setting, and combines both files. It prints nothing if one setting is wrong.
combine() {
  GLOBAL_NAME="$global" REPO_NAME="$repo .kit/alone.conf" awk '
    BEGIN {
      name["global"] = ENVIRON["GLOBAL_NAME"]
      name["repo"] = ENVIRON["REPO_NAME"]
      count = split("machine.account start.repo start.unprotected-repo start.label start.epics start.per-day " \
        "start.hours always-ask.path", keys, " ")
      for (i = 1; i <= count; i++) known[keys[i]] = 1
      in_repo["start.label"] = in_repo["start.epics"] = in_repo["start.hours"] = in_repo["always-ask.path"] = 1
      is_list["start.repo"] = is_list["start.unprotected-repo"] = is_list["always-ask.path"] = 1
      preset["start.label"] = "kit-ready"
      preset["start.epics"] = "true"
      preset["start.per-day"] = 3
      preset["start.hours"] = 6
      # The second part is the control characters U+0080 to U+009F in UTF-8.
      control = "[\001-\037\177]|\302[\200-\237]"
    }

    function problem(scope, key, reason) {
      gsub(control, "?", key)
      gsub(control, "?", reason)
      print "config.sh: " name[scope] ": " key ": " reason | "cat >&2"
      bad = 1
    }

    function reason_against(key, value) {
      if (value ~ control) return "it has a control character"
      if (key == "machine.account")
        return value ~ /^(separate|own)$/ ? "" : "it must be separate or own"
      if (key == "start.repo" || key == "start.unprotected-repo")
        return value ~ /^[A-Za-z0-9][A-Za-z0-9_-]*\/[A-Za-z0-9._-]+$/ && value !~ /\/\.\.?$/ ? "" : \
          "it must be owner/name"
      if (key == "start.label") {
        if (value !~ /^kit-[A-Za-z0-9._-]+$/ || length(value) > 50)
          return "it must begin with kit-, with only letters, digits, dots, - and _, and at most 50 characters"
        # A run sets these labels itself, so it would start the same issue again.
        return tolower(value) ~ /^kit-(working|waits)$/ ? "the kit uses this label for another state" : ""
      }
      if (key == "start.epics")
        return value ~ /^(true|false)$/ ? "" : "it must be true or false"
      if (key == "start.per-day")
        return value ~ /^(0|[1-9][0-9]*)$/ && length(value) <= 6 ? "" : "it must be a number from 0 to 999999"
      if (key == "start.hours")
        return value ~ /^([1-9]|1[0-9]|2[0-4])$/ ? "" : "it must be a number from 1 to 24"
      # The rest is always-ask.path. A pattern that never matches would protect nothing, without an error.
      if (value ~ /^ *$/) return "the pattern is empty"
      if (value ~ /^!/) return "a pattern with ! at the start would take a path off the list"
      if (value ~ /^#/) return "a pattern with # at the start is a comment, so write \"\\\\#\""
      if (value == "/" || value ~ /\/\// || value ~ /(^|\/)\.\.?(\/|$)/)
        return "a pattern cannot be only /, or have //, or a folder . or .., because it would never match"
      match(value, /\\*$/)
      return RLENGTH % 2 == 1 ? "a pattern cannot end with one backslash" : ""
    }

    {
      at = index($0, "\001")
      key = at ? substr($0, 1, at - 1) : $0
      value = at ? substr($0, at + 1) : ""
      if (!(key in known)) problem(scope, key, "unknown key")
      else if (scope == "repo" && !(key in in_repo)) problem(scope, key, "only the global file can set it")
      else if (!at) problem(scope, key, "it has no value")
      else if ((reason = reason_against(key, value)) != "") problem(scope, key, reason ". The value is \"" value "\"")
      else if (key in is_list) {
        if (!((key, value) in seen)) lines[key] = lines[key] key "\t" value "\t" scope "\n"
        seen[key, value] = 1
      }
      else if ((scope, key) in setting) problem(scope, key, "it is there twice")
      else setting[scope, key] = value
    }

    END {
      if (!bad && !(("global", "machine.account") in setting)) problem("global", "machine.account", "it is missing")
      if (!bad && !("start.repo" in lines)) problem("global", "start.repo", "it is missing")
      if (bad) exit 3
      for (i = 1; i <= count; i++) {
        key = keys[i]
        if (key in is_list) {
          printf "%s", lines[key]
          continue
        }
        from = ("global", key) in setting ? "global" : "default"
        value = from == "global" ? setting["global", key] : preset[key]
        if (("repo", key) in setting) {
          wish = setting["repo", key]
          if (key == "start.label" || (key == "start.epics" && wish == "false" && value == "true") ||
            (key == "start.hours" && wish + 0 < value + 0)) {
            from = "repo"
            value = wish
          }
        }
        print key "\t" value "\t" from
      }
    }' scope=global "$tmp/global.lines" scope=repo "$tmp/repo.lines" >"$tmp/result"
}

[ $# -le 1 ] || usage "there are too many arguments"
repo=""
if [ $# -eq 1 ]; then
  repo="$1"
  case "$repo" in
    *[!A-Za-z0-9._/-]* | [!A-Za-z0-9]* | */*/* | */ | */. | */..) usage "the repo must be owner/name" ;;
    */*) ;;
    *) usage "the repo must be owner/name" ;;
  esac
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM

global="${XDG_CONFIG_HOME:-${HOME:-}/.config}/agent-kit/alone.conf"
if [ ! -e "$global" ]; then
  say "$global: it is missing. Copy example.conf from the folder skills/alone of the kit to this path, and fill it in"
  exit 3
fi
if ! cat "$global" >"$tmp/global" 2>/dev/null; then
  say "$global: it cannot be read"
  exit 3
fi
parse global "$global"
: >"$tmp/repo.lines"
combine || exit 3

if [ -n "$repo" ]; then
  fetch
  parse repo "$repo .kit/alone.conf"
  combine || exit 3
fi
cat "$tmp/result"
