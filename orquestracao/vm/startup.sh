#!/bin/bash
# Startup script of the n8n VM. Runs on every boot, as root.
#
# The VM uses Container-Optimized OS, which ships with Docker. This script
# recreates the n8n container with the current configuration from the VM metadata;
# the n8n data (workflows, credentials, history) lives in the n8n_dados volume and
# survives the recreation.
#
# n8n only listens on 127.0.0.1: no port is open to the internet. Access is through
# an SSH tunnel over IAP (see orquestracao/README.md).
set -euo pipefail

atributo() {
  curl -sf -H "Metadata-Flavor: Google" \
    "http://metadata.google.internal/computeMetadata/v1/instance/attributes/$1"
}

IMAGEM=$(atributo n8n-imagem)

docker volume create n8n_dados >/dev/null
docker rm -f n8n >/dev/null 2>&1 || true

# FRAUDFLOW_*: what the workflows read with $env. The emails (the Gmail account
# that sends and who receives) come from the metadata, not from the repository.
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
