#!/usr/bin/env bash
# Prepara a orquestração: a VM do n8n e o que ela usa no BigQuery. Pode rodar
# mais de uma vez: o que já existe é mantido, e a VM recebe a configuração nova.
#
#   1. APIs do Compute Engine e do IAP
#   2. conta de serviço do n8n, só com os papéis necessários
#   3. BigQuery: dataset ops, views da Gold do tempo real, rotinas e permissões
#   4. firewall: SSH só pelo IAP
#   5. VM e2-small com Container-Optimized OS, rodando o n8n em Docker
#
# O n8n pega o token de acesso da conta de serviço da VM, pelo servidor de
# metadados: nenhuma chave de conta de serviço é criada.
#
# Uso, da raiz do repositório:
#   EMAIL_REMETENTE=conta@gmail.com EMAIL_DESTINO=a@x.com,b@y.com bash infra/setup_n8n.sh
# EMAIL_REMETENTE é a conta Gmail que envia; EMAIL_DESTINO, quem recebe
# (padrão: a própria conta).
set -euo pipefail
cd "$(dirname "$0")/.."
source orquestracao/comum.sh

BUCKET="${BUCKET:-fraudflow-pdm-gps-data}"
N8N_IMAGEM="${N8N_IMAGEM:-docker.n8n.io/n8nio/n8n:3.4.1}"
CONTA="fraudflow-n8n@${PROJECT_ID}.iam.gserviceaccount.com"
: "${EMAIL_REMETENTE:?Informe a conta Gmail que envia: EMAIL_REMETENTE=conta@gmail.com bash infra/setup_n8n.sh}"
EMAIL_DESTINO="${EMAIL_DESTINO:-$EMAIL_REMETENTE}"

echo "== APIs"
gcloud services enable compute.googleapis.com iap.googleapis.com --project="$PROJECT_ID"

echo "== Conta de serviço do n8n"
gcloud iam service-accounts describe "$CONTA" --project="$PROJECT_ID" >/dev/null 2>&1 ||
  gcloud iam service-accounts create fraudflow-n8n --display-name="FraudFlow n8n" --project="$PROJECT_ID"
# Rodar consultas e ver os jobs do Dataflow. O acesso aos dados vem por
# dataset, no script 53.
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
    { echo "  ERRO em $arquivo (mensagem do bq acima)"; exit 1; }
done

echo "== Rótulos do holdout"
# Só o par (trans_num, is_fraud) do fraudTest, lido aqui no Cloud Shell e
# carregado de uma vez em bronze.rotulos_holdout. Pula se já estiver completo.
ROTULOS_ESPERADOS=555719
contar_rotulos() {
  bq --project_id="$PROJECT_ID" --location="$REGION" query --use_legacy_sql=false --quiet --format=csv \
    "SELECT COUNT(*) FROM \`${PROJECT_ID}.bronze.rotulos_holdout\`" | tail -1
}
if [[ "$(contar_rotulos)" == "$ROTULOS_ESPERADOS" ]]; then
  echo "  já carregados"
else
  ROTULOS=$(mktemp)
  gcloud storage cat "gs://${BUCKET}/holdout/fraudTest.csv" | python3 -c '
import csv, sys
saida = csv.writer(sys.stdout)
for linha in csv.DictReader(sys.stdin):
    saida.writerow((linha["trans_num"], linha["is_fraud"]))' > "$ROTULOS"
  # Esvazia e carrega, em vez de --replace: mantém o esquema e o NOT NULL.
  bq --project_id="$PROJECT_ID" --location="$REGION" query --use_legacy_sql=false --quiet \
    "TRUNCATE TABLE \`${PROJECT_ID}.bronze.rotulos_holdout\`"
  bq --project_id="$PROJECT_ID" --location="$REGION" load --source_format=CSV \
    "${PROJECT_ID}:bronze.rotulos_holdout" "$ROTULOS"
  rm -f "$ROTULOS"
  echo "  carregados: $(contar_rotulos) de $ROTULOS_ESPERADOS"
fi

echo "== Firewall"
# 35.235.240.0/20 é a faixa de onde o IAP abre os túneis. Nenhuma outra porta
# fica aberta: o n8n escuta só dentro da VM.
gcloud compute firewall-rules describe fraudflow-n8n-iap-ssh --project="$PROJECT_ID" >/dev/null 2>&1 ||
  gcloud compute firewall-rules create fraudflow-n8n-iap-ssh --project="$PROJECT_ID" --network=default \
    --direction=INGRESS --allow=tcp:22 --source-ranges=35.235.240.0/20 --target-tags=fraudflow-n8n

echo "== VM"
url() { gcloud run services describe "$1" --project="$PROJECT_ID" --region="$REGION" --format='value(status.url)'; }
# ^|^ troca o separador da lista: EMAIL_DESTINO pode ter vírgulas.
METADADOS="^|^n8n-imagem=${N8N_IMAGEM}|fraudflow-projeto=${PROJECT_ID}|fraudflow-regiao=${REGION}"
METADADOS+="|fraudflow-api-url=$(url fraudflow-api)|fraudflow-api-bq-url=$(url fraudflow-api-bq)"
METADADOS+="|fraudflow-email-remetente=${EMAIL_REMETENTE}|fraudflow-email-destino=${EMAIL_DESTINO}"

if gcloud compute instances describe "$VM" --project="$PROJECT_ID" --zone="$ZONE" >/dev/null 2>&1; then
  gcloud compute instances add-metadata "$VM" --project="$PROJECT_ID" --zone="$ZONE" \
    --metadata="$METADADOS" --metadata-from-file=startup-script=orquestracao/vm/startup.sh
  echo "  VM já existia: configuração atualizada, recriando o contêiner do n8n"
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

echo "== Esperando o n8n responder (o primeiro boot baixa a imagem)"
for _ in $(seq 1 30); do
  if na_vm "curl -sf localhost:5678/healthz" 2>/dev/null; then
    echo
    echo "Pronto. Próximos passos em orquestracao/README.md:"
    echo "  bash orquestracao/credencial_gmail.sh"
    echo "  bash orquestracao/importar.sh"
    exit 0
  fi
  sleep 20
done
echo "O n8n não respondeu em 10 min. Veja o log: gcloud compute instances get-serial-port-output $VM --zone=$ZONE"
exit 1
