"""Pipeline de streaming do FraudFlow: Pub/Sub → limpeza → API de fraude → BigQuery.

    Pub/Sub (transactions)
        → LimparEventos: tipagem, nomes canônicos, regras da Silver
            → inválidos → silver.transactions_stream_errors (com o motivo)
        → PontuarNaAPI: lotes de transações → POST /v1/score/lote no Cloud Run
            → fraud_score, decisão e modelo anexados a cada transação
        → silver.transactions_stream

Se a API recusar uma transação, ou seguir fora depois das retentativas, a
transação é gravada mesmo assim, sem score, e o motivo vai para a tabela de
erros. Uma falha de gravação no BigQuery também vai para a tabela de erros, em
vez de travar o pipeline. As regras de limpeza ficam em limpeza.py, e a chamada
à API, em pontuacao.py.

Execução: streaming/run.sh (local com DirectRunner ou no Dataflow).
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
    """Separa as mensagens do Pub/Sub em linhas válidas e erros."""

    def expand(self, mensagens):
        return mensagens | beam.ParDo(_Limpar()).with_outputs(ERROS, main="validos")


class _Pontuar(beam.DoFn):
    """Recebe um lote de linhas e devolve cada linha com o resultado da API."""

    def __init__(self, url_api):
        self.url_api = url_api
        self.pontuadas = Metrics.counter("api", "transacoes_pontuadas")
        self.recusadas = Metrics.counter("api", "transacoes_recusadas")
        self.sem_resposta = Metrics.counter("api", "transacoes_sem_resposta")
        self.latencia = Metrics.distribution("api", "latencia_lote_ms")

    def setup(self):
        # Uma sessão por worker, reaproveitada por todos os lotes.
        self.cliente = pontuacao.ClienteAPI(self.url_api)

    def teardown(self):
        self.cliente.fechar()

    def process(self, lote):
        agora = datetime.now(timezone.utc)
        scored_at = limpeza.timestamp_bq(agora)
        try:
            resultados, modelo, latencia_ms = self.cliente.pontuar(lote)
        except Exception as erro:
            # A API seguiu fora depois das retentativas: grava sem score.
            self.sem_resposta.inc(len(lote))
            logging.warning("API indisponível para um lote de %d: %s", len(lote), erro)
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
    """Agrupa as transações em lotes e pontua cada lote numa chamada à API."""

    def __init__(self, url_api):
        super().__init__()
        self.url_api = url_api

    def expand(self, linhas):
        return (linhas
                | "Agrupar em lotes" >> beam.BatchElements(min_batch_size=1, max_batch_size=TAMANHO_MAXIMO_LOTE)
                | "Chamar a API" >> beam.ParDo(_Pontuar(self.url_api)).with_outputs(ERROS, main="pontuadas"))


def _falha_de_gravacao(falha):
    """Linha recusada pelo BigQuery: (tabela, linha, erros)."""
    _, linha, erros = falha
    motivo = erros[0].get("reason", "desconhecido") if erros else "desconhecido"
    return limpeza.erro_para_bigquery(
        f"falha_bigquery:{motivo}", repr(linha), datetime.now(timezone.utc),
        linha.get("pubsub_message_id"), linha.get("transaction_id"))


def _gravar(tabela):
    return WriteToBigQuery(
        tabela,
        method=WriteToBigQuery.Method.STREAMING_INSERTS,
        create_disposition=BigQueryDisposition.CREATE_NEVER,   # tabelas criadas pelo sql/stream/
        write_disposition=BigQueryDisposition.WRITE_APPEND,
        insert_retry_strategy=RetryStrategy.RETRY_ON_TRANSIENT_ERROR,
    )


def run(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument("--subscription", required=True,
                        help="projects/PROJETO/subscriptions/ASSINATURA")
    parser.add_argument("--tabela", required=True, help="PROJETO:silver.transactions_stream")
    parser.add_argument("--tabela_erros", required=True, help="PROJETO:silver.transactions_stream_errors")
    parser.add_argument("--api_url", required=True, help="URL base da API de pontuação no Cloud Run")
    args, beam_args = parser.parse_known_args(argv)

    opcoes = PipelineOptions(beam_args, streaming=True, save_main_session=True)
    no_dataflow = opcoes.view_as(StandardOptions).runner == "DataflowRunner"

    with beam.Pipeline(options=opcoes) as p:
        mensagens = p | "Ler do Pub/Sub" >> beam.io.ReadFromPubSub(
            subscription=args.subscription,
            with_attributes=True,
            # O Pub/Sub entrega cada mensagem pelo menos uma vez. No Dataflow,
            # o atributo transaction_id descarta reenvios da mesma transação.
            # O DirectRunner não implementa essa opção.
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
