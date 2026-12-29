#!/usr/bin/env bash
# Checks, end to end, whether the stream is being processed right now:
#   generator (Cloud Run Job) publishing → Dataflow job running →
#   new rows in BigQuery, scored by the API → n8n up.
#
# Usage, from the repository root: bash demo/conferir.sh
set -uo pipefail
cd "$(dirname "$0")/.."
source demo/comum.sh

echo "== Generator (Cloud Run Job fraudflow-gerador)"
# Latest execution: with no completion time, it is still publishing.
gcloud run jobs executions list --job=fraudflow-gerador --project="$PROJECT_ID" --region="$REGION"   --limit=1 --format='csv[no-heading](name,status.completionTime)' 2>/dev/null |
  awk -F, '{print "  " $1 ": " ($2 == "" ? "RUNNING" : "finished")}'
echo "  cursor: $(gcloud storage cat gs://fraudflow-pdm-gps-data/gerador/cursor.json 2>/dev/null)"

echo "== Dataflow"
JOB=$(job_ativo)
if [[ -n "$JOB" ]]; then
  echo "  $JOB: $(estado_do_job "$JOB")"
else
  echo "  no active job"
fi

echo "== BigQuery: arrivals in the last 5 minutes"
bq --project_id="$PROJECT_ID" --location="$REGION" query --use_legacy_sql=false --quiet --format=pretty "
  SELECT
    (SELECT COUNT(*) FROM \`${PROJECT_ID}.silver.transactions_stream\`
     WHERE processed_at >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 5 MINUTE)) AS validas_5min,
    (SELECT COUNT(*) FROM \`${PROJECT_ID}.silver.transactions_stream_errors\`
     WHERE processed_at >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 5 MINUTE)) AS erros_5min,
    (SELECT MAX(processed_at) FROM \`${PROJECT_ID}.silver.transactions_stream\`) AS ultima_chegada"

echo "== BigQuery: scoring by the API in the last 5 minutes"
# Row without a decision = the API did not score it; the reason is in the error table.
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

echo "== n8n VM"
echo "  fraudflow-n8n: $(gcloud compute instances describe fraudflow-n8n --project="$PROJECT_ID" --zone="$ZONE"   --format='value(status)' 2>/dev/null)   (executions: bash orquestracao/execucoes.sh)"

echo "== Primary API"
curl -s -o /dev/null -w "  /health → %{http_code} em %{time_total}s\n" --max-time 120 \
  "$(url_do_servico fraudflow-api)/health"
