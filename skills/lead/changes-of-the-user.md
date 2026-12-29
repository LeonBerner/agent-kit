# Changes of the user

Changes in the project folder that are not committed belong to the user, unless "Resume" says that they belong to the
effort. Tell the user that you leave them alone, and that no task contains them.

- Do not change, stage, stash or switch anything in the project folder. Do all work in worktrees outside of it, in the
  place that "Worktrees" in `effort.md` says, also "The end" and a change of the `AGENTS.md` of the project,
  on the branch of the plan or of a task.
- Run the checks of the base branch in a worktree too. It has no ignored files, such as `node_modules`. Install first,
  and do not call the base branch broken for that reason.
- For a markdown plan, follow "The branch of the plan" in `effort.md`, and never change the original.
- Claude Code can ask for each edit in a worktree, also in the mode `acceptEdits`, because it is outside of the project
  folder. So right after you make a worktree, tell the user its path, and that `/add-dir <path>` stops these questions in
  that mode. Leave this out only if you know that the mode is auto, or that permission checks are off.
- The name of a file in `git status` is enough if no task touches the file. Do not print its content or its diff, because
  it can be private.
