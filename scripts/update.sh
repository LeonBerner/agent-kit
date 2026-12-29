#!/bin/sh
# Updates the kit plugin for the current user. It needs only Claude Code and git.
# Claude Code cannot refresh a marketplace from a SHA-256 repo, so this script then installs the plugin again:
# https://github.com/anthropics/claude-code/issues/117873
set -eu

if output="$(claude plugin marketplace update agent-kit 2>&1)"; then
  printf '%s\n' "$output"
  claude plugin update kit@agent-kit
  exit 0
fi

# Another error, such as no network, must not remove a plugin that works.
case "$output" in
  *"whether this is still the same repository"*) ;;
  *)
    printf '%s\n' "$output" >&2
    exit 1
    ;;
esac

echo "Claude Code cannot refresh a SHA-256 repo, so this script installs the plugin again."
claude plugin marketplace remove agent-kit --scope user
if ! { claude plugin marketplace add LeonBerner/agent-kit && claude plugin install kit@agent-kit; }; then
  echo "update: the plugin is removed, but the new install failed. To install it, run:" >&2
  echo "  claude plugin marketplace add LeonBerner/agent-kit" >&2
  echo "  claude plugin install kit@agent-kit" >&2
  exit 1
fi
