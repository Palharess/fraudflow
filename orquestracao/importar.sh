#!/usr/bin/env bash
# Sends the repository workflows to n8n on the VM and publishes all of them.
#
# The ids are in the JSON files, so importing again updates the same workflow
# instead of creating a copy. Run after credencial_gmail.sh: without the
# credential, the email nodes have nothing to send with.
#
# Usage, from the repository root: bash orquestracao/importar.sh
set -euo pipefail
cd "$(dirname "$0")/.."
source orquestracao/comum.sh

IDS=$(python3 -c '
import glob, json
print(" ".join(json.load(open(f))["id"] for f in sorted(glob.glob("orquestracao/workflows/*.json"))))')

echo "== Sending $(ls orquestracao/workflows/*.json | wc -l) workflows"
tar -C orquestracao/workflows -cf - . |
  gcloud compute ssh "$VM" --project="$PROJECT_ID" --zone="$ZONE" --tunnel-through-iap --quiet \
    --command='sudo docker exec -i -u node n8n sh -c "
      rm -rf /tmp/workflows && mkdir /tmp/workflows && tar -C /tmp/workflows -xf - &&
      n8n import:workflow --separate --input=/tmp/workflows 2>&1 | grep -i workflow;
      rm -rf /tmp/workflows"'

echo "== Publishing"
# Importing unpublishes; publishing again starts the schedules. The running n8n
# applies the publication by itself, without a restart.
comandos=""
for id in $IDS; do
  comandos+="echo -n '  $id: '; sudo docker exec n8n n8n publish:workflow --id=$id 2>&1 | tail -1; "
done
na_vm "$comandos"
