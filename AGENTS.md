# Instructions for work in this repo

This repo is a Claude Code plugin named `kit`, and the marketplace that lists it. It holds the owner's
opinions on how coding agents work. Codex and OpenCode support comes later.

## Where things go

| You add | Put it in |
| --- | --- |
| A skill or a reusable prompt | `skills/<name>/SKILL.md` |
| A subagent that needs its own context or fewer tools | `agents/<name>.md` |
| A rule that a script can check | `hooks/hooks.json`, with the script in `hooks/` |
| A rule that needs judgement and must apply in every session | `hooks/rules.md` |

## Rules

- **One source.** Write each thing once, in the Claude format. An adapter or a script makes the other
  formats. Never edit generated files by hand.
- **Settings before hooks.** If a tool has a setting for a rule, use the setting. A plugin cannot ship
  user settings, so put the setting in the README under "Settings".
- **Hooks before text.** If a script can decide whether a rule holds, write a hook, not an instruction.
  A model can forget an instruction, but a hook always runs. For example, a hook can check the format of
  a commit title. Keep skills and rules for what needs judgement. When a hook blocks an action, its
  message must say how to fix the problem.
- **Always-on text.** `hooks/rules.md` costs context in every session. Prefer a skill.
- **No symlinks in `skills/` or `agents/`.** Codex drops them without an error. If two skills need the
  same text, put a real file in `shared/` and refer to `../../shared/<file>`.
- **Names.** The `name` field matches the folder or the file name. To use another skill, name it in the
  text.
- **Frontmatter.** Keep each value on one line, so that a small adapter can read it.
- **Plugin agents.** Claude Code ignores `hooks`, `mcpServers`, `permissionMode` and `initialPrompt` in
  them.
- **No `version` in `plugin.json`.** Without it, each commit is an update.
- **Personal, not project.** Add an opinion only if it holds across projects.
- **Writing.** Follow [the writing skill](skills/writing/SKILL.md).

## Checks

Run `test/smoke.sh` before each commit. It does not run a model, so try a new skill in a session too.
