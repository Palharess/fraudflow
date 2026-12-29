"""FraudFlow streaming pipeline: Pub/Sub → cleaning → fraud API → BigQuery.

    Pub/Sub (transactions)
        → LimparEventos: typing, canonical names, Silver rules
            → invalid → silver.transactions_stream_errors (with the reason)
        → PontuarNaAPI: batches of transactions → POST /v1/score/lote on Cloud Run
            → fraud_score, decision and model attached to each transaction
        → silver.transactions_stream

If the API rejects a transaction, or is still down after the retries, the
transaction is stored anyway, without a score, and the reason goes to the error
table. A BigQuery write failure also goes to the error table instead of blocking
the pipeline. The cleaning rules are in limpeza.py and the API call is in
pontuacao.py.

To run: streaming/run.sh (locally with the DirectRunner, or on Dataflow).
"""
import argparse
import json
import logging
from datetime import datetime, timezone

import apache_beam as beam
from apache_beam.io.gcp.bigquery import BigQueryDisposition, WriteToBigQuery
from apache_beam.io.gcp.bigquery_tools import RetryStrategy
from apache_beam.metrics import Metrics
from apache_beam.options.pipeline_options import PipelineOptions, StandardOptions

import limpeza
import pontuacao

ERROS = "erros"
TAMANHO_MAXIMO_LOTE = 50


class _Limpar(beam.DoFn):
    def __init__(self):
        self.validos = Metrics.counter("limpeza", "eventos_validos")
        self.invalidos = Metrics.counter("limpeza", "eventos_invalidos")

    def process(self, mensagem):
        agora = datetime.now(timezone.utc)
        try:
            linha = limpeza.limpar(mensagem.data)
        except limpeza.EventoInvalido as erro:
            self.invalidos.inc()
            yield beam.pvalue.TaggedOutput(ERROS, limpeza.erro_para_bigquery(
                str(erro), mensagem.data, agora, mensagem.message_id,
                (mensagem.attributes or {}).get("transaction_id")))
            return
        self.validos.inc()
        yield limpeza.para_bigquery(linha, agora, mensagem.message_id)


class LimparEventos(beam.PTransform):
    """Splits Pub/Sub messages into valid rows and errors."""

    def expand(self, mensagens):
        return mensagens | beam.ParDo(_Limpar()).with_outputs(ERROS, main="validos")


class _Pontuar(beam.DoFn):
    """Takes a batch of rows and returns each row with the API result."""

    def __init__(self, url_api):
        self.url_api = url_api
        self.pontuadas = Metrics.counter("api", "transacoes_pontuadas")
        self.recusadas = Metrics.counter("api", "transacoes_recusadas")
        self.sem_resposta = Metrics.counter("api", "transacoes_sem_resposta")
        self.latencia = Metrics.distribution("api", "latencia_lote_ms")

    def setup(self):
        # One session per worker, reused by every batch.
        self.cliente = pontuacao.ClienteAPI(self.url_api)

    def teardown(self):
        self.cliente.fechar()

    def process(self, lote):
        agora = datetime.now(timezone.utc)
        scored_at = limpeza.timestamp_bq(agora)
        try:
            resultados, modelo, latencia_ms = self.cliente.pontuar(lote)
        except Exception as erro:
            # The API was still down after the retries: store without a score.
            self.sem_resposta.inc(len(lote))
            logging.warning("API unavailable for a batch of %d: %s", len(lote), erro)
            for linha in lote:
                yield {**linha, **pontuacao.SEM_SCORE}
                yield beam.pvalue.TaggedOutput(ERROS, limpeza.erro_para_bigquery(
                    f"falha_api:{type(erro).__name__}", json.dumps(linha), agora,
                    linha.get("pubsub_message_id"), linha.get("transaction_id")))
            return

        self.latencia.update(int(latencia_ms))
        for linha, resultado in zip(lote, resultados):
            if resultado.get("erro"):
                self.recusadas.inc()
                yield beam.pvalue.TaggedOutput(ERROS, limpeza.erro_para_bigquery(
                    f"api_recusou:{resultado['erro']}"[:500], json.dumps(linha), agora,
                    linha.get("pubsub_message_id"), linha.get("transaction_id")))
            else:
                self.pontuadas.inc()
            yield pontuacao.enriquecer(linha, resultado, modelo, latencia_ms, scored_at)


class PontuarNaAPI(beam.PTransform):
    """Groups transactions into batches and scores each batch in one API call."""

    def __init__(self, url_api):
        super().__init__()
        self.url_api = url_api

    def expand(self, linhas):
        return (linhas
                | "Agrupar em lotes" >> beam.BatchElements(min_batch_size=1, max_batch_size=TAMANHO_MAXIMO_LOTE)
                | "Chamar a API" >> beam.ParDo(_Pontuar(self.url_api)).with_outputs(ERROS, main="pontuadas"))


def _falha_de_gravacao(falha):
    """Row rejected by BigQuery: (table, row, errors)."""
    _, linha, erros = falha
    motivo = erros[0].get("reason", "desconhecido") if erros else "desconhecido"
    return limpeza.erro_para_bigquery(
        f"falha_bigquery:{motivo}", repr(linha), datetime.now(timezone.utc),
        linha.get("pubsub_message_id"), linha.get("transaction_id"))


def _gravar(tabela):
    return WriteToBigQuery(
        tabela,
        method=WriteToBigQuery.Method.STREAMING_INSERTS,
        create_disposition=BigQueryDisposition.CREATE_NEVER,   # tables are created by sql/stream/
        write_disposition=BigQueryDisposition.WRITE_APPEND,
        insert_retry_strategy=RetryStrategy.RETRY_ON_TRANSIENT_ERROR,
    )


def run(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument("--subscription", required=True,
                        help="projects/PROJECT/subscriptions/SUBSCRIPTION")
    parser.add_argument("--tabela", required=True, help="PROJECT:silver.transactions_stream")
    parser.add_argument("--tabela_erros", required=True, help="PROJECT:silver.transactions_stream_errors")
    parser.add_argument("--api_url", required=True, help="Base URL of the scoring API on Cloud Run")
    args, beam_args = parser.parse_known_args(argv)

    opcoes = PipelineOptions(beam_args, streaming=True, save_main_session=True)
    no_dataflow = opcoes.view_as(StandardOptions).runner == "DataflowRunner"

    with beam.Pipeline(options=opcoes) as p:
        mensagens = p | "Ler do Pub/Sub" >> beam.io.ReadFromPubSub(
            subscription=args.subscription,
            with_attributes=True,
            # Pub/Sub delivers each message at least once. On Dataflow, the
            # transaction_id attribute drops repeats of the same transaction.
            # The DirectRunner does not implement this option.
            id_label="transaction_id" if no_dataflow else None,
        )
        limpas = mensagens | "Limpar eventos" >> LimparEventos()
        pontuadas = limpas.validos | "Pontuar na API" >> PontuarNaAPI(args.api_url)

        gravacao = pontuadas.pontuadas | "Gravar transações" >> _gravar(args.tabela)
        recusadas = gravacao.failed_rows_with_errors | "Falhas de gravação" >> beam.Map(_falha_de_gravacao)

        ((limpas[ERROS], pontuadas[ERROS], recusadas)
         | "Juntar erros" >> beam.Flatten()
         | "Gravar erros" >> _gravar(args.tabela_erros))


if __name__ == "__main__":
    logging.getLogger().setLevel(logging.INFO)
    run()
