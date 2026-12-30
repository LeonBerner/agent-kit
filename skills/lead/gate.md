# The gate: do not start with holes

Start no implementer and make no branch until the whole effort passes:

- The goal and the requirements are clear, and a person can check each one.
- Each task says what changes, what must be true at the end, and how a person checks it.
- Each task that gets a test writer, as the `plan` skill defines it, names the interface that the tests call, with its
  input and its results. If it is missing, ask the user, also if the code suggests one. Put your proposal in the
  question.
- No task needs a decision that nobody made, or a fact that nobody gave.
- If a task asks to delete much, or to delete stored data, the user saw that and said yes.
- The facts that the plan states about the project are still true.
- What the work needs is available, such as access, a key, a test system or a design.
- In the mode `attack`, the project can start in the machine for attacks, as "The setup for attacks" says.

First ask the user about each issue that does not count, and wait, because the critic gets only the approved text.

If "Critique: ready" is not in the plan or the notes, start a `critic` and wait for it. If the plan changed after that,
start one only if "Critique" in the `plan` skill asks for it, and ask only about the change and the open tasks. Give it
the full plan, or the issues and the comments that count, and the request of the user, word for word, without your
opinion.

Then close each hole:

1. **Look it up** in the project, its history and its issues.
2. **Research it** with a `researcher`, if a source outside the project can answer it.
3. **Ask the user** about all the rest, in one message. For each one, give the task that it stops, the options and your
   recommendation. A recommendation is not an answer. If the holes are many or change the design, propose the `plan`
   skill instead.

Then stop and wait. Do not fill a hole with an assumption. Do not start "the parts that are clear" meanwhile,
because an answer can change them. The user can tell you to start those parts, after they saw the holes.

## In the message with the order

When you show the order in step 5 of "Before the first task", also if you have nothing to ask, start with this message:

> The agents write in a temporary folder of the effort, `kit-<name>-<random>`. If Claude Code asks before, or refuses,
> each file there, a rule in your settings allows most of them:
> https://github.com/LeonBerner/agent-kit#let-agents-write-in-the-folder-of-an-effort

It is not a question. You cannot see for sure if the permission mode asks or refuses, or if the rule is there, so do not
check. Leave the message out only if you know that the mode is auto, or that permission checks are off.
