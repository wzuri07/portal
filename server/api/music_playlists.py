"""Playlists de música y «Tus me gusta» (compartidas entre la app y la web).

Se guardan en data/media/.playlists.json. Cada canción se guarda por su id y
por su ruta: si un nuevo escaneo cambia el id, se recupera por la ruta.

  GET    /media/playlists                      todas (incluye «Tus me gusta»)
  POST   /media/playlists                      {name, tracks?}  crea
  PATCH  /media/playlists/{pid}                {name?, tracks?} renombra / reordena
  DELETE /media/playlists/{pid}                borra (la de me gusta no)
  POST   /media/playlists/{pid}/tracks         {ids: [...]}     añade (sin repetir)
  DELETE /media/playlists/{pid}/tracks/{id}    quita una canción
"""
from __future__ import annotations

import json
import secrets
import threading
import time

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field

from .auth import current_device, get_db
from .media_scan import MEDIA_DIR, ensure_tables

router = APIRouter(prefix="/media/playlists", tags=["media"])

_FILE = MEDIA_DIR / ".playlists.json"
_lock = threading.Lock()
LIKED = "liked"


def _now() -> str:
    return time.strftime("%Y-%m-%d %H:%M:%S", time.gmtime())


def _load() -> dict:
    try:
        d = json.loads(_FILE.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        d = {}
    d.setdefault("playlists", [])
    if not any(p["id"] == LIKED for p in d["playlists"]):
        d["playlists"].insert(0, {"id": LIKED, "name": "Tus me gusta", "system": True,
                                  "tracks": [], "created": _now(), "updated": _now()})
    return d


def _save(d: dict) -> None:
    _FILE.parent.mkdir(parents=True, exist_ok=True)
    tmp = _FILE.with_suffix(".tmp")
    tmp.write_text(json.dumps(d, ensure_ascii=False, indent=1), encoding="utf-8")
    tmp.replace(_FILE)


def _music_index(db) -> tuple[dict[int, str], dict[str, int]]:
    ensure_tables(db)
    rows = db.execute("SELECT id, path FROM media_items WHERE kind = 'music'").fetchall()
    by_id = {r["id"]: r["path"] for r in rows}
    return by_id, {p: i for i, p in by_id.items()}


def _resolve(p: dict, by_id: dict, by_path: dict) -> list[int]:
    """Ids vigentes de la playlist (repara ids cambiados, quita los borrados)."""
    out = []
    for e in p["tracks"]:
        i = e.get("id")
        if i in by_id and (not e.get("path") or by_id[i] == e["path"]):
            out.append(i)
        elif e.get("path") in by_path:
            out.append(by_path[e["path"]])
    return out


def _public(p: dict, by_id: dict, by_path: dict) -> dict:
    ids = _resolve(p, by_id, by_path)
    return {"id": p["id"], "name": p["name"], "system": bool(p.get("system")),
            "tracks": ids, "created": p.get("created"), "updated": p.get("updated")}


def _find(d: dict, pid: str) -> dict:
    for p in d["playlists"]:
        if p["id"] == pid:
            return p
    raise HTTPException(status_code=404, detail="No existe esa playlist")


def _entries(ids: list[int], by_id: dict) -> list[dict]:
    return [{"id": i, "path": by_id[i]} for i in ids if i in by_id]


class NewPlaylist(BaseModel):
    name: str = Field(min_length=1, max_length=80)
    tracks: list[int] = Field(default_factory=list, max_length=5000)


class EditPlaylist(BaseModel):
    name: str | None = Field(None, min_length=1, max_length=80)
    tracks: list[int] | None = Field(None, max_length=5000)


class AddTracks(BaseModel):
    ids: list[int] = Field(min_length=1, max_length=5000)


@router.get("")
def listar(db=Depends(get_db), dev=Depends(current_device)):
    by_id, by_path = _music_index(db)
    with _lock:
        d = _load()
    return [_public(p, by_id, by_path) for p in d["playlists"]]


@router.post("")
def crear(body: NewPlaylist, db=Depends(get_db), dev=Depends(current_device)):
    by_id, by_path = _music_index(db)
    name = body.name.strip()
    if not name:
        raise HTTPException(status_code=422, detail="Ponle un nombre")
    p = {"id": secrets.token_hex(5), "name": name, "tracks": _entries(list(dict.fromkeys(body.tracks)), by_id),
         "created": _now(), "updated": _now()}
    with _lock:
        d = _load()
        d["playlists"].append(p)
        _save(d)
    return _public(p, by_id, by_path)


@router.patch("/{pid}")
def editar(pid: str, body: EditPlaylist, db=Depends(get_db), dev=Depends(current_device)):
    by_id, by_path = _music_index(db)
    with _lock:
        d = _load()
        p = _find(d, pid)
        if body.name is not None:
            if p.get("system"):
                raise HTTPException(status_code=400, detail="Esta playlist no se puede renombrar")
            p["name"] = body.name.strip() or p["name"]
        if body.tracks is not None:
            p["tracks"] = _entries(list(dict.fromkeys(body.tracks)), by_id)
        p["updated"] = _now()
        _save(d)
    return _public(p, by_id, by_path)


@router.delete("/{pid}")
def borrar(pid: str, dev=Depends(current_device)):
    with _lock:
        d = _load()
        p = _find(d, pid)
        if p.get("system"):
            raise HTTPException(status_code=400, detail="Esta playlist no se puede borrar")
        d["playlists"].remove(p)
        _save(d)
    return {"ok": True}


@router.post("/{pid}/tracks")
def anadir(pid: str, body: AddTracks, db=Depends(get_db), dev=Depends(current_device)):
    by_id, by_path = _music_index(db)
    with _lock:
        d = _load()
        p = _find(d, pid)
        have = set(_resolve(p, by_id, by_path))
        nuevos = [i for i in dict.fromkeys(body.ids) if i in by_id and i not in have]
        # «Tus me gusta» pone lo último arriba, como en las apps de música
        if p["id"] == LIKED:
            p["tracks"] = _entries(nuevos, by_id) + p["tracks"]
        else:
            p["tracks"] += _entries(nuevos, by_id)
        p["updated"] = _now()
        _save(d)
    return {**_public(p, by_id, by_path), "added": len(nuevos)}


@router.delete("/{pid}/tracks/{track_id}")
def quitar(pid: str, track_id: int, db=Depends(get_db), dev=Depends(current_device)):
    by_id, by_path = _music_index(db)
    with _lock:
        d = _load()
        p = _find(d, pid)
        ids = [i for i in _resolve(p, by_id, by_path) if i != track_id]
        p["tracks"] = _entries(ids, by_id)
        p["updated"] = _now()
        _save(d)
    return _public(p, by_id, by_path)
