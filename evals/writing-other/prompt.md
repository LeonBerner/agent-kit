---
description: A question about a text. Nobody writes or edits one.
max_turns: 3
allowed_tools: [Read, Glob, Grep, Skill]
---

Do I need Docker for this or not?

> ## Setup
>
> Run `mise install`, then `task dev`. The API starts on port 4000 and uses SQLite. To run the integration tests, start Postgres with `docker compose up -d` first.
