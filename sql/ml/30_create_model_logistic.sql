-- ===========================================================================
-- 30 · Model v1: logistic regression (baseline)
--
-- ALL model features are created here, in the TRANSFORM. This is the core of the
-- architecture: the TRANSFORM is serialized with the model, so whatever serves it
-- applies exactly this code, not a Python reimplementation that drifts.
--
-- The input is gold.ml_input, which mirrors the streaming event contract.
-- ===========================================================================

CREATE OR REPLACE MODEL `${PROJECT_ID}.gold.fraud_logistic`

TRANSFORM (
  ------------------------------------------------------------------ features
  amount,
  LN(amount)                                              AS log_amount,
  category,

  EXTRACT(HOUR      FROM transaction_ts)                  AS hour,
  EXTRACT(DAYOFWEEK FROM transaction_ts)                  AS day_of_week,
  (EXTRACT(HOUR FROM transaction_ts) >= 22
   OR EXTRACT(HOUR FROM transaction_ts) <= 3)             AS is_night,

  -- Full years of age on the purchase date. DATE_DIFF with YEAR counts year
  -- boundaries, not full years, so 1 is subtracted when the birthday has not come
  -- yet. Computed from transaction_ts, NEVER from unix_time, which would make
  -- everyone seven years younger without raising an error.
  -- Birthdays are compared as a number (month × 100 + day): in an exported model,
  -- the < inside the TRANSFORM only accepts numeric arguments.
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

  --------------------------------------------------- passed through unchanged
  -- Time split column. It must leave the TRANSFORM unchanged for DATA_SPLIT_COL
  -- to see it. Not a feature.
  transaction_ts,

  -- Label.
  is_fraud
)

OPTIONS (
  MODEL_TYPE               = 'LOGISTIC_REG',
  INPUT_LABEL_COLS         = ['is_fraud'],

  -- Frauds are ~0.5% of the cases. Without reweighting, the model learns to always
  -- answer "not fraud" and shows 99.5% accuracy without having learned anything.
  AUTO_CLASS_WEIGHTS       = TRUE,

  -- Time-based split: sorts by this column and reserves the last rows for
  -- validation. Trains on the past, validates on the most recent period.
  DATA_SPLIT_METHOD        = 'SEQ',
  DATA_SPLIT_COL           = 'transaction_ts',
  DATA_SPLIT_EVAL_FRACTION = 0.20,

  -- Registers and versions the model in Vertex AI. There is no cost while no
  -- endpoint is deployed.
  MODEL_REGISTRY           = 'VERTEX_AI',
  VERTEX_AI_MODEL_ID       = 'fraudflow-logistic'
) AS
SELECT * EXCEPT (transaction_id, split_key)
FROM `${PROJECT_ID}.gold.ml_input`;
