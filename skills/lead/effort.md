# What the effort leaves on the machine

`effort.sh` removes at the end what carries the ID of the effort, and nothing else. So mark each thing when you make it:

- **Begin:** `effort.sh begin <name> <project folder>` prints the ID and the temporary folder of the effort. The name
  has only `a-z`, `0-9` and `-`, and at most 30 characters. Right after it, write the notes `plan` and
  `original-branch`. This is the present branch, unless the effort takes over an older one, as step 5 of "Resume" says.
- **Branches:** `chore/<effort>-plan`, `chore/<effort>-combined`, `chore/<effort>-fix` and `chore/<effort>-end` are the
  names for a repo that documents no format for branches. If it documents one, use that format with the same last word,
  such as `ai/<effort>-plan`, wherever a file of this skill names such a branch.
- **One call at a time:** run the calls that change the same effort one after the other, never at the same time. If not,
  one can lose the line of another, and `remove` then never sees that worktree.
- **Worktrees:** run `effort.sh worktree <ID> <absolute path>` before you make one, with a path without `..`, and
  `effort.sh made <ID> <absolute path>` right after. Do this also if a script of the project makes it. Do not remove it
  yourself. Make it in the place that the project documents, or else as the new folder `<project folder>-<ID>-<word>`
  beside the project folder. Never make a worktree or a clone in the temporary folder of the effort, because a
  permission rule can allow each edit there without a question.
- **Agents:** give the ID and the temporary folder to each `implementer` and `test-writer`, also for a fix, in each
  permission mode.
- **You:** follow the rules for temporary files, Docker and programs in `agents/implementer.md` yourself.

## The branch of the plan

This is for a markdown plan that is not committed, or that you must change before the first task, such as for
"Critique: ready" or an answer of the gate. It applies in a clean project folder too, because a task that starts from the
base branch does not have the change.

Never change the original. Right after "begin", make a worktree with the branch `chore/<effort>-plan` from the base
branch, and write a copy of the plan there, with what the gate adds. From then on only the copies count. With a yes to
commits, commit only this copy and the `AGENTS.md`, and handle the branch like a finished task on which each task depends.
Without a yes, the copy stays there uncommitted.

## Clean up

At "The end", and when the user stops the effort:

1. Stop the agents that still run.
2. If each task is finished and the plan is in markdown, write "The end: done" in its copy on the branch of the fix, or
   else on the branch of the last task to merge, and not on the combined branch. With a yes to commits, commit it there
   before `remove`, and push it if that branch is pushed. If not, the line keeps the worktree, or looks like a change of
   the user later. If that branch is merged already, do not commit or push there. Fetch, make the branch
   `chore/<effort>-end` from the updated base branch, and commit the line there. Handle its push and its pull request like
   those of a task, and name it in the report as one to merge.
3. If the project folder is on a branch that this effort made, switch it back to the branch in the note
   `original-branch`. If it has uncommitted work, do not switch, and name the branch and the files under "Kept". If it
   is on a task branch that this effort did not make, do not switch either, and name the branch there.
4. Run `effort.sh remove <ID>` from the project folder, without a question. If it keeps something, do not remove that in
   another way.

After `remove`, begin a new effort and copy the notes before any more work, also in the same conversation.

## In the report

- **Before you merge:** in the project folder, compare `git status --short -uall` with
  `git diff --name-only HEAD...<branch>`. Take the branch of the fix, or else the combined one. If there is none, such as
  when the user stopped the effort, do it for the branch of each task. Do it also if all is merged, because the next pull
  has the same problem. Name each file that is in both, such as the original of a plan that nobody committed. Say that git
  refuses the merge or the pull because of this file, such as with "untracked working tree files would be overwritten by
  merge". Say what the user does first, with the command: move or delete an untracked file, and commit or stash a changed
  one. If no file is in both, leave this heading out.
- **Kept:** each thing that it kept, with the reason and the files that it names. Add each branch that stays and that the
  user does not need, such as the combined one, with the command that deletes it. Add each other temporary folder that an
  agent used, such as the one of the session or one that it made. If the project uses Gradle and
  `pgrep -f '[G]radleDaemon'` finds a daemon, name it too, and say that `gradle --stop` also stops the daemons of other
  sessions.
- **Caches:** only each shared cache that grew by 1 MB or more: its growth and its size in MB or GB, the command word for
  word, and its note with the warning. Say that other sessions can be the cause of a part of the growth. If none grew,
  write only one short sentence. A line of `remove` has the name, the KB at the start, the KB now and the command, so
  the growth is the difference. With `-` at the start, it is unknown, so say that. Run such a command only after a yes.
