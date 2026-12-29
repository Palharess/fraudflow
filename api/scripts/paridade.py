"""Checks, inside the API image, whether the loaded model reproduces BigQuery.

Two comparisons, on the same 50 transactions:
  1. features: the local TRANSFORM against ML.TRANSFORM (f_* columns of the sample);
  2. score: the local model against ML.PREDICT.

Runs in the container, with scripts/ and teste/ mounted (see api/README.md):
    python scripts/paridade.py /teste/amostra.json

Exits with code 0 only if every check passes.
"""
import json
import math
import statistics
import sys
import time
from datetime import date, datetime, timezone
from pathlib import Path

from app.modelo import ModeloLocal

TOLERANCIA = 1e-4
ESPERADO = 50
DIRETORIO_MODELO = Path("/app/modelo")
FEATURES = ("amount", "log_amount", "category", "hour", "day_of_week",
            "is_night", "age", "distance_km", "city_pop")
CATEGORICAS = {"category", "is_night"}

# Candidate formats for the TIMESTAMP input of the TRANSFORM. A format is only
# accepted if the score matches ML.PREDICT: a wrong time zone raises no error, it
# just changes the hour.
FORMATOS_TS = {
    "with +00": "%Y-%m-%d %H:%M:%S+00",
    "plain text": "%Y-%m-%d %H:%M:%S",
    "with UTC": "%Y-%m-%d %H:%M:%S UTC",
    "ISO with Z": "%Y-%m-%dT%H:%M:%SZ",
}


def carregar(caminho):
    linhas = json.loads(Path(caminho).read_text())
    transacoes = [{
        "transaction_ts": datetime.strptime(l["transaction_ts"], "%Y-%m-%d %H:%M:%S").replace(tzinfo=timezone.utc),
        "customer_dob":   date.fromisoformat(l["customer_dob"]),
        "customer_lat":   float(l["customer_lat"]),
        "customer_long":  float(l["customer_long"]),
        "merchant_lat":   float(l["merchant_lat"]),
        "merchant_long":  float(l["merchant_long"]),
        "amount":         float(l["amount"]),
        "category":       l["category"],
        "city_pop":       int(l["city_pop"]),
    } for l in linhas]
    referencia = [float(l["score_bq"]) for l in linhas]
    return linhas, transacoes, referencia


def comparar_features(modelo, linhas, transacoes):
    """Difference of each feature between the local TRANSFORM and ML.TRANSFORM."""
    locais = modelo.features(transacoes)
    print(f"Features of the first transaction (local): {locais[0]}\n")
    com_referencia = [i for i, l in enumerate(linhas) if l.get("f_amount") is not None]
    print(f"Features compared with ML.TRANSFORM on {len(com_referencia)} of {len(linhas)} transactions:")
    iguais = True
    for nome in FEATURES:
        if nome in CATEGORICAS:
            # The category is compared exactly: any difference changes its position
            # in the vocabulary. Only the boolean has its spelling normalized.
            normalizar = str.lower if nome == "is_night" else (lambda v: v)
            erros = sum(normalizar(str(locais[i][nome])) != normalizar(str(linhas[i][f"f_{nome}"]))
                        for i in com_referencia)
            print(f"  {nome:<12} {erros} different")
            iguais &= erros == 0
        else:
            diferenca = max((abs(float(locais[i][nome]) - float(linhas[i][f"f_{nome}"]))
                             for i in com_referencia), default=0.0)
            print(f"  {nome:<12} maximum difference {diferenca:.2e}")
            iguais &= diferenca < 1e-6
    print()
    return iguais and len(com_referencia) == len(linhas)


def main(caminho):
    linhas, transacoes, referencia = carregar(caminho)
    modelo = ModeloLocal(DIRETORIO_MODELO)
    print(f"model: {modelo.versao}\n")

    print("TRANSFORM inputs:")
    for nome, spec in sorted(modelo._entradas.items()):
        print(f"  {nome:<16} {spec.dtype.name}")
    print()

    escolhido, scores = None, None
    for nome, formato in FORMATOS_TS.items():
        modelo.formato_ts = formato
        try:
            candidatos = modelo.pontuar(transacoes)
        except Exception as erro:
            print(f"{nome:<14} rejected: {str(erro).splitlines()[-1][:200]}")
            continue
        if len(candidatos) != len(referencia):
            print(f"{nome:<14} returned {len(candidatos)} scores for {len(referencia)} transactions")
            continue
        diferenca = max(abs(s - r) for s, r in zip(candidatos, referencia))
        print(f"{nome:<14} accepted   maximum difference {diferenca:.2e}")
        if diferenca < TOLERANCIA and escolhido is None:
            escolhido, scores = nome, candidatos
    print()

    # Features are compared in the chosen format or, if none matched, in the first
    # candidate, to show where the difference is.
    modelo.formato_ts = FORMATOS_TS[escolhido or next(iter(FORMATOS_TS))]
    try:
        features_iguais = comparar_features(modelo, linhas, transacoes)
    except Exception as erro:
        print(f"Could not compare the features: {erro}\n")
        features_iguais = False

    verificacoes = {
        f"{ESPERADO} transactions in the sample": len(transacoes) == len(referencia) == ESPERADO,
        # If the join with ML.TRANSFORM duplicated rows, an id would repeat.
        f"{ESPERADO} distinct transaction_id values": len({l["transaction_id"] for l in linhas}) == ESPERADO,
        "both frauds and legitimate transactions present": {str(l["is_fraud"]) for l in linhas} == {"0", "1"},
        "features equal to ML.TRANSFORM": features_iguais,
        "some TIMESTAMP format matched": escolhido is not None,
    }
    if scores is not None:
        diferencas = [abs(s - r) for s, r in zip(scores, referencia)]
        verificacoes[f"{ESPERADO} scores returned"] = len(scores) == ESPERADO
        verificacoes["finite scores between 0 and 1"] = all(math.isfinite(s) and 0 <= s <= 1 for s in scores)
        verificacoes[f"maximum difference < {TOLERANCIA:g}"] = max(diferencas) < TOLERANCIA

        print(f"chosen format: {escolhido} ({FORMATOS_TS[escolhido]!r})")
        print(f"maximum score difference: {max(diferencas):.2e}\n")
        print("Largest differences:")
        for i in sorted(range(len(scores)), key=lambda i: -diferencas[i])[:5]:
            print(f"  {linhas[i]['transaction_ts']}  {linhas[i]['category']:<14} "
                  f"label {linhas[i]['is_fraud']}  bq {referencia[i]:.6f}  local {scores[i]:.6f}")

        tempos = []
        for transacao in transacoes:
            inicio = time.perf_counter()
            modelo.pontuar([transacao])
            tempos.append((time.perf_counter() - inicio) * 1000)
        print("\nInference latency, one transaction at a time, without HTTP:")
        print(f"  first {tempos[0]:.1f} ms · median {statistics.median(tempos[1:]):.1f} ms · "
              f"worst {max(tempos[1:]):.1f} ms")

    print()
    for descricao, ok in verificacoes.items():
        print(f"  [{'ok' if ok else 'FAILED'}] {descricao}")
    aprovado = all(verificacoes.values())
    print(f"\n{'PARITY CONFIRMED' if aprovado else 'PARITY NOT CONFIRMED'} · {modelo.versao}")
    return 0 if aprovado else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
