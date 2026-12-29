#!/usr/bin/env bash
# Deploys the API to Cloud Run.
#
#   bash deploy.sh local       service fraudflow-api     model in the container (primary)
#   bash deploy.sh bigquery    service fraudflow-api-bq  ML.PREDICT (fallback)
#
# By default the image is built on Cloud Build. When IMAGEM_LOCAL is set, an
# image already built in Cloud Shell is deployed instead, such as the one that
# passed the parity test:
#   IMAGEM_LOCAL=fraudflow-api:local bash deploy.sh local
#
# The decision thresholds (APROVAR / REVISAR / BLOQUEAR) are required. They come
# from sql/ml/34_limiares_decisao.sql:
#   LIMIAR_REVISAR=0.xx LIMIAR_BLOQUEAR=0.yy bash deploy.sh local
set -euo pipefail
cd "$(dirname "$0")"

BACKEND="${1:-local}"
: "${LIMIAR_REVISAR:?set LIMIAR_REVISAR (result of sql/ml/34_limiares_decisao.sql)}"
: "${LIMIAR_BLOQUEAR:?set LIMIAR_BLOQUEAR (result of sql/ml/34_limiares_decisao.sql)}"
PROJECT_ID="${PROJECT_ID:-fraudflow-pdm-gps}"
REGION="${REGION:-us-central1}"
REPOSITORIO="fraudflow"

case "$BACKEND" in
  local)
    SERVICO="fraudflow-api"
    DOCKERFILE="Dockerfile"
    MEMORIA="2Gi"     # TensorFlow + XGBoost loaded
    [[ -f modelo/model.bst ]] || { echo "Model not found: first run bash scripts/baixar_modelo.sh"; exit 1; }
    ;;
  bigquery)
    SERVICO="fraudflow-api-bq"
    DOCKERFILE="Dockerfile.bigquery"
    MEMORIA="512Mi"
    ;;
  *)
    echo "Usage: bash deploy.sh local|bigquery"; exit 1 ;;
esac

CONTA="${SERVICO}@${PROJECT_ID}.iam.gserviceaccount.com"
IMAGEM="${REGION}-docker.pkg.dev/${PROJECT_ID}/${REPOSITORIO}/${SERVICO}:$(date +%Y%m%d-%H%M%S)"

echo "== APIs"
gcloud services enable run.googleapis.com artifactregistry.googleapis.com \
  cloudbuild.googleapis.com --project="$PROJECT_ID"

echo "== Image repository"
gcloud artifacts repositories describe "$REPOSITORIO" --location="$REGION" \
  --project="$PROJECT_ID" >/dev/null 2>&1 ||
  gcloud artifacts repositories create "$REPOSITORIO" --repository-format=docker \
    --location="$REGION" --project="$PROJECT_ID"

echo "== Service account"
gcloud iam service-accounts describe "$CONTA" --project="$PROJECT_ID" >/dev/null 2>&1 ||
  gcloud iam service-accounts create "$SERVICO" --display-name="FraudFlow ${SERVICO}" \
    --project="$PROJECT_ID"
# Only the fallback accesses GCP: it runs queries and reads the model in
# BigQuery. The primary gets no role at all, because the model is in the image.
if [[ "$BACKEND" == "bigquery" ]]; then
  for papel in roles/bigquery.jobUser roles/bigquery.dataViewer; do
    gcloud projects add-iam-policy-binding "$PROJECT_ID" \
      --member="serviceAccount:${CONTA}" --role="$papel" --condition=None --quiet >/dev/null
  done
fi

echo "== Image $IMAGEM"
if [[ -n "${IMAGEM_LOCAL:-}" ]]; then
  gcloud auth configure-docker "${REGION}-docker.pkg.dev" --quiet
  docker tag "$IMAGEM_LOCAL" "$IMAGEM"
  docker push "$IMAGEM"
else
  gcloud builds submit . --project="$PROJECT_ID" --config=cloudbuild.yaml \
    --substitutions="_DOCKERFILE=${DOCKERFILE},_IMAGEM=${IMAGEM}"
fi

echo "== Cloud Run"
# No minimum instance: idle costs nothing. For a live demo, setting
# --min-instances=1 avoids a slow first call.
gcloud run deploy "$SERVICO" \
  --project="$PROJECT_ID" --region="$REGION" \
  --image="$IMAGEM" \
  --service-account="$CONTA" \
  --set-env-vars="BACKEND=${BACKEND},PROJECT_ID=${PROJECT_ID},LIMIAR_REVISAR=${LIMIAR_REVISAR},LIMIAR_BLOQUEAR=${LIMIAR_BLOQUEAR}" \
  --memory="$MEMORIA" --cpu=1 --cpu-boost \
  --concurrency=8 --min-instances=0 --max-instances=2 \
  --allow-unauthenticated

URL=$(gcloud run services describe "$SERVICO" --project="$PROJECT_ID" \
  --region="$REGION" --format='value(status.url)')
echo
echo "URL: $URL"
curl -s "$URL/health"; echo
