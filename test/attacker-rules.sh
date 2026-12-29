#!/usr/bin/env bash
# Runs on any machine, as the current user. It calls the hook in a copy of the kit and starts no machine.
set -euo pipefail

cd "$(dirname "$0")/.."

work="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$work"' EXIT
kit="$work/a kit"
mkdir -p "$kit/skills/review" "$work/project" "$work/home"
cp -R hooks "$kit/hooks"
cp -R skills/review/scripts "$kit/skills/review/scripts"
tools="$(sed -n 's/^tools: *//p' agents/attacker.md 2>/dev/null | tr -d ' ' | tr ',' '\n' | sort | xargs || true)"

hook="$kit/hooks/attacker-rules.sh"
box="$kit/skills/review/scripts/attack-box.sh"
folder="$work/kit-attack.a1B2c3"
good="sh \\\"$box\\\" run issue-12 try_1.sh"
mkdir -p "$folder/sub"
cd "$work/project"
export XDG_STATE_HOME="$work/state" HOME="$work/home"
call=(sh "$hook")
failures=0

wrong() {
  echo "attacker-rules: $*" >&2
  failures=$((failures + 1))
}

# Usage: hold_lock <state folder> <text for lock/folder>
hold_lock() {
  mkdir -p "$1/kit-attack/lock"
  echo "$2" >"$1/kit-attack/lock/folder"
}

# Usage: check_input <allowed|blocked|ignored> <what> <input of the hook>
check_input() {
  local code=0 out
  "${call[@]}" <<<"$3" >"$work/out" 2>"$work/err" || code=$?
  out="$(tr -d ' \n' <"$work/out")"
  case "$1" in
    allowed)
      [[ "$code" == 0 && "$out" == '{"hookSpecificOutput":{'*'}}' &&
        "$out" == *'"hookEventName":"PreToolUse"'* && "$out" == *'"permissionDecision":"allow"'* ]]
      ;;
    blocked) [[ "$code" == 2 && -s "$work/err" ]] ;;
    ignored) [[ "$code" == 0 && ! -s "$work/out" && ! -s "$work/err" ]] ;;
  esac || wrong "expected $1, got exit code $code and '$out': $2"
}

# Usage: check <expected> <what> <agent, or "" for the main session> <tool> <tool input as JSON>
check() {
  local input="{\"session_id\":\"s\",\"cwd\":\"$work/project\",\"permission_mode\":\"default\""
  [[ -z "$3" ]] || input+=",\"agent_id\":\"a\",\"agent_type\":\"$3\""
  input+=",\"hook_event_name\":\"PreToolUse\",\"tool_name\":\"$4\",\"tool_input\":$5,\"tool_use_id\":\"t\"}"
  check_input "$1" "$2" "$input"
}

# Usage: runs <expected> <command as JSON text>
runs() {
  check "$1" "the command $2" kit:attacker Bash "{\"command\":\"$2\",\"description\":\"Test\"}"
}

# Usage: writes <expected> <path as JSON text>
writes() {
  check "$1" "a write to $2" kit:attacker Write "{\"file_path\":\"$2\",\"content\":\"x\"}"
}

# Without a machine, the attacker runs and writes nothing.
runs blocked "$good"
writes blocked "$folder/try.sh"

# A start that did not end can leave the file empty.
hold_lock "$XDG_STATE_HOME" ""
writes blocked "/try.sh"

hold_lock "$XDG_STATE_HOME" "$folder"

# With a machine, it runs an attack script.
runs allowed "$good"
runs allowed "sh \\\"$box\\\" run A.b_c-9 9-c_b.A"
check allowed "a run with a timeout" kit:attacker Bash \
  "{\"description\":\"Say \\\"hi\\\"; then stop\",\"timeout\":360000,\"command\":\"$good\"}"

# It runs nothing else.
runs blocked "touch x"
runs blocked ""
runs blocked "sh \\\"$box\\\" stop issue-12"
runs blocked "sh \\\"$box\\\" delete"
runs blocked "sh \\\"$box\\\" start issue-12 $work/project HEAD"
runs blocked "sh \\\"$box\\\" run issue-12"
runs blocked "sh \\\"$box\\\" run issue-12 try.sh more"
runs blocked "sh \\\"$work/other/skills/review/scripts/attack-box.sh\\\" run issue-12 try.sh"
runs blocked "sh \\\"skills/review/scripts/attack-box.sh\\\" run issue-12 try.sh"
runs blocked "sh '$box' run issue-12 try.sh"
runs blocked "bash \\\"$box\\\" run issue-12 try.sh"
runs blocked "sh -x \\\"$box\\\" run issue-12 try.sh"
runs blocked "PATH=. $good"
runs blocked "cd /tmp && $good"
runs blocked "touch x\\n$good"
runs blocked "sh \\\"$box\\\" run \$(touch x) try.sh"
for end in "; touch x" " && touch x" " || touch x" " | tee x" " > x" " < x" " &" " # x" "\\ntouch x" "\\r\\ntouch x" \
  "\\u000atouch x" "\\u003btouch x" "\$(touch x)" "\`touch x\`" "\$HOME" "/../x" "*" "\\\"\\\"" "'x'" "\\\\"; do
  runs blocked "$good$end"
done

# It cannot leave the sandbox of Claude Code.
check blocked "a run without the sandbox" kit:attacker Bash \
  "{\"command\":\"$good\",\"description\":\"Test\",\"dangerouslyDisableSandbox\":true}"
check allowed "a run that keeps the sandbox" kit:attacker Bash \
  "{\"command\":\"$good\",\"description\":\"Test\",\"dangerouslyDisableSandbox\":false}"

# It writes a file directly in the folder of the attacks, with any content.
writes allowed "$folder/try-1.sh"
content="{\\\"agent_type\\\":\\\"kit:reviewer\\\",\\\"file_path\\\":\\\"/etc/x\\\"}\\n\\tprintf '%s\\\\n' \$(id); \\\\"
check allowed "a write with quotes, lines and JSON in its content" kit:attacker Write \
  "{\"file_path\":\"$folder/try.sh\",\"content\":\"$content\"}"
check allowed "a write with the content before the path" kit:attacker Write \
  "{\"content\":\"$content\",\"file_path\":\"$folder/try.sh\"}"

# It writes nowhere else.
writes blocked "$work/project/x"
writes blocked "x"
writes blocked ""
writes blocked "$folder"
writes blocked "$folder/"
writes blocked "$folder/.."
writes blocked "$folder/../x"
writes blocked "$folder/sub/x"
writes blocked "$folder-2/x"
writes blocked "$work/project$folder/x"

# Text in another field does not decide. Claude Code escapes the quotes in it.
quoted="\\\"command\\\":\\\"sh \\\\\\\"$box\\\\\\\" run issue-12 try.sh\\\""
for fields in \
  "\"command\":\"touch x\",\"description\":\"$quoted\"" \
  "\"description\":\"$quoted\",\"command\":\"touch x\"" \
  "\"description\":\"$good\""; do
  check blocked "an accepted command in another field: $fields" kit:attacker Bash "{$fields}"
done
quoted="\\\"file_path\\\":\\\"$folder/x\\\""
for fields in \
  "\"file_path\":\"$work/project/x\",\"content\":\"$quoted\"" \
  "\"content\":\"$quoted\",\"file_path\":\"$work/project/x\""; do
  check blocked "an accepted path in another field: $fields" kit:attacker Write "{$fields}"
done

# What the hook cannot read, and an error in the hook itself, block the attacker too.
check blocked "another tool" kit:attacker Edit \
  "{\"file_path\":\"$folder/try.sh\",\"old_string\":\"a\",\"new_string\":\"b\"}"
check blocked "a command that is not text" kit:attacker Bash "{\"command\":7}"
check_input blocked "input that ends early" \
  "{\"agent_type\":\"kit:attacker\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sh"
check_input blocked "input with spaces" \
  "{ \"agent_type\" : \"kit:attacker\", \"tool_name\" : \"Bash\", \"tool_input\" : { \"command\" : \"touch x\" } }"
check_input blocked "input that names the agent last" \
  "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"touch x\"},\"agent_type\":\"kit:attacker\"}"
call=(env -u HOME -u XDG_STATE_HOME sh "$hook")
runs blocked "touch x"
writes blocked "$folder/try.sh"
call=(env PATH=/nonexistent /bin/sh "$hook")
runs blocked "touch x"
writes blocked "$work/project/x"

# Without XDG_STATE_HOME, the lock is below the home folder.
hold_lock "$HOME/.local/state" "$folder"
call=(env -u XDG_STATE_HOME sh "$hook")
runs allowed "$good"
writes allowed "$folder/try.sh"
call=(sh "$hook")

# The normal permissions apply to everybody else.
for agent in "" kit:implementer attacker other:attacker other-kit:attacker kit:attacker-2; do
  check ignored "a command of '$agent'" "$agent" Bash "{\"command\":\"touch x\"}"
  check ignored "a write of '$agent'" "$agent" Write \
    "{\"file_path\":\"$folder/x\",\"content\":\"x\"}"
done
mention="\\\"agent_type\\\":\\\"kit:attacker\\\""
check ignored "a write of the main session that only mentions the attacker" "" Write \
  "{\"file_path\":\"$work/project/x\",\"content\":\"$mention\"}"
check_input ignored "empty input" ""

# Prints the command that hooks.json has for this hook before a call of the tool.
registered() {
  awk -v tool="$1" '
    /^ *"[A-Za-z]+": *\[/ && !/"hooks"/ { split($0, part, "\""); event = part[2]; matcher = "*" }
    /"matcher":/ { split($0, part, "\""); matcher = part[4] }
    /"command":.*attacker-rules\.sh/ && event == "PreToolUse" &&
      (matcher == "*" || index("|" matcher "|", "|" tool "|")) {
      sub(/^[^:]*: *"/, ""); sub(/",? *$/, ""); gsub(/\\"/, "\""); print
    }' "$kit/hooks/hooks.json"
}

# Claude Code calls the hook for each tool of the attacker that can change something.
[[ "$tools" == "Bash Glob Grep Read Write" ]] || wrong "expected other tools in agents/attacker.md than '$tools'"
export CLAUDE_PLUGIN_ROOT="$kit"
call=(sh -c "$(registered Bash)")
runs allowed "$good"
runs blocked "touch x"
call=(sh -c "$(registered Write)")
writes allowed "$folder/try.sh"
writes blocked "$work/project/x"

# Without these fields, Claude Code lets the call through if the hook fails, and waits 600 seconds for it.
entry="$(awk '
  /^ *\{/ { entry = "" }
  { entry = entry $0 }
  /^ *\}/ { if (entry ~ /attacker-rules\.sh/) print entry; entry = "" }' "$kit/hooks/hooks.json")"
[[ "$entry" == *'"onFailure": "block"'* ]] || wrong "expected '\"onFailure\": \"block\"' for the hook in hooks.json"
[[ "$entry" == *'"timeout": 30'[!0-9]* ]] || wrong "expected '\"timeout\": 30' for the hook in hooks.json"

[[ "$failures" == 0 ]] || exit 1
echo "attacker-rules: ok"
