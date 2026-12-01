"""Painel do FraudFlow: as transações do streaming em tempo real e um botão que
manda uma fraude de verdade pelo pipeline.

A página (estatico/) consulta /api/painel a cada poucos segundos. Tudo vem das
views da Gold (sql/ops/51_gold_stream.sql) e dos registros do n8n: o painel só
lê, com uma exceção, o botão.

O botão "Enviar fraude" sorteia uma fraude confirmada (rótulo do holdout) que já
passou pelo streaming, de preferência uma que o modelo bloqueou, e a publica de
novo no Pub/Sub com um id novo (demo-...). Ela percorre o caminho inteiro:
Dataflow, API de fraude, BigQuery e o e-mail de alerta do n8n. A página
acompanha cada etapa por /api/transacao/{id}.
"""
import json
import os
import re
import threading
import time
import urllib.request
import uuid
from concurrent.futures import ThreadPoolExecutor
from contextlib import asynccontextmanager
from datetime import date, datetime, timezone
from pathlib import Path

from fastapi import FastAPI, HTTPException, Query
from fastapi.responses import FileResponse
from fastapi.staticfiles import StaticFiles
from google.cloud import bigquery, pubsub_v1

PROJETO = os.environ.get("PROJECT_ID", "fraudflow-pdm-gps")
REGIAO = os.environ.get("REGION", "us-central1")
TOPICO = os.environ.get("TOPICO", "transactions")
API_URL = os.environ.get("API_URL", "")
INTERVALO_ENVIO_S = 10
ESTATICO = Path(__file__).parent / "estatico"
ID_VALIDO = re.compile(r"^[A-Za-z0-9_-]{1,64}$")

POR_MINUTO = f"""
SELECT * FROM `{PROJETO}.gold.vw_stream_por_minuto`
WHERE minuto >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL @minutos MINUTE)
ORDER BY minuto"""

# As 50 últimas barradas (REVISAR e BLOQUEAR) e as 50 últimas das demais, numa
# leitura só. A 5 transações/s, as 50 últimas no geral cobrem 10 segundos e
# quase nunca teriam uma barrada; assim a janela inteira de barradas aparece.
RECENTES = f"""
SELECT transaction_id, decisao, fraud_score, amount, category, merchant_name, customer_state,
       RIGHT(card_id, 4) AS cartao_final, transaction_ts, processed_at, latencia_api_ms, atraso_s
FROM `{PROJETO}.gold.vw_stream_decisoes`
WHERE processed_at >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL @minutos MINUTE)
QUALIFY ROW_NUMBER() OVER (
          PARTITION BY IFNULL(decisao IN ('REVISAR', 'BLOQUEAR'), FALSE)
          ORDER BY processed_at DESC
        ) <= 50
ORDER BY processed_at DESC"""

# Uma transação e, se o n8n já avisou, quando foi o e-mail.
TRANSACAO = f"""
SELECT d.transaction_id, d.decisao, d.fraud_score, d.modelo, d.amount, d.category, d.merchant_name,
       d.published_at, d.processed_at, d.scored_at, d.latencia_api_ms, d.atraso_s,
       e.enviado_em AS alerta_enviado_em
FROM `{PROJETO}.gold.vw_stream_decisoes` AS d
LEFT JOIN `{PROJETO}.ops.alertas_enviados` AS e USING (transaction_id)
WHERE d.transaction_id = @id
LIMIT 1"""

# Uma fraude confirmada que já passou pelo streaming; primeiro as bloqueadas.
FRAUDE = f"""
SELECT s.*
FROM `{PROJETO}.silver.transactions_stream` AS s
JOIN `{PROJETO}.bronze.rotulos_holdout` AS r USING (transaction_id)
WHERE r.is_fraud = 1 AND s.fraud_score IS NOT NULL
ORDER BY IF(s.decisao = 'BLOQUEAR', 0, 1), RAND()
LIMIT 1"""


@asynccontextmanager
async def ciclo_de_vida(app):
    app.state.bq = bigquery.Client(project=PROJETO, location=REGIAO)
    app.state.pubsub = pubsub_v1.PublisherClient()
    app.state.topico = app.state.pubsub.topic_path(PROJETO, TOPICO)
    app.state.paralelo = ThreadPoolExecutor(max_workers=4)
    app.state.limiares = {"valor": None, "lido_em": 0.0}
    app.state.ultimo_envio = 0.0
    app.state.trava_envio = threading.Lock()
    yield
    app.state.paralelo.shutdown()


app = FastAPI(title="FraudFlow · painel", version="1.0", lifespan=ciclo_de_vida)
app.mount("/estatico", StaticFiles(directory=ESTATICO), name="estatico")


@app.middleware("http")
async def sem_cache_velho(request, chamar):
    # A página e seus arquivos são revalidados a cada carga (ETag): depois de um
    # deploy, ninguém fica com o CSS ou o JavaScript da versão anterior.
    resposta = await chamar(request)
    if request.url.path == "/" or request.url.path.startswith("/estatico/"):
        resposta.headers["Cache-Control"] = "no-cache"
    return resposta


def _consultar(sql, **parametros):
    tipos = {int: "INT64", str: "STRING"}
    configuracao = bigquery.QueryJobConfig(query_parameters=[
        bigquery.ScalarQueryParameter(nome, tipos[type(valor)], valor) for nome, valor in parametros.items()])
    return [_serializavel(dict(l)) for l in app.state.bq.query_and_wait(sql, job_config=configuracao)]


def _serializavel(linha):
    return {k: v.isoformat() if isinstance(v, (datetime, date)) else v for k, v in linha.items()}


def _limiares():
    """Os limiares da decisão, lidos do /health da API de fraude a cada 5 min.
    Sem resposta da API, o painel segue sem eles (a página não desenha as faixas)."""
    cache = app.state.limiares
    if API_URL and time.monotonic() - cache["lido_em"] > 300:
        try:
            with urllib.request.urlopen(f"{API_URL}/health", timeout=5) as resposta:
                cache["valor"] = json.load(resposta).get("limiares")
        except Exception:
            pass
        cache["lido_em"] = time.monotonic()
    return cache["valor"]


@app.get("/")
def pagina():
    return FileResponse(ESTATICO / "index.html")


@app.get("/health")
def saude():
    return {"status": "ok"}


@app.get("/api/painel")
def painel(minutos: int = Query(30, ge=5, le=180)):
    # As duas consultas em paralelo: a página espera a mais lenta, não a soma.
    por_minuto = app.state.paralelo.submit(_consultar, POR_MINUTO, minutos=minutos)
    recentes = app.state.paralelo.submit(_consultar, RECENTES, minutos=minutos)
    return {
        "atualizado_em": datetime.now(timezone.utc).isoformat(),
        "limiares": _limiares(),
        "por_minuto": por_minuto.result(),
        "recentes": recentes.result(),
    }


@app.get("/api/transacao/{transaction_id}")
def transacao(transaction_id: str):
    if not ID_VALIDO.match(transaction_id):
        raise HTTPException(422, "id de transação inválido")
    linhas = _consultar(TRANSACAO, id=transaction_id)
    return {"encontrada": bool(linhas), **(linhas[0] if linhas else {})}


@app.post("/api/fraude")
def enviar_fraude():
    # Um envio por vez: o botão é para demonstração, não um gerador.
    with app.state.trava_envio:
        espera = INTERVALO_ENVIO_S - (time.monotonic() - app.state.ultimo_envio)
        if espera > 0:
            raise HTTPException(429, f"Aguarde {espera:.0f} s para enviar outra fraude.")
        app.state.ultimo_envio = time.monotonic()

    linhas = list(app.state.bq.query_and_wait(FRAUDE))
    if not linhas:
        raise HTTPException(409, "Ainda não há fraude confirmada no streaming para reenviar.")
    s = linhas[0]
    novo_id = f"demo-{uuid.uuid4().hex[:24]}"
    # O evento volta ao formato do gerador: nomes e texto do CSV de origem. O
    # horário da transação é o original: dele saem hora e período do modelo.
    evento = {
        "trans_num": novo_id,
        "trans_date_trans_time": s["transaction_ts"].strftime("%Y-%m-%d %H:%M:%S"),
        "cc_num": s["card_id"],
        "merchant": s["merchant_name"],
        "category": s["category"],
        "amt": str(s["amount"]),
        "lat": str(s["customer_lat"]),
        "long": str(s["customer_long"]),
        "state": s["customer_state"],
        "city_pop": str(s["city_pop"]),
        "dob": s["customer_dob"].isoformat(),
        "merch_lat": str(s["merchant_lat"]),
        "merch_long": str(s["merchant_long"]),
        "published_at": datetime.now(timezone.utc).isoformat(timespec="milliseconds"),
    }
    app.state.pubsub.publish(app.state.topico, json.dumps(evento).encode(),
                             transaction_id=novo_id, fonte="painel-demo").result(timeout=30)
    return {
        "transaction_id": novo_id,
        "copia_de": s["transaction_id"],
        "decisao_original": s["decisao"],
        "score_original": s["fraud_score"],
        "amount": s["amount"],
        "category": s["category"],
        "merchant_name": s["merchant_name"],
        "customer_state": s["customer_state"],
        "publicada_em": evento["published_at"],
    }
