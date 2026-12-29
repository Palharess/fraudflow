"""The two scoring backends of the API. Both take the same nine fields and
return the same score.

ModeloLocal: the primary. The BigQuery ML export contains the TRANSFORM as a
TensorFlow SavedModel (transform/) and the XGBoost model (model.bst, with its
vocabularies in assets/). The two pieces are chained here: raw fields go through
the TRANSFORM, and the features it returns go to the XGBoost predictor of
bigquery-ml-utils, a library maintained by Google. No feature is computed in
Python.

ModeloBigQuery: the fallback. It queries ML.PREDICT in BigQuery itself: slower,
but with no TensorFlow and no artifact in the container.
"""
import json
import threading
from datetime import timezone
from pathlib import Path

# The nine input fields of the model, the same ones as in gold.ml_input.
CAMPOS = (
    "transaction_ts", "customer_dob",
    "customer_lat", "customer_long", "merchant_lat", "merchant_long",
    "amount", "category", "city_pop",
)

# The TRANSFORM takes the TIMESTAMP as text and only accepts the time zone
# written as +00. Without it, the date functions reject the input. Confirmed by
# the parity test (scripts/paridade.py): same features as ML.TRANSFORM and same
# score as ML.PREDICT on the 50 sample transactions.
FORMATO_TS = "%Y-%m-%d %H:%M:%S+00"


def _score_da_classe_1(probabilidades):
    """Probability of class '1' in a BigQuery list of {label, prob}."""
    return next(p["prob"] for p in probabilidades if str(p["label"]) == "1")


def _como_vocabulario(valor):
    """Converts a TRANSFORM feature to the form stored in the vocabularies.

    The exported vocabulary stores BOOL as 'true'/'false'. The library would hand
    True/False to XGBoost; not being in the vocabulary, the value would be treated
    as missing, and is_night is the strongest feature in the model.
    """
    if isinstance(valor, bool):
        return "true" if valor else "false"
    if isinstance(valor, bytes):
        return valor.decode("utf-8")
    return valor


class ModeloLocal:
    backend = "modelo-local"

    def __init__(self, diretorio, formato_ts=FORMATO_TS):
        # Imported here rather than at the top: the fallback service, which queries
        # ML.PREDICT, neither installs nor loads TensorFlow.
        import tensorflow as tf
        # Importing this module registers the BigQuery date operations used by the
        # TRANSFORM (DATE_DIFF, EXTRACT...).
        import bigquery_ml_utils.inference.transform_predictor.predictor  # noqa: F401
        from bigquery_ml_utils.inference.xgboost_predictor.predictor import Predictor

        diretorio = Path(diretorio)
        self._tf = tf
        self._transform = tf.saved_model.load(str(diretorio / "transform")).signatures["serving_default"]
        self._entradas = self._transform.structured_input_signature[1]
        self._xgboost = Predictor.from_path(str(diretorio))
        metadados = json.loads((diretorio / "assets" / "model_metadata.json").read_text())
        self._rotulo = metadados["label_col"]
        arquivo_versao = diretorio / "VERSAO"
        self.versao = arquivo_versao.read_text().strip() if arquivo_versao.is_file() else "sem VERSAO"
        self.formato_ts = formato_ts
        # One prediction at a time: avoids relying on the thread safety of TensorFlow
        # and XGBoost when Cloud Run serves requests in parallel.
        self._trava = threading.Lock()

    def entrada(self, transacao):
        """Converts the canonical fields to the types the TRANSFORM expects."""
        ts = transacao["transaction_ts"]
        if ts.tzinfo is None:
            ts = ts.replace(tzinfo=timezone.utc)
        return {
            "transaction_ts": ts.astimezone(timezone.utc).strftime(self.formato_ts),
            "customer_dob":   transacao["customer_dob"].isoformat(),
            "customer_lat":   float(transacao["customer_lat"]),
            "customer_long":  float(transacao["customer_long"]),
            "merchant_lat":   float(transacao["merchant_lat"]),
            "merchant_long":  float(transacao["merchant_long"]),
            "amount":         float(transacao["amount"]),
            "category":       str(transacao["category"]),
            "city_pop":       int(transacao["city_pop"]),
        }

    def features(self, transacoes):
        """Runs the TRANSFORM and returns the features of each transaction."""
        instancias = [self.entrada(t) for t in transacoes]
        colunas = {
            nome: self._tf.constant([i[nome] for i in instancias], spec.dtype)
            for nome, spec in self._entradas.items()
        }
        saida = self._transform(**colunas)
        linhas = [{} for _ in instancias]
        for nome, tensor in saida.items():
            for linha, valor in zip(linhas, tensor.numpy().tolist()):
                linha[nome] = _como_vocabulario(valor)
        return linhas

    def pontuar(self, transacoes):
        """fraud_score of each transaction: the probability of class '1'."""
        with self._trava:
            saidas = self._xgboost.predict(self.features(transacoes))
        return [self._score(saida) for saida in saidas]

    def _score(self, saida):
        valores = [str(v) for v in saida[f"{self._rotulo}_values"]]
        return float(saida[f"{self._rotulo}_probs"][valores.index("1")])


class ModeloBigQuery:
    backend = "bigquery-ml-predict"

    def __init__(self, projeto, modelo="gold.fraud_boosted"):
        from google.cloud import bigquery

        self._bq = bigquery
        self._cliente = bigquery.Client(project=projeto, location="us-central1")
        referencia = f"{projeto}.{modelo}"
        treinado = self._cliente.get_model(referencia).modified
        self.versao = f"{modelo} · BigQuery ML · treinado em {treinado:%d/%m/%Y %H:%M} UTC"
        # Transactions are sent as a parameter, never concatenated into the SQL. The
        # index i keeps the response in order.
        self._sql = f"""
            SELECT i, predicted_is_fraud_probs AS probs
            FROM ML.PREDICT(MODEL `{referencia}`, (SELECT * FROM UNNEST(@linhas)))
            ORDER BY i
        """

    def _linha(self, i, t):
        bq = self._bq
        campos = [
            bq.ScalarQueryParameter("i", "INT64", i),
            bq.ScalarQueryParameter("transaction_ts", "TIMESTAMP", t["transaction_ts"]),
            bq.ScalarQueryParameter("customer_dob", "DATE", t["customer_dob"]),
        ]
        campos += [bq.ScalarQueryParameter(c, "FLOAT64", float(t[c]))
                   for c in ("customer_lat", "customer_long", "merchant_lat", "merchant_long", "amount")]
        campos += [
            bq.ScalarQueryParameter("category", "STRING", str(t["category"])),
            bq.ScalarQueryParameter("city_pop", "INT64", int(t["city_pop"])),
        ]
        return bq.StructQueryParameter(None, *campos)

    def pontuar(self, transacoes):
        parametro = self._bq.ArrayQueryParameter(
            "linhas", "STRUCT", [self._linha(i, t) for i, t in enumerate(transacoes)])
        linhas = self._cliente.query_and_wait(
            self._sql, job_config=self._bq.QueryJobConfig(query_parameters=[parametro]))
        return [float(_score_da_classe_1(linha["probs"])) for linha in linhas]
