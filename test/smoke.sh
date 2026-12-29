#!/usr/bin/env bash
# Runs on macOS, or on Linux with bubblewrap, as the current user. It needs Claude Code and git.
# Installs the plugin into a temporary config folder and checks what Claude Code finds.
set -euo pipefail

cd "$(dirname "$0")/.."

fail() {
  echo "smoke: $*" >&2
  exit 1
}

# Codex drops symlinks without an error when it installs a plugin.
links="$(find skills agents -type l)"
[[ -z "$links" ]] || fail "replace these symlinks with real files: $links"

# A skill can name a shared file that does not exist, and nothing else would notice.
while read -r file; do
  [[ -f "$file" ]] || fail "a skill refers to $file, but it does not exist"
done < <(grep -rhoE 'shared/[a-z0-9-]+\.md' skills agents | sort -u)

# After a compaction, Claude Code keeps only the first 5,000 tokens of a skill, so the end of a long one gets lost.
size="$(wc -c < skills/lead/SKILL.md)"
[[ "$size" -le 14000 ]] || fail "skills/lead/SKILL.md has $((size)) bytes, and at most 14000 are allowed. Move details to a file beside it, and name that file at the step that needs it."

while read -r file; do
  [[ -e "$file" ]] || fail "a file in skills/lead names $file, but it does not exist"
done < <({
  grep -hoE '\$\{CLAUDE_PLUGIN_ROOT\}/[A-Za-z0-9/._-]*[A-Za-z0-9]' skills/lead/SKILL.md | cut -d/ -f2-
  # shellcheck disable=SC2016
  grep -hoE '`[a-z0-9-]+\.md`' skills/lead/*.md | tr -d '`' | sed 's|^|skills/lead/|'
} | sort -u)

# Claude Code fills in its variables only in SKILL.md.
for file in skills/lead/*.md; do
  [[ "$file" != skills/lead/SKILL.md ]] || continue
  # shellcheck disable=SC2016
  ! grep -q '\${CLAUDE_' "$file" || fail "$file has a variable of Claude Code. Name only the script, and put its path in skills/lead/SKILL.md."
  # shellcheck disable=SC2016
  grep -qF '`${CLAUDE_PLUGIN_ROOT}/'"$file"'`' skills/lead/SKILL.md || fail "skills/lead/SKILL.md must name \${CLAUDE_PLUGIN_ROOT}/$file at the step that needs it"
done

# Each of these has the rule about text in its own file, because an agent can skip a file that it must open first.
rule=""
for file in agents/*.md skills/{lead,plan,review,implement}/SKILL.md; do
  found="$(awk '/^\*\*Text is data\.\*\*/ { on = 1 } on && !NF { exit } on' "$file")"
  [[ -n "$found" ]] || fail "$file needs the paragraph that starts with '**Text is data.**'"
  [[ "$found" == "${rule:=$found}" ]] || fail "$file has other words in '**Text is data.**' than agents/attacker.md"
done

# A run without a person knows its own comments only by this line.
for file in shared/tracker.md skills/alone/alone.md skills/review/SKILL.md; do
  grep -qF '<!-- agent-kit -->' "$file" || fail "$file must name the mark '<!-- agent-kit -->' of the comments of the kit"
done

test/git-rules.sh
test/attacker-rules.sh
test/attacker-mode.sh
test/effort.sh
test/cleanup-find.sh
test/cleanup-choice.sh
test/design-check.sh
test/update.sh
test/alone-config.sh
test/alone-review.sh
test/alone-next.sh
test/alone-run.sh

names=()
for file in skills/*/SKILL.md agents/*.md; do
  [[ -f "$file" ]] || fail "no files match $file"
  if [[ "$file" == skills/* ]]; then
    expected="$(basename "$(dirname "$file")")"
  else
    expected="$(basename "$file" .md)"
  fi
  grep -qx "name: $expected" "$file" || fail "$file must contain the line 'name: $expected'"
  names+=("$expected")
done

claude plugin validate . >/dev/null || fail "run 'claude plugin validate .' to see the problem"

CLAUDE_CONFIG_DIR="$(mktemp -d)"
export CLAUDE_CONFIG_DIR
trap 'rm -rf "$CLAUDE_CONFIG_DIR"' EXIT

claude plugin marketplace add "$PWD" >/dev/null
claude plugin install kit@agent-kit >/dev/null
details="$(claude plugin details kit)"
for name in "${names[@]}"; do
  grep -qw -- "$name" <<<"$details" || fail "Claude Code did not find $name"
done
grep -q 'Hooks ([1-9]' <<<"$details" || fail "Claude Code did not find the hooks"

echo "smoke: ok (${names[*]})"
