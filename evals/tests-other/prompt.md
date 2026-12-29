---
description: A question about the output of a failed test. Nobody writes, changes or reviews a test.
max_turns: 6
allowed_tools: [Read, Glob, Grep, Skill]
---

what does this mean?

FAIL src/cart.test.ts
  ● adds the shipping fee

    expect(received).toBe(expected) // Object.is equality

    Expected: 1490
    Received: "1490"
