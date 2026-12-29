# Changes of the user

Changes in the project folder that are not committed belong to the user, unless "Resume" says that they belong to the
effort. Tell the user that you leave them alone, and that no task contains them.

- Do not change, stage, stash or switch anything in the project folder. Do all work in worktrees outside of it, in the
  place that "Worktrees" in `effort.md` says, also "The end" and a change of the `AGENTS.md` of the project,
  on the branch of the plan or of a task.
- Run the checks of the base branch in a worktree too. It has no ignored files, such as `node_modules`. Install first,
  and do not call the base branch broken for that reason.
- If a markdown plan is not committed, or the gate changes it, never change the original. Right after "begin", make a
  worktree with the branch `chore/<effort>-plan` from the base branch, and write a copy of the plan there, with what the
  gate adds. From then on only the copies count. With a yes to commits, commit only this copy and the `AGENTS.md`, and
  handle the branch like a finished task on which each task depends. Without a yes, the copy stays there uncommitted.
