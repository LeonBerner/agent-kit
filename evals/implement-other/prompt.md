---
description: A question about code. Nothing changes.
max_turns: 3
allowed_tools: [Read, Glob, Grep, Skill]
---

What do I get back here if the list is empty? And why is there a Map in it and not just an object?

```ts
export function byDay(orders: Order[]) {
  const days = new Map<string, Order[]>();
  for (const order of orders) {
    const day = order.createdAt.slice(0, 10);
    days.set(day, [...(days.get(day) ?? []), order]);
  }
  return days;
}
```
