"""Series: agrupar novelas de la misma saga (Lord of Mysteries 1, 2, ...).

Una novela pertenece como mucho a una serie. Se guarda en la tabla
novel_series (novel_id, name, position); la serie existe mientras tenga
alguna novela. Al borrar una novela se borra su fila (ON DELETE CASCADE).

Rutas (todas con token de dispositivo):
  GET    /series                    [{name, books: [{novel_id, position}]}]
  PUT    /series                    {name, novel_ids: [...]}  crea o reemplaza la serie
  POST   /series/rename             {old, new}
  DELETE /series?name=              deshace la serie (las novelas no se tocan)
  PUT    /books/{id}/series         {name, position?}  añade o mueve una novela
  DELETE /books/{id}/series         la saca de su serie
"""
from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import BaseModel, Field

from .auth import audit, current_device, get_db

router = APIRouter(tags=["series"], dependencies=[Depends(current_device)])

_SCHEMA = """
CREATE TABLE IF NOT EXISTS novel_series (
    novel_id INTEGER PRIMARY KEY REFERENCES novels(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    position INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS novel_series_name ON novel_series(name);
"""


def _ensure(db):
    db.executescript(_SCHEMA)


def _clean(name: str) -> str:
    name = " ".join(name.split())
    if not name:
        raise HTTPException(status_code=400, detail="La serie necesita un nombre")
    return name


def _check_novels(db, ids):
    if not ids:
        return
    marks = ",".join("?" * len(ids))
    found = {r["id"] for r in db.execute(f"SELECT id FROM novels WHERE id IN ({marks})", ids)}
    missing = [i for i in ids if i not in found]
    if missing:
        raise HTTPException(status_code=404, detail=f"No existen las novelas {missing}")


class SeriesIn(BaseModel):
    name: str = Field(min_length=1, max_length=120)
    novel_ids: list[int] = Field(min_length=1, max_length=200)


class RenameIn(BaseModel):
    old: str = Field(min_length=1, max_length=120)
    new: str = Field(min_length=1, max_length=120)


class BookSeriesIn(BaseModel):
    name: str = Field(min_length=1, max_length=120)
    position: int | None = Field(default=None, ge=0, le=10000)


@router.get("/series")
def list_series(db=Depends(get_db)):
    _ensure(db)
    rows = db.execute(
        "SELECT s.name, s.novel_id, s.position FROM novel_series s "
        "JOIN novels n ON n.id = s.novel_id ORDER BY s.name COLLATE NOCASE, s.position, s.novel_id"
    ).fetchall()
    out: dict[str, list] = {}
    for r in rows:
        out.setdefault(r["name"], []).append({"novel_id": r["novel_id"], "position": r["position"]})
    return [{"name": k, "books": v} for k, v in out.items()]


@router.put("/series")
def put_series(body: SeriesIn, db=Depends(get_db), dev=Depends(current_device)):
    _ensure(db)
    name = _clean(body.name)
    ids = list(dict.fromkeys(body.novel_ids))
    _check_novels(db, ids)
    db.execute("DELETE FROM novel_series WHERE name = ?", (name,))
    for pos, nid in enumerate(ids):
        db.execute(
            "INSERT INTO novel_series(novel_id, name, position) VALUES (?, ?, ?) "
            "ON CONFLICT(novel_id) DO UPDATE SET name = excluded.name, position = excluded.position",
            (nid, name, pos),
        )
    audit(db, dev["id"], "series.saved", f"{name}: {ids}")
    db.commit()
    return {"name": name, "books": [{"novel_id": n, "position": p} for p, n in enumerate(ids)]}


@router.post("/series/rename")
def rename_series(body: RenameIn, db=Depends(get_db), dev=Depends(current_device)):
    _ensure(db)
    old, new = _clean(body.old), _clean(body.new)
    if old != new and db.execute("SELECT 1 FROM novel_series WHERE name = ?", (new,)).fetchone():
        raise HTTPException(status_code=409, detail="Ya hay una serie con ese nombre")
    cur = db.execute("UPDATE novel_series SET name = ? WHERE name = ?", (new, old))
    if cur.rowcount == 0:
        raise HTTPException(status_code=404, detail="Serie no encontrada")
    audit(db, dev["id"], "series.renamed", f"{old} -> {new}")
    db.commit()
    return {"name": new}


@router.delete("/series")
def delete_series(name: str = Query(..., max_length=120), db=Depends(get_db), dev=Depends(current_device)):
    _ensure(db)
    cur = db.execute("DELETE FROM novel_series WHERE name = ?", (name,))
    audit(db, dev["id"], "series.deleted", f"{name} ({cur.rowcount})")
    db.commit()
    return {"deleted": cur.rowcount}


@router.put("/books/{novel_id}/series")
def put_book_series(novel_id: int, body: BookSeriesIn, db=Depends(get_db), dev=Depends(current_device)):
    _ensure(db)
    _check_novels(db, [novel_id])
    name = _clean(body.name)
    pos = body.position
    if pos is None:
        row = db.execute(
            "SELECT COALESCE(MAX(position), -1) + 1 AS p FROM novel_series WHERE name = ? AND novel_id != ?",
            (name, novel_id),
        ).fetchone()
        pos = row["p"]
    db.execute(
        "INSERT INTO novel_series(novel_id, name, position) VALUES (?, ?, ?) "
        "ON CONFLICT(novel_id) DO UPDATE SET name = excluded.name, position = excluded.position",
        (novel_id, name, pos),
    )
    audit(db, dev["id"], "series.book_added", f"{novel_id} -> {name}#{pos}")
    db.commit()
    return {"novel_id": novel_id, "name": name, "position": pos}


@router.delete("/books/{novel_id}/series")
def delete_book_series(novel_id: int, db=Depends(get_db), dev=Depends(current_device)):
    _ensure(db)
    cur = db.execute("DELETE FROM novel_series WHERE novel_id = ?", (novel_id,))
    audit(db, dev["id"], "series.book_removed", str(novel_id))
    db.commit()
    return {"removed": cur.rowcount}
