-- ===========================================================================
-- 34 · Limiares da decisão da API: APROVAR / REVISAR / BLOQUEAR
--
-- O fraud_score sozinho não diz o que fazer com a transação. A política tem
-- duas faixas, escolhidas pela curva ROC do modelo v2:
--
--   REVISAR  · o MAIOR limiar que ainda captura pelo menos 95% das fraudes
--              (recall ≥ 0,95). Abaixo dele, a transação é aprovada direto.
--   BLOQUEAR · o MENOR limiar em que pelo menos 90% das transações
--              bloqueadas são fraude de verdade (precisão ≥ 0,90).
--
-- Entre os dois, a transação vai para análise humana.
--
-- Sem tabela de entrada, o ML.ROC_CURVE usa a janela de validação do treino
-- (os 20% finais por tempo), que o modelo não viu ao treinar. O fraudTest, que
-- alimenta o streaming, continua fora da escolha.
--
-- Os dois valores vão para o deploy da API:
--   LIMIAR_REVISAR=... LIMIAR_BLOQUEAR=... bash api/deploy.sh local
-- ===========================================================================

WITH curva AS (
  SELECT
    threshold,
    recall,
    SAFE_DIVIDE(true_positives, true_positives + false_positives) AS precisao,
    SAFE_DIVIDE(false_positives, false_positives + true_negatives) AS taxa_falso_positivo
  FROM ML.ROC_CURVE(MODEL `${PROJECT_ID}.gold.fraud_boosted`)
),
limiares AS (
  SELECT
    (SELECT MAX(threshold) FROM curva WHERE recall >= 0.95)   AS revisar,
    (SELECT MIN(threshold) FROM curva WHERE precisao >= 0.90) AS bloquear
)
-- Os dois limiares e o que cada um significa na validação.
SELECT
  'REVISAR a partir de'  AS faixa, c.threshold AS limiar,
  ROUND(c.recall, 4) AS recall, ROUND(c.precisao, 4) AS precisao,
  ROUND(c.taxa_falso_positivo, 4) AS taxa_falso_positivo
FROM curva AS c, limiares AS l
WHERE c.threshold = l.revisar
UNION ALL
SELECT
  'BLOQUEAR a partir de', c.threshold,
  ROUND(c.recall, 4), ROUND(c.precisao, 4), ROUND(c.taxa_falso_positivo, 4)
FROM curva AS c, limiares AS l
WHERE c.threshold = l.bloquear
ORDER BY limiar;
