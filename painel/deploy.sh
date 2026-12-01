#!/usr/bin/env bash
# Publica o painel web no Cloud Run (fraudflow-painel).
#
# O serviço é privado (--no-allow-unauthenticated): o botão "Enviar fraude"
# publica no Pub/Sub, então o painel não fica aberto na internet. O acesso é
# pelo proxy do gcloud, que autentica com a sua conta:
#   gcloud run services proxy fraudflow-painel --region=us-central1 --port=8080
# e, no Cloud Shell, Visualização na Web → porta 8080.
#
# Uso, da raiz do repositório: bash painel/deploy.sh
set -euo pipefail
cd "$(dirname "$0")"

PROJECT_ID="${PROJECT_ID:-fraudflow-pdm-gps}"
REGION="${REGION:-us-central1}"
REPOSITORIO="fraudflow"
SERVICO="fraudflow-painel"
TOPICO="transactions"
CONTA="${SERVICO}@${PROJECT_ID}.iam.gserviceaccount.com"
IMAGEM="${REGION}-docker.pkg.dev/${PROJECT_ID}/${REPOSITORIO}/${SERVICO}:$(date +%Y%m%d-%H%M%S)"

# Uma conta recém-criada leva alguns segundos para valer no IAM: a primeira
# concessão de papel é repetida até ela ser reconhecida.
tentar() {
  for _ in 1 2 3 4 5 6; do
    "$@" 2>/dev/null && return 0
    echo "  esperando a conta de serviço valer no IAM..."
    sleep 10
  done
  "$@"
}

echo "== Conta de serviço do painel"
gcloud iam service-accounts describe "$CONTA" --project="$PROJECT_ID" >/dev/null 2>&1 ||
  gcloud iam service-accounts create "$SERVICO" --display-name="FraudFlow painel" --project="$PROJECT_ID"
# Rodar consultas; o acesso aos dados vem por dataset e tabela, no script 54.
tentar gcloud projects add-iam-policy-binding "$PROJECT_ID" \
  --member="serviceAccount:${CONTA}" --role=roles/bigquery.jobUser --condition=None --quiet >/dev/null
# Publicar só no tópico das transações (o botão "Enviar fraude").
gcloud pubsub topics add-iam-policy-binding "$TOPICO" --project="$PROJECT_ID" \
  --member="serviceAccount:${CONTA}" --role=roles/pubsub.publisher --quiet >/dev/null

echo "== BigQuery: leitura"
sed -e "s/\${PROJECT_ID}/${PROJECT_ID}/g" -e "s/\${CONTA_PAINEL}/${CONTA}/g" ../sql/ops/54_permissoes_painel.sql |
  bq --project_id="$PROJECT_ID" --location="$REGION" query --use_legacy_sql=false --quiet ||
  { echo "  ERRO nas permissões do BigQuery (mensagem do bq acima)"; exit 1; }

echo "== Imagem $IMAGEM"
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
echo "Pronto. Para abrir o painel:"
echo "  gcloud run services proxy $SERVICO --region=$REGION --port=8080"
echo "e, no Cloud Shell, Visualização na Web → Visualizar na porta 8080."
