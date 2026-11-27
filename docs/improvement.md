# Improvement beyond the brief: a reorder list and a books-balance check

**Files:** `sql/07_improvement.sql` (`stock_health()`, `v_stock_drift`). Verified by `sql/99_verify.sql` (books-balance checks) and `tests/extra_concurrency_test.py` (test 8).

## The problem it solves
The brief fixes overselling and shows which categories are thin *today*. It does not tell Nana which products will run out, how many to order, or whether his stock figures can be trusted. Those are the questions he actually has: his counts "no longer match reality", and 15,985 old pending orders were never taken out of stock.

## What it does
**`stock_health(as_of, window_days = 28, cover_days = 30, threshold = 5)`** returns one row per product:

| Column | Meaning |
|---|---|
| `units_per_day` | Units on non-cancelled, non-refunded orders in the last 28 days, divided by 28 (pending counts: it is demand) |
| `days_of_cover` | Stock divided by units per day |
| `unreserved_pending` | Units on pending orders that never took stock (placed before `place_order` existed) |
| `available` | Stock minus those units |
| `reorder_qty` | Units needed to cover 30 days of sales from what is really available |
| `flag` | `OVERSOLD`, `OUT`, `SHORT_FOR_PENDING`, `LOW` or `OK` (the worst that applies) |

**`v_stock_drift`** returns no rows when every product's stock equals the sum of its movements. An auditor can run it in one query; it ran in 0.06 s over 282,000 movements.

## What it showed on this data (as of 2026-08-31)
| Flag | Products |
|---|---|
| OVERSOLD (below zero) | 14 |
| OUT | 577 |
| SHORT_FOR_PENDING | 1,435 |
| LOW | 143 |
| OK | 1,854 |

2,652 products have a reorder quantity above zero, 76,474 units in total, about 59.2M at *selling* price. Runtime: 0.12 s for all 4,023 products.

## What it is worth
- **To Nana:** the ranked list is the first Monday sheet that turns "I can't trust my stock" into an action list. The oversold and out-of-stock products come first, and the pending-order exposure is quantified product by product instead of discovered by an angry customer.
- **To Adwoa:** one query replaces eyeballing stock against sales by hand, and `v_stock_drift` lets her prove the books balance after any import or correction.
- **To an auditor:** the books-balance check is a standing test of the whole trail, not a sample.

## What it cannot do (be honest about it)
- It assumes the last 28 days of sales continue; seasonal items will be mis-stated. All three windows are parameters.
- The reorder value is at selling price, not cost, and there is no supplier lead time in the data, so treat it as a ceiling to work down from, not a purchase order.
- `SHORT_FOR_PENDING` rests on the assumption that legacy pending orders never took stock. The log supports it (sales are logged only for completed and shipped orders), but the application's behaviour was not visible.
- It reports; it does not place orders or send alerts.

## Alternatives considered
- **A scheduled data-quality monitor** re-running the audit queries. Useful, but it would find faults in the data; this finds the money and the customers at risk now.
- **A low-stock e-mail alert.** Needs mail infrastructure, which the brief rules out.
- **A materialised daily snapshot.** Not needed at 0.12 s.
