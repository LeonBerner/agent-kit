import { DatabaseSync } from "node:sqlite";
import type { Invoice, Invoices } from "../core/invoices.ts";
import type { Order, Orders } from "../core/payments.ts";

export type Store = {
  orders: Orders & { add(order: Order): void };
  invoices: Invoices;
};

export function openStore(path: string): Store {
  const db = new DatabaseSync(path);
  db.exec(`
    create table if not exists orders (
      id text primary key,
      customer_id text not null,
      total_cents integer not null,
      status text not null,
      payment_id text
    );
    create table if not exists invoices (
      id text primary key,
      order_id text not null references orders (id),
      customer_id text not null,
      total_cents integer not null
    );
  `);

  return {
    orders: {
      add(order) {
        db.prepare("insert into orders (id, customer_id, total_cents, status) values (?, ?, ?, ?)").run(
          order.id,
          order.customerId,
          order.totalCents,
          order.status,
        );
      },
      find(id) {
        const row = db.prepare("select * from orders where id = ?").get(id);
        if (row === undefined) return undefined;
        return {
          id: String(row.id),
          customerId: String(row.customer_id),
          totalCents: Number(row.total_cents),
          status: row.status === "paid" ? "paid" : "open",
        };
      },
      completeOrder(id, paymentId) {
        db.exec("begin immediate");
        try {
          db.prepare("update orders set status = 'paid', payment_id = ? where id = ?").run(paymentId, id);
          db.prepare(
            `insert or ignore into invoices (id, order_id, customer_id, total_cents)
             select 'invoice-' || id, id, customer_id, total_cents from orders where id = ?`,
          ).run(id);
          db.exec("commit");
        } catch (error) {
          db.exec("rollback");
          throw error;
        }
      },
    },
    invoices: {
      ofCustomer(customerId) {
        return db.prepare("select * from invoices where customer_id = ? order by id").all(customerId).map(toInvoice);
      },
    },
  };
}

function toInvoice(row: Record<string, unknown>): Invoice {
  return {
    id: String(row.id),
    orderId: String(row.order_id),
    customerId: String(row.customer_id),
    totalCents: Number(row.total_cents),
  };
}
