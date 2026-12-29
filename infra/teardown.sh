#!/usr/bin/env bash
# Shuts down what is billed by the hour, from most to least expensive.
#
#   1. generator: running Cloud Run Job executions are cancelled
#   2. Dataflow streaming job (drain: finishes what it has read, then stops)
#   3. Vertex AI endpoint, if there is one
#   4. Cloud Run minimum instances, if any was left on
#   5. n8n VM: stopped (the workflow schedules stop with it)
#
# Does not delete data, tables, topic, images, services, the job or the VM: once
# stopped, none is billed by the hour (a stopped VM only pays for its disk, cents
# a day).
#
# To resume: gcloud compute instances start fraudflow-n8n --zone=us-central1-a
# (n8n comes up by itself with the published workflows) and bash demo/preparar.sh.
#
# Usage: bash infra/teardown.sh
set -euo pipefail

PROJECT_ID="${PROJECT_ID:-fraudflow-pdm-gps}"
REGION="${REGION:-us-central1}"

echo "== Generator (Cloud Run Job)"
# Running = no completion time yet.
ATIVAS=$(gcloud run jobs executions list --job=fraudflow-gerador --project="$PROJECT_ID"   --region="$REGION" --format='csv[no-heading](name,status.completionTime)' 2>/dev/null |
  awk -F, '$2 == "" {print $1}' || true)
if [[ -z "$ATIVAS" ]]; then
  echo "  no execution running"
else
  for execucao in $ATIVAS; do
    # Cancelling sends SIGTERM: the generator confirms what is pending and saves the cursor.
    gcloud run jobs executions cancel "$execucao" --project="$PROJECT_ID" --region="$REGION" --quiet
    echo "  cancelled: $execucao"
  done
fi

echo "== Dataflow"
# Only the job of this project, by the name streaming/run.sh uses.
JOBS=$(gcloud dataflow jobs list --project="$PROJECT_ID" --region="$REGION" \
  --status=active --filter='name=fraudflow-stream' --format='value(id)')
if [[ -z "$JOBS" ]]; then
  echo "  no active job"
else
  for job in $JOBS; do
    gcloud dataflow jobs drain "$job" --project="$PROJECT_ID" --region="$REGION"
    echo "  drain requested: $job. It is only over when the console shows Drained."
  done
fi

echo "== Vertex AI"
ENDPOINTS=$(gcloud ai endpoints list --project="$PROJECT_ID" --region="$REGION" \
  --filter='displayName=fraudflow-endpoint' --format='value(name)' 2>/dev/null || true)
if [[ -z "$ENDPOINTS" ]]; then
  echo "  no endpoint"
else
  for endpoint in $ENDPOINTS; do
    for implantado in $(gcloud ai endpoints describe "$endpoint" --project="$PROJECT_ID" \
        --region="$REGION" --format='value(deployedModels.id)' | tr ';' ' '); do
      gcloud ai endpoints undeploy-model "$endpoint" --deployed-model-id="$implantado" \
        --project="$PROJECT_ID" --region="$REGION" --quiet
    done
    gcloud ai endpoints delete "$endpoint" --project="$PROJECT_ID" --region="$REGION" --quiet
    echo "  deleted: $endpoint"
  done
fi

echo "== Cloud Run"
for servico in fraudflow-api fraudflow-api-bq; do
  # Updates only if there is a minimum instance: every update creates a new revision.
  minimo=$(gcloud run services describe "$servico" --project="$PROJECT_ID" --region="$REGION" \
    --format='value(spec.template.metadata.annotations."autoscaling.knative.dev/minScale")' 2>/dev/null || true)
  if [[ -n "$minimo" && "$minimo" != "0" ]]; then
    gcloud run services update "$servico" --min-instances=0 \
      --project="$PROJECT_ID" --region="$REGION" --quiet >/dev/null 2>&1
    echo "  $servico: minimum instances turned off (was $minimo)"
  else
    echo "  $servico: already without minimum instances"
  fi
done

echo "== n8n VM"
ESTADO=$(gcloud compute instances describe fraudflow-n8n --project="$PROJECT_ID" --zone="${ZONE:-us-central1-a}"   --format='value(status)' 2>/dev/null || true)
if [[ "$ESTADO" == "RUNNING" ]]; then
  gcloud compute instances stop fraudflow-n8n --project="$PROJECT_ID" --zone="${ZONE:-us-central1-a}" --quiet
  echo "  fraudflow-n8n: stopped"
else
  echo "  fraudflow-n8n: ${ESTADO:-does not exist}"
fi

echo
echo "Check the jobs at https://console.cloud.google.com/dataflow/jobs?project=${PROJECT_ID}"
