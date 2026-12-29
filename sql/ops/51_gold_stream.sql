-- ===========================================================================
-- 51 · Real-time Gold: decisions, alerts and per-minute KPIs
--
-- Three views over silver.transactions_stream, which Dataflow writes already with
-- the score and decision from the API:
--
--   gold.vw_stream_decisoes   · one row per transaction (the first arrival, same
--                               rule as vw_transactions_unified), with the delay
--                               from publishing to the decision
--   gold.vw_alertas           · only the flagged ones: REVISAR and BLOQUEAR
--   gold.vw_stream_por_minuto · volume, decisions, latency and delay per minute
--
-- They are views, not tables: real time does not wait for a load. The dashboard
-- and n8n read from here.
-- ===========================================================================

CREATE OR REPLACE VIEW `${PROJECT_ID}.gold.vw_stream_decisoes`
OPTIONS (description = 'Streaming transactions, without duplicates, with the API decision and the delay')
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
  -- From the generator to the decision: Pub/Sub, Dataflow and the API call.
  TIMESTAMP_DIFF(scored_at, published_at, MILLISECOND) / 1000 AS atraso_s
FROM `${PROJECT_ID}.silver.transactions_stream`
WHERE TRUE
QUALIFY ROW_NUMBER() OVER (
          PARTITION BY transaction_id
          ORDER BY processed_at, pubsub_message_id
        ) = 1;

CREATE OR REPLACE VIEW `${PROJECT_ID}.gold.vw_alertas`
OPTIONS (description = 'Transactions flagged by the API (REVISAR and BLOQUEAR), for alerts and analysis')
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
OPTIONS (description = 'Real-time KPIs per processing minute')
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
