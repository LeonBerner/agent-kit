# Shop

A small shop. A customer pays an order, and sees the invoices of the paid orders.

- `src/core/`: the rules, and the ports that they need
- `src/adapters/`: the database and the web requests

`src/adapters/http.ts` gets the customer from the session, so the customer of a request is always logged in.

Run the tests with `node --test`. There is nothing to install.
