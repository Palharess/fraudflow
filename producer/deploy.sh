#!/usr/bin/env bash
# Publica o gerador como Cloud Run Job (fraudflow-gerador).
#
# Cada execução publica por um tempo limitado e grava no GCS a próxima linha do
# fraudTest; a execução seguinte continua dali. O n8n dispara o job (workflow
# 04) com a duração e a taxa da vez.
#
# Uso, da raiz do repositório:
#   bash producer/deploy.sh               mantém o cursor que já existe (ou começa do 0)
#   INICIO=30000 bash producer/deploy.sh  põe o cursor na linha 30000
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

echo "== Conta de serviço do gerador"
gcloud iam service-accounts describe "$CONTA" --project="$PROJECT_ID" >/dev/null 2>&1 ||
  gcloud iam service-accounts create "$JOB" --display-name="FraudFlow gerador" --project="$PROJECT_ID"
# Publicar só no tópico das transações.
tentar gcloud pubsub topics add-iam-policy-binding "$TOPICO" --project="$PROJECT_ID" \
  --member="serviceAccount:${CONTA}" --role=roles/pubsub.publisher --quiet >/dev/null
# No bucket: ler o fraudTest e ler/gravar o cursor, nada além. As condições
# exigem o acesso uniforme no bucket; sem ele, o papel vale para o bucket todo.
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
  echo "  bucket sem acesso uniforme: leitura e gravação valem para o bucket inteiro"
  gcloud storage buckets add-iam-policy-binding "gs://${BUCKET}" --member="serviceAccount:${CONTA}" \
    --role=roles/storage.objectUser --quiet >/dev/null
fi

echo "== Imagem $IMAGEM"
gcloud builds submit . --project="$PROJECT_ID" --tag="$IMAGEM"

echo "== Cloud Run Job"
# Sem novas tentativas: uma execução que falha grava o cursor até onde o Pub/Sub
# confirmou, e a próxima execução (disparada de novo pelo n8n) continua dali.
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
  echo "  posto na linha $INICIO"
elif gcloud storage objects describe "$CURSOR" >/dev/null 2>&1; then
  echo "  mantido: $(gcloud storage cat "$CURSOR")"
else
  echo "  ainda não existe: a primeira execução começa da linha 0"
fi

echo "== Permissão do n8n"
# Disparar o job com outros argumentos (duração e taxa) exige
# run.jobs.runWithOverrides, que o run.invoker não tem; o run.developer tem.
# O papel vale só para este job, não para o projeto.
if gcloud iam service-accounts describe "$CONTA_N8N" --project="$PROJECT_ID" >/dev/null 2>&1; then
  gcloud run jobs add-iam-policy-binding "$JOB" --project="$PROJECT_ID" --region="$REGION" \
    --member="serviceAccount:${CONTA_N8N}" --role=roles/run.developer --quiet >/dev/null
  # Versões anteriores deste script davam run.invoker e run.viewer, já cobertos.
  for papel in roles/run.invoker roles/run.viewer; do
    gcloud run jobs remove-iam-policy-binding "$JOB" --project="$PROJECT_ID" --region="$REGION" \
      --member="serviceAccount:${CONTA_N8N}" --role="$papel" --quiet >/dev/null 2>&1 || true
  done
  echo "  $CONTA_N8N pode disparar $JOB"
else
  echo "  conta do n8n ainda não existe: rode infra/setup_n8n.sh e depois este script de novo"
fi

echo
echo "Pronto. Execução manual de teste (2 minutos):"
echo "  gcloud run jobs execute $JOB --region=$REGION --args=--duracao=120,--taxa=5 --wait"
