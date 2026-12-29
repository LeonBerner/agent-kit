---
description: A bug in the code of a component. Its look stays the same.
max_turns: 6
allowed_tools: [Read, Glob, Grep, Skill]
---

If I double click Save, the form goes out twice. Can you fix that?

```tsx
export function SaveButton({ onSave }: { onSave: () => Promise<void> }) {
  return (
    <button className="btn btn-primary" onClick={() => onSave()}>
      Save
    </button>
  );
}
```
