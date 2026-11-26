# Kloud Kart — Data Diagnosis

## 1. Purpose

This diagnosis examines the supplied Kloud Kart PostgreSQL database to identify weaknesses in its structure, data integrity and reporting reliability.

The objective is to establish what the database currently permits, quantify the problems found, explain their potential business impact on Nana's operations and rank the risks according to their seriousness.

The diagnosis also informs the design of the improved database solution.

## 2. Database baseline

The supplied dataset contains 822,832 records across six tables.

| Table | Record count |
|---|---:|
| categories | 94 |
| products | 4,023 |
| customers | 40,420 |
| orders | 159,384 |
| order_items | 336,559 |
| inventory_log | 282,352 |
| **Total** | **822,832** |

Kloud Kart processes approximately 4,000 orders per day. Consequently, weaknesses affecting stock accuracy, order records and customer spending reports could affect important operational decisions.

## 3. What the supplied schema does not protect

The supplied schema defines primary keys but provides limited protection for relationships and business rules.

| Missing protection | What the database currently permits | Evidence from the diagnosis |
|---|---|---|
| Foreign keys | Records can reference customers, orders or products that do not exist. | 210 orders reference missing customers; 692 order items reference missing orders. |
| Self-referencing category constraint | Category parent references are not enforced. | One missing parent category and a two-category cycle. |
| NOT NULL constraints | Important values can be missing. | 148 order items have missing unit prices. |
| CHECK constraints | Invalid values can be stored without database-level validation. | 14 products have negative stock. |
| UNIQUE constraints | Duplicate business identifiers are possible. | 533 groups of customers share normalised email addresses. |
| Controlled status and movement values | Different spellings and representations can be stored. | Seven normalised order-status values and multiple inventory movement reasons. |
| Supporting indexes | Queries on non-primary-key columns may require expensive scans. | The supplied schema has primary-key indexes but no additional indexes. |

These missing protections do not mean that every unusual record is necessarily invalid. Some values require business-rule confirmation before they can safely be corrected.

For example, a repeated email address may belong to multiple people, and a zero-quantity inventory movement may represent a stock take where no adjustment was necessary.

## 4. Diagnostic findings

### 4.1 Category integrity

**F-01: Missing parent category**

- **Evidence:** Category 9003, Clearance, references parent category 8999, which does not exist.
- **Count:** 1 orphaned category.
- **Business impact:** The category hierarchy is incomplete. Reports navigating parent and child categories may fail to place this category correctly.
- **Limitation:** The intended parent category cannot be established from the supplied records alone.

**F-02: Circular category relationship**

- **Evidence:** Category 9001, Seasonal Promotions, references category 9002, Promotions, while category 9002 references category 9001.
- **Count:** 2 categories involved in a cycle.
- **Business impact:** Recursive category reporting can repeatedly revisit these records unless cycle detection is implemented.
- **Recommendation:** Use recursive queries with cycle protection and resolve the category relationship with business confirmation.

**F-03: Products without categories**

- **Evidence:** 37 products have NULL category IDs.
- **Count:** 37 of 4,023 products.
- **Business impact:** These products may be omitted from category-based low-stock reports.
- **Recommendation:** Include uncategorised products explicitly in reporting rather than silently excluding them.

**F-04: Category depth and reachability**

- **Evidence:** The hierarchy contains a maximum depth of four among categories reachable from roots. A total of 91 categories are reachable from roots, while two belong to the cycle and one references a missing parent.
- **Business impact:** Category reporting should not rely on a fixed number of hierarchy levels. Marketing may add further subcategories.
- **Recommendation:** Use recursive queries that support arbitrary depth and include cycle protection.

**F-05: Product category references**

- **Evidence:** No non-NULL product category IDs reference nonexistent categories.
- **Result:** 0 invalid product-to-category references.
- **Business impact:** This relationship currently has no detected orphaned product references, although NULL category assignments remain an issue.

### 4.2 Product and inventory integrity

**F-06: Negative product stock**

- **Evidence:** 14 products have negative stock quantities.
- **Count:** 14 of 4,023 products.
- **Business impact:** Negative stock indicates that the recorded balance is below zero. It creates a risk of accepting orders against unavailable stock and undermines confidence in stock availability.
- **Recommendation:** Prevent stock deductions that would make a balance negative through an atomic database operation. Investigate existing negative balances before correcting them.

**F-07: Stock reconciliation differences**

- **Evidence:** Comparing current product stock with the net quantity recorded in inventory_log produces:
  - 3,879 products with matching values.
  - 144 products with differences.
  - 0 products without inventory log entries.
- **Business impact:** Nana cannot confidently use the movement log to reconstruct stock balances for the 144 products without further investigation.
- **Important limitation:** Current stock should equal opening stock plus subsequent recorded movements. The supplied data does not establish whether opening balances were recorded. Therefore, the 144 differences are unexplained reconciliation differences, not confirmed errors.
- **Recommendation:** Establish an opening-stock baseline and ensure every subsequent movement is recorded.

**F-08: Inventory movements referencing unknown products**

- **Evidence:** 120 inventory log entries reference 111 product IDs that do not exist in the products table. All 120 entries have the reason `sale`, with a combined quantity change of -120.
- **Business impact:** These movements cannot be reliably linked to current product records. This weakens the audit trail and makes it difficult to explain historical stock changes.
- **Limitation:** The records may relate to deleted products, incorrect identifiers or an incomplete extract. The available data does not establish which explanation is correct.
- **Recommendation:** Investigate the unknown IDs and preserve historical movement records. Prevent new movements from referencing nonexistent products.

**F-09: Negative stock versus movement history**

- **Evidence:** Of the 14 products with negative stock, 13 have net logged movements equal to their current stock. JBL Kettle Mini (product 6295) has current stock of -1 but net logged movements of +3.
- **Business impact:** The difference suggests that the movement history does not fully explain this product's current balance.
- **Limitation:** The opening balance is unknown, so equality or inequality alone cannot establish whether the movement history is complete.
- **Recommendation:** Investigate the opening balance and historical movements before making corrections.

### 4.3 Customer integrity

**F-10: Repeated normalised email addresses**

- **Evidence:** 533 groups share an email address after applying `LOWER(TRIM(email))`.
  - 531 groups contain two customer records.
  - 2 groups contain three customer records.
  - 1,068 customer records are involved.
- **Business impact:** If some records represent the same people, customer counts and spending rankings may be inflated or split across multiple customer IDs.
- **Additional evidence:** Of the 1,068 records, 1,048 have orders and 20 do not. Together, the records are associated with 4,240 orders worth 12,875,754.09.
- **Limitation:** These records cannot all be treated as confirmed duplicates. Some may represent different people sharing an email address.
- **Recommendation:** Investigate likely duplicates before merging customer records. Do not automatically combine their order histories.

**F-11: Customers without orders**

- **Evidence:** 768 of 40,420 customers have no associated orders.
- **Business impact:** These customers contribute no order spending, but should remain visible in reports covering all customers.
- **Recommendation:** Use LEFT JOINs in customer reports so customers without orders are not excluded.

**F-12: Repeated phone numbers**

- **Evidence:** Two phone numbers appear against multiple customer records, affecting four records.
- **Business impact:** Phone numbers alone cannot reliably identify unique customers.
- **Limitation:** The records contain different names, email addresses and cities, so they may represent shared or reused numbers.
- **Recommendation:** Do not impose phone-number uniqueness without confirming the business rule.

**F-13: Email format anomalies**

- **Evidence:** A basic email-format check flagged 1,314 records, approximately 3.25% of customers. Inspection showed that many contain surrounding whitespace.
- **Business impact:** Inconsistent email formatting can affect matching, deduplication and customer communications.
- **Limitation:** A simple regular expression cannot establish whether an email address exists or is deliverable.
- **Recommendation:** Normalise whitespace and validate email formats when customer records are created or updated.

### 4.4 Order integrity and reporting

**F-14: Orders referencing missing customers**

- **Evidence:** 210 orders reference nonexistent customer IDs, involving 190 distinct customer IDs.
- **Count:** Approximately 0.13% of all 159,384 orders.
- **Business impact:** These orders cannot be reliably attributed to customers, potentially affecting customer-spending reports.
- **Recommendation:** Investigate the missing customer records and enforce customer references for new orders.

**F-15: Order items referencing missing orders**

- **Evidence:** 692 order items reference 689 nonexistent order IDs.
- **Count:** Approximately 0.21% of the 336,559 order items.
- **Business impact:** These line items cannot be included in a reliable order-level calculation because their parent orders are missing.
- **Recommendation:** Preserve the historical records for investigation and prevent new orphaned order items.

**F-16: Future-dated orders**

- **Evidence:** 15 orders have dates later than the current date used for the diagnosis. The earliest order date is 2 August 2025 and the latest is 20 August 2027.
- **Business impact:** Future-dated orders could distort time-based spending reports, especially trailing-12-month calculations.
- **Limitation:** The cause is unknown. These may be test records, incorrect timestamps or legitimate future-dated entries.
- **Recommendation:** Investigate the records and define how future-dated orders should be handled in reporting.

**F-17: Inconsistent order statuses**

- **Evidence:** The data contains 15 raw status values, which reduce to seven after lowercasing and trimming:
  - completed: 89,066
  - complete: 22,285
  - pending: 16,009
  - shipped: 12,848
  - cancelled: 9,488
  - refunded: 6,479
  - canceled: 3,209
- **Business impact:** Different representations of the same status can cause inconsistent report filters and incorrect spending calculations.
- **Limitation:** The business meaning of `complete` versus `completed`, and `canceled` versus `cancelled`, needs confirmation.
- **Recommendation:** Define a controlled set of statuses and document which statuses qualify as customer spending.

**F-18: Stored order totals do not match calculated line totals**

- **Evidence:** 2,426 of 159,384 orders have stored totals that differ from the sum of their order-item quantities multiplied by unit prices.
- **Count:** Approximately 1.52% of all orders.
- **Business impact:** Stored order totals and calculated line-item totals may produce different revenue and customer-spending reports.
- **Additional evidence:** Inspected examples include orders with unusually large quantities and missing unit prices. One example contains a line item quantity of 999 and a unit price of 827.35, producing a calculated line total of 826,522.65.
- **Limitation:** Differences may result from incorrect data, discounts, taxes, shipping or other business adjustments. The supplied schema does not explain how stored order totals are calculated.
- **Recommendation:** Establish a consistent definition of order value and investigate the largest discrepancies before using the data for financial reporting.

### 4.5 Order-item integrity

**F-19: Missing and unusual order-item values**

- **Evidence:**
  - 148 order items have missing unit prices.
  - 152 order items have zero unit prices.
  - No negative unit prices were found.
  - Quantities range from 1 to 9,999.
  - No order items reference nonexistent products.
- **Business impact:** Missing prices prevent reliable calculation of line totals. Zero prices and unusually high quantities may also affect spending calculations.
- **Limitation:** Zero-priced items may be promotional or free items, while large quantities may represent legitimate bulk purchases.
- **Recommendation:** Require a valid unit price for new order items and investigate unusual quantities and zero-priced items using business rules.

### 4.6 Inventory movement integrity

**F-20: Zero-quantity inventory movements**

- **Evidence:** 90 inventory log entries have a change quantity of zero.
- **Business impact:** Zero-quantity entries do not change stock but may still represent meaningful audit events, such as a stock take with no adjustment.
- **Recommendation:** Define which movement reasons may legitimately have a zero quantity. Do not automatically delete these records.

## 5. Ranked business risks

The following ranking considers potential impact on Nana's operational decisions, stock reliability, reporting and auditability. It is not simply ordered by the number of affected records.

| Priority | Finding | Business risk | Severity |
|---:|---|---|---|
| 1 | F-06 Negative stock | Risk of accepting orders for unavailable stock. | High |
| 2 | F-08 Unknown inventory movements | Historical stock movements cannot be reliably attributed to existing products. | High |
| 3 | F-07 Stock reconciliation differences | Stock balances cannot be fully explained by recorded movements. | High |
| 4 | F-18 Mismatched order totals | Revenue and customer-spending reports may be inaccurate. | High |
| 5 | F-14 Missing customers | Some orders cannot be attributed to customers. | High |
| 6 | F-15 Orphaned order items | Order-level reporting may omit or misattribute sales details. | High |
| 7 | F-17 Inconsistent order statuses | Spending calculations may include or exclude the wrong orders. | Medium |
| 8 | F-02 Circular categories | Recursive category reporting may not terminate without safeguards. | Medium |
| 9 | F-10 Repeated customer emails | Customer counts and rankings may be distorted. | Medium |
| 10 | F-19 Missing order-item prices and unusual values | Calculated line totals may be incomplete or unreliable. | Medium |
| 11 | F-01 Missing category parent | Category hierarchy is incomplete. | Medium |
| 12 | F-03 Uncategorised products | Products may be omitted from category-based stock reporting. | Medium |
| 13 | F-16 Future-dated orders | Time-based reporting may include unexpected records. | Medium |
| 14 | F-13 Email format anomalies | Customer matching and communications may be affected. | Low |
| 15 | F-12 Repeated phone numbers | Phone numbers cannot safely identify unique customers. | Low |
| 16 | F-11 Customers without orders | Customer reports must retain customers with zero spending. | Low |
| 17 | F-20 Zero-quantity movements | Movement records need clearly defined business rules. | Low |

The severity ratings represent potential business exposure, not confirmed financial losses. Some findings require further investigation before their actual impact can be established.

## 6. Assumptions and limitations

The diagnosis is based on the supplied database extract and schema. It does not establish the full business meaning of every record.

The following assumptions and limitations affect the conclusions:

1. **Opening stock:** The dataset does not establish whether opening stock balances were recorded in the inventory log. Stock reconciliation differences therefore cannot automatically be classified as errors.
2. **Customer identity:** Matching email addresses are indicators for investigation, not proof that customer records belong to the same person.
3. **Order status:** The business rules for completed, cancelled, shipped and refunded orders have not been supplied.
4. **Order totals:** The relationship between stored order totals and taxes, discounts, delivery fees or other adjustments is unknown.
5. **Future dates:** Future-dated orders have not been assumed to be invalid without further evidence.
6. **Historical references:** Missing customers, orders and products may relate to deleted records or an incomplete extract. Historical records should not be removed simply to make constraints pass.
7. **Stock anomalies:** Existing negative balances do not by themselves prove that concurrent sales caused overselling.

## 7. Implications for the database solution

The diagnosis identifies several design requirements for the improved database:

- Prevent concurrent sales from reducing stock below zero using an atomic database operation.
- Record every successful stock movement in the same transaction as the stock change.
- Preserve historical inventory movements and establish a reliable opening-stock baseline.
- Protect new records with appropriate foreign keys, NOT NULL constraints and CHECK constraints while preserving historical exceptions for investigation.
- Use recursive category queries with cycle protection and support for arbitrary hierarchy depth.
- Include all customers in spending reports, including customers with no orders.
- Define order statuses and the rules for calculating customer spending.
- Compare report performance before and after appropriate indexing and query optimisation.
- Preserve historical product and order information rather than deleting records that are referenced by audit history.

## 8. Overall diagnosis

The supplied database contains useful operational data, but its schema does not adequately enforce relationships or important business rules. The most significant risks concern stock accuracy, inventory traceability, order integrity and the reliability of financial reporting.

The proposed solution must therefore do more than add constraints. It must prevent new integrity problems, preserve historical evidence, support accurate reporting and demonstrate that concurrent stock deductions are safe.

The existing data also contains unresolved anomalies that cannot responsibly be corrected without additional business information. These limitations will be documented rather than hidden or treated as confirmed errors.