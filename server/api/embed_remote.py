import base64
import math
from array import array

from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import BaseModel, Field

from . import embed
from .auth import current_device, get_db

router = APIRouter(prefix="/embed", tags=["embed"], dependencies=[Depends(current_device)])

MAX_BATCH = 6
_PENDING = (
    "FROM chunks c WHERE NOT EXISTS "
    "(SELECT 1 FROM chunk_vectors v WHERE v.chunk_id = c.id AND v.model = ?)"
)


def _check_model(model: str) -> None:
    if model != embed.MODEL:
        raise HTTPException(status_code=400, detail=f"El servidor usa el modelo {embed.MODEL}")


@router.get("/pending")
def pending(
    limit: int = Query(MAX_BATCH, ge=1, le=MAX_BATCH),
    model: str = Query(max_length=100),
    db=Depends(get_db),
):
    _check_model(model)
    rows = db.execute(
        f"SELECT c.id, c.text {_PENDING} ORDER BY c.id LIMIT ?", (model, limit)
    ).fetchall()
    total = db.execute(f"SELECT COUNT(*) {_PENDING}", (model,)).fetchone()[0]
    return {"pending": total, "chunks": [dict(r) for r in rows]}


class VecIn(BaseModel):
    id: int
    vec: str = Field(max_length=20000)


class VectorsIn(BaseModel):
    model: str = Field(max_length=100)
    items: list[VecIn] = Field(min_length=1, max_length=MAX_BATCH)


@router.put("/vectors")
def put_vectors(body: VectorsIn, db=Depends(get_db)):
    _check_model(body.model)
    ref = db.execute(
        "SELECT length(vec) AS n FROM chunk_vectors WHERE model = ? LIMIT 1", (body.model,)
    ).fetchone()
    expected = ref["n"] if ref else None
    saved = 0
    for item in body.items:
        try:
            blob = base64.b64decode(item.vec, validate=True)
        except Exception:
            raise HTTPException(status_code=400, detail="Vector mal codificado")
        if len(blob) % 4 or not 256 <= len(blob) <= 32768 or (expected and len(blob) != expected):
            raise HTTPException(status_code=400, detail="Dimensión de vector inesperada")
        vec = array("f")
        vec.frombytes(blob)
        norm = math.sqrt(sum(x * x for x in vec))
        if not 0.9 <= norm <= 1.1:
            raise HTTPException(status_code=400, detail="El vector no está normalizado")
        if not db.execute("SELECT 1 FROM chunks WHERE id = ?", (item.id,)).fetchone():
            continue
        db.execute(
            "INSERT OR REPLACE INTO chunk_vectors(chunk_id, model, vec) VALUES (?, ?, ?)",
            (item.id, body.model, blob),
        )
        saved += 1
    db.commit()
    return {"saved": saved}
