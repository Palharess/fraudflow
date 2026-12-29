# Functions used by the demo/ scripts. Load with: source demo/comum.sh

PROJECT_ID="${PROJECT_ID:-fraudflow-pdm-gps}"
REGION="${REGION:-us-central1}"
ZONE="${ZONE:-us-central1-a}"

# Id of the active fraudflow-stream job (running, draining or cancelling), or empty.
job_ativo() {
  gcloud dataflow jobs list --project="$PROJECT_ID" --region="$REGION" \
    --status=active --filter='name=fraudflow-stream' --format='value(id)' | head -1
}

estado_do_job() {
  gcloud dataflow jobs describe "$1" --project="$PROJECT_ID" --region="$REGION" \
    --format='value(currentState)'
}

# esperar_estado JOB STATE1 [STATE2...]: waits up to 15 min for the job to reach
# one of the states. Ends with an error if it does not.
esperar_estado() {
  local job="$1"; shift
  local estado=""
  for _ in $(seq 1 45); do
    estado=$(estado_do_job "$job")
    for alvo in "$@"; do
      if [[ "$estado" == "$alvo" ]]; then
        echo "  $job: $estado"
        return 0
      fi
    done
    echo "  $job: $estado, waiting for $*..."
    sleep 20
  done
  echo "  $job did not reach $* in 15 min (last state: $estado)"
  return 1
}

url_do_servico() {
  gcloud run services describe "$1" --project="$PROJECT_ID" --region="$REGION" \
    --format='value(status.url)'
}
