# SQL

Files run in numeric order. They use placeholders such as `${PROJECT_ID}`, which the setup
scripts replace.

| # | File | What it does | Layer |
|---|---|---|---|
| 01 | [bronze/01_bronze_transactions.sql](bronze/01_bronze_transactions.sql) | Raw data plus `ingestion_timestamp` and `source_file` | Bronze |
| 10 | [silver/10_silver_transactions.sql](silver/10_silver_transactions.sql) | Typing, cleaning, deduplication, canonical names | Silver |
| 20 | [gold/20_gold_ml_input.sql](gold/20_gold_ml_input.sql) | Model input; mirrors the streaming event contract | Gold |
| 21 | [gold/21_gold_fraud_analytics.sql](gold/21_gold_fraud_analytics.sql) | Fraud aggregates for BI | Gold |
| 30 | [ml/30_create_model_logistic.sql](ml/30_create_model_logistic.sql) | Baseline: logistic regression | ML |
| 31 | [ml/31_create_model_boosted.sql](ml/31_create_model_boosted.sql) | Served model: boosted trees | ML |
| 32 | [ml/32_evaluate.sql](ml/32_evaluate.sql) | Metrics, confusion matrix, feature importance | ML |
| 33 | [ml/33_predict.sql](ml/33_predict.sql) | Predictions on the validation window | ML |
| 34 | [ml/34_limiares_decisao.sql](ml/34_limiares_decisao.sql) | Decision thresholds from a precision/recall curve | ML |
| 40 | [stream/40_tabelas_stream.sql](stream/40_tabelas_stream.sql) | Tables written by Dataflow: valid and rejected events | Silver |
| 41 | [stream/41_vw_transactions_unified.sql](stream/41_vw_transactions_unified.sql) | History and live traffic in one view | Gold |
| 42 | [stream/42_consultas_demo.sql](stream/42_consultas_demo.sql) | Exploratory queries on the stream | |
| 50 | [ops/50_ops_tabelas.sql](ops/50_ops_tabelas.sql) | Operational records, daily evaluation, late-arriving labels | Ops, Gold |
| 51 | [ops/51_gold_stream.sql](ops/51_gold_stream.sql) | Live decisions, alerts and per-minute KPIs | Gold |
| 52 | [ops/52_ops_rotinas.sql](ops/52_ops_rotinas.sql) | Health view, pending-alerts function, daily evaluation procedure | Ops |
| 53 | [ops/53_permissoes_n8n.sql](ops/53_permissoes_n8n.sql) | What the n8n service account can read and write | |
| 54 | [ops/54_permissoes_painel.sql](ops/54_permissoes_painel.sql) | What the dashboard service account can read | |

`01` to `33` are run from the [notebooks](../Notebooks/), `34` by hand, `40` and `41` by
`infra/setup_streaming.sh`, `50` to `53` by `infra/setup_n8n.sh`, and `54` by
`painel/deploy.sh`.

## Design notes

**Raw ingestion has no SQL.** The CSV goes from Cloud Storage to a staging table through a
BigQuery load job. Script `01` then adds lineage metadata.

**No features in Silver or Gold.** `log_amount`, `hour`, `day_of_week`, `is_night`, `age` and
`distance_km` are created in the model's `TRANSFORM` clause (scripts `30` and `31`). The
`TRANSFORM` is saved with the model, so serving applies the same code. Computing features in
Silver would mean a second implementation in the API, free to diverge.

**Two clocks that disagree.** `trans_date_trans_time` says 2019 to 2020 while `unix_time`, on
the same row, says 2012 to 2013: exactly seven calendar years apart. Silver keeps the first
and drops the second. Computing age from the wrong one would make every customer seven years
younger without raising an error.
