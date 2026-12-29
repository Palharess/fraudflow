#!/usr/bin/env bash
# Runs an n8n workflow on the VM now, by the number of its file in workflows/, and
# shows the result of each node. Same as opening the workflow in the UI and
# clicking "Execute workflow": it goes through the manual trigger.
#
# Usage, from the repository root:
#   bash orquestracao/executar.sh 04     # triggers the generator
#   bash orquestracao/executar.sh 03     # model evaluation for today
set -euo pipefail
cd "$(dirname "$0")/.."
source orquestracao/comum.sh

NUMERO="${1:?Usage: bash orquestracao/executar.sh NN  (the number of the file in orquestracao/workflows/)}"
ARQUIVO=$(ls orquestracao/workflows/"${NUMERO}"_*.json 2>/dev/null | head -1)
[[ -n "$ARQUIVO" ]] || { echo "No workflow orquestracao/workflows/${NUMERO}_*.json"; exit 1; }
ID=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["id"])' "$ARQUIVO")
echo "== $(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["name"])' "$ARQUIVO")"

# A different port for the task broker: 5679 belongs to the n8n already running.
gcloud compute ssh "$VM" --project="$PROJECT_ID" --zone="$ZONE" --tunnel-through-iap --quiet \
  --command="sudo docker exec -e N8N_RUNNERS_BROKER_PORT=5690 n8n n8n execute --id=$ID --rawOutput" 2>/dev/null |
python3 -c '
import json, sys
texto = sys.stdin.read()
# Before the execution JSON, n8n prints log lines, which may contain braces.
execucao = None
inicio = texto.find("{")
while inicio >= 0 and execucao is None:
    try:
        candidato, _ = json.JSONDecoder().raw_decode(texto[inicio:])
        if isinstance(candidato, dict) and "data" in candidato:
            execucao = candidato
    except ValueError:
        pass
    inicio = texto.find("{", inicio + 1)
if execucao is None:
    sys.exit("n8n did not return the execution result:\n" + texto[-2000:])
resultado = execucao["data"]["resultData"]
for no, rodadas in resultado["runData"].items():
    situacao = rodadas[0]["executionStatus"]
    erro = rodadas[0].get("error") or {}
    detalhe = erro.get("description") or erro.get("message") or ""
    print(f"  {situacao:8} {no}  {detalhe}")
print("Result:", execucao["status"])
sys.exit(0 if execucao["status"] == "success" else 1)
'
