"""Checks the deployed API over HTTP: same score as ML.PREDICT, 422 error for
invalid input, and end-to-end latency.

Runs in Cloud Shell, with no dependencies beyond Python:
    python3 scripts/paridade_http.py https://SERVICE.run.app teste/amostra.json

Exits with code 0 only if every check passes.
"""
import json
import statistics
import sys
import time
import urllib.error
import urllib.request

TOLERANCIA = 1e-4
ESPERADO = 50


def chamar(url, corpo=None):
    """Sends the request and returns (status, json, milliseconds)."""
    dados = json.dumps(corpo).encode() if corpo is not None else None
    pedido = urllib.request.Request(url, data=dados, headers={"Content-Type": "application/json"})
    inicio = time.perf_counter()
    try:
        with urllib.request.urlopen(pedido, timeout=60) as resposta:
            status, conteudo = resposta.status, json.load(resposta)
    except urllib.error.HTTPError as erro:
        status, conteudo = erro.code, json.load(erro)
    return status, conteudo, (time.perf_counter() - inicio) * 1000


def corpo_de(linha):
    return {
        "transaction_id": linha["transaction_id"],
        "transaction_ts": linha["transaction_ts"],
        "customer_dob":   linha["customer_dob"],
        "customer_lat":   float(linha["customer_lat"]),
        "customer_long":  float(linha["customer_long"]),
        "merchant_lat":   float(linha["merchant_lat"]),
        "merchant_long":  float(linha["merchant_long"]),
        "amount":         float(linha["amount"]),
        "category":       linha["category"],
        "city_pop":       int(linha["city_pop"]),
    }


def main(url, caminho):
    url = url.rstrip("/")
    linhas = json.loads(open(caminho).read())

    status_saude, saude, ms_saude = chamar(f"{url}/health")
    print(f"/health  {status_saude}  {ms_saude:.0f} ms  {saude}\n")

    respostas, tempos = [], []
    for linha in linhas:
        status, conteudo, ms = chamar(f"{url}/v1/score", corpo_de(linha))
        respostas.append((status, conteudo))
        tempos.append(ms)
    validas = [(l, c) for l, (s, c) in zip(linhas, respostas) if s == 200]
    diferencas = [abs(c["fraud_score"] - float(l["score_bq"])) for l, c in validas]
    ids_ok = all(c["transaction_id"] == l["transaction_id"] for l, c in validas)

    invalida = {**corpo_de(linhas[0]), "amount": 0}
    status_invalida, conteudo_invalida, _ = chamar(f"{url}/v1/score", invalida)

    print(f"backend: {validas[0][1]['backend'] if validas else '?'}")
    print(f"model:   {validas[0][1]['modelo'] if validas else '?'}\n")
    if diferencas:
        print(f"maximum score difference: {max(diferencas):.2e}")
    print("End-to-end HTTP latency, from Cloud Shell:")
    print(f"  first {tempos[0]:.0f} ms · median {statistics.median(tempos[1:]):.0f} ms · "
          f"worst {max(tempos[1:]):.0f} ms")
    print(f"Invalid input (amount = 0): {status_invalida} · {conteudo_invalida['detail'][0]['msg']}\n")

    verificacoes = {
        "/health answered 200": status_saude == 200,
        f"{ESPERADO} responses with status 200": len(validas) == len(linhas) == ESPERADO,
        "transaction_id returned in every response": ids_ok,
        f"maximum difference < {TOLERANCIA:g}": bool(diferencas) and max(diferencas) < TOLERANCIA,
        "invalid input rejected with 422": status_invalida == 422,
    }
    for descricao, ok in verificacoes.items():
        print(f"  [{'ok' if ok else 'FAILED'}] {descricao}")
    aprovado = all(verificacoes.values())
    print(f"\n{'API PASSED' if aprovado else 'API FAILED'} · {url}")
    return 0 if aprovado else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1], sys.argv[2]))
