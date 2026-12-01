# Gerador de eventos como Cloud Run Job. Os argumentos de cada execução
# (duração, taxa) vêm do job ou do n8n; o cursor, da variável GERADOR_CURSOR.
FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY publisher.py .

RUN useradd --create-home gerador
USER gerador

ENTRYPOINT ["python", "publisher.py"]
