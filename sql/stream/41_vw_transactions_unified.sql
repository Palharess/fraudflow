-- ===========================================================================
-- 41 · Unified view: history (batch) + real time (stream)
--
-- A single query sees both sources as one table. The origin column says where each
-- row came from, and arrived_at when it reached BigQuery.
--
-- The two sources cover consecutive periods: batch is fraudTrain, up to 2020-06-21
-- 12:13; stream replays fraudTest, which starts right after.
--
-- Duplicates: the batch side is already unique when it leaves Silver. The stream
-- side may repeat a transaction, because Pub/Sub delivers each message at least
-- once and the generator can be restarted. The view keeps the first arrival of each
-- transaction_id. The physical table keeps the repeats, visible for auditing.
--
-- The API score (fraud_score, decisao, modelo) only exists on the stream: the
-- history was used to train the model and does not go through the API.
--
-- The is_fraud label only exists on the batch side. On the stream it is null: in
-- real life, the label arrives days later, through a chargeback.
-- ===========================================================================

CREATE OR REPLACE VIEW `${PROJECT_ID}.gold.vw_transactions_unified`
OPTIONS (description = 'Historical (batch) and real-time (stream) transactions, without duplicates')
AS
SELECT
  'batch'               AS origin,
  transaction_id,
  card_id,
  transaction_ts,
  amount,
  category,
  merchant_name,
  customer_dob,
  customer_lat,
  customer_long,
  customer_state,
  city_pop,
  merchant_lat,
  merchant_long,
  is_fraud,
  CAST(NULL AS FLOAT64) AS fraud_score,
  CAST(NULL AS STRING)  AS decisao,
  CAST(NULL AS STRING)  AS modelo,
  ingestion_timestamp   AS arrived_at
FROM `${PROJECT_ID}.silver.transactions`

UNION ALL

(
SELECT
  'stream'              AS origin,
  transaction_id,
  card_id,
  transaction_ts,
  amount,
  category,
  merchant_name,
  customer_dob,
  customer_lat,
  customer_long,
  customer_state,
  city_pop,
  merchant_lat,
  merchant_long,
  CAST(NULL AS INT64)   AS is_fraud,
  fraud_score,
  decisao,
  modelo,
  processed_at          AS arrived_at
FROM `${PROJECT_ID}.silver.transactions_stream`
WHERE TRUE
-- First arrival of each transaction; ties are broken by the message id.
QUALIFY ROW_NUMBER() OVER (
          PARTITION BY transaction_id
          ORDER BY processed_at, pubsub_message_id
        ) = 1
);
