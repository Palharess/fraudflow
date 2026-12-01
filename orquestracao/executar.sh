#!/usr/bin/env bash
# Executa agora um workflow do n8n da VM, pelo número do arquivo em workflows/,
# e mostra o resultado de cada nó. É o mesmo que abrir o workflow na interface
# e clicar em "Execute workflow": o caminho segue pelo gatilho manual.
#
# Uso, da raiz do repositório:
#   bash orquestracao/executar.sh 04     # dispara o gerador
#   bash orquestracao/executar.sh 03     # avaliação do modelo no dia de hoje
set -euo pipefail
cd "$(dirname "$0")/.."
source orquestracao/comum.sh

NUMERO="${1:?Uso: bash orquestracao/executar.sh NN  (o número do arquivo em orquestracao/workflows/)}"
ARQUIVO=$(ls orquestracao/workflows/"${NUMERO}"_*.json 2>/dev/null | head -1)
[[ -n "$ARQUIVO" ]] || { echo "Nenhum workflow orquestracao/workflows/${NUMERO}_*.json"; exit 1; }
ID=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["id"])' "$ARQUIVO")
echo "== $(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["name"])' "$ARQUIVO")"

# Outra porta para o broker de tarefas: a 5679 é do n8n que já está rodando.
gcloud compute ssh "$VM" --project="$PROJECT_ID" --zone="$ZONE" --tunnel-through-iap --quiet \
  --command="sudo docker exec -e N8N_RUNNERS_BROKER_PORT=5690 n8n n8n execute --id=$ID --rawOutput" 2>/dev/null |
python3 -c '
import json, sys
texto = sys.stdin.read()
# Antes do JSON da execução o n8n imprime linhas de log, que podem ter chaves.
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
    sys.exit("O n8n não devolveu o resultado da execução:\n" + texto[-2000:])
resultado = execucao["data"]["resultData"]
for no, rodadas in resultado["runData"].items():
    situacao = rodadas[0]["executionStatus"]
    erro = rodadas[0].get("error") or {}
    detalhe = erro.get("description") or erro.get("message") or ""
    print(f"  {situacao:8} {no}  {detalhe}")
print("Resultado:", execucao["status"])
sys.exit(0 if execucao["status"] == "success" else 1)
'
