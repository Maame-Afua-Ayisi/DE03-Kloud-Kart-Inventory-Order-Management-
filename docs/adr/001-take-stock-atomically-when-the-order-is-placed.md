# ADR-001: Take stock atomically, at the moment the order is placed

**Status:** Accepted · **Date:** 2026-11-27 · **Deciders:** Ayisibea (Nana Adjei was not available for questions; decided on his behalf, as the brief allows)

## Context
Nana oversold his best seller twice: two orders took the same last unit. `race_test.py` fires two buyers at one unit (25 rounds) and 400 buyers at 50 units. Measured on the raw schema: "check the stock, then update" failed 25 of 25 rounds and sold 400 of 50 (stock ended at -350). A trigger that reads stock and then writes it failed 24 to 25 of 25 rounds and sold 279 to 400 of 50; adding `CHECK (stock >= 0)` kept stock safe but the losing buyers got a raw database error instead of "out of stock". Separately, pending orders never took stock: the log has 262,088 sale rows against 262,106 lines on completed or shipped orders. After cleaning, 15,985 pending orders hold 63,224 units that were never removed from stock; if they all shipped, about 2,025 products would be short by about 31,600 units. The brief's flash sale is about 400 orders in ten seconds on one product.

## Decision
`place_order(customer, product, quantity)` takes stock with one statement, `UPDATE products SET stock_quantity = stock_quantity - q WHERE product_id = x AND stock_quantity >= q`, and reads the row count straight after it. Only if a row changed does it create the order (status `pending`), its line and its movement, in the same transaction. Otherwise the buyer gets `Out of stock: only N available` and nothing is created. `CHECK (stock >= 0)` stays as a second wall. `cancel_order` returns exactly the units the log says an order took. Legacy pending orders are not reserved retroactively; `stock_health()` lists the exposure.

## Alternatives considered
- **Check the stock, then update:** a gap between the look and the change. Measured: 25 of 25 rounds failed.
- **A trigger alone:** the same gap inside a trigger. Measured: oversold, or the wrong message with a `CHECK`.
- **`SELECT ... FOR UPDATE`, then update:** correct, but two statements where one does the job.
- **`SERIALIZABLE` with retry:** 400 buyers on one row all fail and retry at the busiest second.
- **A queue or single order worker:** new infrastructure, which the brief rules out.
- **Take stock at payment or shipment:** leaves a window where a unit is promised twice.
- **Reserve all legacy pending orders now:** pushes about 2,025 products below zero.

## Consequences
Better: exactly one winner every time (30 full runs of `race_test.py`, 30 passed), no retry loop, no order for a refused buyer. Worse: buyers of the same product queue on one row; measured on one CPU, 595 orders per second with 50 buyers and 123 with 400, against about 40 needed. 400 simultaneous buyers also need 400 connections, so `max_connections` must be raised or a pool used before the first flash sale. An abandoned order now holds stock until it is cancelled, so the shop must use `cancel_order`. To look after: in PL/pgSQL a `PERFORM` resets `FOUND`; my first build tested `FOUND` after a `PERFORM` and failed the race test, so the function reads `ROW_COUNT` immediately.

## Revisit when
Single-product demand on Kloud Kart's own server stays above roughly 100 orders per second, the 400-buyer test fails on that server, or abandoned pending orders older than 7 days hold more than 1% of units on hand (that limit is a proposal for Nana to set).
