"""Ilustraciones de las novelas subidas (EPUB).

Cada imagen se guarda tal cual en `library/{novela}/img/` y en el texto del capítulo
queda una línea propia `[[img:ID]]` en el sitio donde aparecía. Solo los lectores
que lo piden (`/chapters/{id}?images=1`) reciben esas líneas; a los demás (búsqueda,
traducción, versiones viejas de la app) se les quitan.
"""

import re

from fastapi import APIRouter, Depends, HTTPException
from fastapi.responses import FileResponse

from .auth import current_device, get_db
from .db import LIB_DIR

MARK_RE = re.compile(r"\[\[img:(\d+)\]\]")
_MARK_LINE = re.compile(r"^[ \t]*\[\[img:\d+\]\][ \t]*$\n?", re.MULTILINE)

# Solo imágenes de mapa de bits: un SVG puede llevar código.
MIMES = {".jpg": "image/jpeg", ".png": "image/png", ".gif": "image/gif", ".webp": "image/webp"}

SCHEMA = """
CREATE TABLE IF NOT EXISTS chapter_images (
    id INTEGER PRIMARY KEY,
    novel_id INTEGER NOT NULL REFERENCES novels(id) ON DELETE CASCADE,
    file TEXT NOT NULL,
    mime TEXT NOT NULL,
    bytes INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS idx_chapter_images_novel ON chapter_images(novel_id);
"""


def init_tables(db) -> None:
    db.executescript(SCHEMA)
    db.commit()


def is_marker(paragraph: str) -> bool:
    return MARK_RE.fullmatch(paragraph.strip()) is not None


def strip_markers(text: str) -> str:
    """Quita las líneas de imagen (para quien solo quiere el texto)."""
    return _MARK_LINE.sub("", text)


def sniff(data: bytes) -> str | None:
    """Extensión según el contenido real del archivo, no según su nombre."""
    if data[:3] == b"\xff\xd8\xff":
        return ".jpg"
    if data[:8] == b"\x89PNG\r\n\x1a\n":
        return ".png"
    if data[:6] in (b"GIF87a", b"GIF89a"):
        return ".gif"
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return ".webp"
    return None


router = APIRouter(dependencies=[Depends(current_device)])


@router.get("/books/{novel_id}/images/{image_id}")
def get_image(novel_id: int, image_id: int, db=Depends(get_db)):
    row = db.execute(
        "SELECT file, mime FROM chapter_images WHERE id = ? AND novel_id = ?", (image_id, novel_id)
    ).fetchone()
    if not row:
        raise HTTPException(status_code=404, detail="Imagen no encontrada")
    path = (LIB_DIR / row["file"]).resolve()
    if LIB_DIR.resolve() not in path.parents or not path.is_file():
        raise HTTPException(status_code=404, detail="Imagen no encontrada")
    # El id nunca se reutiliza para otra imagen: se puede guardar en caché mucho tiempo.
    return FileResponse(path, media_type=row["mime"], headers={"Cache-Control": "private, max-age=2592000, immutable"})
