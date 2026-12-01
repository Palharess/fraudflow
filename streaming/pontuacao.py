"""Chamada à API de pontuação, em lote, com retentativas.

Python puro (requests), sem o Beam: o pipeline usa este módulo, e os testes
rodam sem nuvem.

Eficiência e tratamento de erros:
  - uma sessão HTTP por worker, reaproveitando a conexão entre requisições;
  - várias transações por requisição (POST /v1/score/lote), em vez de uma;
  - tempo limite em toda requisição;
  - retentativa com espera exponencial em 429 e 5xx;
  - se a API seguir fora depois das retentativas, a transação é gravada sem
    score, e a falha vai para a tabela de erros: nenhum dado se perde.
"""
import time

import requests
from requests.adapters import HTTPAdapter
from urllib3.util.retry import Retry

# Campos de uma linha da silver.transactions_stream que a API recebe.
CAMPOS_API = (
    "transaction_id", "transaction_ts", "customer_dob",
    "customer_lat", "customer_long", "merchant_lat", "merchant_long",
    "amount", "category", "city_pop",
)

# Colunas que a pontuação acrescenta à linha.
SEM_SCORE = {"fraud_score": None, "decisao": None, "modelo": None,
             "latencia_api_ms": None, "scored_at": None}


class ClienteAPI:
    def __init__(self, url_base, tentativas=4, espera_base=0.5, timeout=(3.05, 20)):
        self.url = url_base.rstrip("/") + "/v1/score/lote"
        self.timeout = timeout  # (conexão, resposta), em segundos
        retentativa = Retry(
            total=tentativas,
            backoff_factor=espera_base,              # 0,5 s, 1 s, 2 s, 4 s...
            status_forcelist=(429, 500, 502, 503, 504),
            allowed_methods=frozenset({"POST"}),    # pontuar é idempotente
            raise_on_status=False,
        )
        self.sessao = requests.Session()
        adaptador = HTTPAdapter(max_retries=retentativa, pool_maxsize=4)
        self.sessao.mount("https://", adaptador)
        self.sessao.mount("http://", adaptador)

    def pontuar(self, linhas):
        """Pontua as linhas numa requisição só.

        Devolve (resultados, modelo, latência em ms), com os resultados na mesma
        ordem das linhas. Levanta exceção se a API não responder com sucesso.
        """
        corpo = {"transacoes": [{campo: linha[campo] for campo in CAMPOS_API} for linha in linhas]}
        inicio = time.perf_counter()
        resposta = self.sessao.post(self.url, json=corpo, timeout=self.timeout)
        resposta.raise_for_status()
        dados = resposta.json()
        latencia_ms = (time.perf_counter() - inicio) * 1000
        resultados = dados["resultados"]
        if len(resultados) != len(linhas):
            raise ValueError(f"a API devolveu {len(resultados)} resultados para {len(linhas)} transações")
        return resultados, dados["modelo"], latencia_ms

    def fechar(self):
        self.sessao.close()


def enriquecer(linha, resultado, modelo, latencia_ms, scored_at):
    """A linha da Silver com o resultado da API anexado."""
    return {
        **linha,
        "fraud_score": resultado.get("fraud_score"),
        "decisao": resultado.get("decisao"),
        "modelo": modelo,
        "latencia_api_ms": round(latencia_ms, 1),
        "scored_at": scored_at,
    }
