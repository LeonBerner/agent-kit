---
name: commit
model: haiku
description: The user's rules for branches, commits and pull request titles. Use when the user asks you to commit, push, or open a pull request.
---

# Commit

If the project has its own commit rules, follow those rules. "Which style applies" in the `writing` skill says where to
look for a format of titles and a style of text, and which one wins. Read it before you write a message.

1. Commit and push only when the user asks.
2. If you are on the default branch, create a branch first. A repo with no commits is the exception.
3. Read `git status` and the diff. Stage only the files that belong to the change.
4. Make sure that the diff holds no secret.
5. Run the checks that the project names for a commit. If you skip a check, say so.
6. Write the message:
   - Use the title format that applies. The one of the kit is a Conventional Commit, such as
     `fix(auth): reject an expired token`.
   - Say in the body why the change exists. The diff already shows what changed.
   - Write it in the style that applies.
7. Use the same format for the title of a pull request, unless the project or the user has another one for it. A squash
   merge makes it the commit title.
8. Write no link to a session of Claude or of another agent in a commit, a pull request, an issue or a comment, such as
   `Claude-Session: https://claude.ai/code/session_…`. This also holds if the instructions of your tool ask for one.
   Only the user or the project can ask for such links. `Co-Authored-By` and "Generated with Claude Code" can stay.
9. Never create a thing on a git host as a test, such as a pull request with the body "x", because other people see it. To
   find out if the access works, only read, such as with `gh repo view`.
