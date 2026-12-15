import hashlib
import threading
import time

from fastapi import Depends, HTTPException, Request

from .db import connect

MAX_FAILS = 10
WINDOW_SECONDS = 60
_FAILS: dict[str, list[float]] = {}
_FAILS_LOCK = threading.Lock()


def sha(value: str) -> str:
    return hashlib.sha256(value.encode()).hexdigest()


def get_db():
    conn = connect()
    try:
        yield conn
    finally:
        conn.close()


def audit(db, device_id, action, detail=None):
    db.execute(
        "INSERT INTO audit_log(device_id, action, detail) VALUES (?, ?, ?)",
        (device_id, action, detail),
    )


def _client_ip(request: Request) -> str:
    return request.client.host if request.client else "desconocida"


def _recent_fails(ip: str) -> list[float]:
    now = time.time()
    with _FAILS_LOCK:
        if len(_FAILS) > 1000:
            _FAILS.clear()
        hits = [t for t in _FAILS.get(ip, []) if now - t < WINDOW_SECONDS]
        _FAILS[ip] = hits
        return list(hits)


def _reject(db, request: Request, detail: str):
    ip = _client_ip(request)
    with _FAILS_LOCK:
        _FAILS.setdefault(ip, []).append(time.time())
    audit(db, None, "auth.failed", ip)
    db.commit()
    raise HTTPException(status_code=401, detail=detail)


def current_device(request: Request, db=Depends(get_db)):
    ip = _client_ip(request)
    if len(_recent_fails(ip)) >= MAX_FAILS:
        raise HTTPException(status_code=429, detail="Demasiados intentos fallidos, espera un minuto")
    header = request.headers.get("authorization", "")
    if not header.lower().startswith("bearer "):
        _reject(db, request, "Falta el token")
    row = db.execute(
        "SELECT id, name FROM devices WHERE token_hash = ? AND revoked_at IS NULL",
        (sha(header[7:].strip()),),
    ).fetchone()
    if not row:
        _reject(db, request, "Token inválido o revocado")
    db.execute("UPDATE devices SET last_seen = datetime('now') WHERE id = ?", (row["id"],))
    db.commit()
    return row
