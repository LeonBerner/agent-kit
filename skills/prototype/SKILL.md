---
name: prototype
description: Prototype a user interface or a design playbook as a page that the user can open, and iterate until the user is happy. Use when the user wants to see how something could look, compare variants, explore a direction, or build a playbook of components before the real code.
---

# Prototype

A prototype answers a question about the design. It is cheap, it looks real, and it is not production code. The
user decides by looking, so show and do not describe.

Follow the `design` skill for the quality of what you show. One step differs: show the directions as pages, and do not
ask the user to choose from a text.

## Where it lives

- Use a Claude artifact if you have the tools for it. When the user types this command or asks for an artifact, that is
  the permission to publish it. If you started this skill yourself, ask first.
- Read the rules of the artifact tool before the first version. If its advice on style differs from the direction of the
  user, the direction wins.
- Keep one artifact for one effort, and publish each round to the same address. Never change who can see it.
- Put no secret, no customer data and no private detail in it. Use realistic samples, and mark them as samples.
- The artifact is the workbench, and only the user can open it. The agreed prototype lives in git, as the last section
  says.
- Never put the link to the artifact in version control: not in a file, a commit message, an issue or a pull request.
  Give it to the user in the conversation only.
- Without artifact tools, write one HTML file in a temporary folder and give the user the full path.

## Before the first round

Find out what the user must decide, such as the layout, the mood or how a flow works. Look at the product, its design
system and its real content. Ask only what you cannot find and what would change the first round. At most two questions.

## Round one: go wide

- Show three variants that answer the question in different ways. Two shades of one idea are one variant.
- Use the same real content in each one, so that the user compares the design and not the text.
- Show each variant at full size, with a switch between them. Give each one a short name that is easy to say, and a
  sentence on what it bets on and what it costs.
- Make the parts work that the question depends on, such as a filter, a form or a menu. Fake the rest.
- Build it fast. Leave out what the user does not need for the decision.

## Each next round: narrow

1. Read the reply, and the comments on the artifact if there are any.
2. Say back what you understood as three lists: keep, change, drop. If a remark such as "too heavy" can mean different
   things, show two readings of it. Do not ask for a definition.
3. Change only what the feedback touches. The user must be able to see what is new.
4. Combine variants when the user likes parts of several. Remove the ones that lost.
5. Look at it yourself at 375 and 1280 pixels before you show it.
6. End with what changed and the one question that matters most now.

Say so if a request makes the design worse, and show the alternative beside it. Then follow the user.

If two rounds do not get closer, stop polishing. The direction is probably wrong, so go wide again on that part.

## The playbook

If the project has a playbook, prototype with its tokens and components, and show clearly what is new. If it has none,
build one when the direction is settled, unless the page stands alone. It shows how the design works, so that
a person or an agent can build a new screen that fits. It has these parts:

- **Idea:** the direction, in the form of the `design` skill.
- **Foundations:** color with the job of each one, type, spacing, radius and motion, as named tokens with their values.
- **Components:** each one live, in all of its states: normal, hover, focus, active, disabled, busy, error and empty.
- **Patterns:** how the parts combine, such as a form, a list with a filter, and an empty page.
- **Real screens:** one or two complete screens, to prove that the parts work together.
- **Use and misuse:** for each rule that is easy to break, a right and a wrong example side by side.

Include only what the product needs now. Build each component from the tokens, so that a change of a token shows on the
whole page.

## When the user is happy

The user decides when it is done. Do not call it final yourself. The prototype is not finished while it lives only in an
artifact or a temporary folder. When the user agrees to it:

1. **Save it on its own branch,** `prototype/<name>`, from the default branch. The agreement of the user is the permission
   to commit there. Use a separate git worktree, so that the work in the current folder stays as it is. Put these files
   in `prototypes/<name>/`:
   - `index.html`: the agreed version, from the latest round. Include the comments that the user made and you followed. It
     opens from the disk, with no artifact and no login. Put fonts and images beside it if their license allows it.
   - `README.md`: the question, the decisions with their reasons, what the user rejected and why, the tokens, what is fake,
     and what the prototype does not answer, such as real data, long text, performance and assistive technology.
2. **Check it.** Open the file from the branch and compare it with the artifact. Search both files for the link to the
   artifact and for private details. Commit with the `commit` skill, and then
   remove the worktree.
3. **Ask once if you may push the branch,** unless the user already said so. Without a push, only agents on this machine
   can use it.
4. **Never merge the branch.** It is a reference, not a step to production. If the user changes the design later, commit
   the new version to the same branch.
5. **Give the user the name of the branch,** and offer to continue with the `plan` skill. The plan names the branch and
   the commit. The first task adds the tokens and the rules to the design system of the project.

## Use a prototype from another agent

Find it with `git branch -a --list '*prototype/*'`. Read it with `git show <branch>:prototypes/<name>/README.md`, or open
it from a separate worktree. Reuse the decisions, the tokens, the structure and the words. Write the code again to the
standard of the `implement` skill, with the components of the project. If the prototype and the plan disagree, ask.
