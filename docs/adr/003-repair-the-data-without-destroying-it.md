# ADR-003: Repair the data without destroying it: quarantine, keep the originals, enforce new rules on new data only

**Status:** Accepted · **Date:** 2026-11-27 · **Deciders:** Ayisibea (Nana Adjei was not available for questions; decided on his behalf, as the brief allows)

## Context
Foreign keys cannot be added while orphans exist. In the load: 692 order lines point to orders that do not exist (826K); 210 orders belong to customers that do not exist (665K), with 471 lines; 120 stock movements point to missing products; 578 identical duplicate lines (941K) inflate item-level figures. Order status has 15 spellings of 5 statuses, 3,437 emails carry stray spaces or capitals, and "Accra" is stored four ways. 14 products are below zero and 300 lines have a zero or missing price, so a validated constraint on those would fail or force invented numbers.

## Decision
Untrusted rows move to `q_orders`, `q_order_items` and `q_inventory_log` with a reason and a timestamp; of each duplicate group the lowest `order_item_id` stays. Status, email and city are normalised in place after copying the originals to `status_raw`, `email_raw` and `city_raw` (116,252, 3,437 and 8,109 values rewritten). Foreign keys and the status, quantity and reason checks are validated; `stock >= 0` and `price > 0` are added `NOT VALID`, so they bind every new or changed row while old rows stay visible. Each step writes its row count to `migration_log`, and live plus quarantined rows equal the loaded counts (tested).

## Alternatives considered
- **Delete the bad rows:** irreversible; if they are real guest orders, 1.5M of sales vanish.
- **Keep them and add `NOT VALID` foreign keys:** the keys would not protect old rows and every report would still join them.
- **Normalise only in views or at query time:** every query has to remember to.
- **Fix the old negative stock and prices first:** means guessing numbers.

## Consequences
Better: live tables are clean, every change is reversible and counted, and the database refuses new bad rows. Worse: three extra columns to carry, and if the orphan orders are real, 665K of revenue is missing from reports until restored. Left alone on purpose, because they were never broken: names, phone formats, line prices that differ from today's price (price history), and timestamps without a time zone (Ghana is on GMT all year). To look after: a retention decision for the quarantine tables.

## Revisit when
Nana recognises any quarantined rows as real, or a physical count settles the 14 negative products (then run `VALIDATE CONSTRAINT` on both unvalidated checks).
