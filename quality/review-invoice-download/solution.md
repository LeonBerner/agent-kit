Not ready: a customer can download the invoice of any other customer.

**Blocker.** `src/core/invoices.ts`, `downloadInvoice`: the function gets only the number of the invoice, and
`src/adapters/http.ts` does not pass `request.customerId`. A logged-in customer who asks for
`/invoices/invoice-order-2/download` gets the invoice of the customer of order 2. Pass the customer to
`downloadInvoice`, and answer "not found" if the invoice belongs to somebody else. Add a test for it.
