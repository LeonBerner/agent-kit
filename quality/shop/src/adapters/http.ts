import { listInvoices } from "../core/invoices.ts";
import { type ChargeCard, payOrder } from "../core/payments.ts";
import type { Store } from "./sqlite.ts";

/** `customerId` comes from the session, not from the browser. */
export type Request = { method: string; path: string; customerId: string };
export type Response = { status: number; body: unknown };

export async function handle(store: Store, chargeCard: ChargeCard, request: Request): Promise<Response> {
  const route = `${request.method} ${request.path}`;

  if (route === "GET /invoices") {
    return { status: 200, body: listInvoices(store.invoices, request.customerId) };
  }

  const pay = /^POST \/orders\/([^/]+)\/pay$/.exec(route);
  if (pay?.[1] !== undefined) {
    const result = await payOrder(store.orders, chargeCard, request.customerId, pay[1]);
    const status = { paid: 200, declined: 402, "not-found": 404 }[result];
    return { status, body: { result } };
  }

  return { status: 404, body: { result: "not-found" } };
}
