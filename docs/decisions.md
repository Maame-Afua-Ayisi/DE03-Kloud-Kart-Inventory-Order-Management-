# Key decisions — what I chose, what I rejected, and what it costs Nana if I'm wrong

Numbers refer to `docs/diagnosis.md` (findings F1–F13) and `docs/benchmarks.md`. Nana was not available, so every open point below was decided and is listed here, with the cost if the decision is wrong and what would change it.

---
## 1. Overselling

**Decision.** `place_order` takes the stock with one statement, `UPDATE products SET stock_quantity = stock_quantity - q WHERE product_id = x AND stock_quantity >= q`, and only if that statement changes a row does it create the order, its line and the movement, all in the same transaction. A buyer whose statement changes nothing is told "Out of stock: only N available" and no order is created. A `CHECK (stock_quantity >= 0)` stays as a second wall.

**Why it works.** Postgres locks the row while the statement runs. A second buyer for the same product waits for that lock, then re-tests the `WHERE` against the new stock and fails cleanly. There is no read-then-write gap, no retry loop and no serialization error to leak to the application.

**Did triggers alone solve it? No (measured).** A trigger that reads the stock and then writes it has the same gap as application code: 400 sold of 50 units, stock −350. Adding the `CHECK` stops the stock going negative but the loser receives a raw constraint error instead of "out of stock", which fails the contract. What fixes it is the atomic conditional update; a trigger can host that statement, but it is the statement that matters, not the trigger.

| Alternative | Verdict |
|---|---|
| Check stock, then update (variant A) | Rejected. Measured: 25/25 rounds failed, 400 sold of 50. |
| Trigger alone (variant B), with or without the `CHECK` | Rejected. Oversells, or refuses with the wrong message. |
| `SELECT ... FOR UPDATE`, then update | Correct, but two statements where one does the job; no benefit here. |
| `SERIALIZABLE` with retry | Correct, but 400 buyers on one row means most attempts fail and retry at the same moment: the busiest second of the year gets the most retry work. |
| Advisory locks | Unnecessary; the row lock already does this. |
| A queue or single worker for orders | Needs new infrastructure, which the brief rules out. |

**Open points decided**
- **Stock is taken when the order is placed (status `pending`), not when it ships.** Cost if wrong: abandoned orders hold stock until cancelled, so cancelling must go through `cancel_order`, which returns exactly what the log says that order took. If Nana prefers reserving only after payment, the same statement moves to the payment step.
- **Legacy pending orders are not retro-reserved.** There are 15,985 of them (63,224 units); they never took stock. Taking it now would push about 2,025 products below zero. Cost if wrong: those orders can still be promised stock that has gone; `stock_health()` lists the exposure product by product so Nana can decide order by order.
- **Price is the product's current price at the moment of the order; total = price × quantity.** Cost if wrong: discounts are not applied by this function (the old data shows discounts or surcharges on about 1,610 orders; see 3).
- One product per call, because that is the contract `race_test.py` fixes. A basket needs a loop around it, in the application, ordered by product id to avoid deadlocks.
- Quantity below 1, unknown product and unknown customer are refused with their own clear messages and change nothing.

**What survives flash-sale volume.** Measured on one CPU: 595 orders/second with 50 buyers on one product and 123/second with 400 buyers on one product, against a target of about 40/second. What does not come from the SQL: Postgres allows 100 connections by default, and 400 simultaneous buyers need that many connections (or a pool in the application). That is a setting, not infrastructure, but it must be raised or pooled before the first flash sale. This is untested on Nana's actual server.

**What a naive build would have cost later.** In the 400-buyer test the naive version sold 400 units of 50: 350 refunds, apologies and reviews, in one ten-second sale.

---
## 2. The trail of every stock movement

**Decision.** A trigger on `products` writes a movement row for every change to `stock_quantity`, whoever makes it (`place_order`, a script, someone typing in the database). A caller can label the movement (sale, return, restock...); an unlabelled change is logged as a `correction` whose note says "direct update, no reason supplied", so a change can never be silent. A new column ties each sale to its order. Rows cannot be edited (trigger); the application role can neither update nor delete them (privileges). Manual stock changes go through `record_stock_movement`, which refuses a correction or damage without a real note (136 of the 485 historical corrections had none).

**Rejected.** Logging only inside `place_order` (a restock or hand-edit would bypass it); a "no deletes" trigger (it would break `race_test.py`, which deletes its own fixture rows, and the test must run unmodified).

**Honest limit.** The table's owner can still delete rows; the protection is against the application and against mistakes, not against someone with the database owner's password. Cost if wrong: an auditor should treat the owner login as the one thing to restrict.

**Reconciliation (F1).** 144 products disagreed with their own log by 2,375 units in total. I treated the stock column as the current truth (the application sells from it) and added one labelled `reconciliation` row per product so that stock equals the sum of movements from now on. Cost if wrong: if the log was right and the column wrong, those 144 products are off by the amounts shown, in the same direction as before. Only a physical count settles it; I did not overwrite either side.

---
## 3. The Monday report

**What counts as spend.** Orders that are completed or shipped. Pending, cancelled and refunded do not count. Counting everything would overstate spend by 28% (106.5M on a base of 380.6M). Cost if wrong: pending orders (48.5M) are invisible in spend; if Nana wants them, it is one word in the report.

**Amount.** `orders.total_amount`, not the sum of the lines: lines carry duplicate rows and 300 missing or zero prices. 2,398 orders differ from their lines; for 1,610 of them (67%) the ratio is exactly 0.75, 0.90, 1.10 or 1.25, which looks like deliberate discounts and surcharges, so I did not "correct" them. 114 orders at exactly 0.50 are unexplained. Cost if wrong: if those totals are errors, spend is off by up to 3.5M net.

**One person.** Customer rows with the same trimmed, lower-cased email are added together under the lowest id (533 people, 40,420 rows become 39,885). The rows are not merged in the database. Cost if wrong: two relatives sharing one email would be shown as one customer.

**Definitions.** Trailing 12 months = the 12 calendar months ending with the month of the as-of date. Totals and order counts are lifetime up to that date. Ties in the ranking share a rank. The running total is per person, order by order.

**As-of date.** The report takes a date (default today). The extract ends 2026-08-31 with 24 stray orders dated up to 2027-08, so the demonstration runs as of 2026-08-31. Anchoring to "the latest order date" would have moved the window a year ahead. Cost if wrong: none for production, where "today" is right.

**How it got fast, and which tool.** One pass over the completed/shipped orders with conditional totals and window functions (`rank`, `sum() OVER`), on a partial covering index. The old shape scanned the whole orders table once per customer. Measured: either the index or the single pass alone brings the report from minutes to about a second; the final build, with both and with the extra columns, runs in 0.3 s.

**Materialised summary or live query?** Live. At 0.3 s a stored copy buys nothing and would show stale numbers on Monday morning. It becomes worth it if orders grow roughly a hundredfold; the function is the thing to wrap then.

---
## 4. Category rollup

A recursive query walks the tree; no depth is written into the code. A fifth level added later is counted automatically (shown: hard-coded four joins say 182 sold-out in Electronics, the recursive version says 183). A cycle guard stops a loop from hanging the query, and a trigger refuses an edit that would create one.

**Definitions.** Out of stock = 0 units or fewer; low = 1 to 5 units (parameter, default 5, because 1,949 products are at 10 or fewer and flagging half the catalogue would make the view useless). A product counts once in its own category and once in each ancestor. Products with no category (37, 3.3M of stock) appear in an "(uncategorised)" row so they do not vanish from the totals.

**Repairs.** 9001 "Seasonal Promotions" and 9002 "Promotions" were each other's parent: I made Promotions a root. 9003 "Clearance" pointed at a category that does not exist: I made it a root. Cost if wrong: six products sit one level higher or lower than marketing intended.

---
## 5. What I fixed, what I deliberately did not

**Moved, not deleted.** Rows that cannot be trusted went to `q_orders`, `q_order_items`, `q_inventory_log` with a reason: orders for customers that do not exist (210 orders, 665K), their lines (471), lines with no order (692, 826K), movements for products that do not exist (120), and duplicate lines (575). Cost if wrong: some of these could be real guest orders; they can be moved back with one statement.
**Normalised with the original kept** (`status_raw`, `email_raw`, `city_raw`): status (15 spellings to 5), email, city.
**New rules for new data only** (`NOT VALID`): stock never below zero, price above zero. The 14 negative products and 300 odd lines stay visible rather than being silently altered.
**Left alone on purpose:** timestamps without a time zone (Ghana is on GMT all year with no clock changes, so the missing zone causes no error here); line prices that differ from today's price (that is price history); mixed-case names. Fixing those would have been effort spent on what was never broken.
**No unique index on email.** The 533 duplicate groups would block it, and a merge needs a decision from Nana.

---
## 6. The improvement beyond the brief: a reorder list and a books-balance check

`stock_health()` gives, for every product: units per day (last 28 days), days of cover, units sitting on legacy pending orders that never took stock, what is really available, how many to order to cover 30 days, and a flag (OVERSOLD, OUT, SHORT_FOR_PENDING, LOW, OK). `v_stock_drift` returns no rows when stock equals the sum of movements, so an auditor can check the books in one query.

**What it is worth to Nana.** It turns the stock problem from "I can't trust the counts" into a ranked list: 14 products already oversold, 577 out, 143 low, 1,435 that would run short if all legacy pending orders ship. It is the first thing Adwoa or Nana can open on Monday. Reorder quantities cover 2,652 products and 76,474 units (about 59.2M at selling price, not cost, so treat it as a ceiling to work down from, not a purchase order). Cost if wrong: the 28-day window may not suit seasonal items; days and cover are parameters.

---
## 7. Assumptions list (all of them, with the cost if wrong)

| Assumption | Cost if wrong |
|---|---|
| "complete" = "completed", "canceled" = "cancelled" | 22,259 orders spelled "complete" (and 3,204 "canceled") would be misclassified if they meant something else |
| Stock column is the truth on the 144 drifting products | See section 2 |
| Orphan rows are junk, not real guest orders | 665K of orders and 826K of lines are held in quarantine and can be restored |
| Same email + name = same person | See section 3 |
| Discount/surcharge ratios (0.75, 0.9, 1.1, 1.25) are legitimate | Up to 3.5M net in spend |
| Stock is taken at order placement | See section 1 |
| The extract's busiest month is about 1,170 orders a day; the brief says 4,000 | If the extract is a sample, every timing here has headroom, not less |
| The "before" report is my reconstruction | The real query may be slower or faster; the finding (a scan per customer) fits the symptom |
