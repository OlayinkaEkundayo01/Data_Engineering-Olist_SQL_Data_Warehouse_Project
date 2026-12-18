/*
=================================================================
DDL Script: Create Gold Views
=================================================================
Script Purpose: 
    This script creates views for the Gold layer in the date warehouse. 
    The gold layer represents the final dimensional and fact tables (star schema)

  Each view performs transformation and combine data from Silver layer to produce 
  clean a clean, enriched and business-ready dataset.

Usage: 
  Thia views can be queried for analytics and reporting
=====================================================================
*/

=================================================================
-- Create dimension: gold.dim_customers
=================================================================
CREATE OR ALTER VIEW gold.dim_customers AS
WITH latest AS (
    SELECT
        ci.customer_unique_id,
        ci.customer_id,
        ci.customer_zip_code_prefix,
        ci.customer_city,
        ci.customer_state,
        ci.customer_region_key,
        ROW_NUMBER() OVER (
            PARTITION BY ci.customer_unique_id
            ORDER BY o.order_purchase_timestamp DESC
        ) AS rn
    FROM silver.crm_customers ci
    LEFT JOIN silver.erp_orders o
        ON ci.customer_id = o.customer_id
)
SELECT
    ROW_NUMBER() OVER (ORDER BY customer_unique_id) AS customer_key,
    customer_id,
    customer_unique_id,
    customer_zip_code_prefix,
    customer_city,
    customer_state,
    customer_region_key
FROM latest
WHERE rn = 1;

=================================================================
-- Create dimension: gold.dim_geolocation
=================================================================
CREATE OR ALTER VIEW gold.dim_geolocation AS
SELECT
    ROW_NUMBER() OVER (ORDER BY geolocation_zip_code_prefix) AS geolocation_key,
    geolocation_zip_code_prefix,
    AVG(geolocation_lat) AS geolocation_latitude,
    AVG(geolocation_lng) AS geolocation_longitude
FROM silver.crm_geolocation
GROUP BY geolocation_zip_code_prefix
	
=================================================================
-- Create dimension: gold.dim_products
=================================================================

CREATE VIEW gold.dim_products AS
SELECT
	ROW_NUMBER() OVER (ORDER BY product_id) AS product_key,
	p.product_id,
	p.product_category_name,
	p.product_name_lenght,
	p.product_photos_qty AS product_photos_quantity,
	p.product_weight_g AS product_weight_grams,
	p.product_length_cm AS product_length_centimeter,
	p.product_height_cm AS product_height_centimeter,
	p.product_width_cm AS product_width_centimeter,
	t.product_category_name_english
FROM silver.erp_products p
LEFT JOIN silver.erp_product_category_name_translation t
ON p.product_category_name = t.product_category_name;


=================================================================
-- Create dimension: gold.dim_sellers
=================================================================

CREATE VIEW gold.dim_sellers AS
SELECT
ROW_NUMBER() OVER (ORDER BY seller_id) AS seller_key,
seller_id,
seller_zip_code_prefix,
seller_city,
seller_state
from silver.erp_sellers



=================================================================
-- Create dimension: gold.dim_date
=================================================================
CREATE OR ALTER VIEW gold.dim_date AS
WITH nums AS (
    SELECT TOP (1096)
           ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) - 1 AS n
    FROM sys.all_objects a
    CROSS JOIN sys.all_objects b
),
dates AS (
    SELECT DATEADD(DAY, n, CAST('2016-01-01' AS DATE)) AS d
    FROM nums
)
SELECT
    CAST(CONVERT(CHAR(8), d, 112) AS INT)  AS date_key,
    d                                      AS full_date,
    YEAR(d)                                AS [year],
    DATEPART(QUARTER, d)                   AS [quarter],
    MONTH(d)                               AS [month],
    DATENAME(MONTH, d)                     AS month_name,
    DAY(d)                                 AS [day],
    DATENAME(WEEKDAY, d)                   AS weekday_name,
    CASE WHEN DATEDIFF(DAY, '19000107', d) % 7 IN (0, 6)
         THEN 1 ELSE 0 END                 AS is_weekend
FROM dates;

=================================================================
-- Create fact: gold.fact_sales
=================================================================

CREATE VIEW gold.fact_sales AS
SELECT
    ROW_NUMBER() OVER (ORDER BY o.order_id, o.order_item_id) AS order_item_key,
    o.order_id,
    o.order_item_id,
    p.product_key,
    s.seller_key,
    dc.customer_key,
    CAST(o.shipping_limit_date AS DATE)            AS seller_ship_by_date,
    CAST(r.order_purchase_timestamp AS DATE)       AS order_purchase_date,
    CAST(r.order_approved_at AS DATE)              AS order_approved_date,
    CAST(r.order_delivered_carrier_date AS DATE)   AS carrier_pickup_date,
    CAST(r.order_delivered_customer_date AS DATE)  AS customer_delivery_date,
    r.order_status                                 AS status,
    o.price,
    o.freight_value,
    o.price + o.freight_value AS total_item_value
FROM silver.erp_order_items o
LEFT JOIN silver.erp_orders r
    ON o.order_id = r.order_id
LEFT JOIN silver.crm_customers c
    ON r.customer_id = c.customer_id
LEFT JOIN gold.dim_customers dc
    ON c.customer_unique_id = dc.customer_unique_id
LEFT JOIN gold.dim_products p
    ON o.product_id = p.product_id
LEFT JOIN gold.dim_sellers s
    ON o.seller_id = s.seller_id;;

=================================================================
-- Create fact: gold.fact_payments
=================================================================

CREATE OR ALTER VIEW gold.fact_payments AS
SELECT
    ROW_NUMBER() OVER (ORDER BY p.order_id, p.payment_sequential) AS payment_key,
    dc.customer_key,
    p.order_id,
    p.payment_sequential,
    p.payment_type,
    p.payment_installments,
    p.payment_value,    
    CAST(r.order_purchase_timestamp AS DATE) AS order_purchase_date
FROM silver.erp_order_payments p
LEFT JOIN silver.erp_orders r
    ON p.order_id = r.order_id
LEFT JOIN silver.crm_customers c
    ON r.customer_id = c.customer_id
LEFT JOIN gold.dim_customers dc
    ON c.customer_unique_id = dc.customer_unique_id;


=================================================================
-- Create fact: gold.fact_reviews
=================================================================
CREATE OR ALTER VIEW gold.fact_reviews AS
SELECT
    ROW_NUMBER() OVER (ORDER BY rv.review_id, rv.order_id) AS review_key,
    dc.customer_key,
    rv.review_id,
    rv.order_id,
    rv.review_score,
    CAST(rv.review_creation_date AS DATE) AS review_creation_date,
    CASE WHEN NULLIF(LTRIM(RTRIM(rv.review_comment_message)), '') IS NULL
         THEN 0 ELSE 1 END AS has_comment
FROM silver.crm_order_reviews rv
LEFT JOIN silver.erp_orders r
    ON rv.order_id = r.order_id
LEFT JOIN silver.crm_customers c
    ON r.customer_id = c.customer_id
LEFT JOIN gold.dim_customers dc
    ON c.customer_unique_id = dc.customer_unique_id;
