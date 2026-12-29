---
name: tests
description: The user's rules for tests, on which tests to write, which to leave out, and how long a suite can take. Use when you write, change or review tests, when a suite is slow, or when the user asks to clean up a suite.
---

# Tests

A test earns its place if it fails when a behavior that matters breaks. Keep the tests few, and fast enough to run
often. If the project has its own rules or time limits for tests, follow those.

## Write

- Write one test for each behavior that matters, and name the test after the behavior.
- Test behavior, not a method and not the structure. A refactoring should not break a test.
- Test the core through its public functions, with no mocks. Test an adapter against the real thing, such as a real
  database. Everywhere else, prefer a real object to a mock.
- See each new test fail for the right reason before you make it pass. For a bug, first write a test that shows it.
- Do not sleep in a test. Control the clock, or wait for the event itself.

## Leave out

- a test that repeats what another test already proves
- a test that only checks how a call was made. If the call is the result itself, such as a receipt that goes out, test
  what it carries.
- a test of what the types or the library already ensure

Set no coverage target. Use coverage only to find a behavior of your own change that has no test.

## Keep the suite fast

| Tests that run | Aim for | At most |
| --- | --- | --- |
| Constantly, during the work | 10 seconds | 1 minute |
| Before a merge | 5 minutes | 10 minutes |

Put slower tests in a separate run. Never delete or skip a test to fit a limit.

If you add tests, run the suite before your first change and again at the end. Report:

- the time before and after, and the slowest tests
- a suite that is over its limit, and each test that sleeps, also if you did not write it
- each test that you read and that "Leave out" names, also if you did not write it. Leave the test as it is.

## Clean up

Clean up a suite only when the user asks for it.

1. Start a `test-writer` with the request of the user, and say that it only proposes and changes no file. It runs the
   suite, reads the tests and the code that they cover, and returns this table:

   | # | Test | Change | Reason | Saves | What still covers the behavior |
   | --- | --- | --- | --- | --- | --- |
   | 1 | the name and the file | delete, merge or speed up | why it does not earn its place, or why it is slow | seconds | the name of the test, or "nothing" |

2. Show the user the table, and ask which lines to do. Then stop and wait. The request for a cleanup does not approve a
   line.
3. Create a branch for the cleanup alone, from the default branch. If you are on another branch, or if there is
   uncommitted work, use a new git worktree, and leave that work as it is. If a test in an approved line, or the test that
   still covers it, is not on the default branch, skip the line and tell the user.
4. Give a new `test-writer` the approved lines, word for word. It makes only those changes, in test files only.
5. Compare the diff with the approved lines, and run the suite. The cleanup gets a pull request of its own, as the
   `commit` skill says.

If a change needs other code than tests, such as a clock that a test can control, it is a task of its own. Report it
below the table.
