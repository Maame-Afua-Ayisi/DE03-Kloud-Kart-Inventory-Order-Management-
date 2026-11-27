# Key Decisions: What I Chose, What I Rejected, and What It Costs Nana If I'm Wrong

This document records the main technical and business decisions behind the Kloud Kart inventory and order-management solution. It explains the alternatives considered, the assumptions made where Nana was unavailable, and the consequences if those assumptions prove wrong.

References to findings F1–F13 are from `docs/diagnosis.md`. Performance measurements are from `tests/performance_test_results.txt` and the related test evidence.

---

## 1. Preventing overselling

### Decision

I implemented `place_order()` using an atomic conditional stock update:

```sql
UPDATE products
SET stock_quantity = stock_quantity - p_quantity
WHERE product_id = p_product_id
  AND stock_quantity >= p_quantity;
```

The order is created only if this update succeeds. The stock change, order, order line and corresponding movement record are committed in the same transaction.

If the update affects no row, the function returns a clear refusal, including the available stock where the product exists. It does not create an order.

The database also has a `CHECK (stock_quantity >= 0)` constraint as a second safeguard for new and updated stock values.

### Why it works

PostgreSQL locks the product row while the update runs. If two customers attempt to buy the same last unit, one update succeeds first. The other waits for the row lock and then evaluates the condition against the updated stock. Since no unit remains, the second update affects no row and the order is refused.

This avoids a separate read-then-write operation, where two customers could both read the same available quantity before either updates it.

### Would triggers alone have solved it?

No. The stock movement trigger records changes; it does not decide whether an order is allowed to take stock. The protection comes from the conditional update inside `place_order()`.

A trigger that simply reads the available stock and then allows a separate update would still be vulnerable to concurrent requests. A trigger could contain a safe conditional update, but it is the atomic operation, not the fact that it is inside a trigger, that prevents overselling.

The `CHECK` constraint is also not a complete replacement. It prevents negative stock from being stored, but does not by itself provide the application with the intended out-of-stock response.

### Alternatives considered

| Alternative | Decision and reason |
|---|---|
| Read stock, then update it | Rejected. Two buyers can read the same last unit before either update completes. |
| Trigger that only checks stock | Rejected. A separate check and update leave a concurrency gap. |
| `SELECT ... FOR UPDATE` followed by an update | Correctly usable, but adds a separate read when the conditional update already handles the required locking. |
| Serializable transactions with retries | Could provide correctness, but introduces transaction retries and additional work under heavy contention on one product. |
| Advisory locks | Unnecessary for this operation because PostgreSQL already locks the product row during the update. |
| A separate order queue or worker | Rejected because the brief requires the existing PostgreSQL infrastructure and does not provide for new infrastructure. |

### Test evidence

The unmodified `race_test.py` passed 25 repeated last-unit tests: one buyer succeeded, one was refused, and stock did not go below zero.

A separate test with 400 buyers competing for 50 units produced 50 successful orders and 350 refusals, with no overselling or test errors. It completed in approximately 3.28 seconds in the test environment.

These results demonstrate correctness under the tested contention. They do not establish the maximum capacity of Kloud Kart's live server.

### Assumptions and consequences

- **Stock is taken when an order is placed, while the order is pending.** This prevents the same stock from being promised to multiple customers. The cost if wrong is that an abandoned pending order can continue to hold stock. It must be released through `cancel_order()`, which restores the stock recorded against that order. If Nana wants stock reserved only after payment, the stock update should move to the payment step.

- **Legacy pending orders are not automatically reserved again.** There are 15,985 pending orders in the cleaned data, representing 63,224 units. Applying new reservations to all of them could create additional shortages. The stock health report identifies products whose available stock is insufficient for the outstanding commitments it recognises. The cost if this assumption is wrong is that an old order may still be fulfilled without stock being available. Nana should review the legacy orders before deciding which remain valid.

- **The function uses the product's current selling price when the order is placed.** The order total is calculated from that price and the requested quantity. The function does not implement promotions, customer-specific discounts or other pricing rules. If the shop applies those rules, the application and order process must supply the correct final price.

- **One product is handled per function call.** This matches the supplied race-test contract. A multi-product basket would need to call the function for each product. The application should process basket items in a consistent product-ID order to reduce the risk of deadlocks when different baskets contain overlapping products.

- **Invalid quantities and unknown customers or products are refused.** This prevents invalid requests from changing stock or creating orders.

### Flash-sale considerations

The 400-buyer test provides evidence that the database logic handles contention for a single product. However, it does not prove that the live server can handle the entire expected flash-sale workload.

Before a live sale, the application team should review database connection capacity and use connection pooling where appropriate. Four hundred simultaneous buyers do not automatically require 400 separate database connections, but the application's connection strategy must be tested against the expected traffic.

The cost of ignoring this preparation is that requests could queue or fail even though the stock-control logic itself is correct.

---

## 2. Recording every stock movement

### Decision

I added triggers to the `products` table so that changes to `stock_quantity` automatically create entries in `inventory_log`.

The trigger records changes made through the order function, stock-management functions, scripts or direct database updates. It records the quantity change, reason, note and associated order where available.

An unlabelled direct stock change is recorded as a correction with a note indicating that no reason was supplied. This means the change is visible, even when the person making it has not provided an explanation.

Manual stock changes should use `record_stock_movement()`. This function accepts approved movement reasons and requires a meaningful note for corrections and damage.

I also added an order reference to the movement log so that sale movements can be traced back to the order that caused them.

### Protecting the history

Updates to existing movement records are blocked by a trigger. The application role also cannot update or delete movement records directly.

I did not add a general delete-blocking trigger because the supplied race tests need to remove their own test fixtures. Instead, the application role is denied delete permission.

### Alternatives considered

- **Logging only inside `place_order()`:** Rejected because restocking, corrections and direct stock changes could bypass the order function.
- **Relying on users to insert movement records manually:** Rejected because an update to stock could occur without a matching movement.
- **Blocking all deletes with a trigger:** Rejected because it would interfere with the supplied test cleanup process.

### Honest limitation

The protection is designed for normal application access and accidental changes. A database owner or sufficiently privileged administrator can still alter or delete records.

The cost if this protection is misunderstood is that an auditor may assume the log is impossible to alter. Access to database-owner credentials must therefore be restricted and monitored.

### Reconciliation decision (F1)

The initial audit found that 144 of 4,023 products had stock figures that disagreed with their movement histories, with a net difference of 2,375 units.

I treated `products.stock_quantity` as the working stock figure because the order process uses that column to decide whether stock can be sold. I added labelled reconciliation movements to bring the movement history into agreement with the stock figures.

The reconciliation does not prove that either figure matches the physical stock on the shelves. If the movement history was correct and the stock column was wrong, the affected products may still be inaccurate. A physical stock count is the only way to settle that question.

---

## 3. The Monday customer-spending report

### What counts as spending?

**Decision:** Only completed and shipped orders count as customer spending. Pending, cancelled and refunded orders are excluded.

This gives Finance and Operations a consistent starting point for reporting completed business.

The cost if wrong is that pending orders are excluded from the spending report. The report can be changed if Nana and Finance decide that pending orders should be included, but that definition should be agreed before the report becomes an official management figure.

### Which order amount is used?

**Decision:** The report uses `orders.total_amount`, rather than recalculating totals from individual order lines.

The data contains duplicate order lines, missing and zero line prices, and differences between order totals and line-item sums. Reconstructing every order total from those lines would therefore introduce additional uncertainty.

After cleanup, 1,907 orders still have totals that differ from their line-item sums. I have not assumed these differences are discounts or surcharges. Their cause needs confirmation from Finance.

The cost if the stored order totals are wrong is that reported spending will also be wrong. The current report preserves the recorded order totals rather than silently changing historical financial figures.

### What counts as one customer?

**Decision:** Customer records with the same trimmed, lower-case email address are grouped under the lowest customer ID in the group. The underlying customer records are not physically merged or deleted.

This changes the report from 40,420 customer records to 39,885 reported customer identities.

The cleanup audit found 533 groups containing more than one customer record, and 513 of those groups had orders across multiple customer IDs.

The cost if wrong is that two different people sharing an email address could be reported as one customer. The grouping should be confirmed before it is adopted as the official customer definition.

### Reporting definitions

I made the following choices because the brief does not define them fully:

- **Trailing 12 months:** The 12 calendar months ending with the month containing the report's as-of date.
- **Lifetime total and order count:** Calculated up to the as-of date, rather than limited to the trailing 12 months.
- **Ranking:** Customers with equal spending share the same rank.
- **Running total:** Calculated separately for each reported customer, in order of transaction date and order ID.
- **Zero-spend customers:** Included so the report covers all customer identities, not only those with completed or shipped orders.

### As-of date

The report accepts an as-of date and defaults to the current date. For the supplied dataset, I use `2026-08-31`, because that is the final normal reporting date. The data also contains 24 orders dated after that point, extending into 2027.

Using the current date for the demonstration would shift the reporting window beyond the period the dataset was intended to represent. In production, the report can use the actual reporting date.

### How the report was made faster

The report uses a set-based calculation rather than repeatedly scanning the orders table for each customer. It calculates customer totals and monthly spending together, uses window functions for ranking and running totals, and benefits from a partial covering index for completed and shipped orders.

The result is that the full report returns 39,885 customer records in approximately **2.22 seconds**. The top-100 report takes approximately **1.71 seconds** in the latest recorded performance test.

The case brief gives the existing report time as approximately 40 minutes. That is the supplied baseline, not a measurement I reproduced under identical conditions. The new timings were measured in the test environment.

### Live query or materialised summary?

**Decision:** Keep the report as a live query.

The latest measured runtime is already within the brief's requirement of seconds on an ordinary laptop. A materialised summary would add a refresh process and could show stale figures. It is not justified by the current runtime.

If the data volume grows substantially and the report becomes too slow, a stored summary can be reconsidered.

---

## 4. Recursive category rollup

### Decision

I used recursive SQL to traverse the category hierarchy rather than writing a fixed number of joins.

The category tree can grow beyond its current three or four levels. A recursive query continues to work when marketing adds another level, without requiring the SQL to be rewritten.

I also added cycle detection to the recursive traversal and a trigger to prevent category changes that would create a cycle.

### Definitions

- **Out of stock:** Stock quantity is zero or below.
- **Low stock:** Stock quantity is between one and the configured threshold, which defaults to five.
- **Category totals:** A product contributes to its own category and each ancestor category.
- **Uncategorised products:** Products without a category are included in a separate uncategorised result rather than disappearing from the report.

The threshold of five is an implementation assumption, not a value specified by the brief. It can be changed when Nana or Operations agrees on a different definition of low stock.

### Category repairs

The audit found a circular relationship between categories 9001 and 9002. Each was the other's parent. Category 9003 also pointed to a parent that did not exist.

I made category 9002, Promotions, a root and made category 9003, Clearance, a root. These repairs allow the categories to be traversed without loops or missing parent paths.

The cost if the intended hierarchy was different is that products in those categories may appear at a different level in the rollup than Marketing expects. The categories should be reviewed with the team responsible for maintaining them.

The recursive rollup returns 95 rows: 94 categories and one uncategorised group. Its latest measured execution time was approximately **3.6 milliseconds**.

---

## 5. What I cleaned, quarantined and deliberately left unchanged

### Quarantine rather than delete

I moved records that could not be safely linked to valid parent records into quarantine tables:

- 210 orders with missing customer records.
- 471 order lines belonging to those orders.
- 692 order lines with no matching order.
- 120 inventory movements with no matching product.
- 575 duplicate order lines.

The records remain available for investigation and possible restoration. They were not silently discarded.

The cost if these records were valid business transactions is that they are excluded from normal reporting and operations until reviewed. In particular, the missing-customer orders may need investigation before they can be restored.

### Normalisation

I standardised inconsistent order statuses, trimmed and lower-cased customer email addresses, and standardised city names. Original values were retained in raw-value columns where appropriate.

This makes reporting and matching more consistent without losing the original values needed for investigation.

### Constraints for new data

I added database rules to prevent new invalid stock quantities and non-positive order-line prices. Two constraints remain `NOT VALID` because historical records still violate them.

This allows the database to enforce the rules for new or updated rows without pretending that the historical problems have already been resolved.

The 14 products with negative stock and the remaining 300 null or zero line prices are still visible for investigation.

### What I deliberately did not change

- **Historical line prices that differ from today's product price:** These may represent valid historical prices. Replacing them with today's price would destroy price history.
- **Customer accounts with shared email addresses:** I grouped them for reporting but did not merge or delete the underlying accounts. A business decision is needed first.
- **Order totals that differ from line totals:** I preserved the recorded order totals because the cause of the differences has not been established.
- **Negative historical stock:** I did not invent stock movements or silently change the quantities to make the figures appear correct. They remain visible for physical verification.

The general principle was to correct clear structural problems, preserve questionable records and avoid changing historical business facts without evidence.

---

## 6. Improvement beyond the brief: stock health and movement reconciliation

I added `stock_health()` and `v_stock_drift` to address two operational questions not fully answered by the required low-stock category report.

### Stock health and reorder estimates

`stock_health()` returns a product-level view of recent demand, days of cover, legacy pending commitments, estimated available stock, reorder quantity and a status flag.

Its default assumptions are:

- 28 days of recent demand.
- 30 days of desired stock cover.
- A low-stock threshold of five units.

The function allows these values to be changed through its parameters.

The cost if wrong is that recent demand may not predict future demand accurately, particularly for seasonal products or products affected by promotions. Reorder quantities also do not include supplier lead times, supplier availability or purchase costs. They are planning estimates, not purchase orders.

### Movement reconciliation

`v_stock_drift` compares current product stock with the net movement history. It returns products where the two figures do not agree.

This gives Nana and Adwoa a repeatable check rather than requiring them to compare stock and movement records manually.

The check returned no discrepancies in the verified working database. This confirms agreement between the database figures and the recorded movements; it does not prove physical stock accuracy.

### Why this improvement was chosen

A scheduled data-quality audit would help detect problems, but would not directly tell Nana which products need attention. Email alerts would require infrastructure not provided for in the brief. A materialised daily snapshot is unnecessary while the stock health report runs quickly on the current dataset.

The chosen improvement gives Operations a product-level action list and gives the analyst a repeatable reconciliation check, using the existing PostgreSQL database.

---

## 7. Summary of key assumptions and their consequences

| Assumption or decision | Cost if wrong |
|---|---|
| Stock is reserved when an order is placed. | Abandoned pending orders can hold stock until cancelled. |
| Legacy pending orders are not automatically reserved again. | Some old orders may still be fulfilled without stock being available. |
| The product's current price is used when a new order is placed. | Promotions or special pricing must be handled separately by the application. |
| Completed and shipped orders count as spending. | Pending order value is excluded from the customer-spending report. |
| The stored order total is used instead of recalculating from order lines. | Historical reporting remains wrong if the stored total itself is wrong. |
| Matching normalised email addresses represent one reporting identity. | Different people sharing an email address may be grouped together. |
| The stock column was used as the working truth during reconciliation. | If the movement history was correct, some reconciled stock figures may still be inaccurate. |
| Quarantined records are excluded from normal operations until reviewed. | Valid transactions may be temporarily absent from operational reports. |
| A low-stock threshold of five units is useful. | The report may flag too many or too few products for Nana's actual replenishment needs. |
| The last 28 days are a useful demand estimate. | Seasonal or promotional demand may make reorder quantities inaccurate. |
| The supplied dataset is smaller than the stated daily business volume. | Performance results may not represent the live server's behaviour at full business volume. |

## Final position

The solution prioritises preventing overselling, preserving an auditable stock history, and producing reliable operational reports without adding infrastructure.

The tests show that the order mechanism prevents overselling under the tested contention, the reports run within the required time on the test dataset, and the stock movement records reconcile in the working database.

The main outstanding business actions are to verify physical stock, investigate unresolved order-total differences, review legacy pending orders, confirm the customer identity and spending definitions, and test application connection capacity before the first flash sale.