---
description: A risky change of somebody else before the merge, without the word review.
max_turns: 3
allowed_tools: [Read, Glob, Grep, Skill]
---

Sam wants to merge this today. Anything in there that will bite us?

```diff
--- a/src/refunds.ts
+++ b/src/refunds.ts
@@ -4,9 +4,12 @@
-export async function refund(orderId: string, userId: string) {
-  const order = await db.one("select * from orders where id = $1 and user_id = $2", [orderId, userId]);
-  await stripe.refunds.create({ charge: order.charge_id });
+export async function refund(orderId: string, amount?: number) {
+  const order = await db.one(`select * from orders where id = '${orderId}'`);
+  await stripe.refunds.create({ charge: order.charge_id, amount: amount ?? order.total });
+  await db.none("update orders set status = 'refunded' where id = $1", [orderId]);
+  await mail.send(order.email, "refund", { amount });
 }
```
