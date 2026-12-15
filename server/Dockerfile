FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PL_DATA_DIR=/data \
    PL_EMBED_AUTO=0

WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY api ./api
COPY web ./web
COPY --chmod=755 entrypoint.sh /usr/local/bin/portal-entrypoint
COPY --chmod=755 portal-cli /usr/local/bin/portal-cli

RUN useradd --create-home --uid 1000 portal \
    && mkdir -p /data && chown portal:portal /data

VOLUME ["/data"]
EXPOSE 8000
HEALTHCHECK --interval=30s --timeout=5s --start-period=20s \
  CMD python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8000/health', timeout=4)"

ENTRYPOINT ["portal-entrypoint"]
CMD ["uvicorn", "api.main:app", "--host", "0.0.0.0", "--port", "8000"]
