# Architecture Decision Records

One file per decision: what we chose, why, what we gave up, and the signal that would make us
change our mind. They are short on purpose. Read them in order; each one maps to a stage of the
solution (orders, audit trail, clean, report, rollup).

Only decisions that shape the architecture are recorded here. Smaller judgement calls and every
assumption, with the cost if it is wrong, are in [`../docs/decisions.md`](../docs/decisions.md).

| ADR | Decision | Stage |
| --- | --- | --- |
| [001](001-take-stock-atomically-when-the-order-is-placed.md) | Take stock atomically, at the moment the order is placed | Orders |
| [002](002-log-every-stock-change-in-the-database.md) | Record every stock change in the database itself, in a log that cannot be edited | Audit trail |
| [003](003-repair-the-data-without-destroying-it.md) | Repair the data without destroying it: quarantine, keep the originals, enforce new rules on new data only | Clean |
| [004](004-serve-the-monday-report-live-from-a-set-based-query.md) | Serve the Monday report live from one set-based query on a partial index | Report |
| [005](005-roll-up-categories-with-recursive-queries.md) | Roll low stock up the category tree with recursive queries, and refuse loops at write time | Rollup |

New decision? Copy [`template.md`](template.md) and take the next number. Never edit an accepted
ADR to change its decision: write a new one that supersedes it.
