# Validation

Console output from the tests that gated each stage, recorded in November and December 2026
on the deployed project. Only noise was removed (TensorFlow GPU warnings, install logs).
Output is kept as printed, in Portuguese, with an explanation in English.

---

## 1. Model registered and exported (notebook 05, part A)

After retraining with the numeric age formula:

```
BigQuery ML
  modelo           fraudflow-pdm-gps.gold.fraud_boosted
  tipo             BOOSTED_TREE_CLASSIFIER
  atualizado em    02/11/2026 21:34 UTC

Model Registry
  recurso          projects/189235868606/locations/us-central1/models/fraudflow-boosted
  versão padrão    2
  tipos de deploy aceitos  ['DEDICATED_RESOURCES']

Versões registradas
  v2    criada em 2026-11-02 21:29:27.928015+00:00   aliases=['default']

Exportação concluída: gs://fraudflow-pdm-gps-data/models/fraud_boosted/20261102_221500/
  assets/2_categorical_label.txt
  assets/5_categorical_label.txt
  assets/model_metadata.json
  explanation_metadata.json
  main.py
  model.bst
  transform/fingerprint.pb
  transform/saved_model.pb
  transform/variables/variables.data-00000-of-00001
  transform/variables/variables.index
  xgboost_predictor-0.1.tar.gz
```

## 2. Why the first export failed (notebook 05, part A2)

First attempt, before the fix:

```
Model export with TRANSFORM only supports numerical type arguments of function $less,
but was given type STRING.
```

Both age formulas return the same value for every row in the table (0 different ages):

```
linhas    idades_diferentes
1296675   0
```

Minimal test models: the one comparing dates as text failed with the same error, the one
comparing numbers was exported.

```
export_teste_atual       FALHOU    (idade comparada como texto: mesmo erro)
export_teste_idade_num   EXPORTOU  (idade comparada como número)
```

## 3. Metrics after retraining (notebook 04)

Metrics of both models, then the confusion matrix of the boosted trees at a 0.5 threshold:

```
modelo              recall   precision  f1      roc_auc  accuracy
v1 · logistica      0.8667   0.0412     0.0786  0.9493   0.8794
v2 · boosted tree   0.9701   0.3069     0.4662  0.9984   0.9868

Matriz de confusão do v2 (limiar 0,5)
                 previsto 0   previsto 1
real 0           254626       3370
real 1           46           1492
```

## 4. No machine available for a Vertex AI endpoint (notebook 05, part B)

Three machine types were tried:

```
implantando em e2-standard-2...
sem capacidade para e2-standard-2 agora: 503 Machine type temporarily unavailable,
please deploy with a different machine type or retry
implantando em n2-standard-2...
sem capacidade para n2-standard-2 agora: 503 Machine type temporarily unavailable, ...
implantando em n1-standard-2...
sem capacidade para n1-standard-2 agora: 503 Machine type temporarily unavailable, ...
```

Project quota in the region: *Custom model serving CPUs per region* = 24, usage 0. The limit
was capacity, not quota.

## 5. Parity inside the Docker image (`api/scripts/paridade.py`)

The exported model, inside the image that goes to Cloud Run, compared with BigQuery on the same
50 transactions from the validation window. It checks which timestamp formats the exported
`TRANSFORM` accepts, then every feature, then the score (maximum difference: 0):

```
modelo: fraudflow-boosted v2 · gs://fraudflow-pdm-gps-data/models/fraud_boosted/20261102_221500

Entradas do TRANSFORM:
  amount           float64
  category         string
  city_pop         int64
  customer_dob     string
  customer_lat     float64
  customer_long    float64
  merchant_lat     float64
  merchant_long    float64
  transaction_ts   string

com +00        aceito   diferença máxima 0.00e+00
texto simples  recusado
com UTC        recusado
ISO com Z      recusado

Features comparadas com o ML.TRANSFORM em 50 de 50 transações:
  amount       diferença máxima 0.00e+00
  log_amount   diferença máxima 8.88e-16
  category     0 diferentes
  hour         diferença máxima 0.00e+00
  day_of_week  diferença máxima 0.00e+00
  is_night     0 diferentes
  age          diferença máxima 0.00e+00
  distance_km  diferença máxima 1.42e-14
  city_pop     diferença máxima 0.00e+00

formato escolhido: com +00 ('%Y-%m-%d %H:%M:%S+00')
diferença máxima de score: 0.00e+00

Latência da inferência, uma transação por vez, sem HTTP:
  primeira 2.8 ms · mediana 2.2 ms · pior 3.7 ms

  [ok] 50 transações na amostra
  [ok] 50 transaction_id distintos
  [ok] fraudes e legítimas presentes
  [ok] features iguais às do ML.TRANSFORM
  [ok] algum formato de TIMESTAMP bateu
  [ok] 50 scores devolvidos
  [ok] scores finitos entre 0 e 1
  [ok] diferença máxima < 0.0001

PARIDADE CONFIRMADA · fraudflow-boosted v2
```

Before the `is_night` fix, the same test showed a difference of 0.86:

```
com +00        aceito   diferença máxima 8.59e-01
```

## 6. Primary API, tested over HTTP (`api/scripts/paridade_http.py`)

Median latency of 51 ms from Cloud Shell; an invalid amount is rejected with 422.

```
/health  200  98 ms  {'status': 'ok', 'backend': 'modelo-local', 'modelo': 'fraudflow-boosted v2 · ...'}

backend: modelo-local
diferença máxima de score: 4.99e-07
Latência HTTP de ponta a ponta, do Cloud Shell:
  primeira 441 ms · mediana 51 ms · pior 234 ms
Entrada inválida (amount = 0): 422 · Input should be greater than 0

  [ok] /health respondeu 200
  [ok] 50 respostas 200
  [ok] transaction_id devolvido em cada resposta
  [ok] diferença máxima < 0.0001
  [ok] entrada inválida recusada com 422

API APROVADA · https://fraudflow-api-eflb2lisiq-uc.a.run.app
```

The 4.99e-07 difference comes from rounding the score to 6 decimals in the response.

## 7. Fallback API, tested over HTTP

Same scores, median latency of 613 ms.

```
/health  200  110 ms  {'status': 'ok', 'backend': 'bigquery-ml-predict', 'modelo': 'gold.fraud_boosted · BigQuery ML · treinado em 02/11/2026 21:34 UTC'}

backend: bigquery-ml-predict
diferença máxima de score: 4.99e-07
Latência HTTP de ponta a ponta, do Cloud Shell:
  primeira 1140 ms · mediana 613 ms · pior 1230 ms
Entrada inválida (amount = 0): 422 · Input should be greater than 0

  [ok] /health respondeu 200
  [ok] 50 respostas 200
  [ok] transaction_id devolvido em cada resposta
  [ok] diferença máxima < 0.0001
  [ok] entrada inválida recusada com 422

API APROVADA · https://fraudflow-api-bq-eflb2lisiq-uc.a.run.app
```

## 8. Streaming with the pipeline running locally (DirectRunner)

Generator:

```
Publicando gs://fraudflow-pdm-gps-data/holdout/fraudTest.csv → transactions a 10 eventos/s (linhas 0 a 200)
  primeira linha lida em 1.2 s
200 transações e 6 inválidos de teste em 21 s (10.0/s)
Período reproduzido: 2020-06-21 12:14:25 → 2020-06-21 13:21:16
```

Row counts: 200 valid and 6 rejected, as published:

```
tabela    linhas
validas   200
erros     6
```

Where history ends and live traffic begins, in `gold.vw_transactions_unified`. Labels are empty on
the stream, as they would be in real life:

```
origin  quando               category        valor   is_fraud
batch   21/06/2020 12:12:32  food_dining     105.93  0
batch   21/06/2020 12:13:36  food_dining     74.9    0
batch   21/06/2020 12:13:37  food_dining     4.3     0
stream  21/06/2020 12:14:25  personal_care   2.86
stream  21/06/2020 12:14:33  personal_care   29.84
stream  21/06/2020 12:14:53  health_fitness  41.28
```

One error of each kind, all with the expected reason:

```
error_reason                          eventos  exemplo_id
campo_ausente:amt                     1        teste-invalido-50f4441619df
fora_do_intervalo:customer_lat        1        teste-invalido-d55bff8253aa
json_invalido                         1        teste-invalido-c51ce372e605
nascimento_apos_transacao             1        teste-invalido-3ba914bc5c60
tipo_invalido:trans_date_trans_time   1        teste-invalido-0a37dd1c2c85
valor_nao_positivo                    1        teste-invalido-9cb02873756f
```

## 9. Streaming on Dataflow

Job `fraudflow-stream`, one n1-standard-2 worker. For the first minutes Dataflow reported *Startup
of the worker pool in us-central1 failed to bring up any of the desired 1 workers*, then retried
on its own and started processing.

Generator, continuing the replay:

```
Publicando gs://fraudflow-pdm-gps-data/holdout/fraudTest.csv → transactions a 20 eventos/s (linhas 200 a 1200)
1000 transações e 6 inválidos de teste em 50 s (20.0/s)
Período reproduzido: 2020-06-21 13:21:20 → 2020-06-21 19:03:09
```

The first 50 rows published again, for the duplicate test:

```
Publicando ... (linhas 0 a 50)
50 transações e 0 inválidos de teste em 3 s (20.0/s)
```

Both sources in the unified view:

```
origin  transacoes  primeira_transacao       ultima_transacao         ultima_chegada
batch   1296675     2019-01-01 00:00:18 UTC  2020-06-21 12:13:37 UTC  2026-09-04 12:14:34 UTC
stream  1200        2020-06-21 12:14:25 UTC  2020-06-21 19:03:09 UTC  2026-11-03 15:23:45 UTC
```

Delay from publishing to the start of processing in Beam (560 ms on average, 3.2 s at p95).
`processed_at` is set when the pipeline receives the event, before writing to BigQuery:

```
eventos  atraso_medio_ms  atraso_p95_ms
1050     560              3189
```

Duplicates: 1,250 rows in the table, 1,200 in the view:

```
linhas_na_tabela  transacoes_distintas  linhas_na_view
1250              1200                  1200
```

## 10. Decision thresholds (`sql/ml/34_limiares_decisao.sql`)

On the validation window:

| Decision | Criterion | Threshold | Recall | Precision |
|---|---|---|---|---|
| Review | recall of at least 95% | 0.725 | 95% | |
| Block | precision of at least 95% | 0.9919 | 73% | 95% |

## 11. Dataflow calling the scoring API

`demo/conferir.sh`, with the generator publishing 5 transactions per second. Every transaction in
the 5-minute window has a decision; a missing score would show up as an extra `SEM SCORE` row.

First run (December 1):

```
| decisao | transacoes | score_medio | latencia_lote_p50_ms | latencia_lote_p95_ms |
| APROVAR |        891 |      0.0092 |                 43.0 |                103.0 |
| REVISAR |          4 |      0.9355 |                 36.0 |                100.0 |
```

Later run (December 4):

```
| validas_5min | erros_5min |   ultima_chegada    |
|         1087 |          3 | 2026-12-04 10:46:11 |

| decisao | transacoes | score_medio | latencia_lote_p50_ms | latencia_lote_p95_ms |
| APROVAR |       1098 |      0.0213 |                 21.0 |                 30.0 |
| REVISAR |          3 |      0.8492 |                 19.0 |                 21.0 |
```

The two tables come from separate queries a few seconds apart, which is why the totals differ
slightly. The 3 errors are consistent with the invalid test events the generator injects, about one
per minute.

## 12. Orchestration

n8n triggers the generator (`orquestracao/executar.sh 04`):

```
  success  Executar agora
  success  Parâmetros
  success  Token do GCP
  success  Execuções do gerador
  success  Já está rodando?
  success  Gerador livre?
  success  Disparar gerador
Resultado: success
```

Flagged transactions emailed and recorded a few minutes later:

```
| decisao  | avisadas | ultimo_envio |
| BLOQUEAR |        4 | 15:14:55     |
| REVISAR  |        3 | 15:13:55     |
```

## 13. One fraud, end to end

A confirmed fraud sent from the dashboard: processed 0.7 s after publishing, blocked with a score of
0.9973 (16 ms API call), visible in BigQuery after 5.6 s.

![Dashboard](img/dashboard.png)
