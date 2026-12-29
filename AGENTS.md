# Personal preferences

Before you start, read `AGENTS.local.md` in the root of this repo, if it exists. It holds the personal preferences of
the user. If it disagrees with this file, follow `AGENTS.local.md`.

Git does not copy the file to a worktree. If you work in a worktree, read the file in the main clone.

# Instructions for work in this repo

This repo is a Claude Code plugin named `kit`, and the marketplace that lists it. It holds the owner's
opinions on how coding agents work. Codex and OpenCode support comes later.

## Where things go

| You add | Put it in |
| --- | --- |
| A skill or a reusable prompt | `skills/<name>/SKILL.md` |
| An opinion on a language, framework or tool | `skills/implement/stacks/<name>.md` |
| A subagent that needs its own context or fewer tools | `agents/<name>.md` |
| A rule that a script can check | `hooks/hooks.json`, with the script in `hooks/` |
| A rule that needs judgement and must apply in every session | `hooks/rules.md` |
| A script that a user of the plugin runs | `scripts/<name>.sh` |

## Rules

- **One source.** Write each thing once, in the Claude format. An adapter or a script makes the other
  formats. Never edit generated files by hand.
- **Settings before hooks.** If a tool has a setting for a rule, use the setting. A plugin cannot ship
  user settings, so put the setting in the README under "Settings".
- **Hooks before text.** If a script can decide whether a rule holds, write a hook, not an instruction.
  A model can forget an instruction, but a hook always runs. For example, a hook can check the format of
  a commit title. Keep skills and rules for what needs judgement. When a hook blocks an action, its
  message must say how to fix the problem.
- **Few dependencies.** A hook or a script needs only a POSIX shell, git and the standard Unix tools. Do
  not add Python, Node, `jq` or a package. If a check needs a parser, look for a simpler check first.
  There are three exceptions. `skills/review/scripts/attack-box.sh` also needs Colima, the Docker command and `nc`. The
  scripts in `skills/alone/scripts/` also need `gh` and `claude`. And a script can use a tool that it cleans up after,
  such as Docker. If the tool is missing, the script skips it.
- **Always-on text.** `hooks/rules.md` costs context in every session. Prefer a skill.
- **No symlinks in `skills/` or `agents/`.** Codex drops them without an error. If two skills need the
  same text, put a real file in `shared/` and refer to `../../shared/<file>`.
- **Stack files.** Write one file for each part, such as `react.md` and `pnpm.md`, so that they combine. Start it with a
  "Use when:" line. Add a line only if an agent would do it wrong without the line. Base it on the official
  documentation, not on the code of one project. Add a file when the owner starts to use the stack.
- **Look and feel.** One system for each app: the `design` skill has the rules, and `prototype` makes the playbook.
- **Names.** The `name` field matches the folder or the file name. To use another skill, name it in the
  text.
- **Frontmatter.** Keep each value on one line, so that a small adapter can read it.
- **Models.** Set `model` only where a smaller model did the job well in a test. Use an alias, such as `haiku`.
  Leave it out for design and judgement, so that the part uses the model of the session. In a skill, `model`
  works only when the user types the command.
- **Plugin agents.** Claude Code ignores `hooks`, `mcpServers`, `permissionMode` and `initialPrompt` in
  them.
- **No `version` in `plugin.json`.** Without it, each commit is an update.
- **Evidence.** Add a line only for something that an agent did wrong. Run the same prompt with and without the line, and
  leave it out if the result is the same.
- **Personal, not project.** Add an opinion only if it holds across projects.
- **Writing.** Follow [the writing skill](skills/writing/SKILL.md).
- **Instructions for agents.** Write them in this file. Do not add a `CLAUDE.md`, because Claude Code then ignores
  `AGENTS.md`.

## Docs

- `README.md`: what the repo is, the first setup and the daily commands, with links to the runbooks
- `docs/runbooks/<name>.md`: the steps for one job. Name the file after the job, such as `add-an-adapter.md`.
- `docs/`: all other docs

Before you add a doc, look for one that covers the topic, and update it instead. Create `docs/` when the first doc needs
it. If a change makes a doc wrong, update that doc in the same task.

## Checks

Run `test/smoke.sh` before each commit. It does not run a model, so try a new skill in a session too.

After a change of `attack-box.sh` or `attack.Dockerfile` in `skills/review/scripts/`, also run `test/attack-box.sh`. It
starts a real virtual machine and takes about 10 minutes, so `test/smoke.sh` does not run it.

Before you change the `description` of a skill, or add a skill that Claude can start by itself, add or correct its
cases in `evals/`. After the change, run `test/triggers.sh`. It asks a real model and costs about 4 USD, so
`test/smoke.sh` does not run it. To run one case, use `test/triggers.sh --case <name>`.
