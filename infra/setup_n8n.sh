#!/usr/bin/env bash
# Sets up the orchestration: the n8n VM and what it uses in BigQuery. Safe to run
# more than once: what exists is kept, and the VM gets the new configuration.
#
#   1. Compute Engine and IAP APIs
#   2. n8n service account, with only the roles it needs
#   3. BigQuery: ops dataset, real-time Gold views, routines and permissions
#   4. firewall: SSH only through IAP
#   5. e2-small VM with Container-Optimized OS, running n8n in Docker
#
# n8n gets the access token of the VM service account from the metadata server:
# no service account key is ever created.
#
# Usage, from the repository root:
#   EMAIL_REMETENTE=conta@gmail.com EMAIL_DESTINO=a@x.com,b@y.com bash infra/setup_n8n.sh
# EMAIL_REMETENTE is the Gmail account that sends; EMAIL_DESTINO, who receives
# (default: the same account).
set -euo pipefail
cd "$(dirname "$0")/.."
source orquestracao/comum.sh

BUCKET="${BUCKET:-fraudflow-pdm-gps-data}"
N8N_IMAGEM="${N8N_IMAGEM:-docker.n8n.io/n8nio/n8n:3.4.1}"
CONTA="fraudflow-n8n@${PROJECT_ID}.iam.gserviceaccount.com"
: "${EMAIL_REMETENTE:?Set the Gmail account that sends the emails: EMAIL_REMETENTE=conta@gmail.com bash infra/setup_n8n.sh}"
EMAIL_DESTINO="${EMAIL_DESTINO:-$EMAIL_REMETENTE}"

echo "== APIs"
gcloud services enable compute.googleapis.com iap.googleapis.com --project="$PROJECT_ID"

echo "== n8n service account"
gcloud iam service-accounts describe "$CONTA" --project="$PROJECT_ID" >/dev/null 2>&1 ||
  gcloud iam service-accounts create fraudflow-n8n --display-name="FraudFlow n8n" --project="$PROJECT_ID"
# Run queries and view Dataflow jobs. Data access is granted per dataset, in
# script 53.
for papel in roles/bigquery.jobUser roles/dataflow.viewer; do
  gcloud projects add-iam-policy-binding "$PROJECT_ID" \
    --member="serviceAccount:${CONTA}" --role="$papel" --condition=None --quiet >/dev/null
done

echo "== BigQuery"
for arquivo in sql/ops/50_ops_tabelas.sql sql/ops/51_gold_stream.sql sql/ops/52_ops_rotinas.sql \
               sql/ops/53_permissoes_n8n.sql; do
  echo "  $arquivo"
  sed -e "s/\${PROJECT_ID}/${PROJECT_ID}/g" -e "s/\${BUCKET}/${BUCKET}/g" -e "s/\${CONTA_N8N}/${CONTA}/g" "$arquivo" |
    bq --project_id="$PROJECT_ID" --location="$REGION" query --use_legacy_sql=false --quiet ||
    { echo "  ERROR in $arquivo (bq message above)"; exit 1; }
done

echo "== Holdout labels"
# Only the (trans_num, is_fraud) pair of fraudTest, read here in Cloud Shell and
# loaded at once into bronze.rotulos_holdout. Skipped if already complete.
ROTULOS_ESPERADOS=555719
contar_rotulos() {
  bq --project_id="$PROJECT_ID" --location="$REGION" query --use_legacy_sql=false --quiet --format=csv \
    "SELECT COUNT(*) FROM \`${PROJECT_ID}.bronze.rotulos_holdout\`" | tail -1
}
if [[ "$(contar_rotulos)" == "$ROTULOS_ESPERADOS" ]]; then
  echo "  already loaded"
else
  ROTULOS=$(mktemp)
  gcloud storage cat "gs://${BUCKET}/holdout/fraudTest.csv" | python3 -c '
import csv, sys
saida = csv.writer(sys.stdout)
for linha in csv.DictReader(sys.stdin):
    saida.writerow((linha["trans_num"], linha["is_fraud"]))' > "$ROTULOS"
  # Truncate and load instead of --replace: keeps the schema and the NOT NULL.
  bq --project_id="$PROJECT_ID" --location="$REGION" query --use_legacy_sql=false --quiet \
    "TRUNCATE TABLE \`${PROJECT_ID}.bronze.rotulos_holdout\`"
  bq --project_id="$PROJECT_ID" --location="$REGION" load --source_format=CSV \
    "${PROJECT_ID}:bronze.rotulos_holdout" "$ROTULOS"
  rm -f "$ROTULOS"
  echo "  loaded: $(contar_rotulos) of $ROTULOS_ESPERADOS"
fi

echo "== Firewall"
# 35.235.240.0/20 is the range IAP opens tunnels from. No other port is open:
# n8n only listens inside the VM.
gcloud compute firewall-rules describe fraudflow-n8n-iap-ssh --project="$PROJECT_ID" >/dev/null 2>&1 ||
  gcloud compute firewall-rules create fraudflow-n8n-iap-ssh --project="$PROJECT_ID" --network=default \
    --direction=INGRESS --allow=tcp:22 --source-ranges=35.235.240.0/20 --target-tags=fraudflow-n8n

echo "== VM"
url() { gcloud run services describe "$1" --project="$PROJECT_ID" --region="$REGION" --format='value(status.url)'; }
# ^|^ changes the list separator: EMAIL_DESTINO may contain commas.
METADADOS="^|^n8n-imagem=${N8N_IMAGEM}|fraudflow-projeto=${PROJECT_ID}|fraudflow-regiao=${REGION}"
METADADOS+="|fraudflow-api-url=$(url fraudflow-api)|fraudflow-api-bq-url=$(url fraudflow-api-bq)"
METADADOS+="|fraudflow-email-remetente=${EMAIL_REMETENTE}|fraudflow-email-destino=${EMAIL_DESTINO}"

if gcloud compute instances describe "$VM" --project="$PROJECT_ID" --zone="$ZONE" >/dev/null 2>&1; then
  gcloud compute instances add-metadata "$VM" --project="$PROJECT_ID" --zone="$ZONE" \
    --metadata="$METADADOS" --metadata-from-file=startup-script=orquestracao/vm/startup.sh
  echo "  the VM already existed: configuration updated, recreating the n8n container"
  na_vm "sudo google_metadata_script_runner startup"
else
  gcloud compute instances create "$VM" --project="$PROJECT_ID" --zone="$ZONE" \
    --machine-type=e2-small \
    --image-family=cos-stable --image-project=cos-cloud \
    --boot-disk-size=20GB --boot-disk-type=pd-balanced \
    --service-account="$CONTA" --scopes=cloud-platform \
    --tags=fraudflow-n8n \
    --shielded-secure-boot --shielded-vtpm --shielded-integrity-monitoring \
    --metadata="$METADADOS" --metadata-from-file=startup-script=orquestracao/vm/startup.sh
fi

echo "== Waiting for n8n to answer (the first boot downloads the image)"
for _ in $(seq 1 30); do
  if na_vm "curl -sf localhost:5678/healthz" 2>/dev/null; then
    echo
    echo "Done. Next steps in orquestracao/README.md:"
    echo "  bash orquestracao/credencial_gmail.sh"
    echo "  bash orquestracao/importar.sh"
    exit 0
  fi
  sleep 20
done
echo "n8n did not answer in 10 min. See the log: gcloud compute instances get-serial-port-output $VM --zone=$ZONE"
exit 1
