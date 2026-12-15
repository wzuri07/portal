#!/usr/bin/env bash
# Prueba rápida del servidor: arranca, vincula un dispositivo, sube una novela
# y lee la biblioteca y la música. Uso: bash scripts/smoke_test.sh [URL]
# Sin URL arranca su propio uvicorn con datos temporales.
set -euo pipefail
cd "$(dirname "$0")/.."
PY=${PYTHON:-python}
if [ -z "${1:-}" ]; then
  export PL_DATA_DIR="$(mktemp -d)" PL_EMBED_AUTO=0
  $PY -m uvicorn api.main:app --port 8765 > "$PL_DATA_DIR/server.log" 2>&1 &
  PID=$!; trap 'kill $PID 2>/dev/null || true' EXIT
  B=http://127.0.0.1:8765
  PAIR="$PY -m api.cli pair"
else
  B=$1
  PAIR=${PAIR_CMD:-"docker compose exec -T portal python -m api.cli pair"}
fi
for i in $(seq 1 30); do curl -fs "$B/health" >/dev/null && break; sleep 1; done
curl -fs "$B/health"; echo
CODE=$($PAIR | grep -oE '[0-9]{6}' | tail -1)
TOKEN=$(curl -fs -X POST "$B/auth/pair" -H 'content-type: application/json' \
  -d "{\"code\":\"$CODE\",\"device_name\":\"smoke-test\"}" | $PY -c 'import sys,json; print(json.load(sys.stdin)["token"])')
H="Authorization: Bearer $TOKEN"
test "$(curl -s -o /dev/null -w '%{http_code}' "$B/library")" = 401
printf 'Capítulo 1\nHabía una vez.\n\nCapítulo 2\nFin.\n' > /tmp/portal-smoke.txt
curl -fs -X POST "$B/uploads?title=Prueba" -H "$H" -H 'x-filename: prueba.txt' --data-binary @/tmp/portal-smoke.txt; echo
curl -fs "$B/library" -H "$H" | grep -q '"Prueba"'
curl -fs "$B/media/music" -H "$H" >/dev/null
curl -fs "$B/media/playlists" -H "$H" >/dev/null
curl -fs -o /dev/null "$B/web/"
echo "OK: el servidor funciona"
