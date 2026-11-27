# ADR-002: Record every stock change in the database itself, in a log that cannot be edited

**Status:** Accepted · **Date:** 2026-11-27 · **Deciders:** Ayisibea (Nana Adjei was not available for questions; decided on his behalf, as the brief allows)

## Context
An auditor must be able to walk every movement. In the data: 144 of 4,023 products disagreed with their own log by 2,375 units net; 3,187 units sold on completed or shipped orders were never logged; 136 of 485 corrections had a blank or "??" note; 14 products were already below zero. No physical count exists. `race_test.py` removes its own fixture rows from `inventory_log` with a plain `DELETE` and must run unmodified.

## Decision
A trigger on `products` writes a movement for every change to `stock_quantity`, whoever makes it. A caller labels it (sale, return, restock...) through transaction settings; an unlabelled change is logged as a `correction` saying "direct update, no reason supplied". A new `order_id` column ties each sale to its order. Editing a log row is blocked by a trigger; deleting is closed to the application role by privileges. Manual changes go through `record_stock_movement`, which demands a reason and, for corrections and damage, a real note. The application connects as `kloudkart_app`, which can read and call the order functions but cannot write the tables directly. The 144 disagreements were reconciled by adopting the stock column (the shop sells from it) and adding one labelled `reconciliation` movement per product; the 14 negative products stay visible.

## Alternatives considered
- **Log only inside `place_order`:** a restock or hand edit would bypass it.
- **A trigger that blocks deletes too:** would break `race_test.py`.
- **Adopt the log and overwrite the stock column:** changes what the shop sells with no evidence the log is right.
- **Overwrite the log silently:** destroys the evidence of the disagreement.

## Consequences
Better: `stock = sum(movements)` holds for every product (`v_stock_drift` returns no rows) and no change can be silent. Worse: one extra insert per sale, and the table's owner can still delete rows, so protection is against the application and mistakes, not against whoever holds the owner password. If the log was right and the stock column wrong, 144 products are off by the amounts shown until a physical count of those 144 and the 14 negative products settles it.

## Revisit when
An auditor needs tamper evidence against the database owner (then add a hash chain or ship the log elsewhere), or a physical count disagrees with the stock column for more than a handful of the 144.
