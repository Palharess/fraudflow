#!/usr/bin/env bash
# Runs the streaming pipeline.
#
#   bash run.sh local      DirectRunner in Cloud Shell, for testing (Ctrl+C to stop)
#   bash run.sh dataflow   submits to Dataflow; the job keeps running after the terminal closes
#
# Requires: bash infra/setup_streaming.sh (topic, subscription, tables, service account).
# To stop the Dataflow job: bash infra/teardown.sh
set -euo pipefail
cd "$(dirname "$0")"

MODO="${1:-dataflow}"
PROJECT_ID="${PROJECT_ID:-fraudflow-pdm-gps}"
REGION="${REGION:-us-central1}"
BUCKET="${BUCKET:-gs://fraudflow-pdm-gps-data}"
MAQUINA="${MAQUINA:-n1-standard-2}"
# The API the pipeline calls to score each batch of transactions.
API_URL="${API_URL:-https://fraudflow-api-189235868606.us-central1.run.app}"

COMUNS=(
  --subscription="projects/${PROJECT_ID}/subscriptions/transactions-dataflow"
  --tabela="${PROJECT_ID}:silver.transactions_stream"
  --tabela_erros="${PROJECT_ID}:silver.transactions_stream_errors"
  --api_url="$API_URL"
  --project="$PROJECT_ID"
)

case "$MODO" in
  local)
    # The classic DirectRunner executor: it is the one that implements streaming
    # reads from Pub/Sub. Without the explicit name, the DirectRunner may try
    # another executor first.
    python pipeline.py "${COMUNS[@]}" --runner=BundleBasedDirectRunner
    ;;
  dataflow)
    # One fixed worker: it handles the expected volume and keeps the cost
    # predictable. The fixed name prevents two identical jobs from running at once.
    python pipeline.py "${COMUNS[@]}" \
      --runner=DataflowRunner \
      --region="$REGION" \
      --job_name=fraudflow-stream \
      --service_account_email="fraudflow-dataflow@${PROJECT_ID}.iam.gserviceaccount.com" \
      --temp_location="${BUCKET}/dataflow/temp" \
      --staging_location="${BUCKET}/dataflow/staging" \
      --setup_file=./setup.py \
      --enable_streaming_engine \
      --worker_machine_type="$MAQUINA" \
      --num_workers=1 --max_num_workers=1 \
      --no_wait_until_finish
    # Without --no_wait_until_finish, "with beam.Pipeline" waits for the job to
    # finish, and a streaming job never does: the terminal would hang here.
    echo
    echo "Job submitted. Follow it at: https://console.cloud.google.com/dataflow/jobs?project=${PROJECT_ID}"
    ;;
  *)
    echo "Usage: bash run.sh local|dataflow"; exit 1 ;;
esac
