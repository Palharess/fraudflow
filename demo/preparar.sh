#!/usr/bin/env bash
# Starts the system. Takes 5 to 15 minutes.
#
#   0. n8n VM: started if stopped (the workflows resume by themselves)
#   1. primary API with one instance always on (no cold start)
#   2. health of both APIs and one warm-up request
#   3. Dataflow streaming job: submitted if there is none, then waits until it
#      is running
#
# Afterwards, check everything with: bash demo/conferir.sh
#
# Usage, from the repository root, with the Beam environment active:
#   source ~/venv-beam/bin/activate && bash demo/preparar.sh
#
# To shut everything down later: bash infra/teardown.sh
set -euo pipefail
cd "$(dirname "$0")/.."
source demo/comum.sh

python -c "import apache_beam" 2>/dev/null ||
  { echo "First activate the Beam environment: source ~/venv-beam/bin/activate"; exit 1; }

echo "== 0. n8n VM"
ESTADO_VM=$(gcloud compute instances describe fraudflow-n8n --project="$PROJECT_ID" --zone="$ZONE"   --format='value(status)' 2>/dev/null || true)
if [[ "$ESTADO_VM" == "RUNNING" ]]; then
  echo "  fraudflow-n8n: already running"
else
  gcloud compute instances start fraudflow-n8n --project="$PROJECT_ID" --zone="$ZONE" --quiet >/dev/null
  echo "  fraudflow-n8n: started (n8n comes up by itself in ~1 min, with the workflows published)"
fi

echo "== 1. Primary API: one instance always on"
# Billed while it is on; the teardown sets it back to zero.
gcloud run services update fraudflow-api --project="$PROJECT_ID" --region="$REGION" \
  --min-instances=1 --quiet >/dev/null 2>&1
echo "  fraudflow-api: minimum instances = 1"

echo "== 2. API health and warm-up"
for servico in fraudflow-api fraudflow-api-bq; do
  curl -s -o /dev/null -w "  $servico  /health → %{http_code} em %{time_total}s\n" \
    --max-time 120 "$(url_do_servico "$servico")/health"
done
if python3 demo/testar_api.py >/dev/null; then
  echo "  warm-up request to the primary API: ok"
else
  echo "  WARNING: warm-up failed; run python3 demo/testar_api.py to see the error"
fi

echo "== 3. Dataflow"
JOB=$(job_ativo)
if [[ -n "$JOB" ]]; then
  echo "  there is already an active job: $JOB"
else
  bash streaming/run.sh dataflow
  JOB=$(job_ativo)
fi
esperar_estado "$JOB" JOB_STATE_RUNNING

echo
echo "Next steps (demo/README.md):"
echo "  1. Console → Dataflow → fraudflow-stream: the running job still needs 1 worker."
echo "     No worker in 15 min: MAQUINA=e2-standard-2 bash demo/reiniciar_dataflow.sh"
echo "  2. Open the dashboard and n8n, each in a new Cloud Shell tab:"
echo "     gcloud run services proxy fraudflow-painel --region=$REGION --port=8080"
echo "     gcloud compute ssh fraudflow-n8n --zone=$ZONE --tunnel-through-iap -- -N -L 8081:localhost:5678"
echo "  3. Send traffic through n8n and, 3 minutes later, run the check:"
echo "     bash orquestracao/executar.sh 04"
echo "     bash demo/conferir.sh"
