#!/usr/bin/env bash
# Leva os workflows do repositório para o n8n da VM e publica todos.
#
# Os ids ficam nos JSON, então importar de novo atualiza o mesmo workflow em
# vez de criar uma cópia. Rodar depois de credencial_gmail.sh: sem a credencial,
# os nós de e-mail não têm com o que enviar.
#
# Uso, da raiz do repositório: bash orquestracao/importar.sh
set -euo pipefail
cd "$(dirname "$0")/.."
source orquestracao/comum.sh

IDS=$(python3 -c '
import glob, json
print(" ".join(json.load(open(f))["id"] for f in sorted(glob.glob("orquestracao/workflows/*.json"))))')

echo "== Enviando $(ls orquestracao/workflows/*.json | wc -l) workflows"
tar -C orquestracao/workflows -cf - . |
  gcloud compute ssh "$VM" --project="$PROJECT_ID" --zone="$ZONE" --tunnel-through-iap --quiet \
    --command='sudo docker exec -i -u node n8n sh -c "
      rm -rf /tmp/workflows && mkdir /tmp/workflows && tar -C /tmp/workflows -xf - &&
      n8n import:workflow --separate --input=/tmp/workflows 2>&1 | grep -i workflow;
      rm -rf /tmp/workflows"'

echo "== Publicando"
# Importar despublica; publicar de novo põe os agendamentos para rodar. O n8n
# em execução aplica a publicação sozinho, sem reiniciar.
comandos=""
for id in $IDS; do
  comandos+="echo -n '  $id: '; sudo docker exec n8n n8n publish:workflow --id=$id 2>&1 | tail -1; "
done
na_vm "$comandos"
