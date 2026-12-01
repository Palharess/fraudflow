-- ===========================================================================
-- 34 · Limiares da decisão da API: APROVAR / REVISAR / BLOQUEAR
--
-- O fraud_score sozinho não diz o que fazer com a transação. A política tem
-- duas faixas:
--
--   REVISAR  · a partir de um limiar que ainda captura quase todas as fraudes
--              (recall alto); abaixo dele, a transação é aprovada direto.
--   BLOQUEAR · a partir de um limiar em que quase todos os bloqueios são
--              fraude de verdade (precisão alta).
--
-- Entre os dois, a transação vai para análise humana.
--
-- A curva padrão do ML.ROC_CURVE tem pontos esparsos no topo do score. Aqui a
-- janela de validação do treino (os 20% finais por tempo, que o modelo não viu
-- ao treinar) é pontuada uma vez, e precisão e recall são medidos numa grade
-- fina de limiares. O fraudTest, que alimenta o streaming, fica fora da escolha.
--
-- O resultado lista os candidatos. Os escolhidos vão para o deploy da API:
--   LIMIAR_REVISAR=... LIMIAR_BLOQUEAR=... bash api/deploy.sh local
-- ===========================================================================

WITH corte AS (
  -- Início dos 20% finais por tempo: o mesmo recorte do DATA_SPLIT_METHOD='SEQ'.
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
  -- De 0,005 em 0,005, e de 0,0001 em 0,0001 perto do topo, onde o score satura.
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
