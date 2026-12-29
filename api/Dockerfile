# API with the model exported from BigQuery ML loaded in the container itself.
# Before building: bash scripts/baixar_modelo.sh (fills api/modelo/).
FROM python:3.11-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PYTHONPATH=/app \
    MODELO_DIR=/app/modelo

WORKDIR /app

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY app/ app/
COPY modelo/ modelo/

RUN useradd --create-home api
USER api

# Cloud Run provides the port through the PORT variable.
CMD ["sh", "-c", "exec uvicorn app.main:app --host 0.0.0.0 --port ${PORT:-8080}"]
