#!/bin/sh
# Gives the leftovers of find.sh numbers for a person, and removes the ones that the person chose. It runs on macOS and
# Linux, and needs what find.sh needs.
#
#   choice.sh list [--session <temporary folder>] [<folder>]   looks for leftovers, and prints a line for each row
#   choice.sh show <choice folder> <row>                       prints each temporary folder in a row
#   choice.sh run <choice folder> <number>...                  removes what the numbers name, and nothing else
#
# The arguments of "list" are those of find.sh. It changes nothing but its own new choice folder, which it names in the
# first line. The choice folder is in the temporary folder of the session, if --session names it.
#
# A machine can have hundreds of temporary folders of sessions, so a row can hold many of them: those of one project, or
# all the small ones, with a similar age. The row 7 is all of them, and 7.2 is the second one in "show". Each other
# leftover has a row of its own, and so has a large scratchpad, because its path does not name the project.
#
# "list" prints the number, the group, the kind, the size, the age in days, the name and a remark, with a tab between
# them. The remark "by hand" says that "run" cannot remove it. stderr has the notes of find.sh.
#
# "run" looks again first. It skips a leftover that changed since "list". For the others, it runs the command that
# find.sh printed, for programs first and for containers next. Then it looks a third time, and prints a line for each
# number: the result, the number, the kind, the name and the size that came free. The results:
#   removed   it is gone
#   stopped   the program or the container does not run any more
#   cleaned   the command for the cache ran
#   stayed    the command ran, but the leftover is still there
#   failed    the command gave an error
#   unknown   the command ran, but the last search failed, so nothing shows if the leftover is gone
#   skipped   no command ran, and stderr says why
#
# Exit codes: 0 it worked, also if something stayed. 1 an error, or a list that is not complete. 2 wrong arguments, and
# nothing ran.
set -eu

export LC_ALL=C
umask 077
unset CDPATH

scripts="$(cd "$(dirname "$0")" && pwd)"
script=choice
# shellcheck source=skills/cleanup/scripts/common.sh
. "$scripts/common.sh"

usage() {
  sed -n 's/^#   \(choice\.sh\)/\1/p' "$0" >&2
  exit 2
}

# shellcheck disable=SC2016
human='
  function human(kb) {
    if (kb == "-") return "-"
    if (kb < 1024) return sprintf("%d KB", kb)
    if (kb < 1048576) return sprintf("%.1f MB", kb / 1024)
    return sprintf("%.1f GB", kb / 1048576)
  }'

# Usage: search <name of the new list>
search() {
  set -- "$1" "$(cat "$choice/folder")" "$(cat "$choice/session")"
  sh "$scripts/find.sh" ${3:+--session "$3"} "$2" >"$choice/$1" 2>"$choice/$1.notes" </dev/null
}

# Prints for each line of find.sh its row, its number in the row, the text for the row, and the line.
number_lines() {
  awk -F '\t' -v OFS='\t' '
    pass == 1 {
      if (match($0, / has [0-9]+ git repositories or worktrees$/)) git[substr($0, 7, RSTART - 7)] = 1
      next
    }
    {
      key = NR
      text = "-"
      if ($2 == "folder") {
        parts = split($5, part, "/")
        days = $4 == "-" ? "-" : $4 < 7 ? "0 to 6" : $4 < 30 ? "7 to 29" : "30 or more"
        remark = $5 in git ? "with git repositories or worktrees" : "-"
        alone = ""
        if ($3 == "-" || $3 < 10240) text = "all projects, each one below 10 MB"
        else if (part[parts - 1] != "s") text = "the project " part[parts - 1]
        else {
          # The path of a scratchpad does not name the project.
          text = "an unknown project"
          alone = $5
          remark = "of an unknown project" (remark == "-" ? "" : ", " remark)
        }
        # Work that somebody can lose, and what "run" cannot remove, must not hide among the others.
        key = "folder" SUBSEP alone SUBSEP text SUBSEP days SUBSEP remark SUBSEP ($6 == "-")
        text = days "|" text "|" remark
      }
      if (!(key in row)) row[key] = ++rows
      print row[key], ++members[key], text, $0
    }' pass=1 "$choice/list.notes" pass=2 "$choice/list"
}

print_rows() {
  awk -F '\t' -v OFS='\t' "$human"'
    {
      if ($1 > rows) rows = $1
      count[$1]++
      if ($6 != "-") size[$1] += $6
      if ($6 != "-") sized[$1] = 1
      group[$1] = $4; kind[$1] = $5; name[$1] = $8
      age[$1] = $7 == "-" ? "-" : $7 + 0
      remark[$1] = $9 == "-" ? "by hand" : "-"
      if (split($3, part, "|") == 3) {
        if (part[3] != "-") remark[$1] = part[3] (remark[$1] == "-" ? "" : ", by hand")
        project[$1] = part[2]
        days[$1] = part[1]
      }
    }
    END {
      for (i = 1; i <= rows; i++) {
        if (count[i] > 1) { name[i] = count[i] " temporary folders of sessions of " project[i]; age[i] = days[i] }
        print i, group[i], kind[i], human((i in sized) ? size[i] : "-"), age[i], name[i], remark[i]
      }
    }' "$choice/rows"
}

list() {
  folder='' session='' given=''
  while [ $# -gt 0 ]; do
    case "$1" in
      --session)
        if [ $# -lt 2 ] || [ -z "$2" ] || [ -n "$session" ]; then usage; fi
        session="$(cd "$2" 2>/dev/null && pwd -P)" || die 2 "there is no folder '$2'"
        shift 2
        ;;
      '' | -*) usage ;;
      *)
        [ -z "$given" ] || usage
        given="$1"
        shift
        ;;
    esac
  done
  folder="$(cd "${given:-.}" 2>/dev/null && pwd -P)" || die 2 "there is no such folder, or it cannot be opened"
  temporary="${TMPDIR:-/tmp}"
  choice="$(mktemp -d "${session:-${temporary%/}}/kit-cleanup.XXXXXX")" || die 1 "there is no temporary folder"
  printf '%s\n' "$folder" >"$choice/folder"
  printf '%s\n' "$session" >"$choice/session"
  result=0
  search list || result=$?
  if [ "$result" -gt 1 ]; then
    cat "$choice/list.notes" >&2
    rm -rf "$choice"
    exit "$result"
  fi
  number_lines >"$choice/rows"
  printf 'choice\t%s\n' "$choice"
  print_rows >"$choice/table"
  cat "$choice/table"
  # The remark of the row says this already.
  sed '/ has [0-9]* git repositories or worktrees$/d' "$choice/list.notes" >&2
  exit "$result"
}

# Usage: open_choice <choice folder>
open_choice() {
  choice="$(cd "$1" 2>/dev/null && pwd -P)" || die 2 "there is no choice folder '$1'"
  [ -f "$choice/rows" ] || die 2 "$1 is not a choice folder of 'choice.sh list'"
}

show() {
  open_choice "$1"
  case "$2" in '' | *[!0-9]*) usage ;; esac
  awk -F '\t' -v OFS='\t' -v row="$2" "$human"'
    pass == 1 {
      if (match($0, / has [0-9]+ git repositories or worktrees$/))
        git[substr($0, 7, RSTART - 7)] = substr($0, RSTART + 5)
      next
    }
    $1 == row {
      found = 1
      remark = $8 in git ? git[$8] : ""
      if ($9 == "-") remark = remark (remark == "" ? "" : ", ") "by hand"
      print $1 "." $2, $4, $5, human($6), ($7 == "-" ? "-" : $7 + 0), $8, (remark == "" ? "-" : remark)
    }
    END { exit !found }' pass=1 "$choice/list.notes" pass=2 "$choice/rows" || die 2 "there is no row $2"
}

# Prints the lines of the numbers, each one once: the number, the text of the row and the line.
choose() {
  for number in "$@"; do printf '%s\n' "$number"; done | awk -F '\t' -v OFS='\t' '
    pass == 1 {
      if ($0 !~ /^[1-9][0-9]*(\.[1-9][0-9]*)?$/) {
        print "choice: \"" $0 "\" is not a number of the list" >"/dev/stderr"
        bad = 1
      }
      wanted[$0]
      next
    }
    pass == 2 { count[$1]++; next }
    ($1 in wanted) || (($1 "." $2) in wanted) {
      seen[$1] = seen[$1 "." $2] = 1
      print (count[$1] > 1 ? $1 "." $2 : $1), $4, $5, $6, $7, $8, $9
    }
    END {
      for (number in wanted) if (!(number in seen) && !bad) {
        print "choice: there is no number " number " in the list" >"/dev/stderr"
        bad = 1
      }
      exit bad
    }' pass=1 - pass=2 "$choice/rows" pass=3 "$choice/rows"
}

# Prints "run" or why not, and the chosen line, for each line of "chosen". A program can use a container or a folder,
# and a container can use a volume, so programs come first and containers next.
compare() {
  awk -F '\t' -v OFS='\t' '
    pass == 1 { group[$2, $5] = $1; command[$2, $5] = $6; next }
    {
      if ($7 == "-" && $3 == "effort") why = "it has no command in this list. A new list can have one"
      else if ($7 == "-") why = "you must remove it by hand"
      else if (!(($3, $6) in group)) why = "it is not in the new list"
      else if (group[$3, $6] != $2) why = "it is in the group " group[$3, $6] " now, and was in " $2
      else if (command[$3, $6] != $7) why = "it changed after the list"
      else why = "run"
      rank = $3 == "program" ? 1 : $3 == "container" ? 2 : 3
      lines[rank] = lines[rank] why OFS $0 "\n"
    }
    END { printf "%s%s%s", lines[1], lines[2], lines[3] }' pass=1 "$choice/again" pass=2 "$choice/chosen"
}

# Usage: notes_of <kind> <name>. Prints the notes of the new list on a thing, with the files under them. The notes on an
# effort also name its worktrees.
notes_of() {
  {
    printf '%s\n' "$2" "the $1 $2"
    if [ "$1" = effort ] && [ -f "$states/$2" ]; then values worktree "$states/$2"; fi
  } | awk '
    pass == 1 { names[$0]; next }
    /^  / { if (found) print; next }
    {
      found = 0
      if (!seen[$0]++) for (name in names) {
        if (index($0, "find: " name ": ") == 1 || index($0, "find: " name " has ") == 1) found = 1
      }
      if (found) print "  " substr($0, 7)
    }' pass=1 - pass=2 "$choice/again.notes"
}

# Usage: wait_for_end <process ID>. Waits up to 5 seconds, because a folder stays while a program works in it.
wait_for_end() {
  tries=0
  while is_alive "$1" && [ "$tries" -lt 25 ]; do
    sleep 0.2
    tries=$((tries + 1))
  done
}

run_commands() {
  while IFS="$tab" read -r why number group kind size _ name command; do
    if [ "$why" != run ]; then
      say "$number stays, because $why: $name"
      notes_of "$kind" "$name" >&2
      result=skipped
    elif (cd "${HOME:-/}" && sh -c "$command") >"$choice/output" 2>&1 </dev/null; then
      result=ran
      [ "$kind" != program ] || wait_for_end "$name"
    else
      result=failed
    fi
    if [ "$why" = run ] && [ -s "$choice/output" ]; then
      say "$number, the $kind $name, printed:"
      # An effort also prints how much each cache grew, which has no place here.
      sed "/^cache$tab/d; /^effort: the command for the cache /d; s/^/  /" "$choice/output" >&2
    fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$result" "$number" "$group" "$kind" "$size" "$name" >>"$choice/results"
  done <"$choice/compared"
}

# Usage: print_results <1 if the last search worked, or nothing>
print_results() {
  awk -F '\t' -v OFS='\t' -v searched="$1" "$human"'
    pass == 1 { group[$2, $5] = $1; size[$2, $5] = $3; next }
    {
      listed = ($4, $6) in group
      freed = "-"
      # A search that failed does not show that a thing is gone.
      unknown = $1 == "ran" && !listed && !searched
      if ($1 != "skipped" && !unknown && $5 != "-") {
        freed = listed ? (size[$4, $6] == "-" ? 0 : $5 - size[$4, $6]) : ($1 == "failed" ? 0 : $5)
        if (freed < 0) freed = 0
        total += freed
      }
      result = $1
      if (result == "ran") {
        if (unknown) result = "unknown"
        else if ($4 == "cache") result = "cleaned"
        else if (!listed) result = $4 == "program" ? "stopped" : "removed"
        else if (group[$4, $6] != $3 && $4 == "container") result = "stopped"
        else result = "stayed"
      }
      print result, $2, $4, $6, human(freed)
    }
    END { print "total", "-", "-", "-", human(total + 0) }' pass=1 "$choice/after" pass=2 "$choice/results"
}

run() {
  open_choice "$1"
  shift
  choose "$@" >"$choice/chosen" || exit 2
  # This file gets a line after each command, so it shows what ran if something ends this script.
  : >"$choice/results"
  complete=1
  # A list that is not complete is still true for the lines that it has.
  search again || complete=
  compare >"$choice/compared"
  run_commands
  searched=1
  if ! search after; then
    complete='' searched=''
    say "the last search failed in part, so check yourself what is gone"
  fi
  print_results "$searched"
  [ -n "$complete" ] || exit 1
}

case "${1:-}" in
  list)
    shift
    list "$@"
    ;;
  show)
    [ $# = 3 ] || usage
    shift
    show "$@"
    ;;
  run)
    [ $# -ge 3 ] || usage
    shift
    run "$@"
    ;;
  *) usage ;;
esac
