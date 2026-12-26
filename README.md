# agent-kit

Opinionated skills, subagents and working rules for coding agents, as one Claude Code plugin.

## Install

On a machine with a clone, add the clone. Claude Code then reads your working copy.

```sh
claude plugin marketplace add ~/dev/agent-kit
claude plugin install kit@agent-kit
```

On another machine, add the GitHub repo:

```sh
claude plugin marketplace add LeonBerner/agent-kit
claude plugin install kit@agent-kit
```

To load your edits from a clone, start a new session or run `/reload-plugins`. To update an install
from GitHub:

```sh
claude plugin marketplace update agent-kit
claude plugin update kit@agent-kit
```

## Settings

The plugin cannot set these. Add them to `~/.claude/settings.json`:

```json
{
  "attribution": false
}
```

This turns off the `Co-Authored-By` trailer, the pull request text and the session link. It needs Claude
Code 2.1.281 or later. If a project wants attribution, set `attribution` in its `.claude/settings.json`,
which has priority over the user settings.

## What is in it

| Part | Use |
| --- | --- |
| `/kit:writing` | Write in about 80% Simplified Technical English |
| `/kit:commit` | Branch, commit and title a pull request |
| `kit:reviewer` | Review a change with read-only tools and a fresh context |
| `hooks/rules.md` | Four working rules that load in every session |

## Other tools

Codex can install the skills from this repo with `codex plugin marketplace add LeonBerner/agent-kit`
and `codex plugin add kit@agent-kit`. It does not load the subagent. OpenCode needs an adapter that
does not exist yet. Do not point OpenCode at `agents/`, because OpenCode 1.19.4 then rejects its whole
config.
