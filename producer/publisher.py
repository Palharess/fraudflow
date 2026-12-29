"""FraudFlow event generator: replays fraudTest.csv into Pub/Sub.

Transactions are published in file order, which is chronological, and continue the
timeline from where the history (fraudTrain) stops. Each row becomes a JSON event
with the source fields, using the names and text format of the CSV: typing and
cleaning are the pipeline's job. Left out: the is_fraud label, personal data (name,
address, gender, job) and unix_time.

The transaction time is the original one. The actual publishing time goes in the
published_at field.

With --invalidos N, the generator mixes in N synthetic invalid events, with their own
ids, to exercise the error table. Real transactions are not altered.

With --cursor gs://.../cursor.json (or the GERADOR_CURSOR variable), the generator
starts at the row stored there and, when it finishes, saves the next one. This is how
it runs as a Cloud Run Job (producer/deploy.sh): each execution continues where the
previous one stopped. The cursor only advances over what Pub/Sub has confirmed; if
publishing fails midway, the next execution repeats the unconfirmed rows, and the
repeats are dropped downstream (transaction_id attribute in Dataflow and the Gold
view).

Usage:
    python publisher.py --taxa 20 --limite 2000
    python publisher.py --taxa 20 --limite 2000 --invalidos 12
    python publisher.py --inicio 2000 --taxa 50          # continue from a given row
    python publisher.py --simular --limite 3             # only print, do not publish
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

# Published fields, with the source CSV names.
CAMPOS = (
    "trans_num", "trans_date_trans_time", "cc_num", "merchant", "category",
    "amt", "lat", "long", "state", "city_pop", "dob", "merch_lat", "merch_long",
)

# Invalid test events: the reason the pipeline is expected to record and how the
# event is broken. The last one is not even JSON.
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
    """Next row to publish, saved by the previous execution (0 if there is none)."""
    blob = _blob(caminho)
    if not blob.exists():
        return 0
    return int(json.loads(blob.download_as_text())["proxima_linha"])


def gravar_cursor(caminho, proxima_linha):
    _blob(caminho).upload_from_string(
        json.dumps({"proxima_linha": proxima_linha, "gravado_em": agora()}),
        content_type="application/json")


def linhas_csv(origem):
    """Reads the CSV row by row, without downloading the whole file."""
    if origem.startswith("gs://"):
        from google.cloud import storage

        bucket, _, nome = origem.removeprefix("gs://").partition("/")
        # 1 MiB chunks (~3,800 transactions). The library default is 40 MiB, and the
        # first event had to wait for the whole chunk.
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
    """The nth invalid event, built from a copy of a real one."""
    motivo, estragar = INVALIDOS[numero % len(INVALIDOS)]
    transaction_id = f"teste-invalido-{uuid.uuid4().hex[:12]}"
    if estragar is None:
        dados = f'{{"trans_num": "{transaction_id}", "amt": '.encode()   # truncated JSON
    else:
        dados = json.dumps(estragar({**base, "trans_num": transaction_id, "published_at": agora()})).encode()
    return transaction_id, motivo, dados


class Destino:
    """Publishes to Pub/Sub, or only prints with --simular."""

    def __init__(self, projeto, topico, simular):
        self.simular = simular
        self.pendentes = []           # (future, is it a real transaction?)
        self.validos_confirmados = 0  # real transactions Pub/Sub has confirmed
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
        """Waits for Pub/Sub to confirm what was sent, in order. A failure interrupts;
        what came before it still counts as confirmed."""
        for i, (futuro, valido) in enumerate(self.pendentes):
            try:
                futuro.result(timeout=60)
            except Exception:
                del self.pendentes[:i]
                raise
            self.validos_confirmados += valido
        self.pendentes.clear()


def _interromper(*_):
    # Cloud Run sends SIGTERM when it stops a job: take the same path as Ctrl+C,
    # which confirms what is pending and saves the cursor.
    raise KeyboardInterrupt


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--projeto", default="fraudflow-pdm-gps")
    parser.add_argument("--topico", default="transactions")
    parser.add_argument("--origem", default=ORIGEM, help="CSV in GCS (gs://...) or local")
    parser.add_argument("--taxa", type=float, default=20, help="events per second")
    parser.add_argument("--limite", type=int, default=None, help="how many transactions to publish")
    parser.add_argument("--inicio", type=int, default=None,
                        help="skips the first N rows (default: the cursor, or 0)")
    parser.add_argument("--cursor", default=os.environ.get("GERADOR_CURSOR"),
                        help="gs://.../cursor.json: where to start from and where to save the progress")
    parser.add_argument("--duracao", type=float, default=None, help="stops after N seconds")
    parser.add_argument("--invalidos", type=int, default=0, help="invalid test events to mix in")
    parser.add_argument("--intervalo-invalidos", type=int, default=25,
                        help="one invalid event every N valid transactions")
    parser.add_argument("--simular", action="store_true", help="prints instead of publishing")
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

    print(f"Publishing {args.origem} → {args.topico} at {args.taxa:g} events/s "
          f"(rows {args.inicio} to {fim if fim is not None else 'end'})", file=sys.stderr)
    try:
        for linha in islice(linhas_csv(args.origem), args.inicio, fim):
            if args.duracao is not None and proximo_envio is not None \
                    and time.monotonic() - inicio >= args.duracao:
                break
            if proximo_envio is None:
                print(f"  first row read in {time.monotonic() - inicio:.1f} s", file=sys.stderr)
                inicio = proximo_envio = time.monotonic()
            evento = evento_valido(linha)
            if ultima is not None and evento["trans_date_trans_time"] < ultima:
                fora_de_ordem += 1
            primeira = primeira or evento["trans_date_trans_time"]
            ultima = evento["trans_date_trans_time"]

            # The transaction_id attribute lets Dataflow drop repeats.
            destino.publicar(json.dumps(evento).encode(), valido=True,
                             transaction_id=evento["trans_num"], fonte="replay-fraudTest")
            validos += 1

            com_invalido = invalidos < args.invalidos and validos % args.intervalo_invalidos == 0
            if com_invalido:
                transaction_id, motivo, dados = evento_invalido(evento, invalidos)
                destino.publicar(dados, valido=False, transaction_id=transaction_id,
                                 fonte="teste-invalido", motivo_esperado=motivo)
                invalidos += 1

            # Steady pace. If reading the file was slow (a new chunk coming from GCS),
            # the pace restarts from there, with no burst to catch up.
            proximo_envio += (2 if com_invalido else 1) / args.taxa
            espera = proximo_envio - time.monotonic()
            if espera > 0:
                time.sleep(espera)
            elif espera < -1:
                proximo_envio = time.monotonic()
            if validos % 200 == 0:
                print(f"  {validos} transactions · latest from {ultima}", file=sys.stderr)
    except KeyboardInterrupt:
        print("\nInterrupted.", file=sys.stderr)
    finally:
        try:
            destino.confirmar()
        finally:
            proxima = args.inicio + destino.validos_confirmados
            if args.cursor and not args.simular:
                gravar_cursor(args.cursor, proxima)
                print(f"Cursor saved to {args.cursor}: next row {proxima}", file=sys.stderr)

    segundos = time.monotonic() - inicio
    print(f"\n{validos} transactions and {invalidos} invalid test events in {segundos:.0f} s "
          f"({(validos + invalidos) / max(segundos, 1e-9):.1f}/s)", file=sys.stderr)
    print(f"Replayed period: {primeira} → {ultima}", file=sys.stderr)
    if fora_de_ordem:
        print(f"Warning: {fora_de_ordem} transactions out of chronological order", file=sys.stderr)
    print(f"To continue: --inicio {proxima}", file=sys.stderr)


if __name__ == "__main__":
    main()
