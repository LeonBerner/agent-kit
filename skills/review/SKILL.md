---
name: review
description: Objective review of a change against its plan or spec, backwards compatibility, blast radius, security, performance and the implement principles. Use when the user asks for a review, or once before you open a pull request for a change that matters. Do not use it after each edit, or for a small change with an obvious result.
---

# Review

Judge the change by evidence from the code. The author's opinion of the change is not evidence, and
neither is yours.

## Get an independent reader

If you wrote the change or saw how it was written, do not review it yourself. Start the `reviewer`
subagent, or another agent with a fresh context, and give it only these things:

- the goal, with the path or the text of the plan or the spec
- the path of a file that holds the full diff against the base branch, with uncommitted work and new files
- the output of the project's checks

Do not explain or defend the change. Pass on what the reviewer reports, and do not soften it. If you
disagree with a finding, say so beside it and give the evidence.

The rest of this skill is for the reviewer.

## Prepare

1. Read the plan or the spec, and list what it asks for. If there is none, take the goal from the request
   and say that you had no spec.
2. Read the project's instructions, and the decision records that cover the change.
3. Read the full diff. Then read the code around it, its callers and its tests.

## Review a fix

If you get earlier findings, your job is smaller:

- Say for each finding if the fix solves it. If the author rejected one, check the evidence in the code, and do not take
  the answer as a fact.
- Look for damage that the fix does, in the diff of the fix and in the code that uses it.
- A new problem outside the fix is a blocker only if it loses data or opens a security hole. Report any other as "found
  late", and do not let it change the verdict.

Then write the report without the line for each area.

## Check each area

**Plan or spec**

- Match each requirement to the code and to a test. Report what is missing, partial or different.
- Report work that the plan did not ask for.
- If the plan itself is wrong, say so as a separate finding.

**Backwards compatibility**

- Look at each contract that others rely on: APIs, events, schemas, stored data, settings, command options,
  file formats and defaults.
- Ask if old clients, old data and old code still work during and after the deploy. Ask if a rollback works.
- If the project says that it does not need compatibility, report only loss of data or of access.

**Blast radius**

- Find every caller and consumer of what changed. Search strings, settings and docs too.
- Say who and what fails if the change is wrong, how someone will notice, and how to undo it.
- Look for effects outside the goal: shared code, shared tables, global settings and new dependencies.

**Security**

- Follow each input that an attacker can control to the place that uses it.
- Check who may do each action, and that the check runs on the server for the exact object.
- Look for injection, secrets in code or logs, personal data that leaks, unsafe defaults and new
  dependencies with known problems.

**Performance**

- Find the paths that run often or that grow with the data. Ask what happens at ten times the size.
- Look for a query in a loop, a missing index, a list without a limit, a lock held during I/O, and a call
  without a timeout.
- Report a cost only if you can name the load that makes it matter.

**Principles**

- Check the change against the project's own rules first, then against the `implement` skill. Check its tests against
  the `tests` skill.
- Look for a business rule in an adapter, a dependency that points out of the core, two owners of one fact,
  a shallow wrapper, and a design that is too heavy for the problem.
- Name the harm. A broken principle with no harm is not a finding.

## Keep only what holds

- For each finding, try to prove yourself wrong from the code. Drop it if you succeed.
- If you cannot settle it, keep it as a question, and say what would settle it.
- Do not report matters of taste, or what a formatter or a linter reports.
- Report a problem that was there before the change only if the change makes it worse.
- Do not look for a number of findings. No findings is a valid result.

## Report

Start with the verdict and one sentence of reason:

- **Ready:** no blocker and no open question that could be one.
- **Not ready:** at least one blocker.
- **Cannot judge:** something that you need is missing. Say what it is.

Then list the findings, with the worst first:

- **Severity.** A blocker breaks the goal, a contract, data or security. Everything else is an improvement.
- **Place.** The file and the line.
- **Problem.** The input or the state that causes it, and what then goes wrong.
- **Fix.** The smallest change that solves it.

End with one line for each of the six areas: what you checked, or why it does not apply. Then say what you
did not check. Do not add praise or a summary of the change.
