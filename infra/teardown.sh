#!/usr/bin/env bash
# Desliga o que cobra por hora, do mais caro para o mais barato.
#
#   1. gerador: execuções do Cloud Run Job em andamento são canceladas
#   2. job de streaming no Dataflow (drain: termina o que já leu e para)
#   3. endpoint do Vertex AI, se existir
#   4. instância mínima do Cloud Run, se alguém deixou ligada
#   5. VM do n8n: parada (com ela param os agendamentos dos workflows)
#
# Não apaga dados, tabelas, tópico, imagens, serviços, o job nem a VM: parados,
# eles não cobram por hora (a VM parada só cobra o disco, centavos por dia).
#
# Para voltar: gcloud compute instances start fraudflow-n8n --zone=us-central1-a
# (o n8n sobe sozinho com os workflows publicados) e bash demo/preparar.sh.
#
# Uso: bash infra/teardown.sh
set -euo pipefail

PROJECT_ID="${PROJECT_ID:-fraudflow-pdm-gps}"
REGION="${REGION:-us-central1}"

echo "== Gerador (Cloud Run Job)"
# Em andamento = ainda sem horário de término.
ATIVAS=$(gcloud run jobs executions list --job=fraudflow-gerador --project="$PROJECT_ID"   --region="$REGION" --format='csv[no-heading](name,status.completionTime)' 2>/dev/null |
  awk -F, '$2 == "" {print $1}' || true)
if [[ -z "$ATIVAS" ]]; then
  echo "  nenhuma execução em andamento"
else
  for execucao in $ATIVAS; do
    # Cancelar manda SIGTERM: o gerador confirma o pendente e grava o cursor.
    gcloud run jobs executions cancel "$execucao" --project="$PROJECT_ID" --region="$REGION" --quiet
    echo "  cancelada: $execucao"
  done
fi

echo "== Dataflow"
# Só o job deste projeto, pelo nome que o streaming/run.sh usa.
JOBS=$(gcloud dataflow jobs list --project="$PROJECT_ID" --region="$REGION" \
  --status=active --filter='name=fraudflow-stream' --format='value(id)')
if [[ -z "$JOBS" ]]; then
  echo "  nenhum job ativo"
else
  for job in $JOBS; do
    gcloud dataflow jobs drain "$job" --project="$PROJECT_ID" --region="$REGION"
    echo "  drain pedido: $job. Ele só terminou quando o console mostrar Drained (\"Reduzido\")."
  done
fi

echo "== Vertex AI"
ENDPOINTS=$(gcloud ai endpoints list --project="$PROJECT_ID" --region="$REGION" \
  --filter='displayName=fraudflow-endpoint' --format='value(name)' 2>/dev/null || true)
if [[ -z "$ENDPOINTS" ]]; then
  echo "  nenhum endpoint"
else
  for endpoint in $ENDPOINTS; do
    for implantado in $(gcloud ai endpoints describe "$endpoint" --project="$PROJECT_ID" \
        --region="$REGION" --format='value(deployedModels.id)' | tr ';' ' '); do
      gcloud ai endpoints undeploy-model "$endpoint" --deployed-model-id="$implantado" \
        --project="$PROJECT_ID" --region="$REGION" --quiet
    done
    gcloud ai endpoints delete "$endpoint" --project="$PROJECT_ID" --region="$REGION" --quiet
    echo "  apagado: $endpoint"
  done
fi

echo "== Cloud Run"
for servico in fraudflow-api fraudflow-api-bq; do
  # Só atualiza se houver instância mínima: cada update cria uma revisão nova.
  minimo=$(gcloud run services describe "$servico" --project="$PROJECT_ID" --region="$REGION" \
    --format='value(spec.template.metadata.annotations."autoscaling.knative.dev/minScale")' 2>/dev/null || true)
  if [[ -n "$minimo" && "$minimo" != "0" ]]; then
    gcloud run services update "$servico" --min-instances=0 \
      --project="$PROJECT_ID" --region="$REGION" --quiet >/dev/null 2>&1
    echo "  $servico: instância mínima desligada (era $minimo)"
  else
    echo "  $servico: já sem instância mínima"
  fi
done

echo "== VM do n8n"
ESTADO=$(gcloud compute instances describe fraudflow-n8n --project="$PROJECT_ID" --zone="${ZONE:-us-central1-a}"   --format='value(status)' 2>/dev/null || true)
if [[ "$ESTADO" == "RUNNING" ]]; then
  gcloud compute instances stop fraudflow-n8n --project="$PROJECT_ID" --zone="${ZONE:-us-central1-a}" --quiet
  echo "  fraudflow-n8n: parada"
else
  echo "  fraudflow-n8n: ${ESTADO:-não existe}"
fi

echo
echo "Confira os jobs em https://console.cloud.google.com/dataflow/jobs?project=${PROJECT_ID}"
