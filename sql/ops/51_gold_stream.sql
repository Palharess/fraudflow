-- ===========================================================================
-- 51 · Gold do tempo real: decisões, alertas e indicadores por minuto
--
-- Três views sobre a silver.transactions_stream, que o Dataflow grava já com
-- o score e a decisão da API:
--
--   gold.vw_stream_decisoes   · uma linha por transação (a primeira chegada,
--                               mesma regra da vw_transactions_unified), com o
--                               atraso da publicação até a decisão
--   gold.vw_alertas           · só as barradas: REVISAR e BLOQUEAR
--   gold.vw_stream_por_minuto · volume, decisões, latência e atraso por minuto
--
-- São views, não tabelas: o tempo real não espera uma carga. O painel e o n8n
-- leem daqui.
-- ===========================================================================

CREATE OR REPLACE VIEW `${PROJECT_ID}.gold.vw_stream_decisoes`
OPTIONS (description = 'Transações do streaming, sem duplicatas, com a decisão da API e o atraso')
AS
SELECT
  transaction_id,
  card_id,
  transaction_ts,
  amount,
  category,
  merchant_name,
  customer_state,
  fraud_score,
  decisao,
  modelo,
  latencia_api_ms,
  published_at,
  processed_at,
  scored_at,
  -- Do gerador até a decisão: Pub/Sub, Dataflow e a chamada à API.
  TIMESTAMP_DIFF(scored_at, published_at, MILLISECOND) / 1000 AS atraso_s
FROM `${PROJECT_ID}.silver.transactions_stream`
WHERE TRUE
QUALIFY ROW_NUMBER() OVER (
          PARTITION BY transaction_id
          ORDER BY processed_at, pubsub_message_id
        ) = 1;

CREATE OR REPLACE VIEW `${PROJECT_ID}.gold.vw_alertas`
OPTIONS (description = 'Transações barradas pela API (REVISAR e BLOQUEAR), para alerta e análise')
AS
SELECT
  transaction_id,
  decisao,
  fraud_score,
  transaction_ts,
  amount,
  category,
  merchant_name,
  customer_state,
  RIGHT(card_id, 4) AS cartao_final,
  processed_at
FROM `${PROJECT_ID}.gold.vw_stream_decisoes`
WHERE decisao IN ('REVISAR', 'BLOQUEAR');

CREATE OR REPLACE VIEW `${PROJECT_ID}.gold.vw_stream_por_minuto`
OPTIONS (description = 'Indicadores do tempo real por minuto de processamento')
AS
SELECT
  TIMESTAMP_TRUNC(processed_at, MINUTE)                             AS minuto,
  COUNT(*)                                                          AS transacoes,
  COUNTIF(decisao = 'APROVAR')                                      AS aprovadas,
  COUNTIF(decisao = 'REVISAR')                                      AS em_revisao,
  COUNTIF(decisao = 'BLOQUEAR')                                     AS bloqueadas,
  COUNTIF(decisao IS NULL)                                          AS sem_score,
  ROUND(SUM(amount), 2)                                             AS valor_total,
  ROUND(SUM(IF(decisao = 'BLOQUEAR', amount, 0)), 2)                AS valor_bloqueado,
  APPROX_QUANTILES(latencia_api_ms, 100 IGNORE NULLS)[OFFSET(50)]   AS latencia_api_p50_ms,
  APPROX_QUANTILES(latencia_api_ms, 100 IGNORE NULLS)[OFFSET(95)]   AS latencia_api_p95_ms,
  APPROX_QUANTILES(atraso_s, 100 IGNORE NULLS)[OFFSET(50)]          AS atraso_p50_s,
  APPROX_QUANTILES(atraso_s, 100 IGNORE NULLS)[OFFSET(95)]          AS atraso_p95_s
FROM `${PROJECT_ID}.gold.vw_stream_decisoes`
GROUP BY minuto;
