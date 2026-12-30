import { randomUUID } from "node:crypto";

export type Order = {
  id: string;
  customerId: string;
  totalCents: number;
  status: "open" | "paid";
};

export type Orders = {
  find(id: string): Order | undefined;
  /** Marks the order as paid, and creates its invoice. */
  completeOrder(id: string, paymentId: string): void;
};

export type Charge = { orderId: string; amountCents: number; requestKey: string };

/**
 * The payment provider. For two charges with the same request key, it takes the money once and gives the same answer.
 * It forgets the key of a declined charge. It throws if the connection fails, also after it took the money.
 */
export type ChargeCard = (charge: Charge) => Promise<{ result: "charged"; paymentId: string } | { result: "declined" }>;

export type PayResult = "paid" | "declined" | "not-found";

export async function payOrder(
  orders: Orders,
  chargeCard: ChargeCard,
  customerId: string,
  orderId: string,
): Promise<PayResult> {
  const order = orders.find(orderId);
  if (order === undefined || order.customerId !== customerId) return "not-found";

  const answer = await chargeCard({ orderId, amountCents: order.totalCents, requestKey: randomUUID() });
  if (answer.result === "declined") return "declined";

  orders.completeOrder(orderId, answer.paymentId);
  return "paid";
}
