# Event generator

Publishes the transactions in `fraudTest.csv` to Pub/Sub, one by one, as if they were
happening now. This is the entry point of the streaming layer.

The file covers the period right after the training history, and the model has never
seen it. This is a **replay**: each transaction keeps its original 2020 timestamp, and
the real publishing time goes in a separate field, `published_at`.

## The event

Each CSV row becomes a JSON message with the source field names and text values. Typing
and cleaning are the pipeline's job.

```json
{"trans_num": "2da90c7d74bd46a0caf3777415b3ebd3", "trans_date_trans_time": "2020-06-21 12:14:25",
 "cc_num": "2291163933867244", "merchant": "fraud_Kirlin and Sons", "category": "personal_care",
 "amt": "2.86", "lat": "33.9659", "long": "-80.9355", "state": "SC", "city_pop": "333497",
 "dob": "1968-03-19", "merch_lat": "33.986391", "merch_long": "-81.200714",
 "published_at": "2026-11-03T15:01:42.186+00:00"}
```

Left out on purpose: the `is_fraud` label, personal data (name, address, gender, job)
and `unix_time`, which disagrees with the transaction time by seven years.

Each message carries a `transaction_id` attribute, which Dataflow uses to drop repeats.

## Options

| Option | Default | Meaning |
|---|---|---|
| `--taxa` | 20 | events per second, at a steady pace |
| `--duracao` | none | stop after N seconds |
| `--limite` | none | stop after N transactions |
| `--inicio` | the cursor, or 0 | skip the first N rows |
| `--cursor` | `GERADOR_CURSOR` variable | Cloud Storage file that remembers where the last run stopped |
| `--invalidos` | 0 | how many invalid test events to mix in |
| `--intervalo-invalidos` | 25 | one invalid event every N valid ones |
| `--origem` | the project's `fraudTest.csv` | source CSV, local or in Cloud Storage |
| `--simular` | off | print the events instead of publishing |

```bash
python producer/publisher.py --simular --limite 3
```

## Invalid test events

The dataset is clean, so the generator can mix in deliberately broken events to
exercise the error path. There are six kinds: negative amount, impossible date,
latitude out of range, missing field, birth date after the purchase, and truncated
JSON. They have their own ids (`teste-invalido-...`) and carry the expected error
reason as an attribute. Real transactions are never altered.

## Running as a Cloud Run Job

In the deployed system the generator is a Cloud Run Job, `fraudflow-gerador`, triggered
by the [n8n workflow 04](../orquestracao/README.md). Each run publishes for a fixed time
and resumes where the previous one stopped, using a cursor in Cloud Storage.

The cursor only advances over messages Pub/Sub has **confirmed**. If publishing fails
midway, the next run repeats the unconfirmed rows, and the repeats are dropped
downstream. When Cloud Run cancels a run, the generator handles the SIGTERM: it confirms
what is pending and saves the cursor before exiting.

```bash
bash producer/deploy.sh                 # build, deploy, permissions; keeps the cursor
INICIO=30000 bash producer/deploy.sh    # also moves the cursor to row 30000
```

Two-minute test run:

```bash
gcloud run jobs execute fraudflow-gerador --region=us-central1 --args=--duracao=120,--taxa=5 --wait
```
