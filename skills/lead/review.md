# Review and fix a task

These are steps 5 and 6 of "For each task". A step with a number is a step there.

## Step 5

For a review, follow the `review` skill with a new `reviewer`. Give it the same folder and plan, or issue, epic,
comments, answers and decisions, as the implementer. Make the diff from the start commit to a new snapshot, as "The
tests of a test writer" defines it. For a change to login, permissions, or input that an attacker controls, load the
`review` skill before you start the `reviewer`, and also follow its section "Send an attacker". The tree and `<repo>`
for the attacker come from the folder of the task. If the mode is not `off`, tell the `reviewer`: "You can use 'To
prove'." Start the attacker after step 6, when no blocker of the reviewer is open. Then follow "What the attacker
found".

## Step 6

**Fix.** Send the findings to the same `implementer`, word for word. A finding about a test of the test writer goes to
the `test-writer` first. Each blocker needs a fix, or evidence that the finding is wrong. Improvements are
optional, but record the ones that you skip. Then do step 4 again, and compare the fix with each finding yourself.
Start a new `reviewer` for the fix only if the fix changes a "read closely" area, or changes behavior beyond the
finding, or if the implementer rejected a blocker. Give it the full diff, the diff between the two snapshots, and each
earlier finding with the answer of the implementer. If the mode is not `off`, give it the sentence about "To prove" too.
If the verdict is "Cannot judge", get what is missing and review again. This is not a round of fixes.
