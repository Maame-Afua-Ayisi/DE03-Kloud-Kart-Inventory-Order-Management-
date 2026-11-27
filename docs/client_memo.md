# KLOUD KART
## Client memo: Stock control, reporting and recommended actions

**To:** Nana Adjei, Head of Operations  
**Date:** 27 November 2026  
**Subject:** Improvements to stock control and operational reporting

### What I built

The new order process checks and reduces stock as part of placing an order. This prevents two customers from buying the same last unit: one order succeeds and the other receives an out-of-stock response. In testing, this worked in all 25 repeated last-unit tests. In a separate test, 400 buyers competed for 50 units; exactly 50 orders succeeded and 350 were refused, with no overselling.

The Monday customer report now returns 39,885 customer records in approximately **2.22 seconds**. The top-100 report takes approximately **1.71 seconds**. The low-stock report covers all 94 categories and uncategorised products, including nested categories, in approximately **3.6 milliseconds**.

I also added a stock movement history that records changes such as sales, restocking and corrections, and a stock health report to help identify products that may need replenishing.

### What I found

Before reconciliation, **144 of 4,023 products** had stock figures that disagreed with their movement records, with a net difference of 2,375 units. Reconciliation movements now bring the recorded stock figures into agreement with the movement history. This does not confirm that the physical stock on the shelves is correct. Fourteen products still have negative stock figures, with a combined deficit of 25 units.

There are **15,985 pending orders**, representing 63,224 units. The stock health analysis identifies **2,025 products** where available stock is insufficient to cover outstanding commitments.

I also found 533 groups of customer accounts sharing a normalised email address. In 513 of these groups, orders exist under more than one customer ID. Separately, 210 orders refer to customer records that do not exist. These orders, worth approximately 665,181, have been quarantined for investigation rather than deleted.

### Decisions that need agreement

The order process reserves stock when an order is placed. This protects against overselling, but stock can remain committed to an abandoned pending order until it is cancelled. The alternative—reserving stock only after payment—would require a different order process.

The customer report counts completed and shipped orders as spending, excluding pending, cancelled and refunded orders. This provides a consistent basis for reporting completed business, but Finance should approve this definition before the report becomes the official management figure.

Accounts sharing a normalised email address are grouped as one customer. This brings together spending recorded under multiple accounts, but could combine different people who share an email address. Please confirm this approach before it is adopted as the official customer definition.

### What I recommend next

1. Have the application developer connect the shop to the new order and cancellation processes. Review application and database capacity before the planned flash sales.
2. Arrange a physical count of the 14 products with negative stock and investigate the earlier stock discrepancies.
3. Review pending orders, starting with the oldest, and cancel those that are no longer valid so their stock commitments can be released.
4. Use the stock health report each Monday to identify products that need replenishment or attention.
5. Ask Finance to approve the spending definition and customer-account grouping approach.

### What I could not verify

The stock records have not been checked against a physical count. Also, **1,907 orders** still have totals that differ from the sum of their individual items. I have not assumed these differences are discounts; their cause needs investigation.

The 400-buyer test was run in a test environment, not on the live server. The supplied data averages approximately 1,170 orders per day, below the stated business volume of around 4,000. The tests demonstrate that the order process prevents overselling under the tested conditions, but do not prove the live server's capacity during a real flash sale.

The case gives the existing Monday report time as approximately 40 minutes. I measured the new report in the test environment, but did not reproduce the original report under identical conditions. A production comparison is still needed.

**My recommendation is to connect the new order controls to the shop, verify physical stock, and review outstanding orders before relying on the stock health report for purchasing decisions.**