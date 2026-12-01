"""Política de decisão: transforma o fraud_score em APROVAR, REVISAR ou BLOQUEAR.

    score <  revisar            → APROVAR
    revisar ≤ score < bloquear  → REVISAR   (vai para análise humana)
    score ≥ bloquear            → BLOQUEAR

Os dois limiares vêm do ambiente (o deploy.sh os exige) e são escolhidos pela
curva ROC na janela de validação do treino: sql/ml/34_limiares_decisao.sql.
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
            raise ValueError(f"limiares inválidos: {politica}")
        return politica

    def decidir(self, score):
        if score >= self.bloquear:
            return "BLOQUEAR"
        if score >= self.revisar:
            return "REVISAR"
        return "APROVAR"
