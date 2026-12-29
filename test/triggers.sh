#!/usr/bin/env bash
# Asks a real model the requests in evals/, and prints which skills started and what it cost, about 4 USD for all.
# Extra options go to `claude plugin eval`, such as: test/triggers.sh --case 'plan-*'
set -euo pipefail

cd "$(dirname "$0")/.."

fail() {
  echo "triggers: $*" >&2
  exit 1
}

# Claude Code ignores a word that belongs to no option, so `plan-fits` alone would start all the cases and cost money.
before=word
for argument in "$@"; do
  [[ "$argument" == -* || "$before" == -* ]] || fail "'$argument' belongs to no option. To run one case, use --case <name>"
  before="$argument"
done

# This version brought --disallow-tools.
needed=2.1.299
command -v claude >/dev/null || fail "install Claude Code $needed or later"
version="$(claude --version | cut -d ' ' -f 1)"
[[ "$(printf '%s\n' "$needed" "$version" | sort -V | head -n 1)" == "$needed" ]] ||
  fail "Claude Code $version is too old. Run 'claude update' to get $needed or later"
claude auth status >/dev/null 2>&1 || fail "Claude Code is not logged in. Run 'claude auth login'"

# The runs get only tools that read, so a request cannot change anything on this machine. A run stops at the max_turns of
# its case. The table then has the note "Reached maximum number of turns", which is fine if the case ends in -fits. If it
# ends in -other, raise its max_turns, because the skill could have started later. Claude Code keeps the folder of such a
# run and prints its name.
exec claude plugin eval . --trust-plugin --no-publish --ablation none --disallow-tools Agent --runs 3 --threshold 0.66 \
  --max-cost-usd 10 --concurrency 4 "$@"
