FROM python:3.11-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

WORKDIR /app

COPY requirements.txt .
RUN grep -v '^psycopg2==' requirements.txt > req.txt \
    && pip install --no-cache-dir -r req.txt

COPY . .
RUN mkdir -p logs

EXPOSE 8000

CMD ["gunicorn", "forum-sandbox.wsgi:application", "--bind", "0.0.0.0:8000"]
