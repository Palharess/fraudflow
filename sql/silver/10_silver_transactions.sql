-- ===========================================================================
-- Silver layer: canonical fields
--
-- A single query, run inside BigQuery. 1.3 million rows are read, transformed and
-- written without leaving it: the notebook sends the command and gets the
-- confirmation.
--
-- What happens:
--   1. typing with SAFE_CAST and SAFE.PARSE_* (what does not convert becomes NULL)
--   2. resolving the seven-year conflict between the two time columns
--   3. removing the fraud_ prefix from merchants
--   4. dropping invalid rows, in a countable way
--   5. deduplication by trans_num
--
-- NO model features. Distance, age and time of day are created in the TRANSFORM of
-- CREATE MODEL, so that they travel with the model.
-- ===========================================================================

CREATE OR REPLACE TABLE `${PROJECT_ID}.silver.transactions`
PARTITION BY DATE(transaction_ts)
CLUSTER BY category
AS
WITH tipado AS (
  SELECT
    -- ---- identification ----
    trans_num                                          AS transaction_id,
    cc_num                                             AS card_id,

    -- ---- time ----
    -- TRAP: trans_date_trans_time says 2019-2020 and unix_time, on the SAME row,
    -- says 2012-2013: a constant shift of seven calendar years.
    -- trans_date_trans_time is the only source of time in the project, and
    -- unix_time is not even read here.
    SAFE.PARSE_TIMESTAMP('%Y-%m-%d %H:%M:%S',
                         trans_date_trans_time)        AS transaction_ts,

    -- ---- transaction ----
    SAFE_CAST(amt AS FLOAT64)                          AS amount,
    category                                           AS category,
    -- all 693 merchants come with the fraud_ prefix, even in legitimate
    -- transactions. It is an artifact of the simulator, not leakage, but it is
    -- confusing and invites accidental filtering.
    REGEXP_REPLACE(merchant, r'^fraud_', '')           AS merchant_name,

    -- ---- customer profile (static context of the event contract) ----
    SAFE.PARSE_DATE('%Y-%m-%d', dob)                   AS customer_dob,
    SAFE_CAST(lat AS FLOAT64)                          AS customer_lat,
    SAFE_CAST(`long` AS FLOAT64)                       AS customer_long,
    state                                              AS customer_state,
    SAFE_CAST(city_pop AS INT64)                       AS city_pop,

    -- ---- merchant ----
    SAFE_CAST(merch_lat AS FLOAT64)                    AS merchant_lat,
    SAFE_CAST(merch_long AS FLOAT64)                   AS merchant_long,

    -- ---- label and lineage ----
    SAFE_CAST(is_fraud AS INT64)                       AS is_fraud,
    ingestion_timestamp,
    source_file

    -- Missing on purpose: unix_time (shifted by seven years) and first, last,
    -- street, zip, gender and job, personal data the project chose not to use to
    -- decide on fraud. Leaving them out makes that choice verifiable.
  FROM `${PROJECT_ID}.bronze.transactions`
)

SELECT
  transaction_id,
  card_id,
  transaction_ts,
  amount,
  category,
  merchant_name,
  customer_dob,
  customer_lat,
  customer_long,
  customer_state,
  city_pop,
  merchant_lat,
  merchant_long,
  is_fraud,
  ingestion_timestamp,
  source_file
FROM tipado
WHERE transaction_ts IS NOT NULL
  AND amount IS NOT NULL AND amount > 0
  AND customer_dob IS NOT NULL
  AND customer_dob < DATE(transaction_ts)
  AND customer_lat  BETWEEN  -90 AND  90
  AND customer_long BETWEEN -180 AND 180
  AND merchant_lat  BETWEEN  -90 AND  90
  AND merchant_long BETWEEN -180 AND 180
  AND is_fraud IN (0, 1)
-- One row per transaction. On a tie, the first ingested one is kept.
QUALIFY ROW_NUMBER() OVER (
          PARTITION BY transaction_id
          ORDER BY ingestion_timestamp, source_file
        ) = 1
