#!/bin/bash
# Script de inicialização da VM do n8n. Roda a cada boot, como root.
#
# A VM usa o Container-Optimized OS, que já vem com Docker. Este script recria
# o contêiner do n8n com a configuração atual dos metadados da VM; os dados do
# n8n (workflows, credenciais, histórico) ficam no volume n8n_dados e
# sobrevivem à recriação.
#
# O n8n escuta só em 127.0.0.1: não há porta aberta para a internet. O acesso
# é por túnel SSH via IAP (ver orquestracao/README.md).
set -euo pipefail

atributo() {
  curl -sf -H "Metadata-Flavor: Google" \
    "http://metadata.google.internal/computeMetadata/v1/instance/attributes/$1"
}

IMAGEM=$(atributo n8n-imagem)

docker volume create n8n_dados >/dev/null
docker rm -f n8n >/dev/null 2>&1 || true

# FRAUDFLOW_*: o que os workflows leem com $env. Os e-mails (a conta Gmail
# que envia e quem recebe) vêm dos metadados, não do repositório.
docker run -d --name n8n --restart=unless-stopped \
  -p 127.0.0.1:5678:5678 \
  -v n8n_dados:/home/node/.n8n \
  -e TZ=America/Sao_Paulo \
  -e GENERIC_TIMEZONE=America/Sao_Paulo \
  -e N8N_DIAGNOSTICS_ENABLED=false \
  -e N8N_VERSION_NOTIFICATIONS_ENABLED=false \
  -e N8N_BLOCK_ENV_ACCESS_IN_NODE=false \
  -e EXECUTIONS_DATA_PRUNE=true \
  -e EXECUTIONS_DATA_MAX_AGE=168 \
  -e FRAUDFLOW_PROJETO="$(atributo fraudflow-projeto)" \
  -e FRAUDFLOW_REGIAO="$(atributo fraudflow-regiao)" \
  -e FRAUDFLOW_API_URL="$(atributo fraudflow-api-url)" \
  -e FRAUDFLOW_API_BQ_URL="$(atributo fraudflow-api-bq-url)" \
  -e FRAUDFLOW_EMAIL_REMETENTE="$(atributo fraudflow-email-remetente)" \
  -e FRAUDFLOW_EMAIL_DESTINO="$(atributo fraudflow-email-destino)" \
  "$IMAGEM"
