# Variables and functions of the orquestracao/ scripts. Load with:
#   source orquestracao/comum.sh

PROJECT_ID="${PROJECT_ID:-fraudflow-pdm-gps}"
REGION="${REGION:-us-central1}"
ZONE="${ZONE:-us-central1-a}"
VM="fraudflow-n8n"

# na_vm COMMAND: runs on the VM over SSH through IAP (the VM accepts no SSH from the internet).
na_vm() {
  gcloud compute ssh "$VM" --project="$PROJECT_ID" --zone="$ZONE" --tunnel-through-iap --quiet \
    --command="$1"
}
