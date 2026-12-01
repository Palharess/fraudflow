#!/usr/bin/env bash
# Cria (ou substitui) no n8n a credencial SMTP "Gmail FraudFlow", que os
# workflows usam para mandar e-mail.
#
# A senha é uma senha de app do Google (myaccount.google.com/apppasswords,
# exige verificação em duas etapas), não a senha da conta. Ela é digitada aqui,
# sem eco, e vai pela conexão SSH direto para dentro do contêiner, onde o n8n
# a guarda criptografada. Não fica em arquivo no Cloud Shell nem no repositório.
#
# Uso, da raiz do repositório: bash orquestracao/credencial_gmail.sh
set -euo pipefail
cd "$(dirname "$0")/.."
source orquestracao/comum.sh

read -rp "Conta Gmail que envia: " conta
read -rsp "Senha de app (16 letras, sem espaços): " senha
echo

# O id é o que os workflows referenciam; a mesma credencial é reaproveitada.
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
