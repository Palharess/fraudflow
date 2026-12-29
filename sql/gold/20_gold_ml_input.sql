-- ===========================================================================
-- 20 · gold.ml_input
--
-- Passes through the canonical Silver fields, plus the label. NO feature is
-- computed here: they are all created inside the TRANSFORM of CREATE MODEL, so
-- that they travel with the model wherever it is served.
--
-- This table mirrors the streaming event contract exactly. If a field is not
-- here, the API will not have it.
-- ===========================================================================

CREATE OR REPLACE TABLE `${PROJECT_ID}.gold.ml_input`
PARTITION BY DATE(transaction_ts)
AS
SELECT
  -- identifier: not a feature, used to join the label after the prediction and
  -- to audit a specific case
  transaction_id,

  -- ---- contract fields ----
  transaction_ts,
  customer_dob,
  customer_lat,
  customer_long,
  merchant_lat,
  merchant_long,
  amount,
  category,
  city_pop,

  -- ---- label ----
  is_fraud,

  -- Time split key as text, in the format 'YYYY-MM-DD HH:MM:SS'. In this format
  -- alphabetical order is chronological order, so the DATA_SPLIT_METHOD='SEQ'
  -- split is identical to the one the TIMESTAMP would give.
  -- An alternative to the TIMESTAMP in DATA_SPLIT_COL. The export test in
  -- notebook 05 showed that the TIMESTAMP is accepted, so it is not used today.
  FORMAT_TIMESTAMP('%Y-%m-%d %H:%M:%S', transaction_ts)  AS split_key

FROM `${PROJECT_ID}.silver.transactions`;
