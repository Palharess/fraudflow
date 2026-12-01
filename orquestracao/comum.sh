# Variáveis e funções dos scripts de orquestracao/. Carregar com:
#   source orquestracao/comum.sh

PROJECT_ID="${PROJECT_ID:-fraudflow-pdm-gps}"
REGION="${REGION:-us-central1}"
ZONE="${ZONE:-us-central1-a}"
VM="fraudflow-n8n"

# na_vm COMANDO: roda na VM por SSH via IAP (a VM não aceita SSH da internet).
na_vm() {
  gcloud compute ssh "$VM" --project="$PROJECT_ID" --zone="$ZONE" --tunnel-through-iap --quiet \
    --command="$1"
}
