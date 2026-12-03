#!/usr/bin/env bash
# Prepara a demonstração ao vivo. Rodar ~60 minutos antes da apresentação.
#
#   0. VM do n8n: liga, se estiver parada (os workflows voltam a rodar sozinhos)
#   1. API principal com uma instância sempre ligada (sem partida a frio)
#   2. saúde das duas APIs e uma requisição de aquecimento
#   3. job de streaming no Dataflow: sobe, se ainda não existir, e espera ficar
#      em execução
#
# Depois, conferir tudo com: bash demo/conferir.sh
#
# Uso, da raiz do repositório, com o ambiente do Beam ativo:
#   source ~/venv-beam/bin/activate && bash demo/preparar.sh
#
# Depois da apresentação: bash infra/teardown.sh
set -euo pipefail
cd "$(dirname "$0")/.."
source demo/comum.sh

python -c "import apache_beam" 2>/dev/null ||
  { echo "Ative antes o ambiente do Beam: source ~/venv-beam/bin/activate"; exit 1; }

echo "== 0. VM do n8n"
ESTADO_VM=$(gcloud compute instances describe fraudflow-n8n --project="$PROJECT_ID" --zone="$ZONE"   --format='value(status)' 2>/dev/null || true)
if [[ "$ESTADO_VM" == "RUNNING" ]]; then
  echo "  fraudflow-n8n: já ligada"
else
  gcloud compute instances start fraudflow-n8n --project="$PROJECT_ID" --zone="$ZONE" --quiet >/dev/null
  echo "  fraudflow-n8n: ligada (o n8n sobe sozinho em ~1 min, com os workflows publicados)"
fi

echo "== 1. API principal: uma instância sempre ligada"
# Custa enquanto estiver ligada; o teardown volta para zero.
gcloud run services update fraudflow-api --project="$PROJECT_ID" --region="$REGION" \
  --min-instances=1 --quiet >/dev/null 2>&1
echo "  fraudflow-api: instância mínima = 1"

echo "== 2. Saúde e aquecimento das APIs"
for servico in fraudflow-api fraudflow-api-bq; do
  curl -s -o /dev/null -w "  $servico  /health → %{http_code} em %{time_total}s\n" \
    --max-time 120 "$(url_do_servico "$servico")/health"
done
if python3 demo/testar_api.py >/dev/null; then
  echo "  requisição de aquecimento na API principal: ok"
else
  echo "  AVISO: aquecimento falhou; rode python3 demo/testar_api.py e veja o erro"
fi

echo "== 3. Dataflow"
JOB=$(job_ativo)
if [[ -n "$JOB" ]]; then
  echo "  já existe um job ativo: $JOB"
else
  bash streaming/run.sh dataflow
  JOB=$(job_ativo)
fi
esperar_estado "$JOB" JOB_STATE_RUNNING

echo
echo "Próximos passos (demo/README.md):"
echo "  1. Console → Dataflow → fraudflow-stream: o job em execução ainda precisa de 1 worker."
echo "     Sem worker em 15 min: MAQUINA=e2-standard-2 bash demo/reiniciar_dataflow.sh"
echo "  2. Abrir o painel e o n8n, cada um numa aba nova do Cloud Shell:"
echo "     gcloud run services proxy fraudflow-painel --region=$REGION --port=8080"
echo "     gcloud compute ssh fraudflow-n8n --zone=$ZONE --tunnel-through-iap -- -N -L 8081:localhost:5678"
echo "  3. Tráfego de aquecimento pelo n8n e, 3 minutos depois, a conferência:"
echo "     bash orquestracao/executar.sh 04"
echo "     bash demo/conferir.sh"
