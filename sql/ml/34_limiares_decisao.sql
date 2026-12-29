-- ===========================================================================
-- 34 · Decision thresholds of the API: APROVAR / REVISAR / BLOQUEAR
--
-- The fraud_score alone does not say what to do with a transaction. The policy
-- has two thresholds:
--
--   REVISAR  (review) · from a threshold that still catches almost all frauds
--                       (high recall); below it, the transaction is approved.
--   BLOQUEAR (block)  · from a threshold where almost every block is an actual
--                       fraud (high precision).
--
-- Between the two, the transaction goes to human review.
--
-- The default ML.ROC_CURVE has few points at the top of the score range. Here the
-- training validation window (the last 20% by time, not used to fit the trees) is
-- scored once, and precision and recall are measured on a fine grid of thresholds.
-- fraudTest, which feeds the stream, plays no part in the choice.
--
-- The result lists the candidates. The chosen ones go to the API deployment:
--   LIMIAR_REVISAR=... LIMIAR_BLOQUEAR=... bash api/deploy.sh local
-- ===========================================================================

WITH corte AS (
  -- Start of the last 20% by time: the same split as DATA_SPLIT_METHOD='SEQ'.
  SELECT APPROX_QUANTILES(transaction_ts, 5)[OFFSET(4)] AS inicio_validacao
  FROM `${PROJECT_ID}.gold.ml_input`
),
validacao AS (
  SELECT m.* EXCEPT (split_key)
  FROM `${PROJECT_ID}.gold.ml_input` AS m, corte
  WHERE m.transaction_ts >= corte.inicio_validacao
),
pontuadas AS (
  SELECT
    is_fraud,
    (SELECT p.prob FROM UNNEST(predicted_is_fraud_probs) AS p
     WHERE CAST(p.label AS STRING) = '1') AS score
  FROM ML.PREDICT(MODEL `${PROJECT_ID}.gold.fraud_boosted`, (SELECT * FROM validacao))
),
grade AS (
  -- Steps of 0.005, and of 0.0001 near the top, where the score saturates.
  SELECT ROUND(limiar, 4) AS limiar FROM UNNEST(GENERATE_ARRAY(0.05, 0.99, 0.005)) AS limiar
  UNION DISTINCT
  SELECT ROUND(limiar, 4) FROM UNNEST(GENERATE_ARRAY(0.99, 0.9999, 0.0001)) AS limiar
),
curva AS (
  SELECT
    g.limiar,
    COUNTIF(p.score >= g.limiar AND p.is_fraud = 1)                           AS fraudes_marcadas,
    COUNTIF(p.score >= g.limiar AND p.is_fraud = 0)                           AS legitimas_marcadas,
    SAFE_DIVIDE(COUNTIF(p.score >= g.limiar AND p.is_fraud = 1), COUNTIF(p.is_fraud = 1)) AS recall,
    SAFE_DIVIDE(COUNTIF(p.score >= g.limiar AND p.is_fraud = 1), COUNTIF(p.score >= g.limiar)) AS precisao
  FROM grade AS g CROSS JOIN pontuadas AS p
  GROUP BY g.limiar
),
candidatos AS (
  SELECT 'REVISAR · recall ≥ 95%'      AS criterio, MAX(limiar) AS limiar FROM curva WHERE recall >= 0.95
  UNION ALL SELECT 'BLOQUEAR · precisão ≥ 80%', MIN(limiar) FROM curva WHERE precisao >= 0.80
  UNION ALL SELECT 'BLOQUEAR · precisão ≥ 90%', MIN(limiar) FROM curva WHERE precisao >= 0.90
  UNION ALL SELECT 'BLOQUEAR · precisão ≥ 95%', MIN(limiar) FROM curva WHERE precisao >= 0.95
  UNION ALL SELECT 'BLOQUEAR · precisão ≥ 99%', MIN(limiar) FROM curva WHERE precisao >= 0.99
  UNION ALL SELECT 'BLOQUEAR · score ≥ 0,95',  0.95
)
SELECT
  c.criterio,
  c.limiar,
  ROUND(k.recall, 4)   AS recall,
  ROUND(k.precisao, 4) AS precisao,
  k.fraudes_marcadas,
  k.legitimas_marcadas
FROM candidatos AS c
JOIN curva AS k USING (limiar)
ORDER BY c.limiar;
