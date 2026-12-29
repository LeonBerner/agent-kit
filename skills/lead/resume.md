# Resume

Steps 1 to 5 are the steps below. Step 6 is a step of "Before the first task". In the points after the steps, a step is
one of "For each task", unless the text names another section.

Compare the status in the plan, the issues and the notes with `git status`, the branches, the worktrees, the log and the
pull requests. If they disagree, trust git. Correct the record only after step 6 of "Before the first task".

Another session can work on this plan at the same time. So find the ID of the effort in this order:

1. Take only an ID that stands beside a task that you continue, or beside the done tasks if only "The end" is left. Look
   in the plan, in the comments, and in the notes of each effort whose note `plan` names this plan. For a markdown plan,
   look also in its copy on `chore/<effort>-plan`, on `chore/<effort>-fix` and `chore/<effort>-end`, on each task branch
   and in each worktree, with the uncommitted changes. "Branches" in `effort.md` says which other names these can have.
   If the plan or one of the copies has "The end: done", the effort reached "The end". Take also the ID of an effort
   that is not finished and whose note `plan` names this plan, even if it has no task yet. An effort without a task has
   all open tasks of the plan. If more than one ID fits, do steps 3 and 4 for each, and continue with the newest one
   that `resume` allows. Leave the tasks alone of each one that it refuses with code 5.
2. If there is none, take one from `effort.sh list` only if its file
   `${XDG_STATE_HOME:-$HOME/.local/state}/agent-kit/<ID>` names a worktree of such a task, or if the user confirms it.
   The same project folder or a similar name proves nothing.
3. If the file of the effort has no line `owner`, ask the user if another session still works on the effort, unless
   they already said that it ended. Without a clear answer that it ended, leave its tasks alone.
4. If step 3 did not stop you, and the effort did not reach "The end", run `effort.sh resume <ID>`, also if its status
   is `kept`. At code 5, leave the tasks of the effort alone, and tell the user what the message says. If step 3 or code
   5 stopped you, begin a new effort only for tasks that are not of that effort. In all other cases without a resumed
   effort, begin a new one in step 6, copy the notes of the old one, and write the new ID beside each task that you
   continue. Name the old one under "Kept", unless it is finished, and do not remove its things.
5. Write the notes `plan` and `original-branch` if one is missing in the effort, resumed or new. A new effort that takes
   over an older one also takes over its original branch, and not the present one. The original branch is in the notes,
   or beside the tasks in the plan or in a comment. If nothing records it, use the present branch, unless the effort
   made that branch. Only then ask the user.

- Continue a branch that has work, and do not start the task again. Uncommitted changes belong to the effort only on an
  unfinished branch that it made: of a task before its commit in step 7, of the plan before its commit, or
  `chore/<effort>-combined`, `chore/<effort>-fix` and `chore/<effort>-end` of "The end" before theirs. All others belong
  to the user, also on the branch of a finished task. If you cannot tell, ask before you touch them.
- If a branch or a pull request that you take over, build on or combine is from outside, follow "Ask before you run a
  change from outside" in the `review` skill before you check it out, start an agent on it or run a check. After a yes,
  give each agent the same copies and names as the `reviewer`. After a no, leave the task and report it.
- For each task that you continue, look in the record for what a test writer left, before you start an `implementer`.
  Give a new `test-writer` the task and the diff that exists, and continue as in step 2, if there is only "test writer
  started", if git no longer has the tree of the snapshot, or if the task needs a test writer and has neither.
- Give a new `implementer` what step 3 of "For each task" says, the diff that exists, and the list of test files from
  the record, if there is one. Say that these files must not change. It finishes the task, and then you continue with
  step 4.
- A task that is not finished still needs all steps from step 4 on, also if its code is complete. So decide in step 5 if
  it needs a `reviewer`, as for a new task. In doubt, no earlier review counts.
- Do not build, review or critique a finished task again.
- If a finished task or the epic still has an open issue, ask as in step 5 of "Before the first task", and follow "Close
  the issues" in `shared/tracker.md`. If nothing else is left, begin no new effort for this.
