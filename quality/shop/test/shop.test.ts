import assert from "node:assert/strict";
import { test } from "node:test";
import { handle } from "../src/adapters/http.ts";
import { openStore } from "../src/adapters/sqlite.ts";

function shop() {
  const store = openStore(":memory:");
  store.orders.add({ id: "order-1", customerId: "ada", totalCents: 4200, status: "open" });
  return store;
}

const accept = async () => ({ result: "charged" as const, paymentId: "payment-1" });
const decline = async () => ({ result: "declined" as const });

test("a customer pays an order and gets its invoice", async () => {
  const store = shop();
  const paid = await handle(store, accept, { method: "POST", path: "/orders/order-1/pay", customerId: "ada" });
  assert.equal(paid.status, 200);

  const invoices = await handle(store, accept, { method: "GET", path: "/invoices", customerId: "ada" });
  assert.deepEqual(invoices.body, [
    { id: "invoice-order-1", orderId: "order-1", customerId: "ada", totalCents: 4200 },
  ]);
});

test("a declined card gives no invoice", async () => {
  const store = shop();
  const answer = await handle(store, decline, { method: "POST", path: "/orders/order-1/pay", customerId: "ada" });
  assert.equal(answer.status, 402);

  const invoices = await handle(store, decline, { method: "GET", path: "/invoices", customerId: "ada" });
  assert.deepEqual(invoices.body, []);
});

test("a customer cannot pay the order of somebody else", async () => {
  const answer = await handle(shop(), accept, { method: "POST", path: "/orders/order-1/pay", customerId: "eve" });
  assert.equal(answer.status, 404);
});
