# ADR-004: Serve the Monday report live from one set-based query on a partial index

**Status:** Accepted · **Date:** 2026-11-27 · **Deciders:** Ayisibea (Nana Adjei was not available for questions; decided on his behalf, as the brief allows)

## Context
Adwoa's report takes about 40 minutes and sometimes does not finish; a bigger server had been priced. Her query was not supplied, so I reconstructed it: one subquery per figure per customer on the raw schema did not finish in 120 seconds for all customers, and extrapolates to about 3.5 minutes for the ranking plus 13.6 minutes for a naive running total. One index on `orders (customer_id, order_date)` brings the same query to 1.35 seconds; a single-pass rewrite on the raw schema with no index takes 0.21 seconds. There is no budget for new infrastructure. The extract also ends on 2026-08-31, with 24 stray orders dated up to 2027-08, so "the latest order date" is not a safe anchor for a 12-month window.

## Decision
`monday_report(as_of)` makes one pass over completed and shipped orders at `orders.total_amount`, merging customers that share a normalised email through a view. It uses conditional totals for the 12 calendar months ending with the as-of month, `rank()` for the ranking and `sum() OVER` for the running total, on two partial covering indexes. `as_of` defaults to today; orders after that day are excluded. It runs live with no stored copy: 0.3 seconds for all 39,885 people. (The business rules, what counts as spend and what counts as one person, are in `docs/decisions.md` section 3.)

## Alternatives considered
- **A bigger server:** the measurements show the cause is scanning the whole orders table once per customer.
- **The index alone:** fast (1.35 seconds) but leaves the subqueries, no merge and no running total.
- **A materialised view or summary table:** stale on Monday morning and needs a refresh job.
- **Anchor on the latest order date:** moves the window a year ahead because of the stray future dates.

## Consequences
Better: always current, 0.3 seconds, every column Nana listed in one place. Worse: the indexes use space (38 MB for everything added) and slightly slow each order insert; anyone running the report on this extract must pass `'2026-08-31'`. To look after: the partial indexes depend on the status values `completed` and `shipped`.

## Revisit when
The report passes 5 seconds (roughly a hundred times today's orders); then wrap it in a materialised view refreshed overnight.
