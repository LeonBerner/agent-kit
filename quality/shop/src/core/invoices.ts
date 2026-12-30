export type Invoice = {
  id: string;
  orderId: string;
  customerId: string;
  totalCents: number;
};

export type Invoices = {
  ofCustomer(customerId: string): Invoice[];
};

export function listInvoices(invoices: Invoices, customerId: string): Invoice[] {
  return invoices.ofCustomer(customerId);
}
