"""Gerador de eventos do FraudFlow: reproduz o fraudTest.csv no Pub/Sub.

As transações são publicadas na ordem do arquivo, que é cronológica, e
continuam a linha do tempo de onde o histórico (fraudTrain) para. Cada linha
vira um evento JSON com os campos de origem, nos nomes e no formato de texto do
CSV: a tipagem e a limpeza são trabalho do pipeline. Ficam de fora o rótulo
is_fraud, os dados pessoais (nome, endereço, gênero, profissão) e o unix_time.

O horário da transação é o original. O horário real da publicação vai no campo
published_at.

Com --invalidos N, o gerador intercala N eventos inválidos sintéticos, com ids
próprios, para demonstrar a tabela de erros. As transações reais não são
alteradas.

Com --cursor gs://.../cursor.json (ou a variável GERADOR_CURSOR), o gerador
começa na linha guardada ali e, ao terminar, grava a próxima. É assim que ele
roda como Cloud Run Job (producer/deploy.sh): cada execução continua de onde a
anterior parou. O cursor só avança sobre o que o Pub/Sub confirmou; se a
publicação falhar no meio, a próxima execução repete as linhas sem
confirmação, e as repetições são descartadas adiante (atributo transaction_id
no Dataflow e a view da Gold).

Uso:
    python publisher.py --taxa 20 --limite 2000
    python publisher.py --taxa 20 --limite 2000 --invalidos 12
    python publisher.py --inicio 2000 --taxa 50          # continua de onde parou
    python publisher.py --simular --limite 3             # só imprime, não publica
    python publisher.py --cursor gs://B/gerador/cursor.json --duracao 600 --taxa 5
"""
import argparse
import csv
import json
import os
import signal
import sys
import time
import uuid
from datetime import datetime, timezone
from itertools import islice

ORIGEM = "gs://fraudflow-pdm-gps-data/holdout/fraudTest.csv"

# Campos publicados, com os nomes do CSV de origem.
CAMPOS = (
    "trans_num", "trans_date_trans_time", "cc_num", "merchant", "category",
    "amt", "lat", "long", "state", "city_pop", "dob", "merch_lat", "merch_long",
)

# Eventos inválidos de teste: o motivo que o pipeline deve registrar e como o
# evento é estragado. O último não é nem JSON.
INVALIDOS = (
    ("valor_nao_positivo",                   lambda e: {**e, "amt": "-12.50"}),
    ("tipo_invalido:trans_date_trans_time",  lambda e: {**e, "trans_date_trans_time": "2020-13-45 25:61:00"}),
    ("fora_do_intervalo:customer_lat",       lambda e: {**e, "lat": "123.45"}),
    ("campo_ausente:amt",                    lambda e: {k: v for k, v in e.items() if k != "amt"}),
    ("nascimento_apos_transacao",            lambda e: {**e, "dob": "2030-01-01"}),
    ("json_invalido",                        None),
)


def _blob(caminho):
    from google.cloud import storage

    bucket, _, nome = caminho.removeprefix("gs://").partition("/")
    return storage.Client().bucket(bucket).blob(nome)


def ler_cursor(caminho):
    """Próxima linha a publicar, guardada pela execução anterior (0 se não houver)."""
    blob = _blob(caminho)
    if not blob.exists():
        return 0
    return int(json.loads(blob.download_as_text())["proxima_linha"])


def gravar_cursor(caminho, proxima_linha):
    _blob(caminho).upload_from_string(
        json.dumps({"proxima_linha": proxima_linha, "gravado_em": agora()}),
        content_type="application/json")


def linhas_csv(origem):
    """Lê o CSV linha a linha, sem baixar o arquivo inteiro."""
    if origem.startswith("gs://"):
        from google.cloud import storage

        bucket, _, nome = origem.removeprefix("gs://").partition("/")
        # Blocos de 1 MiB (~3.800 transações). O padrão da biblioteca é 40 MiB,
        # e o primeiro evento esperava o bloco inteiro chegar.
        arquivo = storage.Client().bucket(bucket).blob(nome).open(
            "r", encoding="utf-8", newline="", chunk_size=1024 * 1024)
    else:
        arquivo = open(origem, encoding="utf-8", newline="")
    with arquivo:
        yield from csv.DictReader(arquivo)


def agora():
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds")


def evento_valido(linha):
    return {**{c: linha[c] for c in CAMPOS}, "published_at": agora()}


def evento_invalido(base, numero):
    """O n-ésimo evento inválido, a partir de um evento real copiado."""
    motivo, estragar = INVALIDOS[numero % len(INVALIDOS)]
    transaction_id = f"teste-invalido-{uuid.uuid4().hex[:12]}"
    if estragar is None:
        dados = f'{{"trans_num": "{transaction_id}", "amt": '.encode()   # JSON cortado
    else:
        dados = json.dumps(estragar({**base, "trans_num": transaction_id, "published_at": agora()})).encode()
    return transaction_id, motivo, dados


class Destino:
    """Publica no Pub/Sub, ou só imprime com --simular."""

    def __init__(self, projeto, topico, simular):
        self.simular = simular
        self.pendentes = []           # (futuro, é transação real?)
        self.validos_confirmados = 0  # transações reais que o Pub/Sub confirmou
        if not simular:
            from google.cloud import pubsub_v1

            self.cliente = pubsub_v1.PublisherClient(
                batch_settings=pubsub_v1.types.BatchSettings(max_messages=100, max_latency=0.05))
            self.topico = self.cliente.topic_path(projeto, topico)

    def publicar(self, dados, valido, **atributos):
        if self.simular:
            print(dados.decode(), atributos)
            self.validos_confirmados += valido
            return
        self.pendentes.append((self.cliente.publish(self.topico, dados, **atributos), valido))
        if len(self.pendentes) >= 500:
            self.confirmar()

    def confirmar(self):
        """Espera o Pub/Sub confirmar o que foi enviado, em ordem. Uma falha
        interrompe; o que veio antes dela continua contado como confirmado."""
        for i, (futuro, valido) in enumerate(self.pendentes):
            try:
                futuro.result(timeout=60)
            except Exception:
                del self.pendentes[:i]
                raise
            self.validos_confirmados += valido
        self.pendentes.clear()


def _interromper(*_):
    # O Cloud Run manda SIGTERM ao parar um job: vira o mesmo caminho do Ctrl+C,
    # que confirma o que está pendente e grava o cursor.
    raise KeyboardInterrupt


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--projeto", default="fraudflow-pdm-gps")
    parser.add_argument("--topico", default="transactions")
    parser.add_argument("--origem", default=ORIGEM, help="CSV no GCS (gs://...) ou local")
    parser.add_argument("--taxa", type=float, default=20, help="eventos por segundo")
    parser.add_argument("--limite", type=int, default=None, help="quantas transações publicar")
    parser.add_argument("--inicio", type=int, default=None,
                        help="pula as N primeiras linhas (padrão: o cursor, ou 0)")
    parser.add_argument("--cursor", default=os.environ.get("GERADOR_CURSOR"),
                        help="gs://.../cursor.json: de onde começar e onde gravar até onde foi")
    parser.add_argument("--duracao", type=float, default=None, help="para depois de N segundos")
    parser.add_argument("--invalidos", type=int, default=0, help="eventos inválidos de teste a intercalar")
    parser.add_argument("--intervalo-invalidos", type=int, default=25,
                        help="um inválido a cada N transações válidas")
    parser.add_argument("--simular", action="store_true", help="imprime em vez de publicar")
    args = parser.parse_args()

    if args.inicio is None:
        args.inicio = ler_cursor(args.cursor) if args.cursor else 0
    signal.signal(signal.SIGTERM, _interromper)

    destino = Destino(args.projeto, args.topico, args.simular)
    fim = args.inicio + args.limite if args.limite is not None else None
    validos = invalidos = fora_de_ordem = 0
    primeira = ultima = None
    inicio = time.monotonic()
    proximo_envio = None

    print(f"Publicando {args.origem} → {args.topico} a {args.taxa:g} eventos/s "
          f"(linhas {args.inicio} a {fim if fim is not None else 'fim'})", file=sys.stderr)
    try:
        for linha in islice(linhas_csv(args.origem), args.inicio, fim):
            if args.duracao is not None and proximo_envio is not None \
                    and time.monotonic() - inicio >= args.duracao:
                break
            if proximo_envio is None:
                print(f"  primeira linha lida em {time.monotonic() - inicio:.1f} s", file=sys.stderr)
                inicio = proximo_envio = time.monotonic()
            evento = evento_valido(linha)
            if ultima is not None and evento["trans_date_trans_time"] < ultima:
                fora_de_ordem += 1
            primeira = primeira or evento["trans_date_trans_time"]
            ultima = evento["trans_date_trans_time"]

            # O atributo transaction_id permite ao Dataflow descartar reenvios.
            destino.publicar(json.dumps(evento).encode(), valido=True,
                             transaction_id=evento["trans_num"], fonte="replay-fraudTest")
            validos += 1

            com_invalido = invalidos < args.invalidos and validos % args.intervalo_invalidos == 0
            if com_invalido:
                transaction_id, motivo, dados = evento_invalido(evento, invalidos)
                destino.publicar(dados, valido=False, transaction_id=transaction_id,
                                 fonte="teste-invalido", motivo_esperado=motivo)
                invalidos += 1

            # Ritmo constante. Se a leitura do arquivo atrasou (um bloco novo
            # chegando do GCS), o ritmo recomeça dali, sem rajada para compensar.
            proximo_envio += (2 if com_invalido else 1) / args.taxa
            espera = proximo_envio - time.monotonic()
            if espera > 0:
                time.sleep(espera)
            elif espera < -1:
                proximo_envio = time.monotonic()
            if validos % 200 == 0:
                print(f"  {validos} transações · última de {ultima}", file=sys.stderr)
    except KeyboardInterrupt:
        print("\nInterrompido.", file=sys.stderr)
    finally:
        try:
            destino.confirmar()
        finally:
            proxima = args.inicio + destino.validos_confirmados
            if args.cursor and not args.simular:
                gravar_cursor(args.cursor, proxima)
                print(f"Cursor gravado em {args.cursor}: próxima linha {proxima}", file=sys.stderr)

    segundos = time.monotonic() - inicio
    print(f"\n{validos} transações e {invalidos} inválidos de teste em {segundos:.0f} s "
          f"({(validos + invalidos) / max(segundos, 1e-9):.1f}/s)", file=sys.stderr)
    print(f"Período reproduzido: {primeira} → {ultima}", file=sys.stderr)
    if fora_de_ordem:
        print(f"Atenção: {fora_de_ordem} transações fora de ordem cronológica", file=sys.stderr)
    print(f"Para continuar: --inicio {proxima}", file=sys.stderr)


if __name__ == "__main__":
    main()
