#!/usr/bin/env bash
# Plan B: the job could not get a worker. Cancels the current job, waits until it
# is really over and submits another one, with a different machine type.
#
#   MAQUINA=e2-standard-2 bash demo/reiniciar_dataflow.sh
#
# Cancel rather than drain: a job without a worker has nothing to drain, and
# draining can take long. Messages it did not acknowledge stay in the
# subscription and are read by the new job.
set -euo pipefail
cd "$(dirname "$0")/.."
source demo/comum.sh

python -c "import apache_beam" 2>/dev/null ||
  { echo "First activate the Beam environment: source ~/venv-beam/bin/activate"; exit 1; }

JOB=$(job_ativo)
if [[ -n "$JOB" ]]; then
  echo "== Cancelling $JOB"
  gcloud dataflow jobs cancel "$JOB" --project="$PROJECT_ID" --region="$REGION"
  # The new job can only take the same name once the previous one is over.
  esperar_estado "$JOB" JOB_STATE_CANCELLED JOB_STATE_DRAINED JOB_STATE_FAILED JOB_STATE_DONE
fi

echo "== New job with ${MAQUINA:-n1-standard-2}"
bash streaming/run.sh dataflow
esperar_estado "$(job_ativo)" JOB_STATE_RUNNING
echo "Check the worker in the console, then: bash demo/conferir.sh"
