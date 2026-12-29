-- ===========================================================================
-- 33 · Prediction
--
-- Note the structure: the model gets ONLY the contract fields, without is_fraud.
-- The label comes in later, through a JOIN on transaction_id, just to show hits
-- and misses.
--
-- The API has the same separation: there the event arrives with no label at all,
-- and the model has to decide on its own.
--
-- The rows come from the validation period: the last 20% by time, which
-- DATA_SPLIT_METHOD='SEQ' reserved and the trees were not fitted on.
-- ===========================================================================

WITH corte AS (
  SELECT APPROX_QUANTILES(transaction_ts, 5)[OFFSET(4)] AS inicio_validacao
  FROM `${PROJECT_ID}.gold.ml_input`
),

-- Only the contract fields. No label goes through here.
evento AS (
  SELECT
    transaction_id,
    transaction_ts,
    customer_dob,
    customer_lat,
    customer_long,
    merchant_lat,
    merchant_long,
    amount,
    category,
    city_pop
  FROM `${PROJECT_ID}.gold.ml_input`, corte
  WHERE transaction_ts >= corte.inicio_validacao
),

pontuado AS (
  SELECT
    transaction_id,
    transaction_ts,
    amount,
    category,
    (SELECT p.prob
     FROM UNNEST(predicted_is_fraud_probs) AS p
     WHERE CAST(p.label AS STRING) = '1')                 AS fraud_score
  FROM ML.PREDICT(MODEL `${PROJECT_ID}.gold.fraud_boosted`,
                  (SELECT * FROM evento))
)

-- The label only meets the prediction NOW, after inference.
SELECT
  FORMAT_TIMESTAMP('%d/%m %H:%M', p.transaction_ts)       AS quando,
  p.category                                              AS categoria,
  ROUND(p.amount, 2)                                      AS valor,
  ROUND(p.fraud_score, 4)                                 AS fraud_score,
  IF(p.fraud_score >= 0.30, 'FRAUD', 'LEGIT')             AS decisao,
  r.is_fraud                                              AS rotulo_real,
  IF((p.fraud_score >= 0.30) = (r.is_fraud = 1), 'ok', 'ERRO') AS resultado
FROM pontuado AS p
JOIN `${PROJECT_ID}.gold.ml_input` AS r
  USING (transaction_id)
ORDER BY p.fraud_score DESC
LIMIT 20;
