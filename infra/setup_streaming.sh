#!/usr/bin/env bash
# Sets up the streaming layer. Safe to run more than once: what exists is kept.
#
#   1. Pub/Sub and Dataflow APIs
#   2. transactions topic and transactions-dataflow subscription
#   3. silver.transactions_stream and _errors tables, and the unified view
#   4. Dataflow service account, with only the roles it needs
#
# Usage, from the repository root: bash infra/setup_streaming.sh
set -euo pipefail
cd "$(dirname "$0")/.."

PROJECT_ID="${PROJECT_ID:-fraudflow-pdm-gps}"
REGION="${REGION:-us-central1}"
BUCKET="${BUCKET:-fraudflow-pdm-gps-data}"
TOPICO="transactions"
ASSINATURA="transactions-dataflow"
CONTA="fraudflow-dataflow@${PROJECT_ID}.iam.gserviceaccount.com"

echo "== APIs"
gcloud services enable pubsub.googleapis.com dataflow.googleapis.com --project="$PROJECT_ID"

echo "== Pub/Sub"
gcloud pubsub topics describe "$TOPICO" --project="$PROJECT_ID" >/dev/null 2>&1 ||
  gcloud pubsub topics create "$TOPICO" --project="$PROJECT_ID"
# Unacknowledged messages are kept for one day: if Dataflow is stopped, whatever
# the generator publishes waits for it.
gcloud pubsub subscriptions describe "$ASSINATURA" --project="$PROJECT_ID" >/dev/null 2>&1 ||
  gcloud pubsub subscriptions create "$ASSINATURA" --topic="$TOPICO" \
    --ack-deadline=60 --message-retention-duration=1d --project="$PROJECT_ID"

echo "== BigQuery"
for arquivo in sql/stream/40_tabelas_stream.sql sql/stream/41_vw_transactions_unified.sql; do
  echo "  $arquivo"
  sed "s/\${PROJECT_ID}/${PROJECT_ID}/g" "$arquivo" |
    bq --project_id="$PROJECT_ID" --location="$REGION" query --use_legacy_sql=false --quiet
done

echo "== Dataflow service account"
gcloud iam service-accounts describe "$CONTA" --project="$PROJECT_ID" >/dev/null 2>&1 ||
  gcloud iam service-accounts create fraudflow-dataflow --display-name="FraudFlow Dataflow" \
    --project="$PROJECT_ID"
# Run as a Dataflow worker and write to BigQuery.
for papel in roles/dataflow.worker roles/bigquery.dataEditor; do
  gcloud projects add-iam-policy-binding "$PROJECT_ID" \
    --member="serviceAccount:${CONTA}" --role="$papel" --condition=None --quiet >/dev/null
done
# Read only its own subscription.
for papel in roles/pubsub.subscriber roles/pubsub.viewer; do
  gcloud pubsub subscriptions add-iam-policy-binding "$ASSINATURA" \
    --member="serviceAccount:${CONTA}" --role="$papel" --project="$PROJECT_ID" --quiet >/dev/null
done
# Temporary and staging files of the job, in the project bucket.
gcloud storage buckets add-iam-policy-binding "gs://${BUCKET}" \
  --member="serviceAccount:${CONTA}" --role=roles/storage.objectAdmin --quiet >/dev/null

echo
echo "Done: topic ${TOPICO}, subscription ${ASSINATURA}, tables and view, service account ${CONTA}"
