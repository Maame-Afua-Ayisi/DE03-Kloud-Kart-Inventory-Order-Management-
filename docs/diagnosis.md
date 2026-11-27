# Kloud Kart — Data Diagnosis

## 1. Purpose

This diagnosis evaluates the integrity and reliability of Kloud Kart's original database before any data cleaning, transformations or structural changes.

The investigation uses SQL integrity checks to identify data-quality problems, measure their extent and estimate their potential business impact. Findings are ranked by danger to the business rather than by the number of affected records.

The main concern is whether Nana and Finance can rely on the database when making decisions about stock availability, sales performance, order values and customers.

## 2. Original database baseline

The original database contains:

| Table | Records |
|---|---:|
| Categories | 94 |
| Products | 4,023 |
| Customers | 40,420 |
| Orders | 159,384 |
| Order items | 336,559 |
| Inventory movements | 282,352 |

All findings below are based on the original data before transformations.

## 3. Prioritised findings

### Finding 1 — Inventory balances and sales movements do not reconcile

**Risk ranking: Critical — operational and financial**

The audit found that the recorded stock balances do not consistently agree with the inventory movement history.

- 144 of 4,023 products have stock balances that differ from their movement records.
- The net difference across these products is 2,375 units.
- 14 products already have negative stock balances, with the lowest balance at -4 units.
- Completed and shipped order items account for 415,712 units, while the inventory movement log records 412,525 units as sales.
- This represents a difference of 3,187 units across 47 products.

**Estimated business exposure**

The average recorded value per unit across completed and shipped order items is approximately:

380,566,270.90 ÷ 415,712 = 915.46 per unit.

Using this average as a proxy, the 3,187-unit sales movement difference represents an indicative value of approximately **2,917,560**.

The 2,375-unit net stock discrepancy represents an additional indicative value of approximately **2,174,209**, using the same average unit value.

These are rough estimates, not confirmed losses. Products have different selling prices, and the net stock difference does not show the value of each individual product discrepancy. The two estimates may also relate to overlapping underlying issues and must not be added together.

**Business impact**

Nana may make replenishment and stock availability decisions using balances that do not reflect actual inventory movements. This creates a risk of overselling, missed sales and unnecessary purchasing. It also makes it difficult to establish whether completed sales have been correctly reflected in stock records.

**Likely underlying weakness**

The inventory process does not consistently reconcile stock balances with recorded movements and completed sales. The original database also permits negative stock quantities.

### Finding 2 — Order totals do not consistently agree with item-level values

**Risk ranking: Critical — financial reporting**

The audit identified discrepancies between stored order totals and the sum of their order items.

- 2,398 of 159,384 orders have mismatched totals.
- The net difference across mismatched orders is -3,477,551.62.
- The gross absolute difference is 5,214,733.92.

The audit also found 577 groups of duplicate order lines, representing 578 additional rows with a recorded value of 941,247.62. These duplicates affect 574 orders.

**Estimated business exposure**

The gross absolute difference of approximately **5.21 million** represents the total scale of disagreement between stored order totals and calculated item totals, before differences offset one another.

The duplicate order lines represent a further **941,247.62 in potentially duplicated recorded value**.

These figures indicate potential reporting exposure, not confirmed financial losses. Duplicate lines may also contribute to the order-total discrepancies, so the amounts should not be added together as though they were separate losses.

**Business impact**

Finance and Operations may produce different sales figures depending on whether they use stored order totals or calculate values from order items. Duplicate lines can also inflate reported quantities and values. This reduces confidence in the figures used to monitor sales and revenue.

**Likely underlying weakness**

Order creation and data loading do not consistently prevent duplicate order lines or ensure that stored order totals agree with their item-level details.

### Finding 3 — Records refer to customers, orders or products that do not exist

**Risk ranking: High — reporting and data integrity**

The audit identified records with missing parent relationships:

- 210 orders have no matching customer, representing 665,180.61 in recorded order value.
- 692 order items have no matching order, representing 826,327.80 in recorded item value.
- 120 inventory movement records refer to missing products.

**Estimated business exposure**

The 210 orders represent approximately **665,181 in order value** that cannot be attributed to a valid customer record.

The 692 orphan order items represent approximately **826,328 in recorded item value** that cannot be reconciled to an existing order.

Together, these records identify approximately 1.49 million in affected recorded values. This is an estimate of the value associated with incomplete relationships, not a confirmed loss. The figures should not be treated as additional revenue discrepancies without checking for overlap with other findings.

**Business impact**

These records cannot be reliably included in customer, order or inventory reporting. Finance may be unable to reconcile all order-item values to orders, while Operations may lack complete information about the products associated with recorded inventory movements.

**Likely underlying weakness**

The original database does not enforce sufficient foreign-key relationships to prevent records from referencing missing parent records.

### Finding 4 — Customer identities are fragmented across multiple records

**Risk ranking: High — customer reporting and marketing**

The audit found:

- 1,314 email values containing stray spaces.
- 2,183 email values containing capital letters.
- 533 groups of customer records sharing an email address after trimming spaces and standardising case.
- 535 additional customer rows across those groups.
- 513 groups have orders associated with more than one customer ID.

**Estimated business exposure**

At least 513 customer identity groups have order activity spread across multiple customer IDs. This means spending and purchase histories may be divided across multiple profiles.

The exact monetary value of fragmented spending has not yet been established. It requires aggregating order values across the affected customer IDs and checking that the records represent the same individuals.

**Business impact**

Customer counts may be overstated, while customer spending and purchase histories may be understated when viewed by individual customer ID. Marketing may also contact the same customer more than once or produce inaccurate customer segments.

**Likely underlying weakness**

Customer identity is not consistently standardised or checked for duplication when records are created or imported.

### Finding 5 — Inconsistent order statuses create unreliable reporting

**Risk ranking: High — sales and revenue reporting**

The audit identified 15 different status representations, including variations in spelling, capitalisation and trailing spaces.

After grouping statuses into business categories, the original database contains:

| Order category | Orders | Recorded amount |
|---|---:|---:|
| Completed or shipped | 124,199 | 380,566,270.90 |
| Cancelled or refunded | 19,176 | 57,998,056.34 |
| Pending | 16,009 | 48,832,610.30 |

**Estimated business exposure**

The database contains approximately **48.83 million in pending order value**. This is the value of orders awaiting completion, not confirmed revenue.

The completed and shipped orders represent approximately **380.57 million in recorded order value**. This is a useful baseline for sales reporting, but it is not independently verified revenue because order-total discrepancies remain unresolved.

**Business impact**

Reports that filter using only one spelling or capitalisation may exclude valid orders or classify them incorrectly. This can cause Nana and Finance to produce different order counts and sales figures.

**Likely underlying weakness**

Order statuses are not restricted to a consistent set of accepted values, and reporting processes may not apply consistent status definitions.

### Finding 6 — Product categorisation and pricing information are incomplete

**Risk ranking: Medium to High — inventory valuation and reporting**

The audit found:

- Three categories that cannot be reached from a root category.
- 37 products without a category.
- The stock value of those uncategorised products is 3,281,371.20.
- 148 order lines have missing prices.
- 152 order lines have zero prices.

**Estimated business exposure**

The 37 uncategorised products represent approximately **3.28 million in recorded stock value** that cannot be reliably assigned to a product category.

The 300 order lines with missing or zero prices create additional uncertainty in order-value reporting. Their exact financial impact requires further investigation.

**Business impact**

Category-level reports may omit products or misrepresent stock distribution. Missing and zero prices may also result in incomplete order values and unreliable sales analysis.

**Likely underlying weakness**

Category relationships and order-line price validation are not sufficiently enforced.

### Finding 7 — Orders exist beyond the apparent end of the dataset

**Risk ranking: Medium — reporting accuracy**

The last normal order date is 31 August 2026, at 23:58:07. However, 24 orders are dated after this point, ranging from 6 September 2026 to 20 August 2027.

Their recorded value is 68,040.02.

**Estimated business exposure**

The 24 future-dated orders represent approximately **68,040 in recorded order value** that may distort reporting if included in the wrong reporting period.

**Business impact**

Sales reports covering periods after August 2026 may include records that do not belong to the expected reporting period. This can distort sales trends and period comparisons.

The records require investigation before they are included or excluded from reporting.

**Likely underlying weakness**

Date validation and controls over imported or future-dated transactions may be insufficient.

### Finding 8 — City values are inconsistently formatted

**Risk ranking: Low — reporting consistency**

Accra appears in four formats, including variations in capitalisation and trailing spaces. The audit also found 485 correction records and 136 records without a usable correction reason.

**Estimated business exposure**

The audit does not establish a direct financial value for this issue. Its measurable impact is the risk of splitting one location into multiple categories in reports.

**Business impact**

Location-based reporting may count customers or orders from the same city separately. Missing correction reasons also reduce the traceability of changes.

**Likely underlying weakness**

Location values are not consistently standardised, and correction records do not always contain sufficient explanatory information.

## 4. Findings that require careful interpretation

Not every difference identified by the audit is necessarily an error.

For example, 4,116 order lines have prices that differ from the current product price. This may be legitimate because product prices can change over time. Historical order prices should not automatically be replaced with current prices.

The audit also found no customers registered after their first recorded order. This check did not identify a problem.

These findings demonstrate why business context must be considered before changing data.

## 5. Overall diagnosis and root causes

The most significant issue is not simply that individual records contain errors. The original database lacks sufficient controls to ensure that related business records remain consistent and reliable.

The findings indicate five underlying weaknesses:

1. **Insufficient data integrity controls:** Missing parent records and weak relationship enforcement allow incomplete records to enter the database.
2. **Weak inventory reconciliation:** Stock balances, inventory movements and completed sales do not consistently agree.
3. **Insufficient order validation:** Duplicate order lines and inconsistent order totals undermine financial reporting.
4. **Lack of standardisation:** Customer identifiers, order statuses and location values are not consistently controlled.
5. **Inadequate reporting controls:** Different teams may use different fields, status definitions or calculations to produce their figures.

These weaknesses mean that Nana and Finance cannot consistently rely on the database for stock, sales and customer reporting without additional validation and reconciliation.

## 6. Recommended priorities

The recommended priorities are:

| Priority | Area | Reason |
|---|---|---|
| 1 | Inventory reconciliation and stock validation | Directly affects stock availability, overselling and replenishment decisions |
| 2 | Order totals and duplicate order lines | Creates significant uncertainty in financial and sales reporting |
| 3 | Missing relationships | Prevents complete and reliable order, customer and inventory reporting |
| 4 | Order status standardisation | Ensures consistent definitions of completed, cancelled, refunded and pending orders |
| 5 | Customer identity standardisation | Improves customer counts, spending analysis and marketing lists |
| 6 | Category, price and date validation | Improves reporting completeness and reliability |
| 7 | City standardisation | Improves location-based reporting |

The first two priorities deserve immediate attention because they directly affect Nana's stock decisions and the financial figures used by Finance.

## 7. Assumptions and limitations

- All findings describe the original database before transformations.
- Monetary amounts are expressed in the database's recorded currency units. The currency should be confirmed against the source data before external presentation.
- The average unit value used for inventory exposure is based on completed and shipped order-item values. It is a proxy, not a product-specific valuation.
- Net inventory differences may conceal larger positive and negative differences across individual products.
- Order-total discrepancies and duplicate-line values may overlap. They must not be added together as confirmed losses.
- Pending order value is not recognised revenue.
- Duplicate email groups are potential duplicate identities; they do not prove that every matching record belongs to the same individual.
- Historical price differences are not automatically errors.
- The audit identifies data-quality and integrity risks but does not, by itself, establish the exact application or process that introduced each problem.
- Estimates represent potential business exposure, not confirmed financial losses.

## 8. Conclusion

The original Kloud Kart database contains significant weaknesses in inventory reconciliation, order validation, record relationships and reporting consistency.

The most serious concern is that stock and sales figures cannot be fully reconciled, while order totals and item-level values also disagree. These problems undermine confidence in the information Nana uses to make operational decisions and the figures Finance uses to report business performance.

Kloud Kart should first establish reliable inventory and order records, then strengthen relationship enforcement, standardise key business fields and introduce consistent reporting controls.

Any changes should preserve the original data and be supported by before-and-after verification, clearly showing what was corrected, what remains unresolved and what could not be verified.