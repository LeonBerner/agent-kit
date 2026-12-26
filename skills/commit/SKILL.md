---
name: commit
model: haiku
description: The user's rules for branches, commits and pull request titles. Use when the user asks you to commit, push, or open a pull request.
---

# Commit

If the project has its own commit rules, follow those rules.

1. Commit and push only when the user asks.
2. If you are on the default branch, create a branch first. A repo with no commits is the exception.
3. Read `git status` and the diff. Stage only the files that belong to the change.
4. Make sure that the diff holds no secret.
5. Run the checks that the project names for a commit. If you skip a check, say so.
6. Write the message:
   - Use a Conventional Commit title, such as `fix(auth): reject an expired token`.
   - Say in the body why the change exists. The diff already shows what changed.
   - Follow the `writing` skill.
7. Use a Conventional Commit as the title of a pull request too. A squash merge makes it the commit
   title.
