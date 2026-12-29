# Runbook

How to start the deployed system, check it, watch it work and shut it down. Everything runs
in **Cloud Shell**, from the repository root.

## 1. Start

```bash
source ~/venv-beam/bin/activate && bash demo/preparar.sh
```

The script starts the n8n VM, keeps one API instance warm, and submits the Dataflow job,
waiting until it is running. The worker may take a few more minutes. If none shows up in 15
minutes, the region is probably out of that machine type; resubmit with another one:

```bash
MAQUINA=e2-standard-2 bash demo/reiniciar_dataflow.sh
```

## 2. Generate traffic and check

```bash
bash orquestracao/executar.sh 04    # n8n triggers the generator: 10 minutes at 5 events/s
bash demo/conferir.sh               # a few minutes later
```

Expect the generator and the Dataflow job running, rows arriving in the last 5 minutes, a
decision on every one of them (no `SEM SCORE` row) and the API answering 200. A few errors
are normal: the generator injects invalid events on purpose.

## 3. Watch it

Dashboard and n8n, each in its own Cloud Shell tab, opened with **Web Preview** on the
matching port:

```bash
gcloud run services proxy fraudflow-painel --region=us-central1 --port=8080
```
```bash
gcloud compute ssh fraudflow-n8n --zone=us-central1-a --tunnel-through-iap -- -N -L 127.0.0.1:8081:localhost:5678
```

In the dashboard, **Enviar fraude** ("send a fraud") pushes a confirmed fraud through the
pipeline and tracks it until the alert email.

Latest scored transactions:

```sql
SELECT processed_at, transaction_id, category, amount, fraud_score, decisao, latencia_api_ms
FROM `fraudflow-pdm-gps.silver.transactions_stream`
ORDER BY processed_at DESC
LIMIT 20;
```

Per-minute KPIs:

```sql
SELECT * FROM `fraudflow-pdm-gps.gold.vw_stream_por_minuto`
ORDER BY minuto DESC
LIMIT 10;
```

## 4. Shut down

```bash
bash infra/teardown.sh
```

Cancels the generator, drains Dataflow, releases the warm API instance and stops the VM. No
data is deleted.

## Troubleshooting

| Symptom | What to do |
|---|---|
| Workflow 04 stops at "Gerador livre?" | A generator is already running. This prevents publishing the same rows twice |
| Rows show up as `SEM SCORE` (no score) | The API did not answer. The reason is in `silver.transactions_stream_errors` |
| The dashboard shows a red notice | Restart the proxy and reload |
| No alert email | Check spam, then `bash orquestracao/execucoes.sh` and `ops.alertas_enviados` |
| "Falha: dataflow" email right after starting | Expected while the job is still coming up. A "Normalizado" email follows |

## Scripts

| Script | What it does |
|---|---|
| `preparar.sh` | starts and warms everything up |
| `conferir.sh` | end-to-end check |
| `reiniciar_dataflow.sh` | replaces a job that got no worker |
| `testar_api.py` | calls the API with a fraud, a legitimate transaction and an invalid input |
