#!/bin/sh
# Claude Code runs this before each Bash and Write call, as the current user. It decides only for the agent kit:attacker:
# it approves an attack in the virtual machine of attack-box.sh and a script for one, and blocks everything else.
# If you change this, compare it with the comment about the hook in skills/review/scripts/attack-box.sh.
#
# Exit codes: 0 with an approval on stdout, 0 without output for any other caller, 2 with the reason on stderr.
set -u
LC_ALL=C
export LC_ALL

# The caller must be known also if no tool is in the PATH, so this uses only the shell.
input=
while IFS= read -r line || [ -n "$line" ]; do
  input="$input$line "
done

# Inside a JSON string each quote has a backslash, so these patterns match only real fields.
case "$input" in
  *'"agent_type":"kit:attacker"'*) ;;
  *'"agent_type"'*'"kit:attacker"'*)
    printf '%s\n' "$input" | grep -Eq '"agent_type"[[:space:]]*:[[:space:]]*"kit:attacker"'
    [ $? != 1 ] || exit 0
    ;;
  *) exit 0 ;;
esac

# Claude Code before 2.1.295 ignores "onFailure" in hooks.json, and lets the call pass at any other exit code. So each
# error from here on must end with 2.
trap 'exit 2' EXIT

block() {
  printf '%s\n' "$1" >&2
  exit 2
}

approve() {
  trap - EXIT
  echo '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow"}}'
  exit 0
}

# Prints the value of a field as it is in the JSON, with its quotes, or nothing if there is no such field.
# It uses awk, because a pattern of the shell can take minutes on a long text, and the hook has only 30 seconds.
field() {
  printf '%s\n' "$input" | awk -v key="\"$1\":" '{
    start = index($0, key)
    if (!start) exit 0
    rest = substr($0, start + length(key))
    if (index(rest, key) || !match(rest, /^("([^"\\]|\\.)*"|[a-z]+)/)) exit 1
    print substr(rest, 1, RLENGTH)
  }'
}

plain_name() {
  case "$1" in
    '' | .* | -* | *[!A-Za-z0-9._-]*) return 1 ;;
  esac
}

# A path with one of these characters looks different in JSON or in double quotes, so the comparisons would be wrong.
plain_path() {
  case "$1" in
    *[\"\\\$\`[:cntrl:]]*) return 1 ;;
    /*) ;;
    *) return 1 ;;
  esac
}

check_command() {
  only="$no_own_machine Otherwise run only this, on one line and with nothing else: \
sh \"$box\" run <name> <script name>"
  sandbox="$(field dangerouslyDisableSandbox)" || block "The call cannot be read. $only"
  case "$sandbox" in
    '' | false) ;;
    *) block "The attacker cannot leave the sandbox. Leave out dangerouslyDisableSandbox." ;;
  esac
  command="$(field command)" || block "The command cannot be read. $only"
  start="\"sh \\\"$box\\\" run "
  case "$command" in
    "$start"*' '*'"') ;;
    *) block "The attacker cannot run this command. $only" ;;
  esac
  names="${command#"$start"}"
  names="${names%\"}"
  if ! plain_name "${names%% *}" || ! plain_name "${names#* }"; then
    block "The two names can have only letters, digits, '.', '_' and '-', and start with none of '.' and '-'. $only"
  fi
}

check_file() {
  only="$no_own_machine Otherwise write only a script directly in $folder, \
with letters, digits, '.', '_' and '-' in its name"
  file="$(field file_path)" || block "The path cannot be read. $only."
  case "$file" in
    "\"$folder/"*'"') ;;
    *) block "The attacker cannot write this file. $only." ;;
  esac
  name="${file#"\"$folder/"}"
  plain_name "${name%\"}" || block "The attacker cannot write a file with this name. $only."
}

box="$(cd "${0%/*}/.." && pwd)/skills/review/scripts/attack-box.sh"
plain_path "$box" || block "The path of the kit has a character that this check cannot compare. Run nothing, and say so."

# The lock can belong to another session, and the input of the hook does not say which one the attacker works for.
no_own_machine="If your prompt gave you no machine, run and write nothing, and report the openings."
no_machine="No virtual machine runs for attacks. Run and write nothing, and report the openings that you see in the code."
state="${XDG_STATE_HOME:-${HOME:+$HOME/.local/state}}"
folder=
[ -z "$state" ] || [ ! -f "$state/kit-attack/lock/folder" ] || IFS= read -r folder <"$state/kit-attack/lock/folder"
case "$folder" in
  /*/kit-attack.*) plain_path "$folder" || block "$no_machine" ;;
  *) block "$no_machine" ;;
esac

tool="$(field tool_name)" || tool=
case "$tool" in
  '"Bash"') check_command ;;
  '"Write"') check_file ;;
  *) block "The attacker can use only Read, Grep, Glob, Write and Bash." ;;
esac
approve
