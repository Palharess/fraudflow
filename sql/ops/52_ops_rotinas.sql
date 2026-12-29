-- ===========================================================================
-- 52 · Routines called by n8n
--
-- The n8n workflows carry no SQL: they call these objects by name. The business
-- rule is versioned here, and the workflow only orchestrates.
--
--   ops.vw_saude_streaming   · the health check numbers, in one row
--   ops.alertas_pendentes(n) · flagged in the last n minutes and not alerted yet
--   ops.avaliar_dia(dia)     · computes the daily model evaluation
-- ===========================================================================

-- Last 5 minutes of the stream. The generator's synthetic invalid events
-- (teste-invalido-*) are left out of the errors: they are expected.
CREATE OR REPLACE VIEW `${PROJECT_ID}.ops.vw_saude_streaming`
OPTIONS (description = 'Stream arrivals, scoring and errors in the last 5 minutes')
AS
WITH recentes AS (
  SELECT *
  FROM `${PROJECT_ID}.silver.transactions_stream`
  WHERE processed_at >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 5 MINUTE)
),
erros AS (
  SELECT *
  FROM `${PROJECT_ID}.silver.transactions_stream_errors`
  WHERE processed_at >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 5 MINUTE)
    AND IFNULL(transaction_id, '') NOT LIKE 'teste-invalido-%'
    AND IFNULL(raw_payload, '') NOT LIKE '%"trans_num": "teste-invalido-%'
)
SELECT
  (SELECT MAX(processed_at) FROM `${PROJECT_ID}.silver.transactions_stream`)     AS ultima_chegada,
  (SELECT COUNT(*) FROM recentes)                                                AS transacoes_5min,
  (SELECT COUNTIF(decisao IS NULL) FROM recentes)                                AS sem_score_5min,
  (SELECT APPROX_QUANTILES(latencia_api_ms, 100 IGNORE NULLS)[OFFSET(95)]
   FROM recentes)                                                                AS latencia_api_p95_ms,
  (SELECT APPROX_QUANTILES(TIMESTAMP_DIFF(scored_at, published_at, MILLISECOND) / 1000,
                           100 IGNORE NULLS)[OFFSET(95)]
   FROM recentes)                                                                AS atraso_p95_s,
  (SELECT COUNT(*) FROM erros)                                                   AS erros_5min,
  (SELECT COUNTIF(STARTS_WITH(error_reason, 'falha_api')
               OR STARTS_WITH(error_reason, 'api_recusou')) FROM erros)          AS erros_api_5min;

-- Short window on purpose: if n8n was down, an alert from hours ago no longer
-- helps anyone.
CREATE OR REPLACE TABLE FUNCTION `${PROJECT_ID}.ops.alertas_pendentes`(janela_minutos INT64)
OPTIONS (description = 'Transactions flagged in the last N minutes and not alerted yet')
AS
SELECT a.*
FROM `${PROJECT_ID}.gold.vw_alertas` AS a
WHERE a.processed_at >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL janela_minutos MINUTE)
  AND NOT EXISTS (
        SELECT 1
        FROM `${PROJECT_ID}.ops.alertas_enviados` AS e
        WHERE e.transaction_id = a.transaction_id
      );

-- Joins each decision of the day to the label that arrived later and measures the
-- model. Safe to run again for the same day: the row for that day is replaced.
CREATE OR REPLACE PROCEDURE `${PROJECT_ID}.ops.avaliar_dia`(data_avaliada DATE)
OPTIONS (description = 'Recomputes gold.avaliacao_modelo_diaria for one processing day')
BEGIN
  CREATE TEMP TABLE resultado AS
  WITH decididas AS (
    SELECT
      s.*,
      r.is_fraud
    FROM `${PROJECT_ID}.gold.vw_stream_decisoes` AS s
    LEFT JOIN `${PROJECT_ID}.bronze.rotulos_holdout` AS r
      USING (transaction_id)
    WHERE DATE(s.processed_at, 'America/Sao_Paulo') = data_avaliada
  )
  -- Same column order as the target table.
  SELECT
    data_avaliada                                                       AS dia,
    COUNT(*)                                                            AS transacoes,
    COUNTIF(decisao IS NULL)                                            AS sem_score,
    COUNTIF(is_fraud IS NOT NULL)                                       AS com_rotulo,
    COUNTIF(is_fraud = 1)                                               AS fraudes,
    COUNTIF(decisao = 'APROVAR')                                        AS aprovadas,
    COUNTIF(decisao = 'REVISAR')                                        AS em_revisao,
    COUNTIF(decisao = 'BLOQUEAR')                                       AS bloqueadas,
    COUNTIF(is_fraud = 1 AND decisao IN ('REVISAR', 'BLOQUEAR'))        AS fraudes_barradas,
    COUNTIF(is_fraud = 1 AND decisao = 'APROVAR')                       AS fraudes_aprovadas,
    COUNTIF(is_fraud = 0 AND decisao = 'BLOQUEAR')                      AS legitimas_bloqueadas,
    SAFE_DIVIDE(COUNTIF(is_fraud = 1 AND decisao IN ('REVISAR', 'BLOQUEAR')),
                COUNTIF(is_fraud = 1 AND decisao IS NOT NULL))          AS recall_alerta,
    SAFE_DIVIDE(COUNTIF(is_fraud = 1 AND decisao IN ('REVISAR', 'BLOQUEAR')),
                COUNTIF(is_fraud IS NOT NULL AND decisao IN ('REVISAR', 'BLOQUEAR'))) AS precisao_alerta,
    SAFE_DIVIDE(COUNTIF(is_fraud = 1 AND decisao = 'BLOQUEAR'),
                COUNTIF(is_fraud IS NOT NULL AND decisao = 'BLOQUEAR')) AS precisao_bloqueio,
    ROUND(SUM(IF(is_fraud = 1 AND decisao IN ('REVISAR', 'BLOQUEAR'), amount, 0)), 2) AS valor_fraude_barrado,
    ROUND(SUM(IF(is_fraud = 1 AND decisao = 'APROVAR', amount, 0)), 2) AS valor_fraude_perdido,
    APPROX_QUANTILES(latencia_api_ms, 100 IGNORE NULLS)[OFFSET(50)]     AS latencia_api_p50_ms,
    APPROX_QUANTILES(latencia_api_ms, 100 IGNORE NULLS)[OFFSET(95)]     AS latencia_api_p95_ms,
    APPROX_QUANTILES(atraso_s, 100 IGNORE NULLS)[OFFSET(50)]            AS atraso_p50_s,
    APPROX_QUANTILES(atraso_s, 100 IGNORE NULLS)[OFFSET(95)]            AS atraso_p95_s,
    CURRENT_TIMESTAMP()                                                 AS calculado_em
  FROM decididas
  HAVING COUNT(*) > 0;

  BEGIN TRANSACTION;
  DELETE FROM `${PROJECT_ID}.gold.avaliacao_modelo_diaria` WHERE dia = data_avaliada;
  INSERT INTO `${PROJECT_ID}.gold.avaliacao_modelo_diaria` SELECT * FROM resultado;
  COMMIT TRANSACTION;
END;
