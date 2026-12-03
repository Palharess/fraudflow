#!/usr/bin/env bash
# Confere, de ponta a ponta, se o streaming está processando agora:
#   gerador (Cloud Run Job) publicando → job do Dataflow em execução →
#   linhas novas no BigQuery, pontuadas pela API → n8n ligado.
#
# Uso, da raiz do repositório: bash demo/conferir.sh
set -uo pipefail
cd "$(dirname "$0")/.."
source demo/comum.sh

echo "== Gerador (Cloud Run Job fraudflow-gerador)"
# Última execução: sem horário de término, ainda está publicando.
gcloud run jobs executions list --job=fraudflow-gerador --project="$PROJECT_ID" --region="$REGION"   --limit=1 --format='csv[no-heading](name,status.completionTime)' 2>/dev/null |
  awk -F, '{print "  " $1 ": " ($2 == "" ? "RODANDO" : "terminou")}'
echo "  cursor: $(gcloud storage cat gs://fraudflow-pdm-gps-data/gerador/cursor.json 2>/dev/null)"

echo "== Dataflow"
JOB=$(job_ativo)
if [[ -n "$JOB" ]]; then
  echo "  $JOB: $(estado_do_job "$JOB")"
else
  echo "  nenhum job ativo"
fi

echo "== BigQuery: chegadas nos últimos 5 minutos"
bq --project_id="$PROJECT_ID" --location="$REGION" query --use_legacy_sql=false --quiet --format=pretty "
  SELECT
    (SELECT COUNT(*) FROM \`${PROJECT_ID}.silver.transactions_stream\`
     WHERE processed_at >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 5 MINUTE)) AS validas_5min,
    (SELECT COUNT(*) FROM \`${PROJECT_ID}.silver.transactions_stream_errors\`
     WHERE processed_at >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 5 MINUTE)) AS erros_5min,
    (SELECT MAX(processed_at) FROM \`${PROJECT_ID}.silver.transactions_stream\`) AS ultima_chegada"

echo "== BigQuery: pontuação pela API nos últimos 5 minutos"
# Linha sem decisão = a API não pontuou; o motivo está na tabela de erros.
bq --project_id="$PROJECT_ID" --location="$REGION" query --use_legacy_sql=false --quiet --format=pretty "
  SELECT
    IFNULL(decisao, 'SEM SCORE')            AS decisao,
    COUNT(*)                                AS transacoes,
    ROUND(AVG(fraud_score), 4)              AS score_medio,
    ROUND(APPROX_QUANTILES(latencia_api_ms, 100)[OFFSET(50)], 0) AS latencia_lote_p50_ms,
    ROUND(APPROX_QUANTILES(latencia_api_ms, 100)[OFFSET(95)], 0) AS latencia_lote_p95_ms
  FROM \`${PROJECT_ID}.silver.transactions_stream\`
  WHERE processed_at >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 5 MINUTE)
  GROUP BY decisao
  ORDER BY transacoes DESC"

echo "== VM do n8n"
echo "  fraudflow-n8n: $(gcloud compute instances describe fraudflow-n8n --project="$PROJECT_ID" --zone="$ZONE"   --format='value(status)' 2>/dev/null)   (execuções: bash orquestracao/execucoes.sh)"

echo "== API principal"
curl -s -o /dev/null -w "  /health → %{http_code} em %{time_total}s\n" --max-time 120 \
  "$(url_do_servico fraudflow-api)/health"
