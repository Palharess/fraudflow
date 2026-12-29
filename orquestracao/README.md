# Orchestration with n8n

n8n runs in Docker on a small Compute Engine VM and automates the operation of FraudFlow.
The workflows in [`workflows/`](workflows/) are exported from the running instance.

| Workflow | When | What it does |
|---|---|---|
| `00` Failure notice | another workflow fails | Emails the workflow, node and error. The same error is reported at most every 30 minutes, with a count |
| `01` Health | every 5 minutes | Checks both APIs, the Dataflow job and recent scoring. Records every check and emails only when a component changes state |
| `02` Fraud alert | every minute | Emails the flagged transactions not reported yet, then records them as sent |
| `03` Daily evaluation | daily, 6 am | Compares the day's decisions with the true labels, stores recall and precision, emails the report |
| `04` Traffic generation | weekdays, 9 am, or on demand | Starts the generator job, unless one is already running |

![Fraud alert workflow](../docs/img/n8n-alert-workflow.png)

*Workflow 02: get a token, query pending alerts, build the email, stop if there is nothing
new, send, record, verify the write.*

## Design decisions

- **SQL stays out of the workflows.** They call versioned BigQuery objects by name:
  `ops.vw_saude_streaming`, `ops.alertas_pendentes(n)` and `ops.avaliar_dia(dia)`, all in
  [`sql/ops/`](../sql/ops/). Values are passed as query parameters.
- **No service account key.** Each workflow starts by asking the VM's metadata server for a
  short-lived token, then calls the Google Cloud REST APIs with it.
- **No public port.** n8n listens on `127.0.0.1` inside the VM. The UI is opened through an
  Identity-Aware Proxy tunnel.
- **Two kinds of failure.** A monitored component being down is data: it is recorded and
  reported. A workflow breaking is an error: it stops and triggers workflow `00`.
- **Alerts are at-least-once.** They are recorded *after* the email is sent. If sending
  fails, the transaction stays pending and goes out in the next run.
- **Streaming is monitored, not triggered.** The Dataflow job is a long-running service, so
  the orchestrator watches it. It triggers only work that ends: the generator and the daily
  evaluation.

**Why a VM?** Schedules need a process that is always awake, and n8n keeps state on disk. On
Cloud Run that would take an always-on instance plus an external database.

## Set up from scratch

From Cloud Shell, at the repository root:

```bash
EMAIL_REMETENTE=you@gmail.com EMAIL_DESTINO=you@gmail.com bash infra/setup_n8n.sh   # service account, BigQuery objects, firewall, VM
bash orquestracao/credencial_gmail.sh   # asks for a Gmail app password and stores it encrypted in n8n
bash producer/deploy.sh                 # the job that workflow 04 triggers
bash orquestracao/importar.sh           # imports and publishes the workflows
```

Running the setup again updates the VM configuration and keeps n8n's data.

## Open the UI

```bash
gcloud compute ssh fraudflow-n8n --zone=us-central1-a --tunnel-through-iap -- -N -L 127.0.0.1:8081:localhost:5678
```

With the tunnel open, use Cloud Shell's **Web Preview** on port 8081.

## Scripts

| Script | What it does |
|---|---|
| [`importar.sh`](importar.sh) / [`exportar.sh`](exportar.sh) | Move workflows from the repository to n8n and back. The export strips instance data such as the owner's email |
| [`executar.sh`](executar.sh) | Runs a workflow now and shows each node: `executar.sh 04` |
| [`execucoes.sh`](execucoes.sh) | Lists the latest executions without opening the UI |
| [`credencial_gmail.sh`](credencial_gmail.sh) | Creates the SMTP credential |
| [`vm/startup.sh`](vm/startup.sh) | Runs at every boot and starts the n8n container |
