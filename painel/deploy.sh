#!/usr/bin/env bash
# Deploys the web dashboard to Cloud Run (fraudflow-painel).
#
# The service is private (--no-allow-unauthenticated): the "Send fraud" button
# publishes to Pub/Sub, so the dashboard is not open to the internet. Access is
# through the gcloud proxy, which authenticates with your account:
#   gcloud run services proxy fraudflow-painel --region=us-central1 --port=8080
# and, in Cloud Shell, Web Preview → port 8080.
#
# Usage, from the repository root: bash painel/deploy.sh
set -euo pipefail
cd "$(dirname "$0")"

PROJECT_ID="${PROJECT_ID:-fraudflow-pdm-gps}"
REGION="${REGION:-us-central1}"
REPOSITORIO="fraudflow"
SERVICO="fraudflow-painel"
TOPICO="transactions"
CONTA="${SERVICO}@${PROJECT_ID}.iam.gserviceaccount.com"
IMAGEM="${REGION}-docker.pkg.dev/${PROJECT_ID}/${REPOSITORIO}/${SERVICO}:$(date +%Y%m%d-%H%M%S)"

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

echo "== Dashboard service account"
gcloud iam service-accounts describe "$CONTA" --project="$PROJECT_ID" >/dev/null 2>&1 ||
  gcloud iam service-accounts create "$SERVICO" --display-name="FraudFlow painel" --project="$PROJECT_ID"
# Run queries; data access is granted per dataset and table, in script 54.
tentar gcloud projects add-iam-policy-binding "$PROJECT_ID" \
  --member="serviceAccount:${CONTA}" --role=roles/bigquery.jobUser --condition=None --quiet >/dev/null
# Publish only to the transactions topic (the "Send fraud" button).
gcloud pubsub topics add-iam-policy-binding "$TOPICO" --project="$PROJECT_ID" \
  --member="serviceAccount:${CONTA}" --role=roles/pubsub.publisher --quiet >/dev/null

echo "== BigQuery: read access"
sed -e "s/\${PROJECT_ID}/${PROJECT_ID}/g" -e "s/\${CONTA_PAINEL}/${CONTA}/g" ../sql/ops/54_permissoes_painel.sql |
  bq --project_id="$PROJECT_ID" --location="$REGION" query --use_legacy_sql=false --quiet ||
  { echo "  ERROR in the BigQuery permissions (bq message above)"; exit 1; }

echo "== Image $IMAGEM"
gcloud builds submit . --project="$PROJECT_ID" --tag="$IMAGEM"

echo "== Cloud Run"
API_URL=$(gcloud run services describe fraudflow-api --project="$PROJECT_ID" --region="$REGION" \
  --format='value(status.url)')
gcloud run deploy "$SERVICO" --project="$PROJECT_ID" --region="$REGION" \
  --image="$IMAGEM" \
  --service-account="$CONTA" \
  --no-allow-unauthenticated \
  --set-env-vars="PROJECT_ID=${PROJECT_ID},REGION=${REGION},API_URL=${API_URL}" \
  --cpu=1 --memory=512Mi --concurrency=20 --min-instances=0 --max-instances=2

echo
echo "Done. To open the dashboard:"
echo "  gcloud run services proxy $SERVICO --region=$REGION --port=8080"
echo "and, in Cloud Shell, Web Preview → Preview on port 8080."
