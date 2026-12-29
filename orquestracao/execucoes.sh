#!/usr/bin/env bash
# Latest n8n executions on the VM: workflow, how it started, result and duration.
# Reads the n8n database (SQLite) inside the container, without opening the UI.
#
# Usage, from the repository root:
#   bash orquestracao/execucoes.sh        # latest 15
#   bash orquestracao/execucoes.sh 40     # latest 40
set -euo pipefail
cd "$(dirname "$0")/.."
source orquestracao/comum.sh

QUANTAS="${1:-15}"

gcloud compute ssh "$VM" --project="$PROJECT_ID" --zone="$ZONE" --tunnel-through-iap --quiet \
  --command="sudo docker exec -i -e QUANTAS=$QUANTAS n8n node -" <<'EOF' 2>/dev/null
const fs = require('fs');
const pnpm = '/usr/local/lib/node_modules/n8n/node_modules/.pnpm';
const sqlite3 = require(`${pnpm}/${fs.readdirSync(pnpm).find((d) => d.startsWith('sqlite3@'))}/node_modules/sqlite3`);
const banco = new sqlite3.Database('/home/node/.n8n/database.sqlite', sqlite3.OPEN_READONLY);
const hora = (t) => (t ? new Date(t + 'Z').toLocaleString('pt-BR', { timeZone: 'America/Sao_Paulo' }) : '-');
banco.all(
  `SELECT e.id, w.name AS workflow, e.mode, e.status, e.startedAt, e.stoppedAt
   FROM execution_entity e LEFT JOIN workflow_entity w ON w.id = e.workflowId
   ORDER BY e.id DESC LIMIT ?`,
  [Number(process.env.QUANTAS)],
  (erro, linhas) => {
    if (erro) throw erro;
    for (const l of linhas.reverse()) {
      const s = l.stoppedAt ? ((Date.parse(l.stoppedAt + 'Z') - Date.parse(l.startedAt + 'Z')) / 1000).toFixed(1) + ' s' : '-';
      console.log([String(l.id).padStart(5), hora(l.startedAt), l.status.padEnd(7), l.mode.padEnd(8), s.padStart(7), l.workflow].join('  '));
    }
  },
);
EOF
