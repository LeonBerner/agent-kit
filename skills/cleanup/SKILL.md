---
name: cleanup
allowed-tools: Bash(sh "${CLAUDE_SKILL_DIR}/scripts/choice.sh" list *), Bash(sh "${CLAUDE_SKILL_DIR}/scripts/choice.sh" show *), Bash(sh "${CLAUDE_PLUGIN_ROOT}/skills/review/scripts/attack-box.sh" status)
disable-model-invocation: true
argument-hint: "[folder]"
description: Find what earlier work left on this machine, such as worktrees, containers, programs, temporary folders and caches, and remove only what the user chooses. Use when the user wants to free space or memory after agents worked on the machine.
---

# Clean up

You show what is there, the user chooses, and a script removes it. The things belong to the user and to other sessions, and
most of them cannot come back. So remove nothing that the user did not choose in this session, after the list.

Run each command below alone, with full paths and without a pipe or a redirect.

## 1. Look

1. Run `sh "${CLAUDE_SKILL_DIR}/scripts/choice.sh" list --session "<your scratchpad folder>" "<folder>"`. This can take a
   minute, and it deletes nothing.
   - The folder is the one that the user named, or else the present one.
   - Leave out `--session` if you have no scratchpad folder.
2. Run `sh "${CLAUDE_PLUGIN_ROOT}/skills/review/scripts/attack-box.sh" status`. It prints `free`, or `in use` with a name
   and the age in minutes.

The first line of the list names the choice folder, which the later commands need. Each other line has a number, the group,
the kind, the size, the age in days, the name and a remark. The notes on stderr say what gets lost and who uses a thing. If
the exit code is 1, the list is not complete. Say so, and name the part that is missing.

If the output is cut, read all of it before you go on: in the file that the tool names, or else in the files `table` and
`list.notes` in the choice folder.

## 2. Show

Write the list in your answer, because the user does not see the output of a command. Make a table for each group that has
lines, in this order. Keep each line and its number. The columns are the number, what it is, the size, the age, and what
gets lost.

| Group | Title | What to say |
| --- | --- | --- |
| `old` | Old | Nobody changed it for seven days, and it holds no work. This is the only group that you recommend |
| `data` | Can hold work or data | Look at each one before you choose it |
| `maybe-in-use` | Maybe in use | It is newer, or a program can use it. The number of a program or a container stops it |
| `age-unknown` | Images, age unknown | No container uses it, but nobody knows how old it is. The next use downloads or builds it again |
| `cache` | Shared caches | All projects use it. The next builds are slow without it |

- **What gets lost:** take it from the notes, and name the files and the commits. If the notes say nothing about a thing,
  say what its kind can hold. Do not guess that it is worthless.
- **Efforts:** the command for an effort also removes the worktrees and the things in Docker that the notes name under it.
  Name each one in "What gets lost" of the effort. If a worktree or an image has a line of its own, add its number, such as
  "also removes 4". If it has none, give the full path or the name. The command also stops the programs of the effort and
  deletes its temporary folder, so say this too, with the path from the notes.
- **Programs:** the name is only the process ID, so add the program and its folder from the notes. If other sessions can
  use it, say so.
- **Temporary folders of sessions:** one line can hold many. Say that an open session can still use its folder, and that
  you can show the folders of a line.
- **By hand:** you cannot remove a line with this remark. Say that the user must do it, and why. But an effort
  with this remark needs a new list, after the user started Docker or closed the session that still runs. The notes name
  the reason.
- **Caches:** repeat the warnings from the notes, such as the builds in the Maven cache that nobody can download again.

After the tables, say:

- which numbers you recommend. These are the ones in "Old". If there are none, recommend nothing.
- the state of the machine for attacks with its name and its age, if it is in use. This command does not remove it.
- what the list could not show, such as Docker if it does not run.
- which folder you searched for worktrees and programs. For more projects, the user can run `/kit:cleanup <folder>` with a
  folder that holds them. Efforts with their programs, temporary folders of sessions, Docker and caches are always from the
  whole machine.

Then ask for the numbers, and stop. Do not use a form with a few options, because it cannot hold the list.

## 3. Let the user choose

- If the user wants to see what is in a line, run
  `sh "${CLAUDE_SKILL_DIR}/scripts/choice.sh" show "<choice folder>" <number>`. It prints a number such as `7.2` for each
  folder, and the user can choose these too.
- Without numbers, the answer must name lines or a whole table, such as "the old ones". If it leaves the choice to you, such
  as "yes", "all" or "what is safe", remove nothing, and ask which numbers.
- If the user asks you which ones in another group can go, give facts about them, but do not recommend one.
- If the user chooses an effort in which a program works, say that the program must stop first, and that the effort then
  needs a new list. A log that the program writes changes the effort, and the script then skips it. Ask if you may stop the
  program, with its number. After that, start again at "Look".
- If the user chooses a cache with a step that must come first, such as `gradle --stop`, tell the user before you
  continue. The step also stops the builds of other sessions, so do not run it without a yes.

## 4. Remove

Run `sh "${CLAUDE_SKILL_DIR}/scripts/choice.sh" run "<choice folder>" <number>...` with exactly the chosen numbers, and
with the longest timeout that you can set. It looks again, skips what changed after the list, and runs only the command that
belongs to each number.

- If the exit code is 1, a search failed in part. For a line with the result `unknown`, look yourself if the thing is gone,
  and change nothing.
- If the command ends early, read `results` in the choice folder. It has a line for each number that is done: `ran`,
  `failed` or `skipped`, then the number and the name. The next one may be done in part. Report this, and make a new list.

Do not remove a thing in another way. If a line has the result `skipped`, `failed` or `stayed`, do not try it again with
another command or with `--force`. Give the reason, and let the user decide. For a new try, start again with a new list.

## 5. Report

- What is gone, what stopped, and what stayed with the reason. For an effort, also name each worktree and
  each thing in Docker that went with it, and each thing that it kept.
- The space that came free. The script gives the sum of the sizes, so it can be too high: images share parts, and a
  worktree can be in the list again as a part of an effort.
- If something in Docker went on a Mac: Docker runs in a virtual machine there, and it may not give the space back to the
  Mac at once.
- A container that stopped keeps its data. A new list shows it under "Can hold work or data".
- No branch was deleted, if a worktree went.
