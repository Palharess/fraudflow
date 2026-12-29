# Real-time dashboard

Private web page on Cloud Run (`fraudflow-painel`). It shows transactions as they reach
BigQuery, already scored, and has a button that sends a real fraud through the whole
pipeline.

![Dashboard](../docs/img/dashboard.png)

*Captured before the interface was translated to English.*

## What it shows

- **KPIs for the selected window** (15 minutes to 3 hours): transactions, rate, flagged
  transactions and blocked amount, API latency per batch, time from publishing to decision,
  and transactions without a score.
- **Decisions per minute.** Flagged transactions get a second chart with its own scale: at
  about 1% of the volume, they would be invisible in the main one.
- **Latest transactions**, with filters for flagged and blocked. Clicking a row shows its
  score against the decision thresholds, which are read from the API's `/health`.

The page refreshes every 5 seconds and pauses in background tabs. It has no front-end
dependencies: charts are SVG drawn in plain JavaScript.

## The "send a fraud" button

It picks a **confirmed** fraud from the test set that has already been through the stream,
preferring one the model blocked, and republishes it to Pub/Sub under a new id (`demo-...`).
The page then follows it stage by stage:

| Stage | Where | Source of the timestamp |
|---|---|---|
| Published | Pub/Sub | response to the button |
| Processed | Dataflow | `processed_at` |
| Scored | API on Cloud Run | `scored_at`, with decision, score and latency |
| Stored | BigQuery | when the row shows up in the query |
| Alerted | n8n, every minute | `ops.alertas_enviados.enviado_em` |

This demonstrates the path, not the model: a transaction the model already blocked is
expected to be blocked again. Model quality is measured separately, by the daily evaluation.

## Routes

| Route | What it does |
|---|---|
| `GET /api/painel?minutos=30` | KPIs per minute and latest transactions, from two parallel queries |
| `GET /api/transacao/{id}` | One transaction and, if sent, its alert |
| `POST /api/fraude` | Republishes a confirmed fraud, at most once every 10 seconds |
| `GET /health` | Service health |

Queries are parameterized and read the views in
[`sql/ops/51_gold_stream.sql`](../sql/ops/51_gold_stream.sql).

## Deploy and open

```bash
bash painel/deploy.sh
```

The service account can only read the BigQuery objects it needs and publish to one topic.
The service requires authentication because the button writes to Pub/Sub. To open it:

```bash
gcloud run services proxy fraudflow-painel --region=us-central1 --port=8080
```
