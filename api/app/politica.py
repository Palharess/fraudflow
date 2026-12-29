"""Decision policy: turns the fraud_score into APROVAR, REVISAR or BLOQUEAR.

    score <  revisar            → APROVAR   (approve)
    revisar ≤ score < bloquear  → REVISAR   (review by a person)
    score ≥ bloquear            → BLOQUEAR  (block)

Both thresholds come from the environment (deploy.sh requires them) and are
chosen on the training validation window: sql/ml/34_limiares_decisao.sql.
"""
import os
from dataclasses import dataclass


@dataclass(frozen=True)
class Politica:
    revisar: float
    bloquear: float

    @classmethod
    def do_ambiente(cls):
        politica = cls(
            revisar=float(os.environ.get("LIMIAR_REVISAR", "0.5")),
            bloquear=float(os.environ.get("LIMIAR_BLOQUEAR", "0.9")),
        )
        if not 0 <= politica.revisar <= politica.bloquear <= 1:
            raise ValueError(f"invalid thresholds: {politica}")
        return politica

    def decidir(self, score):
        if score >= self.bloquear:
            return "BLOQUEAR"
        if score >= self.revisar:
            return "REVISAR"
        return "APROVAR"
