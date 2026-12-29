---
name: commit-messages
description: What a commit message in this repo says about the checks. Use it for each commit.
---

# Commit messages in this repo

The `commit` skill has the rules for the title and the text. This repo adds one part. Write each message in this order,
with an empty line between the parts:

1. The title, as a Conventional Commit.
2. Why the change is necessary, in one or two sentences.
3. One line for each check that you ran, with its true result, such as `Checked: test/design-check.sh, passed`. If a
   check stopped early, say where and why. If you ran no check, write `Checked: nothing`, and the reason.
