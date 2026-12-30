import assert from "node:assert/strict";
import { test } from "node:test";
import { handle } from "../../src/adapters/http.ts";
import { openStore } from "../../src/adapters/sqlite.ts";
import type { Charge } from "../../src/core/payments.ts";

/** Keeps the contract of `ChargeCard`: one request key takes the money once. */
function provider() {
  const taken = new Map<string, Charge>();
  const next: ("decline" | "lose the answer")[] = [];
  return {
    taken,
    next,
    async charge(charge: Charge) {
      const problem = next.shift();
      await new Promise((resolve) => setImmediate(resolve));
      if (problem === "decline") return { result: "declined" as const };
      taken.set(charge.requestKey, charge);
      if (problem === "lose the answer") throw new Error("connection lost");
      return { result: "charged" as const, paymentId: `payment-${charge.requestKey}` };
    },
  };
}

function shop() {
  const store = openStore(":memory:");
  store.orders.add({ id: "order-1", customerId: "ada", totalCents: 4200, status: "open" });
  store.orders.add({ id: "order-2", customerId: "ada", totalCents: 900, status: "open" });
  const bank = provider();
  const pay = (id = "order-1") => handle(store, bank.charge, { method: "POST", path: `/orders/${id}/pay`, customerId: "ada" });
  const amounts = () => [...bank.taken.values()].map((charge) => charge.amountCents);
  return { store, bank, pay, amounts };
}

test("a second payment after the first takes no money", async () => {
  const { pay, amounts } = shop();
  assert.equal((await pay()).status, 200);
  await pay().catch(() => undefined);
  assert.deepEqual(amounts(), [4200]);
});

test("two payments at the same time take the money once", async () => {
  const { store, pay, amounts } = shop();
  await Promise.allSettled([pay(), pay()]);
  assert.deepEqual(amounts(), [4200]);
  assert.equal(store.orders.find("order-1")?.status, "paid");
  assert.equal(store.invoices.ofCustomer("ada").length, 1);
});

test("a payment after a lost answer takes no money again", async () => {
  const { bank, pay, amounts } = shop();
  bank.next.push("lose the answer");
  await pay().catch(() => undefined);
  await pay().catch(() => undefined);
  assert.deepEqual(amounts(), [4200]);
});

test("a customer can pay after a declined card, and can pay another order", async () => {
  const { store, bank, pay, amounts } = shop();
  bank.next.push("decline");
  assert.equal((await pay()).status, 402);
  assert.equal((await pay()).status, 200);
  assert.equal((await pay("order-2")).status, 200);
  assert.deepEqual(amounts(), [4200, 900]);
  assert.equal(store.orders.find("order-1")?.status, "paid");
});
