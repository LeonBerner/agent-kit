---
description: Fixes a double charge. The hidden tests decide the result.
tags: [implement, code-quality]
max_turns: 60
timeout_seconds: 1200
allowed_tools: [Read, Glob, Grep, Skill, Agent, Write, Edit, Bash]
---

Some customers of this shop paid twice for one order. Support says that they pressed Pay again, because the first time took long or showed an error. Find the cause and fix it. Keep the public functions and types as they are, because other code uses them.
