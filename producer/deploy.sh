#!/usr/bin/env bash
# Deploys the generator as a Cloud Run Job (fraudflow-gerador).
#
# Each execution publishes for a limited time and saves the next fraudTest row to
# GCS; the following execution continues from there. n8n triggers the job
# (workflow 04) with the duration and rate for that run.
#
# Usage, from the repository root:
#   bash producer/deploy.sh               keeps the existing cursor (or starts from 0)
#   INICIO=30000 bash producer/deploy.sh  sets the cursor to row 30000
set -euo pipefail
cd "$(dirname "$0")"

PROJECT_ID="${PROJECT_ID:-fraudflow-pdm-gps}"
REGION="${REGION:-us-central1}"
BUCKET="${BUCKET:-fraudflow-pdm-gps-data}"
REPOSITORIO="fraudflow"
JOB="fraudflow-gerador"
TOPICO="transactions"
CONTA="${JOB}@${PROJECT_ID}.iam.gserviceaccount.com"
CONTA_N8N="fraudflow-n8n@${PROJECT_ID}.iam.gserviceaccount.com"
CURSOR="gs://${BUCKET}/gerador/cursor.json"
IMAGEM="${REGION}-docker.pkg.dev/${PROJECT_ID}/${REPOSITORIO}/${JOB}:$(date +%Y%m%d-%H%M%S)"

# A newly created account takes a few seconds to be valid in IAM: the first role
# grant is retried until the account is recognized.
tentar() {
  for _ in 1 2 3 4 5 6; do
    "$@" 2>/dev/null && return 0
    echo "  waiting for the service account to be valid in IAM..."
    sleep 10
  done
  "$@"
}

echo "== Generator service account"
gcloud iam service-accounts describe "$CONTA" --project="$PROJECT_ID" >/dev/null 2>&1 ||
  gcloud iam service-accounts create "$JOB" --display-name="FraudFlow gerador" --project="$PROJECT_ID"
# Publish only to the transactions topic.
tentar gcloud pubsub topics add-iam-policy-binding "$TOPICO" --project="$PROJECT_ID" \
  --member="serviceAccount:${CONTA}" --role=roles/pubsub.publisher --quiet >/dev/null
# On the bucket: read fraudTest and read/write the cursor, nothing else. The
# conditions require uniform access on the bucket; without it, the role covers the
# whole bucket.
OBJETOS="projects/_/buckets/${BUCKET}/objects"
if [[ "$(gcloud storage buckets describe "gs://${BUCKET}" --format='value(uniform_bucket_level_access)')" == "True" ]]; then
  gcloud storage buckets add-iam-policy-binding "gs://${BUCKET}" --member="serviceAccount:${CONTA}" \
    --role=roles/storage.objectViewer \
    --condition="expression=resource.name == \"${OBJETOS}/holdout/fraudTest.csv\",title=gerador-le-holdout" \
    --quiet >/dev/null
  gcloud storage buckets add-iam-policy-binding "gs://${BUCKET}" --member="serviceAccount:${CONTA}" \
    --role=roles/storage.objectUser \
    --condition="expression=resource.name.startsWith(\"${OBJETOS}/gerador/\"),title=gerador-cursor" \
    --quiet >/dev/null
else
  echo "  bucket without uniform access: read and write apply to the whole bucket"
  gcloud storage buckets add-iam-policy-binding "gs://${BUCKET}" --member="serviceAccount:${CONTA}" \
    --role=roles/storage.objectUser --quiet >/dev/null
fi

echo "== Image $IMAGEM"
gcloud builds submit . --project="$PROJECT_ID" --tag="$IMAGEM"

echo "== Cloud Run Job"
# No retries: an execution that fails saves the cursor up to what Pub/Sub has
# confirmed, and the next one (triggered again by n8n) continues from there.
gcloud run jobs deploy "$JOB" --project="$PROJECT_ID" --region="$REGION" \
  --image="$IMAGEM" \
  --service-account="$CONTA" \
  --set-env-vars="GERADOR_CURSOR=${CURSOR}" \
  --args="--duracao=600,--taxa=5,--invalidos=10,--intervalo-invalidos=300" \
  --tasks=1 --max-retries=0 --task-timeout=70m \
  --cpu=1 --memory=512Mi

echo "== Cursor"
if [[ -n "${INICIO:-}" ]]; then
  echo "{\"proxima_linha\": ${INICIO}}" | gcloud storage cp - "$CURSOR" --quiet
  echo "  set to row $INICIO"
elif gcloud storage objects describe "$CURSOR" >/dev/null 2>&1; then
  echo "  kept: $(gcloud storage cat "$CURSOR")"
else
  echo "  does not exist yet: the first execution starts from row 0"
fi

echo "== n8n permission"
# Triggering the job with different arguments (duration and rate) requires
# run.jobs.runWithOverrides, which run.invoker lacks and run.developer has. The
# role applies only to this job, not to the project.
if gcloud iam service-accounts describe "$CONTA_N8N" --project="$PROJECT_ID" >/dev/null 2>&1; then
  gcloud run jobs add-iam-policy-binding "$JOB" --project="$PROJECT_ID" --region="$REGION" \
    --member="serviceAccount:${CONTA_N8N}" --role=roles/run.developer --quiet >/dev/null
  # Earlier versions of this script granted run.invoker and run.viewer, now covered.
  for papel in roles/run.invoker roles/run.viewer; do
    gcloud run jobs remove-iam-policy-binding "$JOB" --project="$PROJECT_ID" --region="$REGION" \
      --member="serviceAccount:${CONTA_N8N}" --role="$papel" --quiet >/dev/null 2>&1 || true
  done
  echo "  $CONTA_N8N can trigger $JOB"
else
  echo "  the n8n account does not exist yet: run infra/setup_n8n.sh, then this script again"
fi

echo
echo "Done. Manual test run (2 minutes):"
echo "  gcloud run jobs execute $JOB --region=$REGION --args=--duracao=120,--taxa=5 --wait"
