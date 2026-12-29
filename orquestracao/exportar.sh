#!/usr/bin/env bash
# Brings the workflows into the repository as they are in the n8n VM, after an
# edit in the UI. Each workflow goes to the file that already has the same id; a
# new workflow gets a file named after its id.
#
# The exported JSON contains no password: the credential appears only by id and
# name. Fields that describe the instance rather than the workflow are removed:
# the owner (with the name and email of the n8n account), execution state, version
# counters and dates. Nodes, connections and settings stay as n8n exported them.
#
# Usage, from the repository root: bash orquestracao/exportar.sh && git diff orquestracao/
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
