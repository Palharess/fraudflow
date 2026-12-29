#!/usr/bin/env bash
# Downloads the exported model to api/modelo/, from where the Dockerfile copies it.
# Writes the Registry version and the source of the artifact to api/modelo/VERSAO.
set -euo pipefail

PROJECT_ID="${PROJECT_ID:-fraudflow-pdm-gps}"
REGION="${REGION:-us-central1}"
EXPORT_URI="${EXPORT_URI:-gs://fraudflow-pdm-gps-data/models/fraud_boosted/20261102_221500}"
DESTINO="$(cd "$(dirname "$0")/.." && pwd)/modelo"

rm -rf "$DESTINO"
mkdir -p "$DESTINO"

# The BigQuery export creates empty objects that stand for folders (names ending
# in /). Only actual files are copied.
gcloud storage ls "$EXPORT_URI/**" | grep -v '/$' | while read -r uri; do
  relativo="${uri#"$EXPORT_URI"/}"
  mkdir -p "$DESTINO/$(dirname "$relativo")"
  gcloud storage cp --quiet "$uri" "$DESTINO/$relativo"
done

VERSAO=$(gcloud ai models describe fraudflow-boosted \
  --project="$PROJECT_ID" --region="$REGION" --format='value(versionId)')
echo "fraudflow-boosted v${VERSAO} · ${EXPORT_URI}" > "$DESTINO/VERSAO"

echo
echo "Model in $DESTINO:"
find "$DESTINO" -type f | sed "s|$DESTINO/|  |" | sort
echo "  VERSAO: $(cat "$DESTINO/VERSAO")"
