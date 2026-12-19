# Olist E-Commerce Data Warehouse (SQL Server)

An end-to-end data warehouse built on the Olist Brazilian e-commerce dataset using **Microsoft SQL Server** and a **medallion architecture** (Bronze, Silver, Gold). Raw CSV exports from two source systems (ERP and CRM) are loaded, cleaned and modelled into a **star schema** that gives analysts one trusted source of truth.

---

## Table of Contents

1. [Business Problem](#business-problem)
2. [Architecture](#architecture)
3. [Source Data and Integration Model](#source-data-and-integration-model)
4. [Layer Details](#layer-details)
5. [Gold Layer: Star Schema](#gold-layer-star-schema)
6. [Key Design Decisions and Challenges](#key-design-decisions-and-challenges)
7. [Data Quality Checks](#data-quality-checks)
8. [Sample Analysis](#sample-analysis)
9. [Repository Structure and How to Run](#repository-structure-and-how-to-run)
10. [Limitations and Next Steps](#limitations-and-next-steps)
11. [Author](#author)

---

## Business Problem

> This is a fictional scenario built around a public dataset.

Olist is a Brazilian online marketplace. Its data is held in two separate systems:

- **ERP:** orders, order items, payments, products, sellers
- **CRM:** customers, reviews, geolocation

Each system is exported as raw CSV files with its own quirks, so the same question gets different answers depending on who runs the report:

| Symptom | Root cause in the data |
|---|---|
| "How many customers do we have?" returns 99,441 in one report and 96,096 in another | `customer_id` is generated per order, so only `customer_unique_id` identifies a person |
| Revenue totals are inflated | Orders, items, payments and reviews are joined directly, so values repeat on every item row |
| Joining customers to locations makes the data balloon | Geolocation holds many rows per zip prefix |
| Category reports show Portuguese names and blanks | Some categories have no translation, and some products have no category |
| Analysts clean the data by hand before every report | Inconsistent text, state codes and timestamps |

**Goal:** build a clean, documented warehouse where every metric is calculated once, at the correct grain, so the numbers can be trusted.

---

## Architecture

```
  CSV files            BRONZE                SILVER                  GOLD
 (ERP + CRM)     raw copy, as-is     cleaned and standardized     star schema (views)
 ───────────►   ───────────────►   ─────────────────────►   ─────────────────────►   Analytics
   BULK INSERT   bronze.load_bronze      silver.load_silver        CREATE VIEW         and reporting
```

| Layer | Purpose | Built with |
|---|---|---|
| **Bronze** | Untouched copy of the source files | `BULK INSERT` in a stored procedure (`bronze.load_bronze`) |
| **Silver** | Cleaned, standardized, typed data at the same grain as the source | T-SQL stored procedure (`silver.load_silver`) |
| **Gold** | Business-ready star schema: facts and dimensions | SQL views |

**Tools:** Microsoft SQL Server, T-SQL, SQL Server Management Studio (SSMS), draw.io (diagrams).

---

## Source Data and Integration Model

Dataset: the public *Brazilian E-Commerce Public Dataset by Olist*, nine CSV files, split into two domains.

| Domain | Tables |
|---|---|
| **CRM** | `crm_customers`, `crm_geolocation`, `crm_order_reviews` |
| **ERP** | `erp_orders`, `erp_order_items`, `erp_order_payments`, `erp_products`, `erp_sellers`, `erp_product_category_name_translation` |

The integration model shows how the two systems connect. The CRM and ERP sides meet at these points:

| Link | Join key |
|---|---|
| `erp_orders` to `crm_customers` | `customer_id` |
| `crm_order_reviews` to `erp_orders` | `order_id` |
| `crm_customers` / `erp_sellers` to `crm_geolocation` | zip code prefix |

> Add your diagram here: `docs/integration_model.png`

---

## Layer Details

### Bronze

- Truncates each bronze table, then loads the CSV with `BULK INSERT` (`FORMAT = 'CSV'`, `FIRSTROW = 2`).
- No transformations: bronze is a faithful copy of the source.
- Each step prints its load duration, and the whole procedure is wrapped in `TRY...CATCH`.

### Silver

Each table is truncated and reloaded from bronze. The grain is unchanged, and values are cleaned and standardized:

| Area | Cleaning applied |
|---|---|
| City names | Split into words and converted to proper case (`STRING_SPLIT` + `STRING_AGG`) |
| States | Two-letter codes mapped to full state names |
| Regions | Customers get a region (North, Northeast, Central-West, Southeast, South) derived from the state |
| Reviews | Missing comment title and message replaced with `n/a` |
| Payments and orders | Payment type and order status standardized to proper case |
| Products | Missing category set to `n/a`. Missing name length, description length and photo count set to 0. Missing weight and dimensions are **kept as NULL** so a missing value is not mistaken for a real zero |
| Sellers | City cleaned and state mapped, with `n/a` for unknown codes |
| Geolocation | De-duplicated and city and state standardized |

Every silver procedure logs its own load time and the total batch time.

### Gold

Business-ready views built on silver. See the next section.

---

## Gold Layer: Star Schema

### Dimensions

| View | Grain | Business key | Notes |
|---|---|---|---|
| `gold.dim_customers` | One row per **person** | `customer_unique_id` | Collapsed from 99,441 order-level rows to 96,096 people, keeping the most recent address |
| `gold.dim_products` | One row per product | `product_id` | English category name from the translation table |
| `gold.dim_sellers` | One row per seller | `seller_id` | |
| `gold.dim_geolocation` | One row per zip prefix | `geolocation_zip_code_prefix` | Latitude and longitude averaged per prefix |
| `gold.dim_date` | One row per calendar day | `date_key` (yyyymmdd) | Covers 2016 to 2018 |

Surrogate keys (`customer_key`, `product_key`, `seller_key`, `geolocation_key`) are generated with `ROW_NUMBER()`.

### Facts

| View | Grain | Measures |
|---|---|---|
| `gold.fact_sales` | One row per **order item** | `price`, `freight_value`, `total_item_value` |
| `gold.fact_payments` | One row per order and payment sequence | `payment_value`, `payment_installments` |
| `gold.fact_reviews` | One row per review | `review_score`, `has_comment` |

Each fact connects to the dimensions through surrogate keys. `order_id` is kept on each fact as a degenerate dimension.

### Star schema

> Add your ERD here: `docs/star_schema.png`

---

## Key Design Decisions and Challenges

### 1. `customer_id` does not identify a person

In Olist, `customer_id` is created for every order, so repeat buyers appear under several IDs. Only `customer_unique_id` identifies the real person. `silver.crm_customers` keeps all 99,441 rows, because `erp_orders` links to it through `customer_id`. The gold dimension is collapsed to one row per `customer_unique_id`, using a `ROW_NUMBER()` window to keep each person's most recent record. The fact tables reach `customer_key` through the chain:

```
erp_orders --customer_id--> crm_customers --customer_unique_id--> dim_customers
```

### 2. Geolocation has many rows per zip prefix

The cleaned geolocation table has 738,332 rows for only 19,015 zip prefixes. Joining it directly to customers multiplied the data: the customer dimension grew to **10.3 million rows** and the sales fact to **13.4 million**. The fix was to keep geolocation as its own dimension, averaged to one row per prefix, and not join it into the customer dimension.

### 3. Different tables have different grains

| Table | Grain |
|---|---|
| Order items | one row per item |
| Payments | one row per order and payment sequence |
| Reviews | one row per review |

Merging payments or reviews into the item-level fact would repeat their values on every item. An order with 4 items and a payment of 115 would add up to 460. So they are separate fact tables connected through shared dimensions, and they are never joined to each other on `order_id` without aggregating first. Order status and dates, which are the same for every item, are carried on `fact_sales`.

### 4. Quantity is implicit

Olist has no quantity column. Buying two of the same product creates two item rows, each with the price of one unit. So `COUNT(*)` gives units sold, `COUNT(DISTINCT order_id)` gives orders, and `SUM(price)` gives product revenue.

### 5. Dates

Source timestamps are stored with a UTC offset. The gold facts cast them to `DATE`, which joins to `dim_date.full_date`.

---

## Data Quality Checks

These checks were run after the build and confirm the model is correct.

| Check | Expected result |
|---|---|
| `silver.crm_customers` row count | 99,441 |
| `gold.dim_customers`: rows and distinct `customer_unique_id` | 96,096 and 96,096 |
| `gold.dim_products`: rows and distinct `product_id` | 32,951 and 32,951 |
| `gold.dim_sellers`: rows and distinct `seller_id` | 3,095 and 3,095 |
| `gold.dim_geolocation`: rows and distinct zip prefixes | 19,015 and 19,015 |
| `gold.fact_sales` row count | 112,650 (equals `silver.erp_order_items`) |
| `gold.fact_payments` row count | 103,886 (equals `silver.erp_order_payments`) |
| `gold.fact_reviews` row count | 99,224 (equals `silver.crm_order_reviews`) |

Dimension uniqueness check:

```sql
SELECT 'customers' AS dim, COUNT(*) AS total_rows, COUNT(DISTINCT customer_unique_id) AS distinct_keys FROM gold.dim_customers
UNION ALL
SELECT 'products',  COUNT(*), COUNT(DISTINCT product_id) FROM gold.dim_products
UNION ALL
SELECT 'sellers',   COUNT(*), COUNT(DISTINCT seller_id)  FROM gold.dim_sellers;
```

Missing-key check on the sales fact (all should be 0):

```sql
SELECT
    SUM(CASE WHEN product_key  IS NULL THEN 1 ELSE 0 END) AS missing_product,
    SUM(CASE WHEN seller_key   IS NULL THEN 1 ELSE 0 END) AS missing_seller,
    SUM(CASE WHEN customer_key IS NULL THEN 1 ELSE 0 END) AS missing_customer
FROM gold.fact_sales;
```

---

## Sample Analysis

Customers, orders and items sold per year, each counted at its correct grain:

```sql
SELECT
    YEAR(order_purchase_date)     AS order_year,
    COUNT(DISTINCT customer_key)  AS total_customers,
    COUNT(DISTINCT order_id)      AS total_orders,
    COUNT(*)                      AS items_sold
FROM gold.fact_sales
WHERE order_purchase_date IS NOT NULL
GROUP BY YEAR(order_purchase_date)
ORDER BY order_year;
```

| Year | Customers | Orders | Items sold |
|---|---|---|---|
| 2016 | 309 | 312 | 370 |
| 2017 | 43,225 | 44,579 | 50,864 |
| 2018 | 52,565 | 53,775 | 61,416 |

**Findings**
- Activity grew from a few hundred orders in 2016 to over 50,000 in 2018.
- Orders per customer stay close to 1.0 and items per order near 1.14, so growth came from new customers, not repeat purchases or larger baskets.
- 2016 and 2018 are partial years, so only 2017 is a full year and comparisons should use matching months.

> Add your revenue, average sales and seasonality findings here once the monthly analysis is done.

---

## Repository Structure and How to Run

```
├── scripts/
│   ├── bronze/   proc_load_bronze.sql
│   ├── silver/   proc_load_silver.sql
│   └── gold/     ddl_gold.sql
├── tests/        quality_checks_gold.sql
├── docs/         integration_model.png, star_schema.png
└── README.md
```

**Run order**

1. Create the `bronze`, `silver` and `gold` schemas and the bronze and silver tables.
2. Edit the file paths inside `bronze.load_bronze` to point at your local CSV folder.
3. Run the loads:

```sql
EXEC bronze.load_bronze;
EXEC silver.load_silver;
```

4. Run `ddl_gold.sql` to create the gold views (dimensions first, then facts).
5. Run the quality checks and compare the row counts with the table above.

---

## Limitations and Next Steps

- Gold objects are **views**, so surrogate keys generated with `ROW_NUMBER()` are recalculated on every query. They are stable for a one-time load, but an incremental load would need stored dimension tables with fixed keys.
- The dataset covers under two years, so seasonality can be observed but not proven to be a stable cycle.
- Prices and freight are in Brazilian reais (BRL).
- Planned: a Power BI dashboard on top of the gold layer, a monthly seasonality analysis, delivery-time and late-delivery KPIs, and an order-level fact that combines payments and reviews.

---

## Author

**Olayinka Ekundayo**: data engineer building portfolio projects in data warehousing and cloud data engineering.

- GitHub: [OlayinkaEkundayo01](https://github.com/OlayinkaEkundayo01)
- LinkedIn: [olayinka-ekundayo](https://linkedin.com/in/olayinka-ekundayo-3b149094)
- Email: olayinkaekundayo2@gmail.com
