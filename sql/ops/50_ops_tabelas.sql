-- ===========================================================================
-- 50 · Tabelas da orquestração (Trabalho Final)
--
-- O n8n automatiza três rotinas: verificar a saúde do sistema, avisar por
-- e-mail as transações barradas e avaliar o modelo uma vez por dia. Cada uma
-- deixa registro aqui:
--
--   ops.verificacoes_saude        · cada verificação, componente a componente
--   ops.alertas_enviados          · cada transação já avisada, para não avisar
--                                   duas vezes
--   gold.avaliacao_modelo_diaria  · o desempenho do modelo em produção, por dia
--
-- bronze.holdout_ext é o fraudTest lido no lugar, no Cloud Storage. Ele é a
-- fonte dos rótulos que, na vida real, chegam dias depois da transação, com a
-- contestação da compra. A regra do holdout continua valendo: o fraudTest não
-- é carregado no BigQuery nem entra no treino. A tabela externa só é lida pela
-- avaliação diária, depois que o modelo já decidiu.
-- ===========================================================================

CREATE SCHEMA IF NOT EXISTS `${PROJECT_ID}.ops`
OPTIONS (
  location    = 'us-central1',
  description = 'Registros da orquestração (n8n): saúde e alertas enviados'
);

CREATE TABLE IF NOT EXISTS `${PROJECT_ID}.ops.verificacoes_saude` (
  verificado_em TIMESTAMP NOT NULL,
  componente    STRING    NOT NULL OPTIONS (description = 'api, api_contingencia, dataflow ou pontuacao'),
  ok            BOOL      NOT NULL,
  detalhe       STRING,
  latencia_ms   FLOAT64   OPTIONS (description = 'Tempo da verificação, quando ela é uma chamada HTTP'),
  execucao_n8n  STRING    OPTIONS (description = 'Id da execução do n8n que verificou')
)
PARTITION BY DATE(verificado_em)
OPTIONS (
  description               = 'Uma linha por componente a cada verificação de saúde do n8n',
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
OPTIONS (description = 'Transações já avisadas por e-mail; evita repetir o aviso');

CREATE TABLE IF NOT EXISTS `${PROJECT_ID}.gold.avaliacao_modelo_diaria` (
  dia                  DATE      NOT NULL OPTIONS (description = 'Dia do processamento, no horário de Brasília'),
  transacoes           INT64     OPTIONS (description = 'Transações únicas que chegaram pelo streaming'),
  sem_score            INT64     OPTIONS (description = 'Gravadas sem decisão porque a API não respondeu'),
  com_rotulo           INT64     OPTIONS (description = 'Com rótulo conhecido no holdout'),
  fraudes              INT64,
  aprovadas            INT64,
  em_revisao           INT64,
  bloqueadas           INT64,
  fraudes_barradas     INT64     OPTIONS (description = 'Fraudes que foram para revisão ou bloqueio'),
  fraudes_aprovadas    INT64     OPTIONS (description = 'Fraudes que passaram direto: o prejuízo'),
  legitimas_bloqueadas INT64     OPTIONS (description = 'Clientes bons barrados: o atrito'),
  recall_alerta        FLOAT64   OPTIONS (description = 'Fraudes barradas / fraudes'),
  precisao_alerta      FLOAT64   OPTIONS (description = 'Fraudes entre as barradas (revisão + bloqueio)'),
  precisao_bloqueio    FLOAT64   OPTIONS (description = 'Fraudes entre as bloqueadas'),
  valor_fraude_barrado FLOAT64,
  valor_fraude_perdido FLOAT64,
  latencia_api_p50_ms  FLOAT64   OPTIONS (description = 'Chamada do Dataflow à API, por lote'),
  latencia_api_p95_ms  FLOAT64,
  atraso_p50_s         FLOAT64   OPTIONS (description = 'Da publicação no Pub/Sub até a decisão'),
  atraso_p95_s         FLOAT64,
  calculado_em         TIMESTAMP NOT NULL
)
OPTIONS (description = 'Desempenho diário do modelo em produção, medido com os rótulos que chegam depois');

-- Mesmo layout do fraudTrain na Bronze: as 23 colunas do CSV, todas STRING.
CREATE OR REPLACE EXTERNAL TABLE `${PROJECT_ID}.bronze.holdout_ext` (
  row_id STRING, trans_date_trans_time STRING, cc_num STRING, merchant STRING,
  category STRING, amt STRING, first STRING, last STRING, gender STRING,
  street STRING, city STRING, state STRING, zip STRING, lat STRING, long STRING,
  city_pop STRING, job STRING, dob STRING, trans_num STRING, unix_time STRING,
  merch_lat STRING, merch_long STRING, is_fraud STRING
)
OPTIONS (
  format                = 'CSV',
  uris                  = ['gs://${BUCKET}/holdout/fraudTest.csv'],
  skip_leading_rows     = 1,
  allow_quoted_newlines = TRUE,
  description           = 'fraudTest no Cloud Storage, sem carga: rótulos para a avaliação diária'
);
