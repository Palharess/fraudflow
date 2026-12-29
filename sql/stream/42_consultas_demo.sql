-- ===========================================================================
-- 42 · Exploratory queries on the stream
--
-- Run them in the BigQuery console, one at a time, with the generator and Dataflow
-- running. Replace ${PROJECT_ID} with the project id.
-- ===========================================================================


-- 1. Both sources side by side. Run it twice, a few seconds apart: the stream row
--    grows, the batch row does not.
SELECT
  origin,
  COUNT(*)            AS transacoes,
  MIN(transaction_ts) AS primeira_transacao,
  MAX(transaction_ts) AS ultima_transacao,
  MAX(arrived_at)     AS ultima_chegada
FROM `${PROJECT_ID}.gold.vw_transactions_unified`
GROUP BY origin
ORDER BY origin;


-- 2. The seam: where the history ends and real time begins, on 2020-06-21.
--    The date filter uses the partition of both tables.
SELECT
  origin,
  FORMAT_TIMESTAMP('%d/%m/%Y %H:%M:%S', transaction_ts) AS quando,
  category,
  ROUND(amount, 2) AS valor,
  is_fraud
FROM `${PROJECT_ID}.gold.vw_transactions_unified`
WHERE DATE(transaction_ts) = '2020-06-21'
  AND transaction_ts BETWEEN '2020-06-21 12:10:00' AND '2020-06-21 12:20:00'
ORDER BY transaction_ts;


-- 3. Pipeline delay: from the moment the generator published until Beam started
--    processing the event (processed_at is set before writing to BigQuery), for
--    the events of the last 10 minutes.
SELECT
  COUNT(*)                                                          AS eventos,
  ROUND(AVG(TIMESTAMP_DIFF(processed_at, published_at, MILLISECOND))) AS atraso_medio_ms,
  APPROX_QUANTILES(TIMESTAMP_DIFF(processed_at, published_at, MILLISECOND), 100)[OFFSET(95)]
                                                                    AS atraso_p95_ms
FROM `${PROJECT_ID}.silver.transactions_stream`
WHERE processed_at >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 10 MINUTE);


-- 4. What the cleaning step rejected, by reason, with an example of each.
SELECT
  error_reason,
  COUNT(*)                 AS eventos,
  ANY_VALUE(raw_payload)   AS exemplo
FROM `${PROJECT_ID}.silver.transactions_stream_errors`
WHERE DATE(processed_at) >= DATE_SUB(CURRENT_DATE(), INTERVAL 1 DAY)
GROUP BY error_reason
ORDER BY eventos DESC;


-- 5. Duplicates: the physical table keeps repeats, the view returns each
--    transaction once.
SELECT
  (SELECT COUNT(*) FROM `${PROJECT_ID}.silver.transactions_stream`)                  AS linhas_na_tabela,
  (SELECT COUNT(DISTINCT transaction_id) FROM `${PROJECT_ID}.silver.transactions_stream`) AS transacoes_distintas,
  (SELECT COUNT(*) FROM `${PROJECT_ID}.gold.vw_transactions_unified` WHERE origin = 'stream') AS linhas_na_view;


-- 6. Processing per minute: the pace at which the stream arrives.
SELECT
  TIMESTAMP_TRUNC(processed_at, MINUTE) AS minuto,
  COUNT(*)                              AS eventos
FROM `${PROJECT_ID}.silver.transactions_stream`
WHERE processed_at >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 30 MINUTE)
GROUP BY minuto
ORDER BY minuto DESC;


-- 7. The latest transactions in the streaming Silver table: purchase time (2020, the
--    original) next to arrival time (now, in Brasília time). Run it twice: the top
--    rows change.
SELECT
  FORMAT_TIMESTAMP('%H:%M:%S', processed_at, 'America/Sao_Paulo') AS chegou_as,
  FORMAT_TIMESTAMP('%d/%m/%Y %H:%M', transaction_ts)               AS horario_da_compra,
  category,
  ROUND(amount, 2)                                                 AS valor,
  merchant_name,
  customer_state
FROM `${PROJECT_ID}.silver.transactions_stream`
WHERE processed_at >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 5 MINUTE)
ORDER BY processed_at DESC
LIMIT 10;
