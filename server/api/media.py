"""Música y videos propios (sección Videos / Música de la app y la web).

Los archivos los sube la PC (media/subir_media.py) a data/media con una ficha
<archivo>.info.json. El servidor NO convierte nada: entrega el archivo tal cual
y el reproductor pide trozos con Range (206 Partial Content), así se puede
adelantar sin descargar todo. El CPU del servidor casi no trabaja.

Rutas (token de dispositivo; las marcadas con * aceptan también ?t=<ticket>,
porque el <video>/<img> del navegador no puede mandar la cabecera Bearer):
  GET    /media/summary
  GET    /media/videos                {continue, recent, series, movies}
  GET    /media/music                 {tracks, albums, artists}
  GET    /media/item/{id}
  GET    /media/item/{id}/stream    *  (Range → 206)
  GET    /media/item/{id}/download  *  (adjunto)
  GET    /media/item/{id}/thumb     *  /cover *
  GET    /media/item/{id}/subs/{n}.vtt|.ass|.srt *
  GET    /media/series/{sid}/poster *
  GET    /media/item/{id}/progress    PUT igual con {position, duration, watched?}
  POST   /media/ticket                {t, expires}: válido 24 h para todo /media
  DELETE /media/item/{id}             borra del servidor (archivo + ficha + miniatura + subtítulos)
  DELETE /media/series/{sid}?season=N temporada o serie entera
  DELETE /media/album/{aid}           álbum entero
"""
import base64
import hashlib
import hmac
import json
import re
import secrets
import shutil
import threading
import time
import unicodedata
from pathlib import Path

from fastapi import APIRouter, Depends, HTTPException, Query, Request
from fastapi.responses import FileResponse
from pydantic import BaseModel, Field

from .auth import audit, current_device, get_db
from .db import DATA_DIR
from .media_scan import MEDIA_DIR, ensure_tables, scan

router = APIRouter(prefix="/media", tags=["media"])

TICKET_TTL = 24 * 3600  # 24 h: la música en cola usa la URL con ticket
_KEY_FILE = DATA_DIR / "secrets" / "media_ticket.key"
_key_lock = threading.Lock()
_key: bytes | None = None
_COVER_NAMES = ("cover.jpg", "folder.jpg", "poster.jpg", "cover.png", "folder.png", "poster.png")


# ------------------------------------------------------------------ tickets

def _ticket_key() -> bytes:
    global _key
    with _key_lock:
        if _key is None:
            _KEY_FILE.parent.mkdir(parents=True, exist_ok=True)
            if not _KEY_FILE.is_file():
                _KEY_FILE.write_bytes(secrets.token_bytes(32))
                _KEY_FILE.chmod(0o600)
            _key = _KEY_FILE.read_bytes()
        return _key


def _sign(payload: str) -> str:
    mac = hmac.new(_ticket_key(), payload.encode(), hashlib.sha256).digest()[:18]
    return base64.urlsafe_b64encode(mac).decode().rstrip("=")


def make_ticket(device_id: int) -> tuple[str, int]:
    exp = int(time.time()) + TICKET_TTL
    payload = f"{device_id}.{exp}"
    return f"{payload}.{_sign(payload)}", exp


def _device_from_ticket(t: str, db):
    try:
        dev_s, exp_s, mac = t.split(".")
        dev_id, exp = int(dev_s), int(exp_s)
    except ValueError:
        return None
    if exp < time.time() or not hmac.compare_digest(mac, _sign(f"{dev_id}.{exp}")):
        return None
    return db.execute(
        "SELECT id, name FROM devices WHERE id = ? AND revoked_at IS NULL", (dev_id,)
    ).fetchone()


def device_or_ticket(request: Request, t: str | None = Query(None, max_length=200), db=Depends(get_db)):
    """Token Bearer o ticket ?t= (para <video>, <audio>, <img> y <track> de la web)."""
    if t and not request.headers.get("authorization"):
        row = _device_from_ticket(t, db)
        if row:
            return row
        raise HTTPException(status_code=401, detail="Ticket caducado o inválido")
    return current_device(request, db)


# ------------------------------------------------------------------ utilidades

def _abs(rel: str) -> Path:
    root = MEDIA_DIR.resolve()
    p = (MEDIA_DIR / rel).resolve()
    if root not in p.parents:
        raise HTTPException(status_code=404, detail="No encontrado")
    return p


def _slug(text: str) -> str:
    base = unicodedata.normalize("NFKD", text or "").encode("ascii", "ignore").decode().lower()
    base = re.sub(r"[^a-z0-9]+", "-", base).strip("-")[:40] or "x"
    return f"{base}-{hashlib.sha1((text or '').encode()).hexdigest()[:6]}"


def _info(row) -> dict:
    try:
        return json.loads(row["info_json"] or "{}")
    except ValueError:
        return {}


def _side(row, name: str | None) -> Path | None:
    """Archivo auxiliar (miniatura, portada, subtítulo) en la carpeta del medio."""
    if not name or "/" in name or "\\" in name or name.startswith("."):
        return None
    p = _abs(row["path"]).parent / name
    return p if p.is_file() else None


def _cover_file(row) -> Path | None:
    info = _info(row)
    p = _side(row, info.get("cover"))
    if p:
        return p
    folder = _abs(row["path"]).parent
    for n in _COVER_NAMES:
        if (folder / n).is_file():
            return folder / n
    return None


def _series_dir(row) -> Path | None:
    parts = Path(row["path"]).parts
    if len(parts) >= 3 and parts[:2] == ("videos", "series"):
        return MEDIA_DIR / parts[0] / parts[1] / parts[2]
    return None


def _album_key(row) -> str:
    return f"{row['album_artist'] or row['artist'] or 'Desconocido'}|{row['album'] or 'Sin álbum'}"


def _item(row, prog=None) -> dict:
    info = _info(row)
    d = {
        "id": row["id"], "kind": row["kind"], "title": row["title"],
        "duration": row["duration"], "size": row["size"], "mime": row["mime"],
        "ext": Path(row["path"]).suffix.lower().lstrip("."), "web_ok": bool(row["web_ok"]),
        "added_at": row["added_at"],
    }
    if row["kind"] == "music":
        d.update(artist=row["artist"], album=row["album"], album_artist=row["album_artist"],
                 track=row["track"], disc=row["disc"], year=row["year"], genre=row["genre"],
                 album_id=_slug(_album_key(row)), has_cover=_cover_file(row) is not None,
                 album_type=info.get("album_type") or "album")
    else:
        d.update(series=row["series"], season=row["season"], episode=row["episode"], year=row["year"],
                 has_thumb=_side(row, info.get("thumb")) is not None,
                 width=info.get("width"), height=info.get("height"),
                 subs=len(info.get("subs") or []))
        if row["series"]:
            d["series_id"] = _slug(row["series"])
    if prog is not None:
        d["progress"] = {"position": prog["position"], "duration": prog["duration"],
                         "watched": bool(prog["watched"]), "updated_at": prog["updated_at"]}
    return d


def _row(db, item_id: int):
    row = db.execute("SELECT * FROM media_items WHERE id = ?", (item_id,)).fetchone()
    if not row:
        raise HTTPException(status_code=404, detail="No encontrado")
    return row


def _progress_map(db) -> dict:
    return {r["item_id"]: r for r in db.execute("SELECT * FROM media_progress")}


# ------------------------------------------------------------------ listas

@router.post("/ticket")
def ticket(dev=Depends(current_device)):
    t, exp = make_ticket(dev["id"])
    return {"t": t, "expires": exp}


@router.get("/summary")
def summary(db=Depends(get_db), dev=Depends(current_device)):
    ensure_tables(db)
    counts = {r["kind"]: (r["n"], r["b"] or 0) for r in
              db.execute("SELECT kind, COUNT(*) n, SUM(size) b FROM media_items GROUP BY kind")}
    usage = shutil.disk_usage(DATA_DIR)
    return {
        "music": counts.get("music", (0, 0))[0],
        "movies": counts.get("movie", (0, 0))[0],
        "episodes": counts.get("episode", (0, 0))[0],
        "bytes": sum(b for _, b in counts.values()),
        "disk_free": usage.free, "disk_total": usage.total,
    }


@router.get("/videos")
def videos(db=Depends(get_db), dev=Depends(current_device)):
    ensure_tables(db)
    prog = _progress_map(db)
    rows = db.execute(
        "SELECT * FROM media_items WHERE kind IN ('movie','episode') "
        "ORDER BY series, season, episode, title"
    ).fetchall()
    items = {r["id"]: _item(r, prog.get(r["id"])) for r in rows}
    series: dict[str, dict] = {}
    movies = []
    for r in rows:
        it = items[r["id"]]
        if r["kind"] == "episode" and r["series"]:
            sid = _slug(r["series"])
            s = series.setdefault(sid, {"id": sid, "title": r["series"], "seasons": {}, "episodes": 0,
                                        "bytes": 0, "poster_from": None, "has_poster": False})
            s["seasons"].setdefault(r["season"] or 1, []).append(it)
            s["episodes"] += 1
            s["bytes"] += r["size"] or 0
            sd = _series_dir(r)
            if sd and any((sd / n).is_file() for n in _COVER_NAMES):
                s["has_poster"] = True
            elif s["poster_from"] is None and it.get("has_thumb"):
                s["poster_from"] = r["id"]
        else:
            movies.append(it)
    series_list = []
    for s in sorted(series.values(), key=lambda x: x["title"].lower()):
        s["seasons"] = [{"season": n, "episodes": eps} for n, eps in sorted(s["seasons"].items())]
        s["has_poster"] = s["has_poster"] or s["poster_from"] is not None
        series_list.append(s)
    cont = [
        items[i] for i, p in sorted(prog.items(), key=lambda kv: kv[1]["updated_at"], reverse=True)
        if i in items and not p["watched"] and p["position"] > 5
    ][:12]
    recent = sorted(items.values(), key=lambda x: (x["added_at"], x["id"]), reverse=True)[:12]
    movies.sort(key=lambda x: x["title"].lower())
    return {"continue": cont, "recent": recent, "series": series_list, "movies": movies}


@router.get("/music")
def music(db=Depends(get_db), dev=Depends(current_device)):
    ensure_tables(db)
    rows = db.execute(
        "SELECT * FROM media_items WHERE kind = 'music' ORDER BY "
        "COALESCE(album_artist, artist, ''), album, disc, track, title"
    ).fetchall()
    tracks, albums, artists = [], {}, {}
    for r in rows:
        it = _item(r)
        tracks.append(it)
        aid = it["album_id"]
        a = albums.setdefault(aid, {"id": aid, "title": r["album"] or "Sin álbum",
                                    "artist": r["album_artist"] or r["artist"] or "Desconocido",
                                    "year": r["year"], "type": it["album_type"],
                                    "cover_item": None, "tracks": [], "bytes": 0})
        a["tracks"].append(it["id"])
        a["bytes"] += r["size"] or 0
        if a["cover_item"] is None and it["has_cover"]:
            a["cover_item"] = it["id"]
        ar = artists.setdefault(a["artist"].lower(), {"name": a["artist"], "albums": set(), "tracks": []})
        ar["albums"].add(aid)
    # Canciones donde el artista participa (feat., colaboraciones), como en las apps de música
    for it in tracks:
        nombres = re.split(r"\s*(?:,|&|\bfeat\.?|\bft\.?|×| x )\s*", it.get("artist") or "")
        for n in {x.strip().lower() for x in nombres if x.strip()} | {(it.get("album_artist") or "").lower()}:
            if n in artists:
                artists[n]["tracks"].append(it["id"])
    for a in albums.values():
        if len(a["tracks"]) >= 7 and a["type"] != "album":
            a["type"] = "album"
    return {
        "tracks": tracks,
        "albums": sorted(albums.values(), key=lambda a: (a["artist"].lower(), -(a["year"] or 0), a["title"].lower())),
        "artists": [{"name": v["name"], "albums": sorted(v["albums"]), "tracks": v["tracks"]}
                    for _, v in sorted(artists.items())],
    }


@router.get("/music/enrich")
def enrich_status(dev=Depends(current_device)):
    from .music_enrich import estado, pendientes
    return {**estado(), "sin_revisar": len(pendientes())}


@router.post("/music/enrich")
def enrich_now(todo: bool = Query(False), dev=Depends(current_device)):
    from .music_enrich import ejecutar
    import threading
    threading.Thread(target=ejecutar, kwargs={"todo": todo}, daemon=True).start()
    return {"ok": True}


@router.get("/item/{item_id}")
def item(item_id: int, db=Depends(get_db), dev=Depends(current_device)):
    ensure_tables(db)
    row = _row(db, item_id)
    prog = db.execute("SELECT * FROM media_progress WHERE item_id = ?", (item_id,)).fetchone()
    d = _item(row, prog)
    info = _info(row)
    d["audio_tracks"] = info.get("audio_tracks") or []
    d["subs_list"] = [
        {"n": i, "lang": s.get("lang"), "title": s.get("title"),
         "vtt": bool(_side(row, s.get("vtt"))), "ass": bool(_side(row, s.get("ass"))),
         "embedded": bool(s.get("embedded", True))}
        for i, s in enumerate(info.get("subs") or [])
    ]
    d["vcodec"], d["acodec"], d["container"] = info.get("vcodec"), info.get("acodec"), info.get("container")
    return d


# ------------------------------------------------------------------ archivos

def _nice_name(row) -> str:
    ext = Path(row["path"]).suffix.lower()
    if row["kind"] == "episode" and row["series"]:
        base = f"{row['series']} - S{(row['season'] or 1):02d}E{(row['episode'] or 0):02d}"
    elif row["kind"] == "music" and row["artist"]:
        base = f"{row['artist']} - {row['title']}"
    else:
        base = row["title"] or Path(row["path"]).stem
    return re.sub(r'[\\/:*?"<>|\x00-\x1f]', "", base)[:150] + ext


@router.get("/item/{item_id}/stream")
def stream(item_id: int, db=Depends(get_db), dev=Depends(device_or_ticket)):
    row = _row(db, item_id)
    p = _abs(row["path"])
    if not p.is_file():
        raise HTTPException(status_code=404, detail="El archivo ya no está en el servidor")
    # FileResponse responde a Range con 206: así el reproductor adelanta sin bajar todo.
    return FileResponse(p, media_type=row["mime"], content_disposition_type="inline",
                        headers={"Cache-Control": "private, max-age=3600"})


@router.get("/item/{item_id}/download")
def download(item_id: int, db=Depends(get_db), dev=Depends(device_or_ticket)):
    row = _row(db, item_id)
    p = _abs(row["path"])
    if not p.is_file():
        raise HTTPException(status_code=404, detail="El archivo ya no está en el servidor")
    return FileResponse(p, media_type=row["mime"], filename=_nice_name(row))


def _image(p: Path | None):
    if not p:
        raise HTTPException(status_code=404, detail="Sin imagen")
    return FileResponse(p, headers={"Cache-Control": "private, max-age=86400"})


@router.get("/item/{item_id}/thumb")
def thumb(item_id: int, db=Depends(get_db), dev=Depends(device_or_ticket)):
    row = _row(db, item_id)
    return _image(_side(row, _info(row).get("thumb")))


@router.get("/item/{item_id}/cover")
def cover(item_id: int, db=Depends(get_db), dev=Depends(device_or_ticket)):
    return _image(_cover_file(_row(db, item_id)))


@router.get("/series/{sid}/poster")
def poster(sid: str, db=Depends(get_db), dev=Depends(device_or_ticket)):
    ensure_tables(db)
    rows = [r for r in db.execute("SELECT * FROM media_items WHERE kind = 'episode' ORDER BY season, episode")
            if r["series"] and _slug(r["series"]) == sid]
    if not rows:
        raise HTTPException(status_code=404, detail="Serie no encontrada")
    sd = _series_dir(rows[0])
    if sd:
        for n in _COVER_NAMES:
            if (sd / n).is_file():
                return _image(sd / n)
    for r in rows:
        p = _side(r, _info(r).get("thumb"))
        if p:
            return _image(p)
    raise HTTPException(status_code=404, detail="Sin imagen")


@router.get("/item/{item_id}/subs/{name}")
def subs(item_id: int, name: str, db=Depends(get_db), dev=Depends(device_or_ticket)):
    m = re.fullmatch(r"(\d{1,2})\.(vtt|ass|srt)", name)
    if not m:
        raise HTTPException(status_code=404, detail="Subtítulo no encontrado")
    row = _row(db, item_id)
    lst = _info(row).get("subs") or []
    n, kind = int(m.group(1)), m.group(2)
    if n >= len(lst):
        raise HTTPException(status_code=404, detail="Subtítulo no encontrado")
    p = _side(row, lst[n].get(kind))
    if not p:
        raise HTTPException(status_code=404, detail="Subtítulo no encontrado")
    mt = {"vtt": "text/vtt", "ass": "text/x-ssa", "srt": "application/x-subrip"}[kind] + "; charset=utf-8"
    return FileResponse(p, media_type=mt, headers={"Cache-Control": "private, max-age=86400"})


# ------------------------------------------------------------------ progreso

class ProgressIn(BaseModel):
    position: float = Field(ge=0, le=1e7)
    duration: float = Field(0, ge=0, le=1e7)
    watched: bool | None = None


@router.get("/item/{item_id}/progress")
def get_progress(item_id: int, db=Depends(get_db), dev=Depends(current_device)):
    ensure_tables(db)
    row = db.execute("SELECT * FROM media_progress WHERE item_id = ?", (item_id,)).fetchone()
    return dict(row) if row else None


@router.put("/item/{item_id}/progress")
def put_progress(item_id: int, body: ProgressIn, db=Depends(get_db), dev=Depends(current_device)):
    _row(db, item_id)
    watched = body.watched
    if watched is None:
        watched = body.duration > 0 and body.position >= 0.9 * body.duration
    db.execute(
        "INSERT INTO media_progress(item_id, position, duration, watched) VALUES (?,?,?,?) "
        "ON CONFLICT(item_id) DO UPDATE SET position=excluded.position, duration=excluded.duration, "
        "watched=excluded.watched, updated_at=datetime('now')",
        (item_id, body.position, body.duration, 1 if watched else 0),
    )
    db.commit()
    return {"ok": True, "watched": bool(watched)}



class MoveIn(BaseModel):
    kind: str | None = Field(default=None, pattern=r'^(movie|episode)$')
    series: str | None = Field(default=None, max_length=200)
    season: int | None = Field(default=None, ge=1, le=999)
    title: str | None = Field(default=None, max_length=300)


@router.patch('/item/{item_id}/move')
def move_item(item_id: int, body: MoveIn, db=Depends(get_db), dev=Depends(current_device)):
    row = _row(db, item_id)
    if row['kind'] == 'music':
        raise HTTPException(status_code=400, detail='No se puede mover música aquí')
    info = _info(row)
    new_kind  = body.kind   if body.kind   is not None else row['kind']
    new_title = body.title  if body.title  is not None else (row['title'] or info.get('title') or '')
    if new_kind == 'episode':
        new_series = (body.series or row['series'] or '').strip()
        if not new_series:
            raise HTTPException(status_code=400, detail='La serie necesita un nombre')
        new_season = body.season if body.season is not None else (row['season'] or 1)
    else:
        new_series = None
        new_season = None
    info['kind']   = new_kind
    info['title']  = new_title
    info['series'] = new_series
    info['season'] = new_season
    info['episode'] = row['episode'] if new_kind == 'episode' else None
    for k in ('series', 'season', 'episode'):
        if info[k] is None:
            del info[k]
    p = _abs(row['path'])
    side = p.with_name(p.name + '.info.json')
    side.write_text(__import__('json').dumps(info, ensure_ascii=False, indent=1), encoding='utf-8')
    db.execute(
        'UPDATE media_items SET kind=?, title=?, series=?, season=?, info_json=? WHERE id=?',
        (new_kind, new_title,
         new_series if new_kind == 'episode' else None,
         new_season if new_kind == 'episode' else None,
         __import__('json').dumps(info, ensure_ascii=False), item_id),
    )
    audit(db, dev['id'], 'media.move', f'{row["path"]} → kind={new_kind} series={new_series} season={new_season}')
    db.commit()
    return {'ok': True, 'kind': new_kind, 'series': new_series, 'season': new_season, 'title': new_title}


# ------------------------------------------------------------------ borrar

def _remove_dir_if_empty(d: Path) -> None:
    """Borra carpetas vacías (o solo con portada) subiendo hasta data/media/<tipo>."""
    root = MEDIA_DIR.resolve()
    stop = {root, (MEDIA_DIR / "musica").resolve(), (MEDIA_DIR / "videos").resolve(),
            (MEDIA_DIR / "videos" / "series").resolve(), (MEDIA_DIR / "videos" / "peliculas").resolve()}
    d = d.resolve()
    while root in d.parents and d not in stop:
        rest = [x for x in d.iterdir() if x.name not in _COVER_NAMES]
        if rest:
            return
        for x in d.iterdir():
            x.unlink()
        d.rmdir()
        d = d.parent


def _delete_row(db, row) -> int:
    p = _abs(row["path"])
    info = _info(row)
    freed = 0
    extra = [p.with_name(p.name + ".info.json"), _side(row, info.get("thumb"))]
    for s in info.get("subs") or []:
        for k in ("vtt", "ass", "srt"):
            extra.append(_side(row, s.get(k)))
    for f in [p, *extra]:
        if f and f.exists() and not f.is_symlink():
            freed += f.stat().st_size
            f.unlink()
    db.execute("DELETE FROM media_items WHERE id = ?", (row["id"],))
    if p.parent.exists():
        _remove_dir_if_empty(p.parent)
    return freed


@router.delete("/item/{item_id}")
def delete_item(item_id: int, db=Depends(get_db), dev=Depends(current_device)):
    row = _row(db, item_id)
    freed = _delete_row(db, row)
    audit(db, dev["id"], "media.delete", row["path"])
    db.commit()
    return {"deleted": 1, "freed_bytes": freed}


@router.delete("/series/{sid}")
def delete_series(sid: str, season: int | None = Query(None, ge=0, le=999),
                  db=Depends(get_db), dev=Depends(current_device)):
    ensure_tables(db)
    rows = [r for r in db.execute("SELECT * FROM media_items WHERE kind = 'episode'")
            if r["series"] and _slug(r["series"]) == sid and (season is None or (r["season"] or 1) == season)]
    if not rows:
        raise HTTPException(status_code=404, detail="Serie no encontrada")
    freed = sum(_delete_row(db, r) for r in rows)
    audit(db, dev["id"], "media.delete_series", f"{rows[0]['series']} · temporada {season if season is not None else 'todas'} · {len(rows)}")
    db.commit()
    return {"deleted": len(rows), "freed_bytes": freed}


@router.delete("/album/{aid}")
def delete_album(aid: str, db=Depends(get_db), dev=Depends(current_device)):
    ensure_tables(db)
    rows = [r for r in db.execute("SELECT * FROM media_items WHERE kind = 'music'") if _slug(_album_key(r)) == aid]
    if not rows:
        raise HTTPException(status_code=404, detail="Álbum no encontrado")
    freed = sum(_delete_row(db, r) for r in rows)
    audit(db, dev["id"], "media.delete_album", f"{_album_key(rows[0])} · {len(rows)}")
    db.commit()
    return {"deleted": len(rows), "freed_bytes": freed}


def start_background_scan() -> None:
    """Escaneo al arrancar, en un hilo para no retrasar el inicio del servidor."""
    def run():
        try:
            scan()
        except Exception as e:  # nunca tumbar el servidor por esto
            print("escaneo de medios:", e)
    threading.Thread(target=run, name="media-scan", daemon=True).start()
