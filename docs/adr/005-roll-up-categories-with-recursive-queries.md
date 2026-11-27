# ADR-005: Roll low stock up the category tree with recursive queries, and refuse loops at write time

**Status:** Accepted · **Date:** 2026-11-27 · **Deciders:** Ayisibea (Nana Adjei was not available for questions; decided on his behalf, as the brief allows)

## Context
Categories nest 4 levels today and marketing keeps adding subcategories. The data had a loop (9001 and 9002 were each other's parent) and a category whose parent does not exist (9003). 37 products have no category (3.3M of stock). 1,949 of 4,023 products hold 10 units or fewer, so a threshold of 10 would flag half the catalogue (577 are at zero, 1,094 hold 1 to 5).

## Decision
A recursive closure of every (descendant, ancestor) pair with a visited-list guard, plus a recursive breadcrumb view; `low_stock_rollup(threshold)` counts each product once in its own category and once in each ancestor. Out of stock is 0 units or fewer; low is 1 to `threshold` units, default 5. Products with no category appear in an "(uncategorised)" row. A trigger refuses any edit that would create a loop. Categories 9002 and 9003 were made roots.

## Alternatives considered
- **Hard-coded four self-joins:** measured on a fifth level: 182 sold-out products in Electronics where the true count is 183.
- **A stored path column or nested sets:** must be maintained on every edit.
- **The `ltree` extension:** an install the brief does not allow.

## Consequences
Better: any depth (tested to 14 levels), about 2 ms for all categories, and a bad edit is refused when it is made. Worse: a small cost on category edits, and six products in category 9001 may sit a level away from where marketing intended. The threshold of 5 is an assumption for Nana to set.

## Revisit when
The tree grows beyond about 10,000 categories or is re-parented often.
