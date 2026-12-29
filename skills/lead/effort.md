# What the effort leaves on the machine

`effort.sh` removes at the end what carries the ID of the effort, and nothing else. So mark each thing when you make it:

- **Begin:** `effort.sh begin <name> <project folder>` prints the ID and the temporary folder of the effort. The name
  has only `a-z`, `0-9` and `-`, and at most 30 characters. Right after it, write the notes `plan` and
  `original-branch`. This is the present branch, unless the effort takes over an older one, as step 5 of "Resume" says.
- **One call at a time:** run the calls that change the same effort one after the other, never at the same time. If not,
  one can lose the line of another, and `remove` then never sees that worktree.
- **Worktrees:** run `effort.sh worktree <ID> <absolute path>` before you make one, and
  `effort.sh made <ID> <absolute path>` right after. Do this also if a script of the project makes it. Do not remove it
  yourself. Make it in the place that the project documents, or else as the new folder `<project folder>-<ID>-<word>`
  beside the project folder. Never make a worktree or a clone in the temporary folder of the effort, because a
  permission rule can allow each edit there without a question.
- **Agents:** give the ID and the temporary folder to each `implementer` and `test-writer`, also for a fix, in each
  permission mode.
- **You:** follow the rules for temporary files, Docker and programs in `agents/implementer.md` yourself.

## Clean up

At "The end", and when the user stops the effort:

1. Stop the agents that still run.
2. If the project folder is on a branch that this effort made, switch it back to the branch in the note
   `original-branch`. If it has uncommitted work, do not switch, and name the branch and the files under "Kept". If it
   is on a task branch that this effort did not make, do not switch either, and name the branch there.
3. Run `effort.sh remove <ID>` from the project folder, without a question. If it keeps something, do not remove that in
   another way.

After `remove`, begin a new effort and copy the notes before any more work, also in the same conversation.

## In the report

- **Kept:** each thing that it kept, with the reason and the files that it names. If the plan has a copy, add the
  original, and say that it can be in the way at the next pull. Add each other temporary folder that an agent used, such
  as the one of the session or one that it made. If the project uses Gradle and `pgrep -f '[G]radleDaemon'` finds a
  daemon, name it too, and say that `gradle --stop` also stops the daemons of other sessions.
- **Caches:** a table with each shared cache, also one that did not grow: its size and its growth in MB or GB, the
  command word for word, and its note. A line of `remove` has the name, the KB at the start, the KB now and the command.
  Say that other sessions can be the cause of a part of the growth. Run such a command only after a yes.
