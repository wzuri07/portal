import platform
import secrets
import shutil
import threading
import time

import logging

from fastapi import Depends, FastAPI, HTTPException, Query, Request
from pydantic import BaseModel, Field

from . import pairing, telegram
from .auth import audit, current_device, get_db, sha
from .images import strip_markers
from .db import LIB_DIR, init_db

log = logging.getLogger("api")

init_db()
# Sin documentación pública: solo los dispositivos vinculados deben conocer la API.
app = FastAPI(title="Portal API", version="1.0.0", docs_url=None, redoc_url=None, openapi_url=None)
START = time.time()

_failed_pairings: list[float] = []
_failed_pairings_lock = threading.Lock()


def _check_pair_rate() -> None:
    now = time.time()
    with _failed_pairings_lock:
        _failed_pairings[:] = [t for t in _failed_pairings if now - t < 60]
        if len(_failed_pairings) >= 5:
            raise HTTPException(status_code=429, detail="Demasiados intentos, espera un minuto")


class PairIn(BaseModel):
    code: str
    device_name: str


# Peticiones de código desde el navegador: como mucho 3 cada 10 minutos por IP.
PAIR_REQUESTS_MAX = 3
PAIR_REQUESTS_WINDOW = 600
_pair_requests: dict[str, list[float]] = {}


def _check_request_rate(ip: str) -> None:
    now = time.time()
    with _failed_pairings_lock:
        if len(_pair_requests) > 1000:
            _pair_requests.clear()
        hits = [t for t in _pair_requests.get(ip, []) if now - t < PAIR_REQUESTS_WINDOW]
        if len(hits) >= PAIR_REQUESTS_MAX:
            _pair_requests[ip] = hits
            wait = int(PAIR_REQUESTS_WINDOW - (now - hits[0])) // 60 + 1
            raise HTTPException(
                status_code=429,
                detail=f"Ya pediste {PAIR_REQUESTS_MAX} códigos. Espera {wait} min y vuelve a intentarlo.",
            )
        hits.append(now)
        _pair_requests[ip] = hits


class PairRequestIn(BaseModel):
    device_name: str = Field("", max_length=60)


@app.get("/health")
def health():
    _, _, free = shutil.disk_usage("/")
    return {
        "status": "ok",
        "uptime_s": int(time.time() - START),
        "disk_free_gb": round(free / 1e9, 1),
        "python": platform.python_version(),
    }


@app.post("/auth/pair/request")
def request_pairing(body: PairRequestIn, request: Request, db=Depends(get_db)):
    """Crea un código y lo manda a Telegram. El código nunca vuelve al navegador."""
    ip = request.client.host if request.client else "desconocida"
    _check_request_rate(ip)
    if not telegram.configured():
        log.warning("Petición de emparejamiento sin Telegram configurado (TELEGRAM_* en .env)")
        raise HTTPException(
            status_code=503,
            detail="El envío por Telegram no está configurado. Genera el código en el servidor con "
            "python -m api.cli pair.",
        )
    if pairing.active_count(db) >= pairing.MAX_ACTIVE:
        raise HTTPException(status_code=429, detail="Hay demasiados códigos pendientes. Espera unos minutos.")
    code = pairing.create_code(db)
    db.commit()
    who = telegram.describe_client(request.headers.get("user-agent", ""))
    sent = telegram.send(pairing.message(code, who))
    if not sent:
        pairing.discard(db, code)  # nadie lo ha visto: no debe quedar válido
    audit(db, None, "pair.requested", f"{ip} · {who} · {'enviado' if sent else 'no enviado'}")
    db.commit()
    if not sent:
        raise HTTPException(
            status_code=502,
            detail="No se pudo enviar el código a Telegram. Inténtalo más tarde o genera uno en el servidor.",
        )
    return {"sent": True, "expires_in": pairing.TTL_MINUTES * 60}


@app.post("/auth/pair")
def pair(body: PairIn, db=Depends(get_db)):
    _check_pair_rate()
    code = "".join(body.code.split()).upper().replace("-", "")
    row = db.execute(
        "SELECT id FROM pairing_codes WHERE code_hash = ? AND used_at IS NULL "
        "AND expires_at > datetime('now')",
        (sha(code),),
    ).fetchone()
    if not row:
        with _failed_pairings_lock:
            _failed_pairings.append(time.time())
        audit(db, None, "pair.failed", None)
        db.commit()
        raise HTTPException(status_code=403, detail="Código inválido o caducado")
    name = body.device_name.strip()[:60] or "dispositivo"
    token = secrets.token_urlsafe(32)
    db.execute("UPDATE pairing_codes SET used_at = datetime('now') WHERE id = ?", (row["id"],))
    cur = db.execute("INSERT INTO devices(name, token_hash) VALUES (?, ?)", (name, sha(token)))
    audit(db, cur.lastrowid, "device.paired", name)
    db.commit()
    return {"device_id": cur.lastrowid, "token": token}


@app.get("/devices")
def list_devices(db=Depends(get_db), dev=Depends(current_device)):
    rows = db.execute(
        "SELECT id, name, created_at, last_seen, revoked_at FROM devices ORDER BY id"
    ).fetchall()
    return [dict(r) for r in rows]


@app.post("/devices/{device_id}/revoke")
def revoke_device(device_id: int, db=Depends(get_db), dev=Depends(current_device)):
    cur = db.execute(
        "UPDATE devices SET revoked_at = datetime('now') WHERE id = ? AND revoked_at IS NULL",
        (device_id,),
    )
    if cur.rowcount == 0:
        raise HTTPException(status_code=404, detail="Dispositivo no encontrado")
    audit(db, dev["id"], "device.revoked", str(device_id))
    db.commit()
    return {"revoked": device_id}


_NOVEL_SELECT = """
SELECT n.id, n.title, n.author, n.cover_path, n.description, n.added_at,
  n.original_url, n.tags, n.categories,
  (SELECT s.name FROM sources s WHERE s.id = n.source_id) AS source,
  (SELECT COUNT(*) FROM chapters c WHERE c.novel_id = n.id) AS chapters_total,
  (SELECT COUNT(*) FROM chapters c WHERE c.novel_id = n.id AND c.status = 'downloaded')
    AS chapters_downloaded
FROM novels n
"""


@app.get("/library")
def library(
    q: str | None = None,
    limit: int = Query(50, ge=1, le=200),
    offset: int = Query(0, ge=0),
    db=Depends(get_db),
    dev=Depends(current_device),
):
    if q:
        terms = [t.replace('"', "") for t in q.split()]
        match = " ".join('"%s"*' % t for t in terms if t)
        if not match:
            return []
        rows = db.execute(
            _NOVEL_SELECT
            + " JOIN novels_fts ON novels_fts.rowid = n.id WHERE novels_fts MATCH ?"
            " ORDER BY novels_fts.rank LIMIT ? OFFSET ?",
            (match, limit, offset),
        ).fetchall()
    else:
        rows = db.execute(
            _NOVEL_SELECT + " ORDER BY n.added_at DESC, n.id DESC LIMIT ? OFFSET ?",
            (limit, offset),
        ).fetchall()
    return [dict(r) for r in rows]


@app.get("/books/{novel_id}")
def get_book(novel_id: int, db=Depends(get_db), dev=Depends(current_device)):
    row = db.execute(_NOVEL_SELECT + " WHERE n.id = ?", (novel_id,)).fetchone()
    if not row:
        raise HTTPException(status_code=404, detail="Novela no encontrada")
    return dict(row)


@app.get("/books/{novel_id}/chapters")
def list_chapters(novel_id: int, db=Depends(get_db), dev=Depends(current_device)):
    rows = db.execute(
        "SELECT id, number, title, status FROM chapters WHERE novel_id = ? ORDER BY number",
        (novel_id,),
    ).fetchall()
    return [dict(r) for r in rows]


@app.get("/chapters/{chapter_id}")
def get_chapter(
    chapter_id: int,
    images: bool = Query(False, description="Incluir las líneas [[img:ID]] de las ilustraciones"),
    db=Depends(get_db),
    dev=Depends(current_device),
):
    row = db.execute(
        "SELECT id, novel_id, number, title, file, clean_file, status FROM chapters WHERE id = ?",
        (chapter_id,),
    ).fetchone()
    if not row:
        raise HTTPException(status_code=404, detail="Capítulo no encontrado")
    result = dict(row)
    file_rel = result.pop("file")
    clean_rel = result.pop("clean_file")
    text = None
    if row["status"] == "downloaded" and file_rel:
        path = (LIB_DIR / file_rel).resolve()
        if LIB_DIR.resolve() in path.parents and path.is_file():
            text = path.read_text(encoding="utf-8")
    # Solo el texto original descargado: ya no hay versiones limpias ni mejoradas.
    # Las ilustraciones solo van a los lectores que saben mostrarlas.
    result["text"] = text if images or text is None else strip_markers(text)
    result["clean_text"] = None
    result["tmr"] = None
    return result


from fastapi.responses import FileResponse  # noqa: E402


@app.get("/books/{novel_id}/cover")
def get_cover(novel_id: int, db=Depends(get_db), dev=Depends(current_device)):
    row = db.execute("SELECT cover_path FROM novels WHERE id = ?", (novel_id,)).fetchone()
    if not row or not row["cover_path"]:
        raise HTTPException(status_code=404, detail="Sin portada")
    path = (LIB_DIR / row["cover_path"]).resolve()
    if LIB_DIR.resolve() not in path.parents or not path.is_file():
        raise HTTPException(status_code=404, detail="Sin portada")
    return FileResponse(path, headers={"Cache-Control": "private, max-age=86400"})
from pydantic import Field  # noqa: E402


class ProgressIn(BaseModel):
    chapter_id: int
    position: float = Field(0.0, ge=0.0, le=1.0)


@app.get("/books/{novel_id}/progress")
def get_progress(novel_id: int, db=Depends(get_db), dev=Depends(current_device)):
    row = db.execute(
        "SELECT rp.chapter_id, rp.position, rp.updated_at, c.number AS chapter_number "
        "FROM reading_progress rp JOIN chapters c ON c.id = rp.chapter_id "
        "WHERE rp.novel_id = ?",
        (novel_id,),
    ).fetchone()
    return dict(row) if row else None


@app.put("/books/{novel_id}/progress")
def put_progress(novel_id: int, body: ProgressIn, db=Depends(get_db), dev=Depends(current_device)):
    ok = db.execute(
        "SELECT 1 FROM chapters WHERE id = ? AND novel_id = ?", (body.chapter_id, novel_id)
    ).fetchone()
    if not ok:
        raise HTTPException(status_code=404, detail="Capítulo no encontrado en esta novela")
    db.execute(
        "INSERT INTO reading_progress(novel_id, chapter_id, position) VALUES (?, ?, ?) "
        "ON CONFLICT(novel_id) DO UPDATE SET chapter_id = excluded.chapter_id, "
        "position = excluded.position, updated_at = datetime('now')",
        (novel_id, body.chapter_id, body.position),
    )
    db.commit()
    log_reading(db, dev["id"], novel_id, body.chapter_id)
    return {"ok": True}


from fastapi import Request  # noqa: E402
from fastapi.responses import JSONResponse  # noqa: E402

MAX_BODY_BYTES = 65536


@app.middleware("http")
async def security_middleware(request: Request, call_next):
    length = request.headers.get("content-length", "")
    limit = body_limit(request.url.path, MAX_BODY_BYTES)
    if length.isdigit() and int(length) > limit:
        return JSONResponse({"detail": "Petición demasiado grande"}, status_code=413)
    response = await call_next(request)
    response.headers["X-Content-Type-Options"] = "nosniff"
    return response



# Web (página + marcadores, estadísticas, estado del servidor, subir novelas)
from .web import body_limit, init_tables, log_reading  # noqa: E402
from .web import router as web_router  # noqa: E402
from .db import connect as _connect  # noqa: E402

from . import images as _images  # noqa: E402

_c = _connect()
init_tables(_c)
_images.init_tables(_c)
_c.close()
app.include_router(web_router)
app.include_router(_images.router)

from .embed_remote import router as embed_remote_router  # noqa: E402

app.include_router(embed_remote_router)


from .files import router as files_router  # noqa: E402

app.include_router(files_router)

from .series import router as series_router  # noqa: E402

app.include_router(series_router)


from .profile import cleanup_orphans as _profile_cleanup, router as profile_router  # noqa: E402

app.include_router(profile_router)

try:
    from .auth import get_db as _gdb
    for _db in _gdb():
        _profile_cleanup(_db)
        break
except Exception as _e:  # no impedir el arranque por la limpieza
    print('limpieza de fotos de perfil:', _e)

# M?sica y videos (data/media): rutas /media y escaneo al arrancar
from .media import router as media_router, start_background_scan as _media_scan  # noqa: E402

app.include_router(media_router)
_media_scan()

# Buscador de datos de canciones (iTunes) en segundo plano, cada 10 min
from .music_enrich import start_background as _music_enrich  # noqa: E402

_music_enrich()

# Playlists de m?sica y ?Tus me gusta? (compartidas app y web)
from .music_playlists import router as music_playlists_router  # noqa: E402

app.include_router(music_playlists_router)
