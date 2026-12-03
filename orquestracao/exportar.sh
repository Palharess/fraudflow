#!/usr/bin/env bash
# Traz para o repositório os workflows como estão no n8n da VM, depois de uma
# edição pela interface. Cada workflow vai para o arquivo que já tem o mesmo
# id; um workflow novo ganha um arquivo com o próprio id.
#
# O JSON exportado não leva senha: a credencial aparece só pelo id e nome. Os
# campos que descrevem a instância, e não o workflow, são retirados: o dono
# (com nome e e-mail da conta do n8n), o estado das execuções, os contadores de
# versão e as datas. Nós, conexões e configurações ficam como o n8n exportou.
#
# Uso, da raiz do repositório: bash orquestracao/exportar.sh && git diff orquestracao/
set -euo pipefail
cd "$(dirname "$0")/.."
source orquestracao/comum.sh

TEMP=$(mktemp -d)
trap 'rm -rf "$TEMP"' EXIT

gcloud compute ssh "$VM" --project="$PROJECT_ID" --zone="$ZONE" --tunnel-through-iap --quiet \
  --command='sudo docker exec -u node n8n sh -c "
    rm -rf /tmp/exportados && mkdir /tmp/exportados &&
    n8n export:workflow --all --separate --pretty --output=/tmp/exportados >/dev/null 2>&1 &&
    tar -C /tmp/exportados -cf - . && rm -rf /tmp/exportados"' | tar -C "$TEMP" -xf -

python3 - "$TEMP" <<'EOF'
import glob, json, os, sys
destino = "orquestracao/workflows"
DA_INSTANCIA = {"shared", "staticData", "activeVersionId", "versionCounter", "versionId", "versionMetadata",
                "triggerCount", "isArchived", "sourceWorkflowId", "createdAt", "updatedAt"}
por_id = {json.load(open(f, encoding="utf-8"))["id"]: f for f in glob.glob(f"{destino}/*.json")}
for arquivo in sorted(glob.glob(f"{sys.argv[1]}/*.json")):
    workflow = {k: v for k, v in json.load(open(arquivo, encoding="utf-8")).items() if k not in DA_INSTANCIA}
    alvo = por_id.get(workflow["id"], f"{destino}/{workflow['id']}.json")
    with open(alvo, "w", encoding="utf-8") as f:
        json.dump(workflow, f, ensure_ascii=False, indent=2)
        f.write("\n")
    print(f"  {workflow['name']} → {alvo}")
EOF
