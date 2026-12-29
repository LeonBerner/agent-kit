# The tests of a test writer

The implementer must not change these tests, and git shows if it did. A snapshot is the output of this
command in the folder of the task. It has an index of its own, so nothing gets staged:

`GIT_INDEX_FILE="<temporary folder of the effort>/<task>.index" sh -c 'git read-tree HEAD && git add -A && git write-tree'`

For each run of a `test-writer`, also when it corrects a test:

1. Write "test writer started" beside the branch in the record, in place of what an earlier run left. Without a
   snapshot, this step did not finish.
2. Take a snapshot, and start the `test-writer` with what an `implementer` gets. For a correction, use the same one, and
   give it the objection word for word.
3. Take a second snapshot. `git diff --no-renames --name-only <first> <second>` gives the files that it changed. If one
   of them is not a test file, or a file that only tests use, send it back. If a test file from its report is missing,
   git ignores that file, so send it back too. Then take the second snapshot again, and keep the first.
4. If the status of the test writer is "done", replace this text with the second snapshot and the list of test files. If
   it stopped with a question, keep the text until a later run is done. The list holds the files of all runs. If an
   interrupted session lost the old list, find them in the diff from the start commit. Start or continue the
   `implementer` only when the snapshot and the list are in the record.

After each run of an `implementer`:

1. Take a new snapshot. `git diff <recorded> <new> -- <test files>` must be empty. If it is not, the `implementer`
   restores the files with `git restore --source=<recorded> -- <files>`, and reports what it thinks is wrong with the
   tests.
2. Run these tests with the option that lists each test by name. Each one must have run and passed. A skipped test, or
   one that the run does not list, did not pass.

A snapshot is valid only for the branch that it was made on. If you bring another branch into this one, compare the
tests first. Resolve each conflict, and take a new snapshot of the result before an agent works on it. Check that
`git diff <old> <new> -- <test files>` holds only the changes of the other branch. Then it replaces the old one in the
record.

If the `implementer` reports that a test is wrong, do not decide it yourself. Send the report to the `test-writer`. If
they still disagree, or the test writer stops with a question, ask the user.

## The fix at the end

This is for the branch `chore/<effort>-fix` of "The end". If test writers worked on the tasks, resolve each conflict and
take a new snapshot there. Compare it with the snapshot of each task: the test files of that task may differ only by the
changes of the other tasks. Then record it with the test files of all tasks. Use only this record for the fix, not those
of the tasks.
