"""Live API requests: a fraud, a legitimate transaction and an invalid input.

Both transactions come from the validation sample (api/teste/amostra.json, created
by api/scripts/gerar_amostra.sh): the model was not fitted on them. The true label
is only shown after the response, as in real life.

Usage, from the repository root:
    python3 demo/testar_api.py                 # primary API
    python3 demo/testar_api.py --contingencia  # fallback API (ML.PREDICT)
"""
import json
import sys
from pathlib import Path

RAIZ = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(RAIZ / "api" / "scripts"))
from paridade_http import chamar, corpo_de  # noqa: E402

URLS = {
    "principal":    "https://fraudflow-api-189235868606.us-central1.run.app",
    "contingencia": "https://fraudflow-api-bq-189235868606.us-central1.run.app",
}
AMOSTRA = RAIZ / "api" / "teste" / "amostra.json"


def mostrar(titulo, corpo, url, rotulo=None):
    print(f"\n{'=' * 72}\n{titulo}\n{'=' * 72}")
    print("POST /v1/score")
    print(json.dumps(corpo, ensure_ascii=False))
    status, resposta, ms = chamar(f"{url}/v1/score", corpo)
    print(f"\n← {status} in {ms:.0f} ms (round trip, measured here)")
    print(json.dumps(resposta, indent=2, ensure_ascii=False))
    if rotulo is not None:
        print(f"\nTrue label, revealed only now: {'FRAUD' if str(rotulo) == '1' else 'legitimate'}")


def main():
    url = URLS["contingencia" if "--contingencia" in sys.argv else "principal"]
    if not AMOSTRA.is_file():
        sys.exit("Sample not found: first run  bash api/scripts/gerar_amostra.sh")
    linhas = json.loads(AMOSTRA.read_text())
    fraude = next(l for l in linhas if str(l["is_fraud"]) == "1")
    legitima = next(l for l in linhas if str(l["is_fraud"]) == "0")

    print(f"API: {url}")
    mostrar("1. A transaction from the validation window", corpo_de(fraude), url, fraude["is_fraud"])
    mostrar("2. Another transaction from the validation window", corpo_de(legitima), url, legitima["is_fraud"])
    invalida = {**corpo_de(legitima), "amount": -5, "category": "crypto"}
    mostrar("3. Invalid input: negative amount and unknown category", invalida, url)


if __name__ == "__main__":
    main()
