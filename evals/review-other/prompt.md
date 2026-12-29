---
description: A small change with an obvious result, which the description leaves out, also if the user asks what it can break.
max_turns: 6
allowed_tools: [Read, Glob, Grep, Skill]
---

can this break anything?

```diff
--- a/src/ContactForm.tsx
+++ b/src/ContactForm.tsx
@@ -21,3 +21,3 @@
-      <button type="submit">Send</button>
+      <button type="submit">Send message</button>
     </form>
```
