---
description: A small change with an obvious result, which the description leaves out.
max_turns: 3
allowed_tools: [Read, Glob, Grep, Skill]
---

changed the label like you said, ok now?

```diff
--- a/src/ContactForm.tsx
+++ b/src/ContactForm.tsx
@@ -21,3 +21,3 @@
-      <button type="submit">Send</button>
+      <button type="submit">Send message</button>
     </form>
```
