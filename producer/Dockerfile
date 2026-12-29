# Event generator as a Cloud Run Job. The arguments of each execution (duration,
# rate) come from the job or from n8n; the cursor, from the GERADOR_CURSOR variable.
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
