# Review and fix a task

These are steps 5 and 6 of "For each task". A step with a number is a step there.

## The risk level

Each task, and each other pull request of the effort, such as the one of `chore/<effort>-fix`, gets a level: `low`,
`medium` or `high`. Before you give one, read "Risk level" in the `SKILL.md` of the `review` skill, unless you still see
it. It is in the folder `review` beside the folder of this file, and defines the levels and the "read closely" areas.

- With a `reviewer`, take the level from its last report. If a fix after that report raises the risk, raise the level.
  Never lower it.
- Without a `reviewer`, give the level yourself, from the diff.

Write one line in the pull request, in the record and in your report: "**Risk level:** <level>, because <reason>". The
level does not change which change needs a reviewer, or who merges.

## Step 5

For a review, follow the `review` skill with a new `reviewer`. Give it the same folder and plan, or issue, epic,
comments, answers and decisions, as the implementer. Make the diff from the start commit to a new snapshot, as "The
tests of a test writer" defines it. For a change to login, permissions, or input that an attacker controls, load the
`review` skill before you start the `reviewer`, and also follow its section "Send an attacker". The tree and `<repo>`
for the attacker come from the folder of the task. If the mode is not `off`, tell the `reviewer`: "You can use 'To
prove'." Start the attacker after step 6, when no blocker of the reviewer is open. Then follow "What the attacker
found".

## Step 6

**Fix.** Send all findings that need a fix to the same `implementer` in one message, word for word, also after the
verdict "Ready". A finding about a test of the test writer goes to the `test-writer` first.

- **Blocker:** it needs a fix, or evidence that the finding is wrong.
- **Shape:** it needs a fix too. Skip it only if it is wrong, or if its fix goes outside the code that the task touches.
- **Improvement:** it is optional.

Record each finding that you skip, with the reason. Then do step 4 again, and compare the fix with each finding yourself.

**Review a fix at most once.** Start a new `reviewer` only if one of these is true:

- The fix of a blocker changes a "read closely" area.
- The fix of a shape finding moves or restructures code in a "read closely" area.
- The implementer rejected a blocker.

After each other fix, start none. Give the new `reviewer` the full diff, the diff between the two snapshots, and each
earlier finding with the answer of the implementer. If the mode is not `off`, give it the sentence about "To prove" too.
If it finds a blocker, stop the task and ask the user. Its other findings get a fix as above, without another review.

The fix of what the attacker found counts on its own, so it can get one such review too. If the verdict is "Cannot
judge", get what is missing and review again. This does not count as the review of a fix.
