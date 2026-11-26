
-- ============================================================
-- KLOUD KART: DATA DIAGNOSIS
-- DE03 - Inventory & Order Management
--
-- Purpose:
-- Investigate the existing database before designing
-- and implementing the solution.
--
-- Database: kloud_kart
-- PostgreSQL: 18
--
-- IMPORTANT:
-- All queries in this file are read-only.
-- They do not modify the source data.
-- ============================================================


-- ============================================================
-- 1. DATABASE BASELINE
-- ============================================================

-- 1.1 Count records in all six tables

SELECT 'categories' AS table_name, COUNT(*) AS total_records
FROM categories
UNION ALL
SELECT 'products', COUNT(*) FROM products
UNION ALL
SELECT 'customers', COUNT(*) FROM customers
UNION ALL
SELECT 'orders', COUNT(*) FROM orders
UNION ALL
SELECT 'order_items', COUNT(*) FROM order_items
UNION ALL
SELECT 'inventory_log', COUNT(*) FROM inventory_log;


-- ============================================================
-- 2. CATEGORY ANALYSIS
-- ============================================================

-- 2.1 Inspect a sample of category records

SELECT *
FROM categories
ORDER BY category_id
LIMIT 15;


-- 2.2 Identify categories referencing nonexistent parents

SELECT
    c.category_id,
    c.category_name,
    c.parent_id
FROM categories c
LEFT JOIN categories p
    ON c.parent_id = p.category_id
WHERE c.parent_id IS NOT NULL
  AND p.category_id IS NULL;


-- 2.3 Inspect the suspected circular relationship
-- Categories 9001 and 9002 were identified during inspection.

SELECT
    c.category_id,
    c.category_name,
    c.parent_id,
    p.category_name AS parent_name
FROM categories c
JOIN categories p
    ON c.parent_id = p.category_id
WHERE c.category_id IN (9001, 9002);


-- 2.4 Measure hierarchy depth and category reachability
-- The path check prevents recursion through a cycle.

WITH RECURSIVE category_tree AS (
    SELECT
        category_id,
        category_name,
        parent_id,
        1 AS depth,
        ARRAY[category_id] AS path
    FROM categories
    WHERE parent_id IS NULL

    UNION ALL

    SELECT
        c.category_id,
        c.category_name,
        c.parent_id,
        ct.depth + 1,
        ct.path || c.category_id
    FROM categories c
    JOIN category_tree ct
        ON c.parent_id = ct.category_id
    WHERE NOT c.category_id = ANY(ct.path)
)
SELECT
    MAX(depth) AS maximum_depth,
    COUNT(*) AS categories_reachable_from_roots
FROM category_tree;


-- ============================================================
-- 3. PRODUCT ANALYSIS
-- ============================================================

-- 3.1 Count products with and without category assignments

SELECT
    COUNT(*) AS total_products,
    COUNT(category_id) AS products_with_category,
    COUNT(*) - COUNT(category_id) AS products_without_category
FROM products;


-- 3.2 Identify products referencing nonexistent categories

SELECT
    p.product_id,
    p.product_name,
    p.category_id
FROM products p
LEFT JOIN categories c
    ON p.category_id = c.category_id
WHERE p.category_id IS NOT NULL
  AND c.category_id IS NULL;


-- 3.3 Inspect products without category assignments

SELECT
    product_id,
    product_name,
    category_id,
    price,
    stock_quantity
FROM products
WHERE category_id IS NULL
ORDER BY product_id
LIMIT 20;


-- 3.4 Check stock and pricing anomalies

SELECT
    COUNT(*) AS total_products,
    COUNT(*) FILTER (WHERE stock_quantity < 0) AS negative_stock,
    COUNT(*) FILTER (WHERE stock_quantity = 0) AS zero_stock,
    COUNT(*) FILTER (WHERE stock_quantity IS NULL) AS missing_stock,
    COUNT(*) FILTER (WHERE price < 0) AS negative_prices,
    COUNT(*) FILTER (WHERE price = 0) AS zero_prices,
    COUNT(*) FILTER (WHERE price IS NULL) AS missing_prices
FROM products;


-- 3.5 Inspect products with negative stock

SELECT
    product_id,
    product_name,
    category_id,
    stock_quantity,
    price
FROM products
WHERE stock_quantity < 0
ORDER BY stock_quantity ASC, product_id;


-- ============================================================
-- 4. INVENTORY LOG ANALYSIS
-- ============================================================

-- 4.1 Summarise movements by reason

SELECT
    reason,
    COUNT(*) AS movement_count,
    SUM(change_qty) AS net_quantity_change,
    MIN(created_at) AS first_recorded,
    MAX(created_at) AS last_recorded
FROM inventory_log
GROUP BY reason
ORDER BY movement_count DESC;


-- 4.2 Check inventory log field completeness and zero movements

SELECT
    COUNT(*) AS total_movements,
    COUNT(*) FILTER (
        WHERE product_id IS NULL
    ) AS missing_product_ids,
    COUNT(*) FILTER (
        WHERE change_qty IS NULL
    ) AS missing_quantities,
    COUNT(*) FILTER (
        WHERE change_qty = 0
    ) AS zero_movements,
    COUNT(*) FILTER (
        WHERE reason IS NULL OR TRIM(reason) = ''
    ) AS missing_reasons,
    COUNT(*) FILTER (
        WHERE created_at IS NULL
    ) AS missing_timestamps
FROM inventory_log;


-- 4.3 Check for inventory movements referencing unknown products

SELECT
    COUNT(DISTINCT il.product_id) AS distinct_product_ids_in_log,
    COUNT(DISTINCT p.product_id) AS ids_matching_products_table,
    COUNT(DISTINCT il.product_id)
        FILTER (WHERE p.product_id IS NULL) AS unknown_product_ids,
    COUNT(*) FILTER (
        WHERE p.product_id IS NULL
    ) AS log_entries_with_unknown_products
FROM inventory_log il
LEFT JOIN products p
    ON il.product_id = p.product_id;


-- 4.4 Inspect inventory movements for unknown product IDs

SELECT
    il.product_id,
    COUNT(*) AS movement_count,
    SUM(il.change_qty) AS net_quantity_change,
    MIN(il.created_at) AS first_movement,
    MAX(il.created_at) AS latest_movement
FROM inventory_log il
LEFT JOIN products p
    ON il.product_id = p.product_id
WHERE p.product_id IS NULL
GROUP BY il.product_id
ORDER BY movement_count DESC, il.product_id
LIMIT 20;


-- 4.5 Identify movement reasons for unknown product IDs

SELECT
    il.reason,
    COUNT(*) AS movement_count,
    SUM(il.change_qty) AS net_quantity_change,
    COUNT(DISTINCT il.product_id) AS affected_product_ids
FROM inventory_log il
LEFT JOIN products p
    ON il.product_id = p.product_id
WHERE p.product_id IS NULL
GROUP BY il.reason
ORDER BY movement_count DESC;


-- 4.6 Compare negative-stock products with their movement histories

SELECT
    p.product_id,
    p.product_name,
    p.stock_quantity AS current_stock,
    COUNT(il.log_id) AS movement_count,
    COALESCE(SUM(il.change_qty), 0) AS net_logged_movement,
    MIN(il.created_at) AS first_logged_movement,
    MAX(il.created_at) AS latest_logged_movement
FROM products p
LEFT JOIN inventory_log il
    ON p.product_id = il.product_id
WHERE p.stock_quantity < 0
GROUP BY
    p.product_id,
    p.product_name,
    p.stock_quantity
ORDER BY p.stock_quantity ASC, p.product_id;


-- 4.7 Inspect the movement history of JBL Kettle Mini
-- Product 6295 had a stock balance that differed from
-- its net logged movements.

SELECT
    log_id,
    product_id,
    change_qty,
    reason,
    created_at,
    note
FROM inventory_log
WHERE product_id = 6295
ORDER BY created_at, log_id;


-- 4.8 Summarise movements for JBL Kettle Mini by reason

SELECT
    reason,
    COUNT(*) AS movement_count,
    SUM(change_qty) AS net_quantity_change,
    MIN(created_at) AS first_movement,
    MAX(created_at) AS latest_movement
FROM inventory_log
WHERE product_id = 6295
GROUP BY reason
ORDER BY reason;


-- 4.9 Compare current product stock with net logged movements
-- Equality is not necessarily expected if opening stock is
-- not represented in the movement log.

WITH movement_totals AS (
    SELECT
        product_id,
        SUM(change_qty) AS net_logged_movement
    FROM inventory_log
    GROUP BY product_id
)
SELECT
    COUNT(*) AS total_products,
    COUNT(*) FILTER (
        WHERE p.stock_quantity = COALESCE(m.net_logged_movement, 0)
    ) AS matching_products,
    COUNT(*) FILTER (
        WHERE p.stock_quantity <> COALESCE(m.net_logged_movement, 0)
    ) AS mismatching_products,
    COUNT(*) FILTER (
        WHERE m.product_id IS NULL
    ) AS products_without_log_entries
FROM products p
LEFT JOIN movement_totals m
    ON p.product_id = m.product_id;


-- 4.10 Measure the size and direction of stock differences

WITH movement_totals AS (
    SELECT
        product_id,
        SUM(change_qty) AS net_logged_movement
    FROM inventory_log
    GROUP BY product_id
),
differences AS (
    SELECT
        p.product_id,
        p.product_name,
        p.stock_quantity,
        COALESCE(m.net_logged_movement, 0) AS net_logged_movement,
        p.stock_quantity - COALESCE(m.net_logged_movement, 0)
            AS stock_difference
    FROM products p
    LEFT JOIN movement_totals m
        ON p.product_id = m.product_id
    WHERE p.stock_quantity <> COALESCE(m.net_logged_movement, 0)
)
SELECT
    COUNT(*) AS mismatching_products,
    MIN(stock_difference) AS smallest_difference,
    MAX(stock_difference) AS largest_difference,
    AVG(ABS(stock_difference)) AS average_absolute_difference,
    COUNT(*) FILTER (
        WHERE stock_difference < 0
    ) AS current_stock_below_logged,
    COUNT(*) FILTER (
        WHERE stock_difference > 0
    ) AS current_stock_above_logged
FROM differences;


-- 4.11 Identify the first recorded movement for each product ID
-- Note: this includes IDs that may not exist in products.

WITH first_movements AS (
    SELECT
        product_id,
        reason,
        change_qty,
        created_at,
        ROW_NUMBER() OVER (
            PARTITION BY product_id
            ORDER BY created_at, log_id
        ) AS movement_rank
    FROM inventory_log
)
SELECT
    reason,
    COUNT(*) AS product_ids_whose_first_movement_has_this_reason,
    SUM(change_qty) AS total_first_movement_quantity,
    MIN(created_at) AS earliest_date,
    MAX(created_at) AS latest_date
FROM first_movements
WHERE movement_rank = 1
GROUP BY reason
ORDER BY product_ids_whose_first_movement_has_this_reason DESC;


-- ============================================================
-- 5. CUSTOMER ANALYSIS
-- ============================================================

-- 5.1 Check customer data completeness

SELECT
    COUNT(*) AS total_customers,
    COUNT(*) FILTER (
        WHERE full_name IS NULL OR TRIM(full_name) = ''
    ) AS missing_names,
    COUNT(*) FILTER (
        WHERE email IS NULL OR TRIM(email) = ''
    ) AS missing_emails,
    COUNT(*) FILTER (
        WHERE phone IS NULL OR TRIM(phone) = ''
    ) AS missing_phones,
    COUNT(*) FILTER (
        WHERE city IS NULL OR TRIM(city) = ''
    ) AS missing_cities
FROM customers;


-- 5.2 Identify repeated email addresses after normalisation

SELECT
    LOWER(TRIM(email)) AS normalized_email,
    COUNT(*) AS customer_count
FROM customers
GROUP BY LOWER(TRIM(email))
HAVING COUNT(*) > 1
ORDER BY customer_count DESC, normalized_email;


-- 5.3 Inspect customer records with repeated normalised emails

WITH duplicate_emails AS (
    SELECT LOWER(TRIM(email)) AS normalized_email
    FROM customers
    GROUP BY LOWER(TRIM(email))
    HAVING COUNT(*) > 1
)
SELECT
    c.customer_id,
    c.full_name,
    c.email,
    c.city,
    d.normalized_email
FROM customers c
JOIN duplicate_emails d
    ON LOWER(TRIM(c.email)) = d.normalized_email
ORDER BY d.normalized_email, c.customer_id
LIMIT 30;


-- 5.4 Examine order activity for customers with repeated emails

WITH duplicate_emails AS (
    SELECT LOWER(TRIM(email)) AS normalized_email
    FROM customers
    GROUP BY LOWER(TRIM(email))
    HAVING COUNT(*) > 1
),
duplicate_customers AS (
    SELECT
        c.customer_id,
        c.full_name,
        c.email
    FROM customers c
    JOIN duplicate_emails d
        ON LOWER(TRIM(c.email)) = d.normalized_email
)
SELECT
    dc.customer_id,
    dc.full_name,
    LOWER(TRIM(dc.email)) AS normalized_email,
    COUNT(o.order_id) AS order_count,
    COALESCE(SUM(o.total_amount), 0) AS total_order_value
FROM duplicate_customers dc
LEFT JOIN orders o
    ON o.customer_id = dc.customer_id
GROUP BY
    dc.customer_id,
    dc.full_name,
    LOWER(TRIM(dc.email))
ORDER BY normalized_email, dc.customer_id
LIMIT 30;


-- 5.5 Quantify order activity among all records with repeated emails

WITH duplicate_emails AS (
    SELECT LOWER(TRIM(email)) AS normalized_email
    FROM customers
    GROUP BY LOWER(TRIM(email))
    HAVING COUNT(*) > 1
),
duplicate_customers AS (
    SELECT c.customer_id
    FROM customers c
    JOIN duplicate_emails d
        ON LOWER(TRIM(c.email)) = d.normalized_email
),
customer_order_activity AS (
    SELECT
        dc.customer_id,
        COUNT(o.order_id) AS order_count,
        COALESCE(SUM(o.total_amount), 0) AS total_order_value
    FROM duplicate_customers dc
    LEFT JOIN orders o
        ON o.customer_id = dc.customer_id
    GROUP BY dc.customer_id
)
SELECT
    COUNT(*) AS customer_records,
    COUNT(*) FILTER (
        WHERE order_count > 0
    ) AS customers_with_orders,
    COUNT(*) FILTER (
        WHERE order_count = 0
    ) AS customers_without_orders,
    SUM(order_count) AS total_orders,
    ROUND(SUM(total_order_value), 2) AS total_order_value
FROM customer_order_activity;


-- 5.6 Count customers with and without orders

SELECT
    COUNT(*) AS total_customers,
    COUNT(*) FILTER (
        WHERE o.customer_id IS NULL
    ) AS customers_without_orders,
    COUNT(*) FILTER (
        WHERE o.customer_id IS NOT NULL
    ) AS customers_with_orders
FROM customers c
LEFT JOIN (
    SELECT DISTINCT customer_id
    FROM orders
) o
    ON c.customer_id = o.customer_id;


-- 5.7 Identify repeated phone numbers

SELECT
    TRIM(phone) AS normalized_phone,
    COUNT(*) AS customer_count
FROM customers
GROUP BY TRIM(phone)
HAVING COUNT(*) > 1
ORDER BY customer_count DESC, normalized_phone;


-- 5.8 Inspect customers with repeated phone numbers

SELECT
    customer_id,
    full_name,
    email,
    phone,
    city,
    registered_at
FROM customers
WHERE TRIM(phone) IN (
    SELECT TRIM(phone)
    FROM customers
    GROUP BY TRIM(phone)
    HAVING COUNT(*) > 1
)
ORDER BY TRIM(phone), customer_id;


-- 5.9 Check basic email format

SELECT
    COUNT(*) AS total_customers,
    COUNT(*) FILTER (
        WHERE email !~* '^[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}$'
    ) AS email_format_failures
FROM customers;


-- 5.10 Inspect a sample of email format failures

SELECT
    customer_id,
    full_name,
    email
FROM customers
WHERE email !~* '^[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}$'
ORDER BY customer_id
LIMIT 30;


-- 5.11 Check customer registration dates

SELECT
    COUNT(*) AS total_customers,
    COUNT(*) FILTER (
        WHERE registered_at IS NULL
    ) AS missing_registration_dates,
    COUNT(*) FILTER (
        WHERE registered_at > CURRENT_TIMESTAMP
    ) AS future_registration_dates,
    MIN(registered_at) AS earliest_registration,
    MAX(registered_at) AS latest_registration
FROM customers;


-- ============================================================
-- 6. ORDER ANALYSIS
-- ============================================================

-- 6.1 Identify orders referencing nonexistent customers

SELECT
    COUNT(*) AS orphaned_orders,
    COUNT(DISTINCT o.customer_id) AS affected_customer_ids
FROM orders o
LEFT JOIN customers c
    ON o.customer_id = c.customer_id
WHERE c.customer_id IS NULL;


-- 6.2 Check order dates

SELECT
    COUNT(*) AS total_orders,
    COUNT(*) FILTER (
        WHERE order_date IS NULL
    ) AS missing_order_dates,
    COUNT(*) FILTER (
        WHERE order_date > CURRENT_TIMESTAMP
    ) AS future_order_dates,
    MIN(order_date) AS earliest_order,
    MAX(order_date) AS latest_order
FROM orders;


-- 6.3 Examine raw order status values

SELECT
    status,
    COUNT(*) AS order_count
FROM orders
GROUP BY status
ORDER BY order_count DESC;


-- 6.4 Examine order statuses after basic normalisation

SELECT
    LOWER(TRIM(status)) AS normalized_status,
    COUNT(*) AS order_count
FROM orders
GROUP BY LOWER(TRIM(status))
ORDER BY order_count DESC;


-- 6.5 Check missing and blank order statuses

SELECT
    COUNT(*) AS total_orders,
    COUNT(*) FILTER (
        WHERE status IS NULL
    ) AS missing_statuses,
    COUNT(*) FILTER (
        WHERE TRIM(status) = ''
    ) AS blank_statuses
FROM orders;


-- 6.6 Check order amounts

SELECT
    COUNT(*) AS total_orders,
    COUNT(*) FILTER (
        WHERE total_amount IS NULL
    ) AS missing_amounts,
    COUNT(*) FILTER (
        WHERE total_amount = 0
    ) AS zero_amounts,
    COUNT(*) FILTER (
        WHERE total_amount < 0
    ) AS negative_amounts,
    MIN(total_amount) AS minimum_amount,
    MAX(total_amount) AS maximum_amount
FROM orders;


-- ============================================================
-- 7. ORDER ITEM ANALYSIS
-- ============================================================

-- 7.1 Check order items referencing nonexistent orders

SELECT
    COUNT(*) AS orphaned_order_items,
    COUNT(DISTINCT oi.order_id) AS affected_order_ids
FROM order_items oi
LEFT JOIN orders o
    ON oi.order_id = o.order_id
WHERE o.order_id IS NULL;


-- 7.2 Check order items referencing nonexistent products

SELECT
    COUNT(*) AS orphaned_order_items,
    COUNT(DISTINCT oi.product_id) AS affected_product_ids
FROM order_items oi
LEFT JOIN products p
    ON oi.product_id = p.product_id
WHERE p.product_id IS NULL;


-- 7.3 Check missing order and product identifiers

SELECT
    COUNT(*) AS total_items,
    COUNT(*) FILTER (
        WHERE order_id IS NULL
    ) AS missing_order_ids,
    COUNT(*) FILTER (
        WHERE product_id IS NULL
    ) AS missing_product_ids
FROM order_items;


-- 7.4 Check order-item quantities and unit prices

SELECT
    COUNT(*) AS total_order_items,
    COUNT(*) FILTER (
        WHERE quantity IS NULL
    ) AS missing_quantities,
    COUNT(*) FILTER (
        WHERE quantity = 0
    ) AS zero_quantities,
    COUNT(*) FILTER (
        WHERE quantity < 0
    ) AS negative_quantities,
    COUNT(*) FILTER (
        WHERE unit_price IS NULL
    ) AS missing_unit_prices,
    COUNT(*) FILTER (
        WHERE unit_price = 0
    ) AS zero_unit_prices,
    COUNT(*) FILTER (
        WHERE unit_price < 0
    ) AS negative_unit_prices,
    MIN(quantity) AS minimum_quantity,
    MAX(quantity) AS maximum_quantity,
    MIN(unit_price) AS minimum_unit_price,
    MAX(unit_price) AS maximum_unit_price
FROM order_items;


-- 7.5 Compare stored order totals with calculated item totals
-- This returns one aggregate result across all orders.
-- SUM ignores NULL unit prices, so affected orders may have
-- incomplete calculated totals.

WITH item_totals AS (
    SELECT
        order_id,
        SUM(quantity * unit_price) AS calculated_total,
        COUNT(*) AS item_count,
        COUNT(*) FILTER (
            WHERE unit_price IS NULL
        ) AS items_with_missing_prices
    FROM order_items
    GROUP BY order_id
),
comparisons AS (
    SELECT
        o.order_id,
        o.total_amount,
        it.calculated_total,
        COALESCE(it.items_with_missing_prices, 0)
            AS items_with_missing_prices
    FROM orders o
    LEFT JOIN item_totals it
        ON o.order_id = it.order_id
)
SELECT
    COUNT(*) AS orders_checked,
    COUNT(*) FILTER (
        WHERE ROUND(total_amount, 2) <>
              ROUND(COALESCE(calculated_total, 0), 2)
    ) AS orders_with_mismatched_totals,
    COUNT(*) FILTER (
        WHERE items_with_missing_prices > 0
    ) AS orders_with_missing_item_prices
FROM comparisons;


-- 7.6 Inspect the largest differences between stored and
-- calculated order totals

WITH item_totals AS (
    SELECT
        order_id,
        SUM(quantity * unit_price) AS calculated_total,
        COUNT(*) FILTER (
            WHERE unit_price IS NULL
        ) AS items_with_missing_prices
    FROM order_items
    GROUP BY order_id
)
SELECT
    o.order_id,
    o.total_amount AS stored_total,
    ROUND(it.calculated_total, 2) AS calculated_item_total,
    ROUND(o.total_amount - it.calculated_total, 2) AS difference,
    it.items_with_missing_prices
FROM orders o
JOIN item_totals it
    ON o.order_id = it.order_id
WHERE ROUND(o.total_amount, 2) <>
      ROUND(it.calculated_total, 2)
ORDER BY ABS(o.total_amount - it.calculated_total) DESC
LIMIT 20;


-- 7.7 Inspect line items behind the largest discrepancies
-- Selected order IDs from the earlier investigation.

SELECT
    oi.order_id,
    oi.order_item_id,
    p.product_name,
    oi.quantity,
    oi.unit_price,
    oi.quantity * oi.unit_price AS calculated_line_total
FROM order_items oi
LEFT JOIN products p
    ON oi.product_id = p.product_id
WHERE oi.order_id IN (569332, 583621, 551664)
ORDER BY oi.order_id, oi.order_item_id;


-- ============================================================
-- END OF DATA DIAGNOSIS
-- ============================================================
