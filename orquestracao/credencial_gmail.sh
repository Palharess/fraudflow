#!/usr/bin/env bash
# Creates (or replaces) in n8n the SMTP credential "Gmail FraudFlow", which the
# workflows use to send email.
#
# The password is a Google app password (myaccount.google.com/apppasswords,
# requires 2-step verification), not the account password. It is typed here,
# without echo, and goes over SSH straight into the container, where n8n stores
# it encrypted. It is not written to any file in Cloud Shell or the repository.
#
# Usage, from the repository root: bash orquestracao/credencial_gmail.sh
set -euo pipefail
cd "$(dirname "$0")/.."
source orquestracao/comum.sh

read -rp "Gmail account that sends: " conta
read -rsp "App password (16 letters, no spaces): " senha
echo

# Workflows reference this id; the same credential is reused.
CREDENCIAL=$(CONTA="$conta" SENHA="$senha" python3 -c '
import json, os
print(json.dumps([{
    "id": "FraudflowGmail01", "name": "Gmail FraudFlow", "type": "smtp",
    "data": {"user": os.environ["CONTA"], "password": os.environ["SENHA"].replace(" ", ""),
             "host": "smtp.gmail.com", "port": 465, "secure": True},
}]))')
unset senha

echo "$CREDENCIAL" | gcloud compute ssh "$VM" --project="$PROJECT_ID" --zone="$ZONE" \
  --tunnel-through-iap --quiet --command='sudo docker exec -i n8n sh -c "
    cat > /tmp/credencial.json &&
    n8n import:credentials --input=/tmp/credencial.json 2>&1 | grep -i credential;
    rm -f /tmp/credencial.json"'
