#!/bin/sh
# Installs the kit plugin from GitHub for the current user. It needs only Claude Code and git.
set -eu

claude plugin marketplace add LeonBerner/agent-kit
claude plugin install kit@agent-kit
