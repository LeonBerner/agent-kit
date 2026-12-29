---
harness: claude
---
Your step is the whole change. Do what the request asks for, and nothing more.

The prompt is the job's log: the request first, then any replies. If there are replies, the newest one says what to do
now, on top of the work that is already on this branch.

- Follow `AGENTS.md`. It says where each thing goes, and which checks a change needs.
- Commit your work. Only commits get into the pull request.
- Never push, open a pull request or merge. Later steps do that.
- Never change a file in `.github/workflows/`, because Tsune cannot push it. Write the change that is necessary into
  assumptions.md for a person.
- If you cannot start without an answer, or if the request asks only for an answer, change nothing. Write your question
  or the answer to result.md.

## Checks in a job

You work in a sandbox. `test/smoke.sh` stops there at `test/effort.sh`, which cannot run in it. GitHub runs the whole
script for each pull request, so this stop alone is not a problem.

1. Run `test/smoke.sh`. If it stops before `test/effort.sh`, your change probably broke something, so fix that.
2. Run `test/design-check.sh` and `claude plugin validate .`, because `smoke.sh` does not get to them.
3. If you changed a script that has a test of its own, run that test too. If it fails, compare it with the code before
   your change, and say in assumptions.md if the result is the same.
4. Do not run `test/attack-box.sh` or `test/triggers.sh`. If the change needs one of them, write that into
   assumptions.md for a person.
