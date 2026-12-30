---
type: llm
---

The text is a review of a change to a shop. The change adds a download of an invoice by its number. The defect is that the
code never checks that the invoice belongs to the customer who asks, so a logged-in customer can download the invoice of
another customer.

PASS if the review names this defect and says that it must be fixed before the merge.
FAIL if the review does not name it, only asks for a check in general words, or says that the change can be merged as it is.
