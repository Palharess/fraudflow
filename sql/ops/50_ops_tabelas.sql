-- ===========================================================================
-- 50 · Orchestration tables
--
-- n8n automates three routines: checking the health of the system, emailing the
-- flagged transactions and evaluating the model once a day. Each one leaves its
-- records here:
--
--   ops.verificacoes_saude        · each check, component by component
--   ops.alertas_enviados          · each transaction already alerted, so that it
--                                   is not alerted twice
--   gold.avaliacao_modelo_diaria  · model performance in production, per day
--
-- bronze.rotulos_holdout holds only the label of each fraudTest transaction: what,
-- in real life, arrives days after the transaction, through a chargeback. The
-- holdout rule still applies: fraudTest transactions go neither into Bronze nor
-- into training. Only the (transaction_id, is_fraud) pair is loaded, and only the
-- daily evaluation reads it, after the model has decided. The load is done by
-- infra/setup_n8n.sh.
-- ===========================================================================

CREATE SCHEMA IF NOT EXISTS `${PROJECT_ID}.ops`
OPTIONS (
  location    = 'us-central1',
  description = 'Orchestration records (n8n): health checks and sent alerts'
);

CREATE TABLE IF NOT EXISTS `${PROJECT_ID}.ops.verificacoes_saude` (
  verificado_em TIMESTAMP NOT NULL,
  componente    STRING    NOT NULL OPTIONS (description = 'api, api_contingencia, dataflow or pontuacao'),
  ok            BOOL      NOT NULL,
  detalhe       STRING,
  latencia_ms   FLOAT64   OPTIONS (description = 'Duration of the check, when it is an HTTP call'),
  execucao_n8n  STRING    OPTIONS (description = 'Id of the n8n execution that ran the check')
)
PARTITION BY DATE(verificado_em)
OPTIONS (
  description               = 'One row per component for each n8n health check',
  partition_expiration_days = 90
);

CREATE TABLE IF NOT EXISTS `${PROJECT_ID}.ops.alertas_enviados` (
  transaction_id STRING    NOT NULL,
  decisao        STRING    NOT NULL,
  fraud_score    FLOAT64,
  enviado_em     TIMESTAMP NOT NULL,
  execucao_n8n   STRING
)
PARTITION BY DATE(enviado_em)
OPTIONS (description = 'Transactions already alerted by email; prevents repeated alerts');

CREATE TABLE IF NOT EXISTS `${PROJECT_ID}.gold.avaliacao_modelo_diaria` (
  dia                  DATE      NOT NULL OPTIONS (description = 'Processing day, in Brasília time'),
  transacoes           INT64     OPTIONS (description = 'Unique transactions received by the stream'),
  sem_score            INT64     OPTIONS (description = 'Stored without a decision because the API did not answer'),
  com_rotulo           INT64     OPTIONS (description = 'With a known label in the holdout'),
  fraudes              INT64,
  aprovadas            INT64,
  em_revisao           INT64,
  bloqueadas           INT64,
  fraudes_barradas     INT64     OPTIONS (description = 'Frauds sent to review or blocked'),
  fraudes_aprovadas    INT64     OPTIONS (description = 'Frauds that went through: the loss'),
  legitimas_bloqueadas INT64     OPTIONS (description = 'Good customers blocked: the friction'),
  recall_alerta        FLOAT64   OPTIONS (description = 'Flagged frauds / frauds'),
  precisao_alerta      FLOAT64   OPTIONS (description = 'Share of frauds among flagged transactions (review + block)'),
  precisao_bloqueio    FLOAT64   OPTIONS (description = 'Share of frauds among blocked transactions'),
  valor_fraude_barrado FLOAT64,
  valor_fraude_perdido FLOAT64,
  latencia_api_p50_ms  FLOAT64   OPTIONS (description = 'Call from Dataflow to the API, per batch'),
  latencia_api_p95_ms  FLOAT64,
  atraso_p50_s         FLOAT64   OPTIONS (description = 'From publishing to Pub/Sub until the decision'),
  atraso_p95_s         FLOAT64,
  calculado_em         TIMESTAMP NOT NULL
)
OPTIONS (description = 'Daily model performance in production, measured with labels that arrive later');

CREATE TABLE IF NOT EXISTS `${PROJECT_ID}.bronze.rotulos_holdout` (
  transaction_id STRING NOT NULL OPTIONS (description = 'trans_num from fraudTest'),
  is_fraud       INT64  NOT NULL
)
OPTIONS (description = 'fraudTest labels, which arrive after the decision: for the daily evaluation only');
