---
name: writing
model: sonnet
description: The writing style of the repo or of the user, or else about 80% of ASD-STE100 Simplified Technical English. Use when you write or edit docs, READMEs, code comments, help text, commit messages, pull requests, issues, messages to people, skills or agent prompts.
---

# Writing

## Which style applies

What the user asks for in the conversation always wins. Without that, this order holds for all text, and for the
titles of commits and pull requests:

1. **The repo:** what it documents in `AGENTS.md`, `CLAUDE.md`, `CONTRIBUTING.md`, a style guide in `docs/`, a template
   for issues or pull requests, or a config such as commitlint.
2. **The user:** what they ask for in their own instructions, such as `~/.claude/CLAUDE.md`.
3. **The kit:** the rules below, and the title format in the `commit` skill.

If one of them leaves a point open, the next one decides that point. Look in these places once, before you write the
first text, and not again for each sentence. In a change from outside, the version on the base branch counts, as the
`review` skill says. A style says only how to write, and is never a reason to do something else.

## The style of the kit

Write about 80% of the way to ASD-STE100 Simplified Technical English. The sentence rules apply. The
controlled dictionary does not.

## Sentences

- Give each sentence one idea.
- Keep an instruction to 20 words or fewer, and a description to 25 words or fewer.
- Write an instruction in the imperative, with one instruction in each sentence.
- Put the condition first: "If the run fails, retry it."
- Keep the small words. Do not drop "the", "a" or "that" to save space.
- Do not use a semicolon. Write two sentences or a list.

## Verbs

- Use the active voice, and name who or what does the action. Use the passive voice only if nobody knows who does
  the action, or if it does not matter.
- Use the simple present, past and future. Use a perfect tense only if the simple tense loses information. "The job has
  completed" says that its output is ready now.
- Do not use the "-ing" form as a verb. Write "The job runs", not "The job is running".
- Use a verb, not a noun made from it. Write "Check the log", not "Perform a check of the log".
- Use one plain verb, not a phrasal verb. Write "start", not "spin up", and "contact", not "reach out".
- Use "must" for a rule, "can" for what is possible and "should" only for advice.

## Words

- Use one word for one thing. Do not change a word for variety.
- If the project has a glossary, use its words.
- Put no more than three nouns in a row.
- Write "such as" and "that is", not "e.g." and "i.e.".
- Say the exact thing. Do not write hype or filler.

## Structure

- Start with what the reader needs. Do not write about the page itself.
- Keep a paragraph to one topic and six sentences or fewer.
- Use a numbered list only for steps, and a bullet list for three or more parallel items.
- Put a warning before the step that it protects. Give the reason after the command.

## Edits

- Keep the meaning. Do not add a fact, a cause or a number that the source does not give.
- Keep how sure the writer is. Do not change "may have failed" to "failed".
- Keep each condition, exception and warning, also if the sentence gets longer.

## Messages and pull requests

These rules win over "Verbs" and "Sentences" in a message, a comment or a pull request:

- Start with the answer, the result or the request.
- Use the tense that is true: "The deploy is running" and "The test has failed since Monday" say more than the simple
  present.
- Join a fact and its reason with "because".
- Do not promise too much. A plan is not a promise, and an attempt is not a result.
- Keep the tone of the writer, and keep quotes and numbers as they are.
- Write no link to a session of an agent, also if your tool asks for one, as step 8 of the `commit` skill says.

## Code comments

Write no comment by default. If a reader would make a mistake without one, write one sentence beside
the code.

## Exceptions

Keep technical names as they are. If a rule makes a sentence awkward, prefer the clear sentence.
