"""Perfil del lector, compartido entre la app y la web.

Antes vivía solo en el teléfono; ahora se guarda en el servidor para que la
app y la web muestren lo mismo.

Fotos: el servidor guarda solo las fotos ACTUALES. Al cambiar una foto, la
anterior se borra del disco y se reemplaza por la nueva (no queda historial).
  - avatar: una sola imagen (o la portada de una novela, sin archivo propio)
  - fondos: hasta 7 imágenes para el fondo de la app (con rotación opcional)
Las imágenes viven en DATA_DIR/profile/.

Rutas (todas con token de dispositivo):
  GET    /profile                       todo el perfil
  PUT    /profile                       {name?, year_goal?}
  POST   /profile/import                {name?, joined_at?, year_goal?, books?} (migración desde el teléfono;
                                        solo rellena lo que el servidor aún no tiene)
  PUT    /profile/books/{novel_id}      {shelf?, rating?, note?, favorite?}
  DELETE /profile/books/{novel_id}
  PUT    /profile/avatar                cuerpo = imagen JPG/PNG/WEBP (reemplaza y borra la anterior)
  PUT    /profile/avatar/novel/{id}     usar la portada de una novela (borra la imagen anterior)
  DELETE /profile/avatar
  GET    /profile/avatar                la imagen
  POST   /profile/backgrounds           cuerpo = imagen (máx. 7)
  PUT    /profile/backgrounds/{id}      cuerpo = imagen: reemplaza esa foto (borra la anterior)
  DELETE /profile/backgrounds/{id}
  DELETE /profile/backgrounds           borra todas
  PUT    /profile/backgrounds/settings  {rotate?, rotate_minutes?, index?}  (rotate_minutes: 1, 5, 10 o 30)
  GET    /profile/backgrounds/{id}      la imagen
"""
import json
import secrets
import time

from fastapi import APIRouter, Depends, HTTPException, Request
from fastapi.responses import FileResponse
from pydantic import BaseModel, Field

from .auth import audit, current_device, get_db
from .db import DATA_DIR

router = APIRouter(tags=["profile"], dependencies=[Depends(current_device)])

IMG_DIR = DATA_DIR / "profile"
IMG_MAX_BYTES = 8 * 1024 * 1024
MAX_BACKGROUNDS = 7
SHELVES = ("reading", "pending", "finished", "abandoned")
MAX_FAVORITES = 3
ROTATE_MINUTES = (1, 5, 10, 30)

_SCHEMA = """
CREATE TABLE IF NOT EXISTS profile (
    id INTEGER PRIMARY KEY CHECK (id = 1),
    name TEXT NOT NULL DEFAULT 'Mi perfil',
    joined_at TEXT NOT NULL DEFAULT (datetime('now')),
    year_goal INTEGER NOT NULL DEFAULT 12,
    avatar_file TEXT,
    avatar_novel_id INTEGER,
    bg_rotate INTEGER NOT NULL DEFAULT 0,
    bg_index INTEGER NOT NULL DEFAULT 0,
    imported INTEGER NOT NULL DEFAULT 0,
    updated_at TEXT NOT NULL DEFAULT (datetime('now'))
);
INSERT OR IGNORE INTO profile(id) VALUES (1);
CREATE TABLE IF NOT EXISTS profile_books (
    novel_id INTEGER PRIMARY KEY REFERENCES novels(id) ON DELETE CASCADE,
    shelf TEXT NOT NULL DEFAULT 'pending',
    rating INTEGER NOT NULL DEFAULT 0,
    note TEXT NOT NULL DEFAULT '',
    favorite INTEGER NOT NULL DEFAULT 0,
    finished_at TEXT,
    updated_at TEXT NOT NULL DEFAULT (datetime('now'))
);
CREATE TABLE IF NOT EXISTS profile_backgrounds (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    file TEXT NOT NULL,
    position INTEGER NOT NULL DEFAULT 0,
    added_at TEXT NOT NULL DEFAULT (datetime('now'))
);
"""


def _ensure(db):
    db.executescript(_SCHEMA)
    # Columna añadida después: las bases ya creadas no la tienen.
    cols = {r[1] for r in db.execute("PRAGMA table_info(profile)")}
    if "bg_rotate_minutes" not in cols:
        db.execute("ALTER TABLE profile ADD COLUMN bg_rotate_minutes INTEGER NOT NULL DEFAULT 30")
        db.commit()


def _image_ext(data: bytes) -> str | None:
    if data[:3] == b"\xff\xd8\xff":
        return ".jpg"
    if data[:8] == b"\x89PNG\r\n\x1a\n":
        return ".png"
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return ".webp"
    return None


async def _read_image(request: Request) -> tuple[bytes, str]:
    buf = bytearray()
    async for chunk in request.stream():
        buf += chunk
        if len(buf) > IMG_MAX_BYTES:
            raise HTTPException(status_code=413, detail="La imagen supera 8 MB")
    data = bytes(buf)
    ext = _image_ext(data)
    if not ext:
        raise HTTPException(status_code=400, detail="La imagen debe ser JPG, PNG o WEBP")
    return data, ext


def _write(prefix: str, data: bytes, ext: str) -> str:
    IMG_DIR.mkdir(parents=True, exist_ok=True)
    name = f"{prefix}-{int(time.time())}-{secrets.token_hex(4)}{ext}"
    tmp = IMG_DIR / (name + ".tmp")
    tmp.write_bytes(data)
    tmp.replace(IMG_DIR / name)
    return name


def _remove(name: str | None) -> None:
    """Borra una foto vieja del disco (solo dentro de IMG_DIR)."""
    if not name:
        return
    p = (IMG_DIR / name).resolve()
    if IMG_DIR.resolve() in p.parents:
        p.unlink(missing_ok=True)


def _book_out(r) -> dict:
    return {"shelf": r["shelf"], "rating": r["rating"], "note": r["note"],
            "favorite": bool(r["favorite"]), "finishedAt": r["finished_at"],
            "updatedAt": r["updated_at"]}


def _profile(db) -> dict:
    _ensure(db)
    p = db.execute("SELECT * FROM profile WHERE id = 1").fetchone()
    books = {str(r["novel_id"]): _book_out(r) for r in db.execute(
        "SELECT b.* FROM profile_books b JOIN novels n ON n.id = b.novel_id")}
    bgs = [{"id": r["id"], "version": r["file"]} for r in db.execute(
        "SELECT id, file FROM profile_backgrounds ORDER BY position, id")]
    avatar = None
    if p["avatar_file"]:
        avatar = {"kind": "image", "version": p["avatar_file"]}
    elif p["avatar_novel_id"]:
        avatar = {"kind": "novel", "novel_id": p["avatar_novel_id"]}
    return {
        "name": p["name"], "joined_at": p["joined_at"], "year_goal": p["year_goal"],
        "avatar": avatar, "books": books,
        "backgrounds": {"items": bgs, "rotate": bool(p["bg_rotate"]),
                        "rotate_minutes": p["bg_rotate_minutes"],
                        "index": min(p["bg_index"], max(len(bgs) - 1, 0))},
        "imported": bool(p["imported"]), "updated_at": p["updated_at"],
    }


def _touch(db):
    db.execute("UPDATE profile SET updated_at = datetime('now') WHERE id = 1")


# ------------------------------------------------------------------ datos

class ProfileIn(BaseModel):
    name: str | None = Field(default=None, min_length=1, max_length=60)
    year_goal: int | None = Field(default=None, ge=1, le=500)


class BookIn(BaseModel):
    shelf: str | None = None
    rating: int | None = Field(default=None, ge=0, le=5)
    note: str | None = Field(default=None, max_length=4000)
    favorite: bool | None = None


class ImportIn(BaseModel):
    name: str | None = Field(default=None, max_length=60)
    joined_at: str | None = Field(default=None, max_length=40)
    year_goal: int | None = Field(default=None, ge=1, le=500)
    books: dict[str, dict] | None = None


@router.get("/profile")
def get_profile(db=Depends(get_db)):
    return _profile(db)


@router.put("/profile")
def put_profile(body: ProfileIn, db=Depends(get_db), dev=Depends(current_device)):
    _ensure(db)
    if body.name is not None:
        name = " ".join(body.name.split())
        if not name:
            raise HTTPException(status_code=400, detail="Escribe un nombre visible")
        db.execute("UPDATE profile SET name = ? WHERE id = 1", (name,))
    if body.year_goal is not None:
        db.execute("UPDATE profile SET year_goal = ? WHERE id = 1", (body.year_goal,))
    _touch(db)
    audit(db, dev["id"], "profile.updated", None)
    db.commit()
    return _profile(db)


def _apply_book(db, novel_id: int, body: BookIn):
    if body.shelf is not None and body.shelf not in SHELVES:
        raise HTTPException(status_code=400, detail="Estado de lectura no válido")
    if not db.execute("SELECT 1 FROM novels WHERE id = ?", (novel_id,)).fetchone():
        raise HTTPException(status_code=404, detail="Novela no encontrada")
    prev = db.execute("SELECT * FROM profile_books WHERE novel_id = ?", (novel_id,)).fetchone()
    shelf = body.shelf or (prev["shelf"] if prev else "pending")
    rating = body.rating if body.rating is not None else (prev["rating"] if prev else 0)
    note = body.note if body.note is not None else (prev["note"] if prev else "")
    fav = body.favorite if body.favorite is not None else (bool(prev["favorite"]) if prev else False)
    if fav and not (prev and prev["favorite"]):
        n = db.execute("SELECT COUNT(*) AS c FROM profile_books WHERE favorite = 1 AND novel_id != ?",
                       (novel_id,)).fetchone()["c"]
        if n >= MAX_FAVORITES:
            raise HTTPException(status_code=409, detail="Elige hasta 3 novelas favoritas")
    finished = prev["finished_at"] if prev else None
    if shelf == "finished" and not (prev and prev["shelf"] == "finished"):
        finished = time.strftime("%Y-%m-%dT%H:%M:%S")
    if shelf != "finished":
        finished = None
    db.execute(
        "INSERT INTO profile_books(novel_id, shelf, rating, note, favorite, finished_at, updated_at) "
        "VALUES (?, ?, ?, ?, ?, ?, datetime('now')) ON CONFLICT(novel_id) DO UPDATE SET "
        "shelf = excluded.shelf, rating = excluded.rating, note = excluded.note, "
        "favorite = excluded.favorite, finished_at = excluded.finished_at, updated_at = excluded.updated_at",
        (novel_id, shelf, rating, note, int(fav), finished),
    )


@router.put("/profile/books/{novel_id}")
def put_book(novel_id: int, body: BookIn, db=Depends(get_db), dev=Depends(current_device)):
    _ensure(db)
    _apply_book(db, novel_id, body)
    _touch(db)
    audit(db, dev["id"], "profile.book", str(novel_id))
    db.commit()
    r = db.execute("SELECT * FROM profile_books WHERE novel_id = ?", (novel_id,)).fetchone()
    return _book_out(r)


@router.delete("/profile/books/{novel_id}")
def delete_book(novel_id: int, db=Depends(get_db), dev=Depends(current_device)):
    _ensure(db)
    cur = db.execute("DELETE FROM profile_books WHERE novel_id = ?", (novel_id,))
    _touch(db)
    db.commit()
    return {"removed": cur.rowcount}


@router.post("/profile/import")
def import_profile(body: ImportIn, db=Depends(get_db), dev=Depends(current_device)):
    """Sube el perfil que había en el teléfono. No pisa lo que el servidor ya tenga."""
    _ensure(db)
    p = db.execute("SELECT * FROM profile WHERE id = 1").fetchone()
    if body.name and p["name"] == "Mi perfil":
        db.execute("UPDATE profile SET name = ? WHERE id = 1", (" ".join(body.name.split())[:60],))
    if body.joined_at and not p["imported"]:
        db.execute("UPDATE profile SET joined_at = ? WHERE id = 1", (body.joined_at[:40],))
    if body.year_goal and p["year_goal"] == 12:
        db.execute("UPDATE profile SET year_goal = ? WHERE id = 1", (body.year_goal,))
    added = 0
    for key, v in (body.books or {}).items():
        try:
            nid = int(key)
        except ValueError:
            continue
        if db.execute("SELECT 1 FROM profile_books WHERE novel_id = ?", (nid,)).fetchone():
            continue
        if not db.execute("SELECT 1 FROM novels WHERE id = ?", (nid,)).fetchone():
            continue
        shelf = v.get("shelf") if v.get("shelf") in SHELVES else "pending"
        fav = bool(v.get("favorite")) and db.execute(
            "SELECT COUNT(*) AS c FROM profile_books WHERE favorite = 1").fetchone()["c"] < MAX_FAVORITES
        db.execute(
            "INSERT INTO profile_books(novel_id, shelf, rating, note, favorite, finished_at) VALUES (?, ?, ?, ?, ?, ?)",
            (nid, shelf, max(0, min(5, int(v.get("rating") or 0))), str(v.get("note") or "")[:4000], int(fav),
             v.get("finishedAt") if shelf == "finished" else None),
        )
        added += 1
    db.execute("UPDATE profile SET imported = 1 WHERE id = 1")
    _touch(db)
    audit(db, dev["id"], "profile.imported", f"{added} novelas")
    db.commit()
    return _profile(db)


# ------------------------------------------------------------------ avatar

@router.put("/profile/avatar")
async def put_avatar(request: Request, db=Depends(get_db), dev=Depends(current_device)):
    _ensure(db)
    data, ext = await _read_image(request)
    old = db.execute("SELECT avatar_file FROM profile WHERE id = 1").fetchone()["avatar_file"]
    name = _write("avatar", data, ext)
    db.execute("UPDATE profile SET avatar_file = ?, avatar_novel_id = NULL WHERE id = 1", (name,))
    _touch(db)
    audit(db, dev["id"], "profile.avatar", f"{len(data)} bytes")
    db.commit()
    _remove(old)  # la foto anterior se elimina del servidor
    return _profile(db)


@router.put("/profile/avatar/novel/{novel_id}")
def put_avatar_novel(novel_id: int, db=Depends(get_db), dev=Depends(current_device)):
    _ensure(db)
    if not db.execute("SELECT 1 FROM novels WHERE id = ?", (novel_id,)).fetchone():
        raise HTTPException(status_code=404, detail="Novela no encontrada")
    old = db.execute("SELECT avatar_file FROM profile WHERE id = 1").fetchone()["avatar_file"]
    db.execute("UPDATE profile SET avatar_file = NULL, avatar_novel_id = ? WHERE id = 1", (novel_id,))
    _touch(db)
    db.commit()
    _remove(old)
    return _profile(db)


@router.delete("/profile/avatar")
def delete_avatar(db=Depends(get_db), dev=Depends(current_device)):
    _ensure(db)
    old = db.execute("SELECT avatar_file FROM profile WHERE id = 1").fetchone()["avatar_file"]
    db.execute("UPDATE profile SET avatar_file = NULL, avatar_novel_id = NULL WHERE id = 1")
    _touch(db)
    db.commit()
    _remove(old)
    return _profile(db)


@router.get("/profile/avatar")
def get_avatar(db=Depends(get_db)):
    _ensure(db)
    name = db.execute("SELECT avatar_file FROM profile WHERE id = 1").fetchone()["avatar_file"]
    if not name or not (IMG_DIR / name).is_file():
        raise HTTPException(status_code=404, detail="Sin foto de perfil")
    return FileResponse(IMG_DIR / name, headers={"Cache-Control": "private, max-age=86400"})


# ------------------------------------------------------------------ fondos

class BgSettingsIn(BaseModel):
    rotate: bool | None = None
    rotate_minutes: int | None = None
    index: int | None = Field(default=None, ge=0, le=MAX_BACKGROUNDS - 1)


@router.post("/profile/backgrounds")
async def add_background(request: Request, db=Depends(get_db), dev=Depends(current_device)):
    _ensure(db)
    n = db.execute("SELECT COUNT(*) AS c FROM profile_backgrounds").fetchone()["c"]
    if n >= MAX_BACKGROUNDS:
        raise HTTPException(status_code=409, detail=f"Máximo {MAX_BACKGROUNDS} fotos de fondo")
    data, ext = await _read_image(request)
    name = _write("fondo", data, ext)
    pos = db.execute("SELECT COALESCE(MAX(position), -1) + 1 AS p FROM profile_backgrounds").fetchone()["p"]
    db.execute("INSERT INTO profile_backgrounds(file, position) VALUES (?, ?)", (name, pos))
    db.execute("UPDATE profile SET bg_index = ? WHERE id = 1", (n,))
    _touch(db)
    audit(db, dev["id"], "profile.background.added", f"{len(data)} bytes")
    db.commit()
    return _profile(db)


@router.put("/profile/backgrounds/settings")
def bg_settings(body: BgSettingsIn, db=Depends(get_db), dev=Depends(current_device)):
    _ensure(db)
    n = db.execute("SELECT COUNT(*) AS c FROM profile_backgrounds").fetchone()["c"]
    if body.rotate is not None:
        if body.rotate and n < 2:
            raise HTTPException(status_code=400, detail="Guarda al menos dos imágenes para activar la rotación")
        db.execute("UPDATE profile SET bg_rotate = ? WHERE id = 1", (int(body.rotate),))
    if body.rotate_minutes is not None:
        if body.rotate_minutes not in ROTATE_MINUTES:
            raise HTTPException(status_code=400, detail="El intervalo debe ser 1, 5, 10 o 30 minutos")
        db.execute("UPDATE profile SET bg_rotate_minutes = ? WHERE id = 1", (body.rotate_minutes,))
    if body.index is not None:
        db.execute("UPDATE profile SET bg_index = ? WHERE id = 1", (min(body.index, max(n - 1, 0)),))
    _touch(db)
    db.commit()
    return _profile(db)


@router.put("/profile/backgrounds/{bg_id}")
async def replace_background(bg_id: int, request: Request, db=Depends(get_db), dev=Depends(current_device)):
    _ensure(db)
    row = db.execute("SELECT file FROM profile_backgrounds WHERE id = ?", (bg_id,)).fetchone()
    if not row:
        raise HTTPException(status_code=404, detail="Foto no encontrada")
    data, ext = await _read_image(request)
    name = _write("fondo", data, ext)
    db.execute("UPDATE profile_backgrounds SET file = ? WHERE id = ?", (name, bg_id))
    _touch(db)
    db.commit()
    _remove(row["file"])
    return _profile(db)


@router.delete("/profile/backgrounds/{bg_id}")
def delete_background(bg_id: int, db=Depends(get_db), dev=Depends(current_device)):
    _ensure(db)
    row = db.execute("SELECT file FROM profile_backgrounds WHERE id = ?", (bg_id,)).fetchone()
    if not row:
        raise HTTPException(status_code=404, detail="Foto no encontrada")
    db.execute("DELETE FROM profile_backgrounds WHERE id = ?", (bg_id,))
    n = db.execute("SELECT COUNT(*) AS c FROM profile_backgrounds").fetchone()["c"]
    db.execute("UPDATE profile SET bg_index = MIN(bg_index, ?), bg_rotate = CASE WHEN ? < 2 THEN 0 ELSE bg_rotate END WHERE id = 1",
               (max(n - 1, 0), n))
    _touch(db)
    db.commit()
    _remove(row["file"])
    return _profile(db)


@router.delete("/profile/backgrounds")
def clear_backgrounds(db=Depends(get_db), dev=Depends(current_device)):
    _ensure(db)
    files = [r["file"] for r in db.execute("SELECT file FROM profile_backgrounds")]
    db.execute("DELETE FROM profile_backgrounds")
    db.execute("UPDATE profile SET bg_index = 0, bg_rotate = 0 WHERE id = 1")
    _touch(db)
    db.commit()
    for f in files:
        _remove(f)
    return _profile(db)


@router.get("/profile/backgrounds/{bg_id}")
def get_background(bg_id: int, db=Depends(get_db)):
    _ensure(db)
    row = db.execute("SELECT file FROM profile_backgrounds WHERE id = ?", (bg_id,)).fetchone()
    if not row or not (IMG_DIR / row["file"]).is_file():
        raise HTTPException(status_code=404, detail="Foto no encontrada")
    return FileResponse(IMG_DIR / row["file"], headers={"Cache-Control": "private, max-age=86400"})


def cleanup_orphans(db) -> int:
    """Borra del disco fotos que ya no usa nadie (por si algo falló a mitad)."""
    _ensure(db)
    used = {r["file"] for r in db.execute("SELECT file FROM profile_backgrounds")}
    a = db.execute("SELECT avatar_file FROM profile WHERE id = 1").fetchone()["avatar_file"]
    if a:
        used.add(a)
    n = 0
    if IMG_DIR.is_dir():
        for f in IMG_DIR.iterdir():
            if f.is_file() and f.name not in used:
                f.unlink(missing_ok=True)
                n += 1
    return n
