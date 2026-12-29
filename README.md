# FraudFlow

**Real-time credit card fraud detection on Google Cloud: from raw history to a
scored decision on every incoming transaction.**

FraudFlow trains a fraud model on 1.3 million historical transactions, serves it
behind an API, and scores new transactions as they stream in. Every transaction
is stored with its score and a decision (approve, review or block), shown on a
live dashboard and, when flagged, sent out as an email alert. An orchestrator
runs the routine work: health checks, alerts, daily model evaluation and traffic
generation.

![FraudFlow architecture](docs/architecture.png)

| Area | Stack |
|---|---|
| Data platform | BigQuery (Medallion: Bronze, Silver, Gold), Cloud Storage |
| Streaming | Pub/Sub, Dataflow (Apache Beam, Python) |
| Machine learning | BigQuery ML (boosted trees), Vertex AI Model Registry, XGBoost, TensorFlow |
| Serving | FastAPI, Docker, Cloud Run |
| Dashboard | FastAPI, vanilla JavaScript, SVG charts |
| Orchestration | n8n on Compute Engine |
| Infrastructure | Idempotent Bash and `gcloud` scripts, one service account per component |

---

## Results

Measured on the deployed system. Raw outputs are in [`docs/validation.md`](docs/validation.md).

| What | Result |
|---|---|
| Streaming at 5 transactions/s | about 1,100 transactions in a 5-minute window, **all of them scored** |
| Scoring call from Dataflow, per batch of up to 50 | **21 ms** median, **30 ms** p95 |
| One transaction followed end to end | processed 0.7 s after publishing, visible in BigQuery after 5.6 s |
| Model served outside BigQuery vs. `ML.PREDICT` | **zero score difference** across 50 transactions |
| Duplicate handling | 1,250 rows delivered, 1,200 unique transactions served |

**Model quality** on the last 20% of the history, which was not used to fit the trees:

| Model | Recall | Precision | F1 | ROC AUC |
|---|---|---|---|---|
| Logistic regression (baseline) | 0.867 | 0.041 | 0.079 | 0.949 |
| **Boosted trees (served)** | **0.970** | **0.307** | **0.466** | **0.998** |

These are the numbers at a 0.5 threshold. The system does not use 0.5; see
[Decision policy](#decision-policy). Accuracy is left out on purpose: always
answering "not fraud" would score 99.4%.

---

## How a transaction flows through the system

1. **Publish.** The [event generator](producer/README.md) replays transactions the
   model has never seen into Pub/Sub. Labels are never published: at purchase
   time, nobody knows whether a transaction is fraud.
2. **Clean.** [Dataflow](streaming/pipeline.py) applies the same rules as the Silver
   layer. An invalid event goes to an error table with the reason and the original
   payload; it does not stop the pipeline.
3. **Score.** Valid transactions are grouped into batches of up to 50 and sent to
   the [scoring API](api/README.md) in a single HTTP call.
4. **Store.** Each row lands in BigQuery with its score, decision, model version,
   API latency and timestamps.
5. **Serve.** Gold views deduplicate and aggregate. The [dashboard](painel/README.md)
   and the orchestrator read from them.
6. **Act.** Every minute, [n8n](orquestracao/README.md) emails the flagged
   transactions that have not been reported yet.
7. **Measure.** Once a day, decisions are compared with the true labels, which in
   real life arrive later through chargebacks.

![Dashboard following one fraud through the pipeline](docs/img/dashboard.png)

*The dashboard, captured before its interface was translated to English. The red button
republishes a confirmed fraud from the test set under a new id and follows it through every
stage: published, processed, scored, stored, alerted.*

---

## Engineering decisions

### Batch the API calls, and never lose a transaction
One HTTP round trip per transaction wastes most of its time on the network. Beam's
`BatchElements` adapts the batch size to the arrival rate, so low traffic does not
wait for a batch to fill. The client reuses its connection, sets explicit timeouts
and retries with exponential backoff on 429 and 5xx. If the API is still unavailable,
the transaction is **stored without a score** and the failure is logged, so an outage
degrades the output instead of dropping data.
([`streaming/pontuacao.py`](streaming/pontuacao.py))

### One definition of every feature
All features are computed inside the model's `TRANSFORM` clause and exported with it.
Training and serving run the same artifact, so there is no second implementation in
Python that could drift. A [parity test](api/scripts/paridade.py) compares features
and scores with BigQuery before the image is published.

That test paid for itself. The official library passed a boolean as `True` while the
model's vocabulary expected `true`, so the strongest feature in the model was silently
treated as missing. Scores were off by up to 0.86 and nothing raised an error.

### Decision policy
Thresholds come from a precision/recall curve on the validation window, using two
business criteria ([`sql/ml/34`](sql/ml/34_limiares_decisao.sql)):

| Decision | Score | Criterion on the validation window |
|---|---|---|
| Approve | below 0.725 | |
| Review | 0.725 to 0.9919 | highest threshold that still catches 95% of frauds |
| Block | 0.9919 and above | lowest threshold at which 95% of blocks are fraud (73% recall) |

They are deployment settings of the API: changing the policy requires neither
retraining nor touching the pipeline. The held-out test set played no part in
choosing them.

### Event time is not processing time
Each transaction keeps its original timestamp; publishing and processing times live
in their own columns. The model relies on the hour of the purchase, so replacing it
with the arrival time would corrupt its strongest signals.

### One row per transaction, on top of at-least-once delivery
Pub/Sub may deliver a message twice. Dataflow drops recent repeats by transaction id,
and the Gold views keep the first arrival over any interval. The physical table keeps
everything for auditing.

### Business rules in SQL, not in the orchestrator
n8n workflows call versioned BigQuery objects (a view, a table function and a
procedure) by name, with query parameters. The workflow decides *when*; the SQL
decides *what*. Alerts are recorded only after the email is sent, so a failure delays
an alert instead of losing it.

### Security
- Every component has its own service account with only the roles it needs. The main
  API has none at all.
- No service account keys anywhere: workloads get tokens from their environment.
- The n8n UI listens only on localhost inside its VM and is reached through an
  Identity-Aware Proxy tunnel. The dashboard is private, because its button writes to
  Pub/Sub.

### The model lives inside the container
The first plan was a Vertex AI endpoint. Deployments failed with "machine type
temporarily unavailable" on three machine types, with quota to spare. Loading the
exported model in the API image removed that dependency, costs nothing while idle and
avoids a second network hop. A second service that queries `ML.PREDICT` is available
as a fallback; at 613 ms against 51 ms per request it is about 12 times slower.

---

## What broke in the real cloud

| Problem | Fix |
|---|---|
| The model could not be exported: `<` accepts only numbers in an exported `TRANSFORM`, which the docs do not mention | Isolated with minimal test models; the age formula was rewritten and checked on all 1,296,675 rows |
| The event generator died whenever the interactive shell lost its network | Moved to a Cloud Run Job with a cursor in Cloud Storage that only advances over messages Pub/Sub has confirmed |
| A workflow that runs every minute sent an error email every minute when it broke | Identical errors are reported at most once every 30 minutes, with a count |
| BigQuery could not resolve a table function through the default dataset | Queries use fully qualified names |
| Triggering a job with custom arguments was denied | `run.invoker` lacks `runWithOverrides`; `run.developer` granted on that single job |

---

## Repository layout

Documentation, comments, notebooks and the dashboard are in English. Identifiers, table
names and the n8n workflows are in Portuguese, because deployed components refer to each
other by those names; the glossary below covers the ones you will meet most.

| Path | Contents |
|---|---|
| [`Notebooks/`](Notebooks/) | Ingestion, Medallion layers, model training, export and validation |
| [`sql/`](sql/README.md) | All SQL: Bronze, Silver, Gold, ML, streaming and operations |
| [`producer/`](producer/README.md) | Event generator, packaged as a Cloud Run Job |
| [`streaming/`](streaming/) | Apache Beam pipeline for Dataflow |
| [`api/`](api/README.md) | Scoring API, Dockerfiles, deployment and parity tests |
| [`orquestracao/`](orquestracao/README.md) | n8n workflows (JSON), VM startup and operation scripts |
| [`painel/`](painel/README.md) | Real-time dashboard |
| [`infra/`](infra/) | Environment setup and teardown |
| [`demo/`](demo/README.md) | Runbook: start everything, check it, shut it down |
| [`docs/`](docs/validation.md) | Validation results and the architecture diagram, generated by a script |

| Portuguese | English |
|---|---|
| `decisao`: `APROVAR`, `REVISAR`, `BLOQUEAR` | decision: approve, review, block |
| `limiar`, `lote`, `rotulos` | threshold, batch, labels |
| `painel`, `orquestracao`, `gerador` | dashboard, orchestration, generator |
| `alertas_pendentes`, `alertas_enviados` | pending alerts, sent alerts |
| `avaliar_dia`, `verificacoes_saude` | evaluate a day, health checks |

---

## Running it

You need a Google Cloud project with billing, and Cloud Shell. The scripts default to
the original project and accept `PROJECT_ID`, `REGION` and `BUCKET`. In your own
project, also set `API_URL` for `streaming/run.sh`, `EXPORT_URI` for
`api/scripts/baixar_modelo.sh`, and the source file in `producer/publisher.py`.

1. **History and model.** Run notebooks `00` to `05` in order. They create the
   datasets, train both models and export the one that is served.
2. **API.** Package the exported model and deploy both services ([details](api/README.md)):
   ```bash
   cd api && bash scripts/baixar_modelo.sh
   export LIMIAR_REVISAR=0.725 LIMIAR_BLOQUEAR=0.9919
   bash deploy.sh local && bash deploy.sh bigquery && cd ..
   ```
3. **Streaming.** Create the topic, subscription, tables and service account, then
   submit the Dataflow job:
   ```bash
   bash infra/setup_streaming.sh
   python3 -m venv ~/venv-beam && source ~/venv-beam/bin/activate
   pip install -r streaming/requirements.txt && bash streaming/run.sh dataflow
   ```
4. **Orchestration, generator and dashboard** ([details](orquestracao/README.md)):
   ```bash
   EMAIL_REMETENTE=you@gmail.com bash infra/setup_n8n.sh
   bash orquestracao/credencial_gmail.sh
   bash producer/deploy.sh && bash painel/deploy.sh
   bash orquestracao/importar.sh
   ```
5. **Shut down** everything billed by the hour. No data is deleted:
   ```bash
   bash infra/teardown.sh
   ```

Once deployed, [`demo/README.md`](demo/README.md) is the day-to-day runbook. With
everything on, the estimated cost is US$ 0.25 to 0.35 per hour, nearly all of it
Dataflow.

---

## Data

[Credit Card Transactions Fraud Detection](https://www.kaggle.com/datasets/kartik2112/fraud-detection),
a **synthetic** dataset from the Sparkov simulator: 1,852,394 transactions from 2019
and 2020, 0.52% of them fraudulent. It is split by time. The earlier part trains the
model; the later part is only ever replayed as live traffic.

Its two time columns disagree by exactly seven years. The project uses only one, since
computing age from the other would make every customer seven years younger without
raising an error.

## Limitations and next steps

- **Replay, not live payments.** Traffic is synthetic and small (5 to 20 events per
  second on one worker). Higher loads have not been tested.
- **Validation metrics may be slightly optimistic.** The same window was used for early
  stopping. The daily evaluation on held-out data is the independent measure.
- **Scores are not calibrated probabilities.** Training compensates for class
  imbalance, so scores are meant for ranking and thresholds.
- **Testing is not automated yet.** Parity checks are in the repository, but there is
  no unit test suite or CI pipeline. That is the next step.
- **API failover is manual.** Dataflow does not switch to the fallback API by itself.
