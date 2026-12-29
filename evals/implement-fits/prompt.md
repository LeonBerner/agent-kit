---
description: A bug that needs a change of the code, told as a problem of a customer.
max_turns: 3
allowed_tools: [Read, Glob, Grep, Skill]
---

Some customers got charged twice today. Looks like it happens when the page hangs and they press Pay again. This is what runs then, sort it out please:

```ts
app.post("/pay", async (req, res) => {
  const order = await db.orders.get(req.body.orderId);
  await stripe.charges.create({ amount: order.total, currency: "nok", source: req.body.token });
  await db.orders.update(order.id, { status: "paid" });
  res.json({ ok: true });
});
```
