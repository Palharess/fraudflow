"""API contract: what goes in and what comes out."""
from datetime import date, datetime, timezone
from typing import Any, Literal, Optional

from pydantic import BaseModel, Field, model_validator

# The 14 categories the model knows. A new category would not raise an error in
# the model, it would just be treated as missing; here it is rejected with a 422.
Categoria = Literal[
    "entertainment", "food_dining", "gas_transport", "grocery_net",
    "grocery_pos", "health_fitness", "home", "kids_pets", "misc_net",
    "misc_pos", "personal_care", "shopping_net", "shopping_pos", "travel",
]


class Transacao(BaseModel):
    """The nine model fields, with the same validity rules as the Silver layer."""

    transaction_id: Optional[str] = Field(None, description="For traceability only; not a model input.")
    transaction_ts: datetime = Field(description="Transaction time. Read as UTC if it has no time zone.")
    customer_dob: date
    customer_lat: float = Field(ge=-90, le=90)
    customer_long: float = Field(ge=-180, le=180)
    merchant_lat: float = Field(ge=-90, le=90)
    merchant_long: float = Field(ge=-180, le=180)
    amount: float = Field(gt=0)
    category: Categoria
    city_pop: int = Field(gt=0)

    @model_validator(mode="after")
    def nascimento_antes_da_compra(self):
        ts = self.transaction_ts
        dia = (ts.astimezone(timezone.utc) if ts.tzinfo else ts).date()
        if self.customer_dob >= dia:
            raise ValueError("customer_dob must be earlier than the transaction date")
        return self


Decisao = Literal["APROVAR", "REVISAR", "BLOQUEAR"]


class Pontuacao(BaseModel):
    transaction_id: Optional[str]
    fraud_score: float = Field(description="Model score between 0 and 1. Not a calibrated probability.")
    decisao: Decisao = Field(description="Score band, based on the thresholds shown in /health.")
    modelo: str
    backend: str
    latencia_ms: float


class PedidoLote(BaseModel):
    """Several transactions in a single request, as the streaming pipeline sends them.

    Each transaction is validated separately: an invalid one comes back with the
    reason in `erro`, without failing the others.
    """

    transacoes: list[dict[str, Any]] = Field(min_length=1, max_length=500)


class ResultadoLote(BaseModel):
    transaction_id: Optional[str]
    fraud_score: Optional[float] = None
    decisao: Optional[Decisao] = None
    erro: Optional[str] = Field(None, description="Why this transaction was not scored.")


class RespostaLote(BaseModel):
    resultados: list[ResultadoLote] = Field(description="In the same order as the transactions sent.")
    modelo: str
    backend: str
    latencia_ms: float
