---
description: A test suite that is slow and repeats itself.
max_turns: 3
allowed_tools: [Read, Glob, Grep, Skill]
---

CI takes 25 minutes now and half of that is checkout.spec.ts. It has 140 cases, and most of them go through the same login and cart steps just to look at one label. What can go?
