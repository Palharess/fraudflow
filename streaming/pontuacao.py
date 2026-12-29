"""Batched calls to the scoring API, with retries.

Plain Python (requests), without Beam: the pipeline uses this module, and tests
run without the cloud.

Efficiency and error handling:
  - one HTTP session per worker, reusing the connection across requests;
  - several transactions per request (POST /v1/score/lote) instead of one;
  - a timeout on every request;
  - retries with exponential backoff on 429 and 5xx;
  - if the API is still down after the retries, the transaction is stored
    without a score and the failure goes to the error table: no data is lost.
"""
import time

import requests
from requests.adapters import HTTPAdapter
from urllib3.util.retry import Retry

# Fields of a silver.transactions_stream row that are sent to the API.
CAMPOS_API = (
    "transaction_id", "transaction_ts", "customer_dob",
    "customer_lat", "customer_long", "merchant_lat", "merchant_long",
    "amount", "category", "city_pop",
)

# Columns that scoring adds to the row.
SEM_SCORE = {"fraud_score": None, "decisao": None, "modelo": None,
             "latencia_api_ms": None, "scored_at": None}


class ClienteAPI:
    def __init__(self, url_base, tentativas=4, espera_base=0.5, timeout=(3.05, 20)):
        self.url = url_base.rstrip("/") + "/v1/score/lote"
        self.timeout = timeout  # (connect, read), in seconds
        retentativa = Retry(
            total=tentativas,
            backoff_factor=espera_base,              # 0.5 s, 1 s, 2 s, 4 s...
            status_forcelist=(429, 500, 502, 503, 504),
            allowed_methods=frozenset({"POST"}),    # scoring is idempotent
            raise_on_status=False,
        )
        self.sessao = requests.Session()
        adaptador = HTTPAdapter(max_retries=retentativa, pool_maxsize=4)
        self.sessao.mount("https://", adaptador)
        self.sessao.mount("http://", adaptador)

    def pontuar(self, linhas):
        """Scores the rows in a single request.

        Returns (results, model, latency in ms), with the results in the same order
        as the rows. Raises an exception if the API does not answer successfully.
        """
        corpo = {"transacoes": [{campo: linha[campo] for campo in CAMPOS_API} for linha in linhas]}
        inicio = time.perf_counter()
        resposta = self.sessao.post(self.url, json=corpo, timeout=self.timeout)
        resposta.raise_for_status()
        dados = resposta.json()
        latencia_ms = (time.perf_counter() - inicio) * 1000
        resultados = dados["resultados"]
        if len(resultados) != len(linhas):
            raise ValueError(f"the API returned {len(resultados)} results for {len(linhas)} transactions")
        return resultados, dados["modelo"], latencia_ms

    def fechar(self):
        self.sessao.close()


def enriquecer(linha, resultado, modelo, latencia_ms, scored_at):
    """The Silver row with the API result attached."""
    return {
        **linha,
        "fraud_score": resultado.get("fraud_score"),
        "decisao": resultado.get("decisao"),
        "modelo": modelo,
        "latencia_api_ms": round(latencia_ms, 1),
        "scored_at": scored_at,
    }
