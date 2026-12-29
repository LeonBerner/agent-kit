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

test/git-rules.sh
test/attacker-rules.sh
test/attacker-mode.sh
test/effort.sh
test/cleanup-find.sh
test/cleanup-choice.sh
test/design-check.sh
test/update.sh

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
