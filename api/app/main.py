"""API de pontuação de fraude do FraudFlow."""
import os
import time
from contextlib import asynccontextmanager

from fastapi import FastAPI, Request
from pydantic import ValidationError

from .modelo import CAMPOS, ModeloBigQuery, ModeloLocal
from .politica import Politica
from .schemas import PedidoLote, Pontuacao, RespostaLote, ResultadoLote, Transacao


def carregar_modelo():
    """BACKEND=local (padrão): modelo no container. BACKEND=bigquery: ML.PREDICT."""
    backend = os.environ.get("BACKEND", "local")
    if backend == "local":
        return ModeloLocal(os.environ.get("MODELO_DIR", "/app/modelo"))
    if backend == "bigquery":
        return ModeloBigQuery(os.environ["PROJECT_ID"])
    raise ValueError(f"BACKEND desconhecido: {backend!r}")


@asynccontextmanager
async def lifespan(app):
    # O modelo é carregado uma vez, antes de o servidor aceitar conexões. No
    # Cloud Run, a instância só recebe tráfego depois disso.
    app.state.modelo = carregar_modelo()
    app.state.politica = Politica.do_ambiente()
    yield


app = FastAPI(title="FraudFlow API", version="3.0", lifespan=lifespan)


@app.get("/health")
def health(request: Request):
    modelo, politica = request.app.state.modelo, request.app.state.politica
    return {"status": "ok", "backend": modelo.backend, "modelo": modelo.versao,
            "limiares": {"revisar": politica.revisar, "bloquear": politica.bloquear}}


@app.post("/v1/score", response_model=Pontuacao)
def score(transacao: Transacao, request: Request):
    modelo, politica = request.app.state.modelo, request.app.state.politica
    inicio = time.perf_counter()
    fraud_score = modelo.pontuar([transacao.model_dump(include=set(CAMPOS))])[0]
    return Pontuacao(
        transaction_id=transacao.transaction_id,
        fraud_score=round(fraud_score, 6),
        decisao=politica.decidir(fraud_score),
        modelo=modelo.versao,
        backend=modelo.backend,
        latencia_ms=round((time.perf_counter() - inicio) * 1000, 2),
    )


def _motivo(erro):
    """Resumo de um erro de validação: 'campo: mensagem; campo: mensagem'."""
    return "; ".join(f"{'.'.join(map(str, e['loc'])) or 'transacao'}: {e['msg']}" for e in erro.errors())


@app.post("/v1/score/lote", response_model=RespostaLote)
def score_lote(pedido: PedidoLote, request: Request):
    """Pontua várias transações com uma única chamada ao modelo."""
    modelo, politica = request.app.state.modelo, request.app.state.politica
    inicio = time.perf_counter()

    resultados, validas = [], []
    for bruta in pedido.transacoes:
        try:
            transacao = Transacao.model_validate(bruta)
        except ValidationError as erro:
            identificador = bruta.get("transaction_id")
            resultados.append(ResultadoLote(
                transaction_id=None if identificador is None else str(identificador), erro=_motivo(erro)))
            continue
        resultados.append(ResultadoLote(transaction_id=transacao.transaction_id))
        validas.append((len(resultados) - 1, transacao))

    if validas:
        scores = modelo.pontuar([t.model_dump(include=set(CAMPOS)) for _, t in validas])
        for (posicao, _), fraud_score in zip(validas, scores):
            resultados[posicao].fraud_score = round(fraud_score, 6)
            resultados[posicao].decisao = politica.decidir(fraud_score)

    return RespostaLote(
        resultados=resultados,
        modelo=modelo.versao,
        backend=modelo.backend,
        latencia_ms=round((time.perf_counter() - inicio) * 1000, 2),
    )
