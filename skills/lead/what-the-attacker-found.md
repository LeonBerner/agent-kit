# What the attacker found

A proven hole is a blocker, and gets a test before its fix:

1. Give a `test-writer` the task and the report of the attack. It turns the hole into a failing test. Follow "The tests
   of a test writer", also if the task had no test writer before.
2. Give the `implementer` the report of the attack and the list of the test files. Then do steps 4 and 6 of "For each
   task".
3. Run the same attack again on the final code, as the `review` skill says. The normal way must still work in its
   output, and the harm must be gone. If the harm is still there, the blocker came back after a fix.

An opening that nobody attacked is a suspicion. This is each result "not run", each line of the reviewer under "To
prove" that has no result, and each other remark of the attacker that says that something is wrong. "Not run" does not
say that the attacker believes it: the report can also name a line of code that speaks against it. Compare each one with
the code yourself:

- **Clearly real:** handle it like a proven hole, but do not repeat an attack. If the new test does not fail, the
  opening is not clear.
- **Clearly wrong:** drop it, and give the line of code that shows this in the report.
- **Not clear:** the pull request waits for a person.

In the mode `attack`, the pull request also waits for a person in these cases, whatever you found in the code:

- No attack could run, or the attacker ended without a report.
- A line of the reviewer under "To prove" is "not proven" or "not run", or has no result.
- The same attack could not run again after the fix, or its normal way did not work.

An idea of the attacker itself that is "not proven" goes in the report, and nothing waits for it.

If the pull request waits, do not merge it, also if the user allowed merges. Name the open points in it.

In a public repository, everything that others can read says only that security points are open, also if the task stops.
This includes the pull request, the issue and its comments, the plan file and the commit message. The user gets the list
in your report.

If a later review of the task adds a line under "To prove", start a new attacker for that line.

## In the report

- **Security:** for each task that needs an attacker, the mode, each proven hole with its fix, each opening that you
  dropped with the reason, and each point for which a pull request waits. If the value of the mode is unknown, say so.
