"""Cleaning of the transaction event: the same rules as the Silver layer.

Plain Python, without Beam: the pipeline uses these functions, and tests run
with no dependencies.

The event arrives as the generator publishes it: the source CSV fields, with
their original names and text values. The output is a row of
silver.transactions_stream, with canonical names and BigQuery types. The only
Silver rule that does not apply is is_fraud IN (0, 1): the event carries no
label.
"""
import json
import math
import re
from datetime import datetime, timezone

# Fields the event must contain, with the source CSV names.
OBRIGATORIOS = (
    "trans_num", "trans_date_trans_time", "cc_num", "merchant", "category",
    "amt", "lat", "long", "state", "city_pop", "dob", "merch_lat", "merch_long",
)


class EventoInvalido(ValueError):
    """The reason is a short code, stored in the error table."""


def _numero(evento, campo, tipo=float):
    try:
        valor = tipo(evento[campo])
    except (TypeError, ValueError, OverflowError):
        raise EventoInvalido(f"tipo_invalido:{campo}") from None
    # "inf" and "nan" convert to float without an error, and infinity would pass "value > 0".
    if not math.isfinite(valor):
        raise EventoInvalido(f"tipo_invalido:{campo}")
    return valor


def _data_hora(texto, formato, campo):
    try:
        return datetime.strptime(texto, formato)
    except (TypeError, ValueError):
        raise EventoInvalido(f"tipo_invalido:{campo}") from None


def limpar(bruto):
    """Converts the raw event (JSON as bytes or text) into a canonical row.

    Raises EventoInvalido with the reason when the event breaks a rule.
    """
    try:
        evento = json.loads(bruto)
    except ValueError:
        raise EventoInvalido("json_invalido") from None
    if not isinstance(evento, dict):
        raise EventoInvalido("json_invalido")

    ausentes = [c for c in OBRIGATORIOS if evento.get(c) in (None, "")]
    if ausentes:
        raise EventoInvalido("campo_ausente:" + ",".join(ausentes))

    # This is the transaction time, as in Silver: the model derives hour, is_night
    # and age from it. Processing time is kept in its own column.
    transaction_ts = _data_hora(evento["trans_date_trans_time"], "%Y-%m-%d %H:%M:%S",
                                "trans_date_trans_time").replace(tzinfo=timezone.utc)
    customer_dob = _data_hora(evento["dob"], "%Y-%m-%d", "dob").date()

    linha = {
        "transaction_id": str(evento["trans_num"]),
        "card_id":        str(evento["cc_num"]),
        "transaction_ts": transaction_ts,
        "amount":         _numero(evento, "amt"),
        "category":       str(evento["category"]),
        # The fraud_ prefix is an artifact of the dataset simulator, present even in
        # legitimate transactions. Silver removes it, and so does this.
        "merchant_name":  re.sub(r"^fraud_", "", str(evento["merchant"])),
        "customer_dob":   customer_dob,
        "customer_lat":   _numero(evento, "lat"),
        "customer_long":  _numero(evento, "long"),
        "customer_state": str(evento["state"]),
        "city_pop":       _numero(evento, "city_pop", int),
        "merchant_lat":   _numero(evento, "merch_lat"),
        "merchant_long":  _numero(evento, "merch_long"),
    }

    # Silver validity rules (sql/silver/10_silver_transactions.sql).
    if not linha["amount"] > 0:
        raise EventoInvalido("valor_nao_positivo")
    if not customer_dob < transaction_ts.date():
        raise EventoInvalido("nascimento_apos_transacao")
    for campo, limite in (("customer_lat", 90), ("customer_long", 180),
                          ("merchant_lat", 90), ("merchant_long", 180)):
        if not -limite <= linha[campo] <= limite:
            raise EventoInvalido(f"fora_do_intervalo:{campo}")

    linha["published_at"] = _publicado_em(evento.get("published_at"))
    return linha


def _publicado_em(texto):
    """When the generator published the event. Metadata: null if malformed."""
    try:
        return datetime.fromisoformat(texto).astimezone(timezone.utc)
    except (TypeError, ValueError):
        return None


def timestamp_bq(valor):
    return valor.strftime("%Y-%m-%d %H:%M:%S.%f+00:00") if valor else None


def para_bigquery(linha, processed_at, message_id):
    """Row of silver.transactions_stream in the BigQuery insert format."""
    return {
        **linha,
        "transaction_ts":    timestamp_bq(linha["transaction_ts"]),
        "customer_dob":      linha["customer_dob"].isoformat(),
        "published_at":      timestamp_bq(linha["published_at"]),
        "processed_at":      timestamp_bq(processed_at),
        "pubsub_message_id": message_id,
    }


def erro_para_bigquery(motivo, bruto, processed_at, message_id, transaction_id=None):
    """Row of silver.transactions_stream_errors.

    The id comes from the event itself; if it is not readable JSON, from the
    message attribute, passed in transaction_id.
    """
    texto = bruto.decode("utf-8", errors="replace") if isinstance(bruto, bytes) else str(bruto)
    try:
        transaction_id = json.loads(texto).get("trans_num") or transaction_id
    except (ValueError, AttributeError):
        pass
    return {
        "processed_at":      timestamp_bq(processed_at),
        "error_reason":      motivo,
        "transaction_id":    str(transaction_id) if transaction_id is not None else None,
        "raw_payload":       texto[:10_000],
        "pubsub_message_id": message_id,
    }
