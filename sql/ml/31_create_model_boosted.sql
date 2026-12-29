-- ===========================================================================
-- 31 · Model v2: boosted trees
--
-- Same TRANSFORM as v1, on purpose: the comparison between the two models is only
-- fair if the features are exactly the same. What changes is the algorithm.
--
-- COST: model training has its own pricing and is not covered by the free tier.
-- Boosted trees also have a training component billed separately.
-- ===========================================================================

CREATE OR REPLACE MODEL `${PROJECT_ID}.gold.fraud_boosted`

TRANSFORM (
  amount,
  LN(amount)                                              AS log_amount,
  category,

  EXTRACT(HOUR      FROM transaction_ts)                  AS hour,
  EXTRACT(DAYOFWEEK FROM transaction_ts)                  AS day_of_week,
  (EXTRACT(HOUR FROM transaction_ts) >= 22
   OR EXTRACT(HOUR FROM transaction_ts) <= 3)             AS is_night,

  -- Birthday compared as a number: in an exported model, the < inside the
  -- TRANSFORM only accepts numeric arguments.
  DATE_DIFF(DATE(transaction_ts), customer_dob, YEAR)
    - IF(EXTRACT(MONTH FROM DATE(transaction_ts)) * 100
           + EXTRACT(DAY FROM DATE(transaction_ts))
         < EXTRACT(MONTH FROM customer_dob) * 100
           + EXTRACT(DAY FROM customer_dob), 1, 0)        AS age,

  -- Haversine in km. Written with ATAN2/SIN/COS/SQRT/POW on purpose: ST_DISTANCE
  -- and ST_GEOGPOINT are NOT in the list of functions BigQuery accepts inside the
  -- TRANSFORM when exporting or deploying the model, and GEOGRAPHY is a forbidden
  -- type there. With ST_* the model TRAINS normally, but serving it outside
  -- BigQuery is at risk. ACOS(-1) is pi.
  2 * 6371.0 * ATAN2(
    SQRT(
      POW(SIN((merchant_lat - customer_lat) * ACOS(-1) / 360), 2)
      + COS(customer_lat * ACOS(-1) / 180)
        * COS(merchant_lat * ACOS(-1) / 180)
        * POW(SIN((merchant_long - customer_long) * ACOS(-1) / 360), 2)
    ),
    SQRT(1 -
      ( POW(SIN((merchant_lat - customer_lat) * ACOS(-1) / 360), 2)
        + COS(customer_lat * ACOS(-1) / 180)
          * COS(merchant_lat * ACOS(-1) / 180)
          * POW(SIN((merchant_long - customer_long) * ACOS(-1) / 360), 2) )
    )
  )                                                       AS distance_km,

  city_pop,

  transaction_ts,
  is_fraud
)

OPTIONS (
  MODEL_TYPE               = 'BOOSTED_TREE_CLASSIFIER',
  BOOSTER_TYPE             = 'GBTREE',
  TREE_METHOD              = 'HIST',
  MAX_ITERATIONS           = 50,
  EARLY_STOP               = TRUE,
  SUBSAMPLE                = 0.85,
  MAX_TREE_DEPTH           = 8,

  INPUT_LABEL_COLS         = ['is_fraud'],
  AUTO_CLASS_WEIGHTS       = TRUE,

  DATA_SPLIT_METHOD        = 'SEQ',
  DATA_SPLIT_COL           = 'transaction_ts',
  DATA_SPLIT_EVAL_FRACTION = 0.20,

  MODEL_REGISTRY           = 'VERTEX_AI',
  VERTEX_AI_MODEL_ID       = 'fraudflow-boosted'
) AS
SELECT * EXCEPT (transaction_id, split_key)
FROM `${PROJECT_ID}.gold.ml_input`;
