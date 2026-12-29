-- ===========================================================================
-- 40 · Streaming tables
--
-- Dataflow writes here the transactions that arrive through Pub/Sub. The tables
-- live in the existing layers: the stream is the same Silver, only arriving in
-- real time.
--
-- silver.transactions_stream: same canonical columns as silver.transactions, same
-- partition (transaction date) and same clustering (category). No is_fraud: the
-- event arrives without a label. Three extra columns tell the journey of the event:
-- when it was published, when it was processed and the message id. Five more hold
-- what the API answered: score, decision, model version, call latency and when the
-- score arrived.
--
-- silver.transactions_stream_errors: what the pipeline rejected, with the reason
-- and the original event. Partitioned by processing date, which is how operations
-- look up errors.
-- ===========================================================================

CREATE TABLE IF NOT EXISTS `${PROJECT_ID}.silver.transactions_stream` (
  transaction_id    STRING    NOT NULL,
  card_id           STRING,
  transaction_ts    TIMESTAMP NOT NULL  OPTIONS (description = 'Transaction time (event time)'),
  amount            FLOAT64,
  category          STRING,
  merchant_name     STRING,
  customer_dob      DATE,
  customer_lat      FLOAT64,
  customer_long     FLOAT64,
  customer_state    STRING,
  city_pop          INT64,
  merchant_lat      FLOAT64,
  merchant_long     FLOAT64,
  published_at      TIMESTAMP OPTIONS (description = 'When the generator published to Pub/Sub'),
  processed_at      TIMESTAMP NOT NULL  OPTIONS (description = 'When Dataflow processed it (processing time)'),
  pubsub_message_id STRING,
  fraud_score       FLOAT64   OPTIONS (description = 'Score from the fraud API; null if the API did not score it'),
  decisao           STRING    OPTIONS (description = 'APROVAR, REVISAR or BLOQUEAR, from the API policy'),
  modelo            STRING    OPTIONS (description = 'Version of the model that scored it'),
  latencia_api_ms   FLOAT64   OPTIONS (description = 'Round trip of the API call, for the whole batch'),
  scored_at         TIMESTAMP OPTIONS (description = 'When Dataflow received the score')
)
PARTITION BY DATE(transaction_ts)
CLUSTER BY category
OPTIONS (description = 'Transactions received by streaming (Pub/Sub → Dataflow), cleaned and scored by the API');

-- Dataflow calls the API and attaches the result. On a table created before that
-- integration, the columns are added without recreating anything; older rows have
-- them as null.
ALTER TABLE `${PROJECT_ID}.silver.transactions_stream`
  ADD COLUMN IF NOT EXISTS fraud_score     FLOAT64   OPTIONS (description = 'Score from the fraud API; null if the API did not score it'),
  ADD COLUMN IF NOT EXISTS decisao         STRING    OPTIONS (description = 'APROVAR, REVISAR or BLOQUEAR, from the API policy'),
  ADD COLUMN IF NOT EXISTS modelo          STRING    OPTIONS (description = 'Version of the model that scored it'),
  ADD COLUMN IF NOT EXISTS latencia_api_ms FLOAT64   OPTIONS (description = 'Round trip of the API call, for the whole batch'),
  ADD COLUMN IF NOT EXISTS scored_at       TIMESTAMP OPTIONS (description = 'When Dataflow received the score');

CREATE TABLE IF NOT EXISTS `${PROJECT_ID}.silver.transactions_stream_errors` (
  processed_at      TIMESTAMP NOT NULL,
  error_reason      STRING    NOT NULL,
  transaction_id    STRING,
  raw_payload       STRING    OPTIONS (description = 'Event as received, for diagnosis'),
  pubsub_message_id STRING
)
PARTITION BY DATE(processed_at)
OPTIONS (
  description = 'Events rejected by the streaming pipeline, with the reason',
  partition_expiration_days = 30
);
