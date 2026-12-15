"""Rutas para la web (y la app): página web, marcadores, estadísticas,
estado del servidor y subida de novelas (TXT, EPUB, DOCX).

Se registra en main.py con:
    from .web import router as web_router, log_reading
    app.include_router(web_router)
"""
import html
import logging
import os
import re
import shutil
import threading
import time
import zipfile
from datetime import date, timedelta
from html.parser import HTMLParser
import posixpath
from io import BytesIO
from pathlib import Path, PurePosixPath
from urllib.parse import unquote
from xml.etree import ElementTree as ET

from fastapi import APIRouter, Depends, HTTPException, Query, Request
from fastapi.responses import FileResponse, RedirectResponse
from pydantic import BaseModel, Field

from . import embed, images, rag
from .auth import audit, current_device, get_db
from .db import LIB_DIR

log = logging.getLogger("web")

WEB_DIR = Path(__file__).resolve().parent.parent / "web"
# EPUB y DOCX pueden traer muchas imágenes (que se descartan): se aceptan hasta 300 MB y
# se guardan en disco mientras llegan, no en memoria. El TXT se lee entero: 30 MB.
UPLOAD_MAX_BYTES = 300 * 1024 * 1024
TXT_MAX_BYTES = 30 * 1024 * 1024
MAX_CHAPTERS = 5000

router = APIRouter(tags=["web"])
auth = [Depends(current_device)]

SCHEMA = """
CREATE TABLE IF NOT EXISTS bookmarks (
    id INTEGER PRIMARY KEY,
    novel_id INTEGER NOT NULL REFERENCES novels(id) ON DELETE CASCADE,
    chapter_id INTEGER NOT NULL REFERENCES chapters(id) ON DELETE CASCADE,
    note TEXT,
    created_at TEXT NOT NULL DEFAULT (datetime('now')),
    UNIQUE (chapter_id)
);
CREATE TABLE IF NOT EXISTS reading_log (
    chapter_id INTEGER NOT NULL REFERENCES chapters(id) ON DELETE CASCADE,
    novel_id INTEGER NOT NULL REFERENCES novels(id) ON DELETE CASCADE,
    day TEXT NOT NULL,
    PRIMARY KEY (chapter_id, day)
);
CREATE TABLE IF NOT EXISTS reading_time (
    day TEXT PRIMARY KEY,
    seconds INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS translations (
    chapter_id INTEGER NOT NULL REFERENCES chapters(id) ON DELETE CASCADE,
    lang TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'running',
    file TEXT,
    title TEXT,
    error TEXT,
    model TEXT,
    updated_at TEXT NOT NULL DEFAULT (datetime('now')),
    PRIMARY KEY (chapter_id, lang)
);
CREATE TABLE IF NOT EXISTS glossary (
    id INTEGER PRIMARY KEY,
    novel_id INTEGER NOT NULL REFERENCES novels(id) ON DELETE CASCADE,
    source TEXT NOT NULL,
    target TEXT NOT NULL DEFAULT '',
    ignore_case INTEGER NOT NULL DEFAULT 0,
    whole_word INTEGER NOT NULL DEFAULT 1,
    created_at TEXT NOT NULL DEFAULT (datetime('now')),
    updated_at TEXT NOT NULL DEFAULT (datetime('now')),
    UNIQUE (novel_id, source)
);
"""


def init_tables(db) -> None:
    db.executescript(SCHEMA)
    db.commit()


# ---------------------------------------------------------------- página web

# El token vive en localStorage: connect-src 'self' impide enviarlo a otro sitio aunque
# se colara HTML en un título o capítulo descargado. El script en línea obliga a 'unsafe-inline'.
WEB_CSP = (
    "default-src 'self'; script-src 'self' 'unsafe-inline'; "
    "style-src 'self' 'unsafe-inline' https://fonts.googleapis.com; font-src https://fonts.gstatic.com; "
    "img-src 'self' data: blob: https:; connect-src 'self'; frame-ancestors 'none'; "
    "base-uri 'none'; object-src 'none'; form-action 'self'"
)


@router.get("/", include_in_schema=False)
def root():
    return RedirectResponse("/web/")


@router.get("/web", include_in_schema=False)
@router.get("/web/", include_in_schema=False)
def web_page():
    page = WEB_DIR / "index.html"
    if not page.is_file():
        raise HTTPException(status_code=404, detail="La web no está instalada")
    # La página no contiene datos: todo se pide luego con el token del navegador.
    return FileResponse(page, media_type="text/html", headers={
        "Cache-Control": "no-cache",
        "X-Frame-Options": "DENY",
        "Referrer-Policy": "no-referrer",
        "Content-Security-Policy": WEB_CSP,
    })


# ---------------------------------------------------------- registro de lectura

_last_ping: dict[int, float] = {}
_ping_lock = threading.Lock()
IDLE_GAP = 300  # más de 5 min sin guardar progreso = pausa, no cuenta como lectura


def log_reading(db, device_id: int, novel_id: int, chapter_id: int) -> None:
    """Se llama cada vez que un dispositivo guarda el progreso de lectura."""
    try:
        today = db.execute("SELECT date('now', 'localtime') AS d").fetchone()["d"]
        db.execute(
            "INSERT OR IGNORE INTO reading_log(chapter_id, novel_id, day) VALUES (?, ?, ?)",
            (chapter_id, novel_id, today),
        )
        now = time.time()
        with _ping_lock:
            prev = _last_ping.get(device_id)
            _last_ping[device_id] = now
        if prev and 0 < now - prev < IDLE_GAP:
            db.execute(
                "INSERT INTO reading_time(day, seconds) VALUES (?, ?) "
                "ON CONFLICT(day) DO UPDATE SET seconds = seconds + excluded.seconds",
                (today, int(now - prev)),
            )
        db.commit()
    except Exception:
        log.warning("No se pudo registrar la lectura", exc_info=True)


@router.get("/stats", dependencies=auth)
def stats(db=Depends(get_db)):
    today = date.fromisoformat(db.execute("SELECT date('now', 'localtime') AS d").fetchone()["d"])
    start = today - timedelta(days=90)
    per = {r["day"]: r["n"] for r in db.execute(
        "SELECT day, COUNT(*) AS n FROM reading_log WHERE day >= ? GROUP BY day", (start.isoformat(),)
    )}
    days = [(start + timedelta(days=i)).isoformat() for i in range(91)]
    heat = [per.get(d, 0) for d in days]

    streak, d = 0, today
    if not per.get(d.isoformat()):
        d -= timedelta(days=1)  # hoy todavía no ha leído: la racha sigue viva desde ayer
    while per.get(d.isoformat()):
        streak += 1
        d -= timedelta(days=1)

    seconds = db.execute("SELECT COALESCE(SUM(seconds), 0) AS s FROM reading_time").fetchone()["s"]
    top = db.execute(
        "SELECT n.id AS novel_id, n.title, COUNT(DISTINCT rl.chapter_id) AS chapters "
        "FROM reading_log rl JOIN novels n ON n.id = rl.novel_id "
        "GROUP BY n.id ORDER BY chapters DESC LIMIT 6"
    ).fetchall()
    week = days[-7:]
    return {
        "streak_days": streak,
        "minutes_total": seconds // 60,
        "chapters_week": sum(per.get(x, 0) for x in week),
        "per_day": [[x, per.get(x, 0)] for x in week],
        "heat": heat,
        "top": [dict(r) for r in top],
    }


# ------------------------------------------------------------------ marcadores

class BookmarkIn(BaseModel):
    novel_id: int
    chapter_id: int
    note: str = Field("", max_length=300)


_BM_SELECT = (
    "SELECT b.id, b.novel_id, n.title AS novel_title, b.chapter_id, c.number AS chapter_number, "
    "c.title AS chapter_title, b.note, b.created_at FROM bookmarks b "
    "JOIN novels n ON n.id = b.novel_id JOIN chapters c ON c.id = b.chapter_id "
)


@router.get("/bookmarks", dependencies=auth)
def list_bookmarks(db=Depends(get_db)):
    return [dict(r) for r in db.execute(_BM_SELECT + "ORDER BY b.id DESC LIMIT 500")]


@router.post("/bookmarks")
def add_bookmark(body: BookmarkIn, db=Depends(get_db), dev=Depends(current_device)):
    ok = db.execute(
        "SELECT 1 FROM chapters WHERE id = ? AND novel_id = ?", (body.chapter_id, body.novel_id)
    ).fetchone()
    if not ok:
        raise HTTPException(status_code=404, detail="Capítulo no encontrado en esta novela")
    db.execute(
        "INSERT INTO bookmarks(novel_id, chapter_id, note) VALUES (?, ?, ?) "
        "ON CONFLICT(chapter_id) DO UPDATE SET note = excluded.note",
        (body.novel_id, body.chapter_id, body.note.strip()),
    )
    audit(db, dev["id"], "bookmark.added", str(body.chapter_id))
    db.commit()
    return dict(db.execute(_BM_SELECT + "WHERE b.chapter_id = ?", (body.chapter_id,)).fetchone())


@router.delete("/bookmarks/{bookmark_id}")
def delete_bookmark(bookmark_id: int, db=Depends(get_db), dev=Depends(current_device)):
    cur = db.execute("DELETE FROM bookmarks WHERE id = ?", (bookmark_id,))
    if cur.rowcount == 0:
        raise HTTPException(status_code=404, detail="Marcador no encontrado")
    audit(db, dev["id"], "bookmark.deleted", str(bookmark_id))
    db.commit()
    return {"deleted": bookmark_id}


# ----------------------------------------------------------- estado del servidor

def _cpu_temp() -> float | None:
    found: dict[str, float] = {}
    for p in sorted(Path("/sys/class/hwmon").glob("hwmon*/temp*_input")):
        try:
            name = (p.parent / "name").read_text().strip()
            val = int(p.read_text()) / 1000
        except (OSError, ValueError):
            continue
        if 0 < val < 120:
            found.setdefault(name, val)
    for name in ("k10temp", "zenpower", "coretemp", "cpu_thermal", "acpitz"):
        if name in found:
            return round(found[name], 1)
    return round(next(iter(found.values())), 1) if found else None


@router.get("/system/status", dependencies=auth)
def system_status():
    total, _, free = shutil.disk_usage("/")
    mem = {}
    try:
        with open("/proc/meminfo") as f:
            for line in f:
                k, v = line.split(":", 1)
                mem[k] = int(v.split()[0])
        with open("/proc/uptime") as f:
            uptime = float(f.read().split()[0])
    except OSError:
        uptime = 0
    t, a = mem.get("MemTotal", 0), mem.get("MemAvailable", 0)
    return {
        "disk_free_gb": round(free / 1e9, 1),
        "disk_total_gb": round(total / 1e9, 1),
        "ram_used_gb": round((t - a) / 1e6, 1),
        "ram_total_gb": round(t / 1e6, 1),
        "cpu_temp_c": _cpu_temp(),
        "load_1m": round(os.getloadavg()[0], 2),
        "uptime_h": round(uptime / 3600, 1),
        "backup": _backup_summary(),
    }


# ------------------------------------------------------------- subir novelas
# El archivo llega como cuerpo binario (sin multipart) con la cabecera X-Filename.

_CH_HEAD = re.compile(
    r"^\s*(?:#+\s*)?(?:chapter|cap[ií]tulo|cap\.)\s*(\d{1,5})\b.*$|^\s*第\s*([0-9零一二三四五六七八九十百千]+)\s*[章回].*$",
    re.IGNORECASE,
)


def _split_text(text: str) -> list[tuple[str, list[str]]]:
    """Divide texto plano en capítulos por encabezados tipo 'Chapter 12' o '第12章'."""
    chapters: list[tuple[str, list[str]]] = []
    title, buf = None, []
    for raw in text.splitlines():
        line = raw.strip()
        if _CH_HEAD.match(line) and len(line) < 120:
            if title is not None or any(buf):
                chapters.append((title or "Prólogo", buf))
            title, buf = line.lstrip("# ").strip(), []
        elif line:
            buf.append(line)
    if title is not None or buf:
        chapters.append((title or "Capítulo 1", buf))
    chapters = [(t, p) for t, p in chapters if p]
    if len(chapters) == 1 and len(chapters[0][1]) > 400:
        # Sin encabezados: bloques de ~150 párrafos para que el lector no sea eterno.
        paras = chapters[0][1]
        chapters = [(f"Parte {i // 150 + 1}", paras[i:i + 150]) for i in range(0, len(paras), 150)]
    return chapters


class _TextHTML(HTMLParser):
    BLOCK = {"p", "div", "br", "h1", "h2", "h3", "h4", "li", "section", "blockquote"}

    def __init__(self):
        super().__init__()
        self.parts, self.title, self._in_title, self._skip = [], "", False, 0
        self.images: list[str] = []  # rutas de <img src> y <svg><image href> en orden

    def handle_starttag(self, tag, attrs):
        if tag in ("script", "style", "title"):
            self._skip += 1
        if tag in ("img", "image") and not self._skip:
            a = dict(attrs)
            src = a.get("src") or a.get("xlink:href") or a.get("href")
            if src:
                # Marca en su propia línea; _parse_epub la cambia por la imagen guardada.
                self.parts.append(f"\n\x00IMG{len(self.images)}\x00\n")
                self.images.append(src)
        if tag in self.BLOCK:
            self.parts.append("\n")
        if tag in ("h1", "h2", "h3"):
            self._in_title = True

    def handle_endtag(self, tag):
        if tag in ("script", "style", "title"):
            self._skip = max(0, self._skip - 1)
        if tag in self.BLOCK:
            self.parts.append("\n")
        if tag in ("h1", "h2", "h3"):
            self._in_title = False

    def handle_data(self, data):
        if self._skip:
            return
        if self._in_title and not self.title and data.strip():
            self.title = data.strip()
        self.parts.append(data)


# Lo que se descomprime de un EPUB: texto, portada e ilustraciones.
UNZIP_MAX_TOTAL = 450 * 1024 * 1024
UNZIP_MAX_MEMBER = 50 * 1024 * 1024
IMG_MAX_BYTES = 20 * 1024 * 1024  # una ilustración más grande se omite
IMG_MAX_COUNT = 3000
_IMG_TOKEN = re.compile(r"\x00IMG(\d+)\x00")
_TMP_MARK = re.compile(r"\[\[img:#(\d+)\]\]")


class _ImageSink:
    """Guarda las ilustraciones de un EPUB en una carpeta provisional.

    Cada imagen distinta se guarda una vez y se devuelve una marca provisional
    `[[img:#n]]`; al crear la novela se cambia por el id definitivo."""

    def __init__(self, folder: Path, skip: str | None = None):
        self.folder, self.skip = folder, skip
        self.saved: dict[str, str | None] = {}
        self.items: list[tuple[str, str, int]] = []  # (archivo, mime, bytes)

    def add(self, z: zipfile.ZipFile, key: str) -> str | None:
        if key == self.skip:  # la portada ya se guarda aparte
            return None
        if key in self.saved:
            return self.saved[key]
        mark = None
        try:
            info = z.getinfo(key)
        except KeyError:
            info = None
        if info and info.file_size <= IMG_MAX_BYTES and len(self.items) < IMG_MAX_COUNT:
            data = _zread(z, key)
            ext = images.sniff(data)
            if ext:
                name = f"{len(self.items) + 1}{ext}"
                self.folder.mkdir(parents=True, exist_ok=True)
                (self.folder / name).write_bytes(data)
                self.items.append((name, images.MIMES[ext], len(data)))
                mark = f"[[img:#{len(self.items)}]]"
        self.saved[key] = mark
        return mark


def _zip_path(page: str, src: str) -> str | None:
    """Ruta dentro del zip de una imagen enlazada desde [page] (None si es externa)."""
    src = unquote(src.split("#", 1)[0].split("?", 1)[0]).strip()
    if not src or re.match(r"^[a-z][a-z0-9+.-]*:", src, re.I):  # http:, data:…
        return None
    joined = posixpath.normpath(posixpath.join(posixpath.dirname(page), src))
    return None if joined.startswith("../") else joined


def _open_zip(data) -> zipfile.ZipFile:
    """Abre un EPUB/DOCX (bytes o ruta en disco). Los límites contra "bombas zip" se
    aplican al leer cada parte con _zread: las imágenes, que no se usan, no cuentan."""
    z = zipfile.ZipFile(BytesIO(data) if isinstance(data, (bytes, bytearray)) else data)
    z.read_total = 0
    return z


def _zread(z: zipfile.ZipFile, name: str) -> bytes:
    """Lee una parte del zip sin pasar de UNZIP_MAX_MEMBER ni de UNZIP_MAX_TOTAL en total."""
    size = z.getinfo(name).file_size  # zipfile no descomprime más de lo que dice la cabecera
    z.read_total += size
    if size > UNZIP_MAX_MEMBER or z.read_total > UNZIP_MAX_TOTAL:
        raise HTTPException(status_code=400, detail="El archivo descomprimido es demasiado grande")
    return z.read(name)


def _parse_epub(data, img_dir: Path | None = None) -> tuple[dict, list[tuple[str, list[str]]], list]:
    """Devuelve (datos, capítulos, imágenes). Con [img_dir] guarda allí las ilustraciones."""
    z = _open_zip(data)
    ns = {"c": "urn:oasis:names:tc:opendocument:xmlns:container",
          "opf": "http://www.idpf.org/2007/opf", "dc": "http://purl.org/dc/elements/1.1/"}
    opf_path = ET.fromstring(_zread(z, "META-INF/container.xml")).find(".//c:rootfile", ns).get("full-path")
    opf = ET.fromstring(_zread(z, opf_path))
    base = PurePosixPath(opf_path).parent
    meta = {
        "title": (opf.findtext(".//dc:title", "", ns) or "").strip(),
        "author": (opf.findtext(".//dc:creator", "", ns) or "").strip(),
        "description": re.sub(r"<[^>]+>", " ", html.unescape(opf.findtext(".//dc:description", "", ns) or "")).strip(),
    }
    manifest = {i.get("id"): i for i in opf.findall(".//opf:manifest/opf:item", ns)}
    cover_id = next((m.get("content") for m in opf.findall(".//opf:metadata/opf:meta", ns) if m.get("name") == "cover"), None)
    cover_item = manifest.get(cover_id) if cover_id else next(
        (i for i in manifest.values() if "cover-image" in (i.get("properties") or "")), None)
    cover_key = None
    if cover_item is not None:
        try:
            cover_key = posixpath.normpath(str(base / cover_item.get("href")))
            meta["cover"] = (_zread(z, cover_key), PurePosixPath(cover_item.get("href")).suffix.lower())
        except KeyError:
            pass
    sink = _ImageSink(img_dir, skip=cover_key) if img_dir else None
    chapters = []
    pending: list[str] = []  # ilustraciones de páginas sin texto: van al capítulo siguiente
    for ref in opf.findall(".//opf:spine/opf:itemref", ns):
        item = manifest.get(ref.get("idref"))
        if item is None or "html" not in (item.get("media-type") or ""):
            continue
        page = posixpath.normpath(str(base / item.get("href")))
        try:
            raw = _zread(z, page).decode("utf-8", "replace")
        except KeyError:
            continue
        p = _TextHTML()
        p.feed(raw)
        paras = []
        for x in "".join(p.parts).split("\n"):
            x = x.strip()
            token = _IMG_TOKEN.fullmatch(x)
            if token:
                key = _zip_path(page, p.images[int(token.group(1))]) if sink else None
                mark = sink.add(z, key) if key else None
                if mark:
                    paras.append(mark)
            elif x:
                paras.append(_IMG_TOKEN.sub("", x))
        words = sum(len(x.split()) for x in paras if not _TMP_MARK.fullmatch(x))
        if words < 60:  # portada, índice, créditos… (sus ilustraciones sí se guardan)
            pending += [x for x in paras if _TMP_MARK.fullmatch(x)]
            continue
        title = p.title or f"Capítulo {len(chapters) + 1}"
        if paras and paras[0] == title:
            paras = paras[1:]
        chapters.append((title, pending + paras))
        pending = []
    if pending and chapters:
        chapters[-1][1].extend(pending)
    return meta, chapters, (sink.items if sink else [])


def _parse_docx(data) -> tuple[dict, list[tuple[str, list[str]]]]:
    z = _open_zip(data)
    w = "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}"
    root = ET.fromstring(_zread(z, "word/document.xml"))
    lines = []
    for para in root.iter(w + "p"):
        text = "".join(t.text or "" for t in para.iter(w + "t")).strip()
        style = para.find(f"{w}pPr/{w}pStyle")
        is_head = style is not None and re.match(r"(Heading|Ttulo|Titulo|Título)\s*[12]", style.get(w + "val", ""), re.I)
        if text:
            lines.append(("# " + text) if is_head and not _CH_HEAD.match(text) else text)
    text = "\n".join(lines)
    if not _CH_HEAD.search(text) and any(l.startswith("# ") for l in lines):
        # Usa los títulos de Word como separadores de capítulo.
        chapters, title, buf = [], None, []
        for l in lines:
            if l.startswith("# "):
                if buf:
                    chapters.append((title or f"Capítulo {len(chapters) + 1}", buf))
                title, buf = l[2:], []
            else:
                buf.append(l)
        if buf:
            chapters.append((title or f"Capítulo {len(chapters) + 1}", buf))
        return {}, chapters
    return {}, _split_text("\n".join(l[2:] if l.startswith("# ") else l for l in lines))


def _decode_text(data: bytes) -> str:
    for enc in ("utf-8-sig", "gb18030", "latin-1"):
        try:
            return data.decode(enc)
        except UnicodeDecodeError:
            continue
    return data.decode("utf-8", "replace")


@router.post("/uploads")
async def upload_novel(
    request: Request,
    title: str = Query("", max_length=200),
    db=Depends(get_db),
    dev=Depends(current_device),
):
    filename = os.path.basename(unquote(request.headers.get("x-filename", ""))).strip()[:200]
    ext = os.path.splitext(filename)[1].lower()
    if ext not in (".txt", ".epub", ".docx"):
        raise HTTPException(status_code=400, detail="Formato no admitido: usa EPUB, DOCX o TXT")
    limit = TXT_MAX_BYTES if ext == ".txt" else UPLOAD_MAX_BYTES
    # Se guarda en disco mientras llega (/tmp es memoria en el servidor) y se borra al terminar.
    UPLOAD_TMP.mkdir(parents=True, exist_ok=True)
    for old in UPLOAD_TMP.iterdir():  # restos de subidas cortadas (reinicio, red caída)
        try:
            if time.time() - old.stat().st_mtime > 3600:
                shutil.rmtree(old, ignore_errors=True) if old.is_dir() else old.unlink()
        except OSError:
            pass
    fd, tmp_name = tempfile.mkstemp(dir=UPLOAD_TMP, suffix=ext)
    tmp = Path(tmp_name)
    img_tmp = tmp.with_suffix(".img")  # ilustraciones mientras se crea la novela
    pics: list = []
    try:
        size = 0
        with os.fdopen(fd, "wb") as out:
            async for chunk in request.stream():
                size += len(chunk)
                if size > limit:
                    raise HTTPException(
                        status_code=413, detail=f"El archivo supera {limit // (1024 * 1024)} MB"
                    )
                out.write(chunk)
        try:
            if ext == ".epub":
                meta, chapters, pics = await run_in_threadpool(_parse_epub, str(tmp), img_tmp)
            elif ext == ".docx":
                meta, chapters = await run_in_threadpool(_parse_docx, str(tmp))
            else:
                meta, chapters = {}, _split_text(_decode_text(tmp.read_bytes()))
        except (zipfile.BadZipFile, ET.ParseError, KeyError, AttributeError):
            raise HTTPException(status_code=400, detail="No se pudo leer el archivo; puede estar dañado")
        if not chapters:
            raise HTTPException(status_code=400, detail="El archivo no tiene texto que se pueda leer")
        return _save_upload(db, dev, title, filename, ext, meta, chapters[:MAX_CHAPTERS], tmp, img_tmp, pics)
    finally:
        tmp.unlink(missing_ok=True)
        shutil.rmtree(img_tmp, ignore_errors=True)


def _save_upload(db, dev, title, filename, ext, meta, chapters, tmp: Path, img_tmp: Path, pics: list) -> dict:
    """Crea la novela con sus capítulos, ilustraciones y el archivo original."""
    name = title.strip() or meta.get("title") or os.path.splitext(filename)[0] or "Novela subida"
    db.execute("INSERT OR IGNORE INTO sources(name, base_url) VALUES ('manual', NULL)")
    source_id = db.execute("SELECT id FROM sources WHERE name = 'manual'").fetchone()["id"]
    cur = db.execute(
        "INSERT INTO novels(title, author, description, source_id, categories) VALUES (?, ?, ?, ?, 'subida')",
        (name[:200], (meta.get("author") or "")[:120] or None, (meta.get("description") or "")[:4000] or None, source_id),
    )
    novel_id = cur.lastrowid
    folder = LIB_DIR / str(novel_id)
    folder.mkdir(parents=True, exist_ok=True)
    # Ilustraciones: a su carpeta definitiva y marcas provisionales -> ids reales.
    ids: dict[str, str] = {}
    if pics:
        shutil.move(str(img_tmp), str(folder / "img"))
        for n, (fname, mime, nbytes) in enumerate(pics, start=1):
            c = db.execute(
                "INSERT INTO chapter_images(novel_id, file, mime, bytes) VALUES (?, ?, ?, ?)",
                (novel_id, f"{novel_id}/img/{fname}", mime, nbytes),
            )
            ids[str(n)] = f"[[img:{c.lastrowid}]]"
        chapters = [(t, [_TMP_MARK.sub(lambda m: ids.get(m.group(1), ""), x) for x in paras]) for t, paras in chapters]
    # El archivo tal como se subió: permite volver a importarlo si cambia el lector.
    shutil.move(str(tmp), str(folder / f"original{ext}"))
    for n, (ch_title, paras) in enumerate(chapters, start=1):
        rel = f"{novel_id}/{n}.md"
        (LIB_DIR / rel).write_text(f"# {ch_title}\n\n" + "\n\n".join(paras) + "\n", encoding="utf-8")
        db.execute(
            "INSERT INTO chapters(novel_id, number, title, file, status) VALUES (?, ?, ?, ?, 'downloaded')",
            (novel_id, n, ch_title[:200], rel),
        )
    cover = meta.get("cover")
    if cover and cover[1] in (".jpg", ".jpeg", ".png", ".webp") and len(cover[0]) <= 5_000_000:
        rel = f"{novel_id}/cover{cover[1]}"
        (LIB_DIR / rel).write_bytes(cover[0])
        db.execute("UPDATE novels SET cover_path = ? WHERE id = ?", (rel, novel_id))
    audit(db, dev["id"], "novel.uploaded", f"{novel_id}: {filename} ({len(chapters)} caps, {len(pics)} imágenes)")
    db.commit()

    def index():
        from .db import connect
        conn = connect()
        try:
            for (cid,) in conn.execute("SELECT id FROM chapters WHERE novel_id = ?", (novel_id,)).fetchall():
                rag.index_chapter(conn, cid)
            embed.kick()
        except Exception:
            log.warning("No se pudo indexar la novela subida %s", novel_id, exc_info=True)
        finally:
            conn.close()

    threading.Thread(target=index, daemon=True, name=f"index-{novel_id}").start()
    return {"novel_id": novel_id, "title": name, "chapters": len(chapters), "images": len(pics)}


# --------------------------------------------------------- actualizar la app
# Opcional: un APK propio publicado con POST /app/publish (token en data/secrets).
# Android solo acepta la actualización si está firmada con la misma clave que la app
# instalada, así que un APK ajeno no puede reemplazarla.

import hashlib  # noqa: E402
import json  # noqa: E402
import tempfile  # noqa: E402

from starlette.concurrency import run_in_threadpool  # noqa: E402

from .db import DATA_DIR  # noqa: E402

APP_DIR = DATA_DIR / "app"
UPLOAD_TMP = DATA_DIR / "tmp" / "uploads"
APK_MAX_BYTES = 150 * 1024 * 1024
COVER_MAX_BYTES = 8 * 1024 * 1024


def body_limit(path: str, default: int) -> int:
    """Tamaño máximo de petición por ruta (lo usa el middleware de main.py)."""
    if path == "/uploads":
        return UPLOAD_MAX_BYTES
    if path == "/app/publish":
        return APK_MAX_BYTES
    if re.fullmatch(r"/books/\d+/cover", path):
        return COVER_MAX_BYTES
    if path in ("/profile/avatar", "/profile/backgrounds") or re.fullmatch(r"/profile/backgrounds/\d+", path):
        return COVER_MAX_BYTES
    return default


def _latest() -> dict | None:
    meta = APP_DIR / "latest.json"
    apk = APP_DIR / "app-release.apk"
    if not meta.is_file() or not apk.is_file():
        return None
    try:
        return json.loads(meta.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None


@router.get("/app/latest", dependencies=auth)
def app_latest():
    info = _latest()
    if not info:
        raise HTTPException(status_code=404, detail="No hay versiones publicadas")
    return info


@router.get("/app/apk", dependencies=auth)
def app_apk():
    if not _latest():
        raise HTTPException(status_code=404, detail="No hay versiones publicadas")
    return FileResponse(
        APP_DIR / "app-release.apk",
        media_type="application/vnd.android.package-archive",
        filename="biblioteca.apk",
    )


@router.post("/app/publish")
async def app_publish(
    request: Request,
    version_name: str = Query(..., max_length=40, pattern=r"^[0-9A-Za-z.\-]+$"),
    version_code: int = Query(..., ge=1),
    notes: str = Query("", max_length=1000),
    db=Depends(get_db),
    dev=Depends(current_device),
):
    current = _latest()
    if current and version_code < int(current.get("version_code", 0)):
        raise HTTPException(
            status_code=409,
            detail=f"Ya hay publicada una versión más nueva ({current.get('version_name')}+{current.get('version_code')}). "
                   "Sube el número de versión en pubspec.yaml.",
        )
    APP_DIR.mkdir(parents=True, exist_ok=True)
    sha, size = hashlib.sha256(), 0
    fd, tmp_name = tempfile.mkstemp(dir=APP_DIR, suffix=".part")
    tmp = Path(tmp_name)
    try:
        with os.fdopen(fd, "wb") as out:
            async for chunk in request.stream():
                size += len(chunk)
                if size > APK_MAX_BYTES:
                    raise HTTPException(status_code=413, detail="El APK es demasiado grande")
                sha.update(chunk)
                out.write(chunk)
        with open(tmp, "rb") as f:
            if f.read(2) != b"PK" or size < 100_000:
                raise HTTPException(status_code=400, detail="El archivo no parece un APK")
        tmp.replace(APP_DIR / "app-release.apk")
    finally:
        tmp.unlink(missing_ok=True)
    info = {
        "version_name": version_name,
        "version_code": version_code,
        "notes": notes.strip(),
        "size": size,
        "sha256": sha.hexdigest(),
        "published_at": time.strftime("%Y-%m-%d %H:%M:%S", time.gmtime()),
    }
    (APP_DIR / "latest.json").write_text(json.dumps(info, ensure_ascii=False), encoding="utf-8")
    audit(db, dev["id"], "app.published", f"{version_name}+{version_code} ({size} bytes)")
    db.commit()
    return info


# ------------------------------------------------------------ búsqueda unificada
# Combina la búsqueda por significado (embeddings en Ollama) con la de palabras
# exactas (FTS5). Si Ollama está ocupado o no responde, usa solo palabras exactas.

import urllib.error  # noqa: E402
import urllib.request  # noqa: E402
from array import array  # noqa: E402

from .ai import llm  # noqa: E402

SEARCH_EMBED_TIMEOUT = 25


def _embed_query_quick(query: str) -> array:
    q = query.strip()[:500]
    if "qwen3-embedding" in embed.MODEL:
        q = f"Instruct: {embed.TASK}\nQuery:{q}"
    body = json.dumps({"model": embed.MODEL, "input": [q], "keep_alive": "10m"}).encode()
    req = urllib.request.Request(
        f"{llm.OLLAMA_URL}/api/embed", body, {"Content-Type": "application/json"}
    )
    try:
        with urllib.request.urlopen(req, timeout=SEARCH_EMBED_TIMEOUT) as resp:
            vecs = json.load(resp).get("embeddings") or []
    except (urllib.error.URLError, TimeoutError, OSError, ValueError) as exc:
        raise llm.AIUnavailable(str(exc)) from exc
    if not vecs:
        raise llm.AIUnavailable("Ollama no devolvió el vector")
    return array("f", vecs[0])


_PASSAGE_SQL = (
    "SELECT c.id, c.idx, c.chapter_id, c.text, ch.number, ch.title, ch.novel_id, n.title AS novel, "
    "(SELECT COUNT(*) FROM chunks c2 WHERE c2.chapter_id = c.chapter_id) AS n_chunks "
    "FROM chunks c JOIN chapters ch ON ch.id = c.chapter_id JOIN novels n ON n.id = ch.novel_id "
)


def _passage(r, snippet: str, score, match: str) -> dict:
    n = max(1, r["n_chunks"] or 1)
    return {
        "novel_id": r["novel_id"],
        "novel_title": r["novel"],
        "chapter_id": r["chapter_id"],
        "chapter_number": r["number"],
        "chapter_title": r["title"],
        "snippet": snippet,
        "score": score,
        "match": match,
        # posición aproximada del pasaje dentro del capítulo (0..1) para abrir el lector ahí
        "position": round(r["idx"] / n, 3),
    }


def _semantic(db, qvec: array, limit: int) -> tuple[list[dict], list[tuple[float, int]]]:
    top = embed._top(db, "chunk_vectors", "chunk_id", qvec, limit * 6)
    out: list[dict] = []
    if top:
        marks = ",".join("?" * len(top))
        rows = {r["id"]: r for r in db.execute(_PASSAGE_SQL + f"WHERE c.id IN ({marks})", [i for _, i in top])}
        seen = set()
        for score, cid in top:
            r = rows.get(cid)
            if r is None or r["chapter_id"] in seen:
                continue
            seen.add(r["chapter_id"])
            text = " ".join(r["text"].split())
            out.append(_passage(r, text[:280] + ("…" if len(text) > 280 else ""), round(score, 3), "semantic"))
            if len(out) >= limit:
                break
    novels = embed._top(db, "novel_vectors", "novel_id", qvec, 6)
    return out, novels


def _keyword(db, query: str, limit: int) -> list[dict]:
    words = rag._keywords(query)
    if not words:
        return []
    sql = (
        "SELECT c.id, c.idx, c.chapter_id, ch.number, ch.title, ch.novel_id, n.title AS novel, "
        "(SELECT COUNT(*) FROM chunks c2 WHERE c2.chapter_id = c.chapter_id) AS n_chunks, "
        "snippet(chunks_fts, 0, '[', ']', ' … ', 32) AS snip "
        "FROM chunks_fts JOIN chunks c ON c.id = chunks_fts.rowid "
        "JOIN chapters ch ON ch.id = c.chapter_id JOIN novels n ON n.id = ch.novel_id "
        "WHERE chunks_fts MATCH ? ORDER BY bm25(chunks_fts) LIMIT ?"
    )
    rows = []
    for joiner in (" AND ", " OR "):
        rows = db.execute(sql, (joiner.join('"%s"' % w for w in words), limit * 4)).fetchall()
        if rows:
            break
    out, seen = [], set()
    for r in rows:
        if r["chapter_id"] in seen:
            continue
        seen.add(r["chapter_id"])
        out.append(_passage(r, " ".join(r["snip"].split()), None, "text"))
        if len(out) >= limit:
            break
    return out


@router.get("/search/all", dependencies=auth)
def search_all(
    q: str = Query(min_length=1, max_length=200),
    mode: str = Query("auto", pattern="^(auto|semantic|text)$"),
    limit: int = Query(8, ge=1, le=20),
    db=Depends(get_db),
):
    query = q.strip()
    pending, novels_pending = embed.pending_counts(db)
    total = db.execute("SELECT COUNT(*) FROM chunks").fetchone()[0]
    result = {
        "query": query, "mode": mode, "used": [], "notice": None,
        "novels": [], "passages": [],
        "index": {"chunks": total, "pending": pending},
    }
    have_vectors = db.execute(
        "SELECT 1 FROM chunk_vectors WHERE model = ? LIMIT 1", (embed.MODEL,)
    ).fetchone() is not None

    novel_scores: dict[int, float | None] = {}
    if mode in ("auto", "semantic"):
        if not have_vectors:
            result["notice"] = "La búsqueda por significado aún no tiene capítulos indexados; se usaron palabras exactas."
        else:
            try:
                qvec = _embed_query_quick(query)
                passages, novels = _semantic(db, qvec, limit)
                result["passages"] += passages
                for s, nid in novels:
                    novel_scores[nid] = round(s, 3)
                result["used"].append("semantic")
            except llm.AIUnavailable:
                result["notice"] = "El modelo de búsqueda no respondió (¿Ollama ocupado?); se usaron palabras exactas."

    if mode == "text" or (mode == "auto") or not result["used"]:
        have = {p["chapter_id"] for p in result["passages"]}
        extra = [p for p in _keyword(db, query, limit) if p["chapter_id"] not in have]
        # En modo automático, las coincidencias exactas complementan (nombres propios, términos raros).
        room = limit if mode == "text" or not result["used"] else max(3, limit // 2)
        result["passages"] += extra[:room]
        result["used"].append("text")
        match = rag._keywords(query)
        if match:
            fts = " OR ".join('"%s"*' % w.replace('"', "") for w in match)
            for r in db.execute(
                "SELECT rowid FROM novels_fts WHERE novels_fts MATCH ? ORDER BY rank LIMIT 6", (fts,)
            ):
                novel_scores.setdefault(r["rowid"], None)

    if novel_scores:
        ids = list(novel_scores)[:6]
        marks = ",".join("?" * len(ids))
        rows = {r["id"]: r for r in db.execute(
            f"SELECT n.id, n.title, n.author, n.description, "
            f"(SELECT COUNT(*) FROM chapters c WHERE c.novel_id = n.id AND c.status = 'downloaded') AS chapters_downloaded "
            f"FROM novels n WHERE n.id IN ({marks})", ids)}
        for nid in ids:
            r = rows.get(nid)
            if r:
                d = dict(r)
                d["description"] = (d["description"] or "")[:220]
                d["score"] = novel_scores[nid]
                result["novels"].append(d)
    return result


# ------------------------------------------------- eliminar novelas y portadas

import ipaddress  # noqa: E402
import socket  # noqa: E402
from urllib.parse import quote, urlparse  # noqa: E402

import requests  # noqa: E402

USER_AGENT = "Portal/1.0 (+https://github.com/wzuri07/portal)"


def _novel_or_404(db, novel_id: int):
    row = db.execute("SELECT id, title, cover_path FROM novels WHERE id = ?", (novel_id,)).fetchone()
    if not row:
        raise HTTPException(status_code=404, detail="Novela no encontrada")
    return row


@router.delete("/books/{novel_id}")
def delete_novel(novel_id: int, db=Depends(get_db), dev=Depends(current_device)):
    """Borra la novela, sus capítulos, progreso, marcadores, índice de búsqueda y archivos."""
    row = _novel_or_404(db, novel_id)
    n_ch = db.execute("SELECT COUNT(*) AS n FROM chapters WHERE novel_id = ?", (novel_id,)).fetchone()["n"]
    # Las descargas en curso de esta novela se cancelan; el worker se detiene en el siguiente capítulo.
    db.execute(
        "UPDATE downloads SET status = 'cancelled', updated_at = datetime('now') "
        "WHERE novel_id = ? AND status IN ('queued', 'running')",
        (novel_id,),
    )
    db.execute("DELETE FROM novels WHERE id = ?", (novel_id,))  # el resto se borra en cascada
    audit(db, dev["id"], "novel.deleted", f"{novel_id}: {row['title']} ({n_ch} caps)")
    db.commit()
    folder = (LIB_DIR / str(novel_id)).resolve()
    if LIB_DIR.resolve() in folder.parents and folder.is_dir():
        shutil.rmtree(folder, ignore_errors=True)
    return {"deleted": novel_id, "title": row["title"], "chapters": n_ch}


def _image_ext(data: bytes) -> str | None:
    if data[:3] == b"\xff\xd8\xff":
        return ".jpg"
    if data[:8] == b"\x89PNG\r\n\x1a\n":
        return ".png"
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return ".webp"
    return None


def _save_cover(db, novel_id: int, data: bytes, device_id: int, how: str) -> dict:
    ext = _image_ext(data)
    if not ext:
        raise HTTPException(status_code=400, detail="La imagen debe ser JPG, PNG o WEBP")
    if len(data) > COVER_MAX_BYTES:
        raise HTTPException(status_code=413, detail="La imagen supera 8 MB")
    folder = LIB_DIR / str(novel_id)
    folder.mkdir(parents=True, exist_ok=True)
    for old in folder.glob("cover.*"):
        old.unlink(missing_ok=True)
    rel = f"{novel_id}/cover{ext}"
    tmp = LIB_DIR / f"{novel_id}/cover.tmp"
    tmp.write_bytes(data)
    tmp.replace(LIB_DIR / rel)
    db.execute("UPDATE novels SET cover_path = ? WHERE id = ?", (rel, novel_id))
    audit(db, device_id, "cover.changed", f"{novel_id} ({how}, {len(data)} bytes)")
    db.commit()
    return {"novel_id": novel_id, "cover_version": int(time.time())}


@router.put("/books/{novel_id}/cover")
async def upload_cover(novel_id: int, request: Request, db=Depends(get_db), dev=Depends(current_device)):
    _novel_or_404(db, novel_id)
    buf = bytearray()
    async for chunk in request.stream():
        buf += chunk
        if len(buf) > COVER_MAX_BYTES:
            raise HTTPException(status_code=413, detail="La imagen supera 8 MB")
    return _save_cover(db, novel_id, bytes(buf), dev["id"], "subida")


def _public_host(host: str) -> bool:
    """True si todas las IP del dominio son públicas (evita que el servidor pida a la LAN o a Tailscale)."""
    try:
        infos = socket.getaddrinfo(host, 443, proto=socket.IPPROTO_TCP)
    except socket.gaierror:
        return False
    for info in infos:
        ip = ipaddress.ip_address(info[4][0])
        if (ip.is_private or ip.is_loopback or ip.is_link_local or ip.is_reserved
                or ip.is_multicast or ip.is_unspecified or ip in ipaddress.ip_network("100.64.0.0/10")):
            return False
    return True


def _fetch_image(url: str) -> bytes:
    for _ in range(4):  # sigue hasta 3 redirecciones, comprobando cada destino
        p = urlparse(url)
        if p.scheme not in ("http", "https") or not p.hostname or not _public_host(p.hostname):
            raise HTTPException(status_code=400, detail="Ese enlace no es una dirección pública válida")
        try:
            r = requests.get(url, headers={"User-Agent": USER_AGENT, "Accept": "image/*"},
                             timeout=15, stream=True, allow_redirects=False)
        except requests.RequestException:
            raise HTTPException(status_code=502, detail="No se pudo descargar la imagen")
        if r.is_redirect and r.headers.get("location"):
            url = requests.compat.urljoin(url, r.headers["location"])
            r.close()
            continue
        if r.status_code != 200:
            raise HTTPException(status_code=502, detail=f"El sitio respondió {r.status_code} al pedir la imagen")
        data = bytearray()
        for chunk in r.iter_content(65536):
            data += chunk
            if len(data) > COVER_MAX_BYTES:
                raise HTTPException(status_code=413, detail="La imagen supera 8 MB")
        return bytes(data)
    raise HTTPException(status_code=400, detail="Demasiadas redirecciones")


class CoverUrlIn(BaseModel):
    url: str = Field(min_length=8, max_length=2000)


@router.post("/books/{novel_id}/cover/from-url")
def cover_from_url(novel_id: int, body: CoverUrlIn, db=Depends(get_db), dev=Depends(current_device)):
    _novel_or_404(db, novel_id)
    data = _fetch_image(body.url.strip())
    return _save_cover(db, novel_id, data, dev["id"], "enlace")


@router.get("/books/{novel_id}/cover/search", dependencies=auth)
def cover_search(novel_id: int, q: str = Query("", max_length=200), db=Depends(get_db)):
    """Portadas candidatas desde catálogos públicos de libros (Google Books y Open Library)."""
    row = _novel_or_404(db, novel_id)
    query = (q or row["title"]).strip()
    out: list[dict] = []
    s = requests.Session()
    s.headers["User-Agent"] = USER_AGENT
    try:
        r = s.get("https://www.googleapis.com/books/v1/volumes",
                  params={"q": query, "maxResults": 20, "printType": "books"}, timeout=10)
        for it in (r.json().get("items") or []) if r.ok else []:
            vi = it.get("volumeInfo") or {}
            thumb = (vi.get("imageLinks") or {}).get("thumbnail")
            if thumb:
                thumb = thumb.replace("http://", "https://")
                out.append({
                    "thumb": thumb,
                    "url": thumb.replace("&edge=curl", "") + "&fife=w800",
                    "title": vi.get("title", ""),
                    "author": ", ".join(vi.get("authors") or [])[:80],
                    "source": "Google Books",
                })
    except (requests.RequestException, ValueError):
        log.warning("Google Books no respondió", exc_info=True)
    try:
        r = s.get("https://openlibrary.org/search.json",
                  params={"q": query, "limit": 20, "fields": "title,author_name,cover_i"}, timeout=10)
        for d in (r.json().get("docs") or []) if r.ok else []:
            cid = d.get("cover_i")
            if cid:
                out.append({
                    "thumb": f"https://covers.openlibrary.org/b/id/{cid}-M.jpg",
                    "url": f"https://covers.openlibrary.org/b/id/{cid}-L.jpg",
                    "title": d.get("title", ""),
                    "author": ", ".join(d.get("author_name") or [])[:80],
                    "source": "Open Library",
                })
    except (requests.RequestException, ValueError):
        log.warning("Open Library no respondió", exc_info=True)
    return {
        "query": query,
        "results": out[:24],
        "web_search": f"https://www.google.com/search?tbm=isch&q={quote(query + ' novel cover')}",
    }


# ------------------------------------------------------------ copias de seguridad
# La copia (api.backup) guarda la base de datos y la biblioteca en DATA_DIR/backups.
# La crea cada noche private-library-backup.timer (systemd, 03:30); aquí solo se listan,
# se descargan y se pueden pedir a mano. La PC descarga la más reciente con pull-backup.ps1.

from . import backup as _backup  # noqa: E402

BACKUP_KEEP = int(os.environ.get("PL_BACKUP_KEEP", "7"))
_backup_lock = threading.Lock()
_backup_state = {"running": False, "error": None}


def _backups() -> list[Path]:
    return sorted(_backup.BACKUP_DIR.glob("pl-backup-*.tar.gz"))


def _backup_info(p: Path) -> dict:
    st = p.stat()
    return {
        "name": p.name,
        "size_mb": round(st.st_size / 1e6, 1),
        "created_at": time.strftime("%Y-%m-%d %H:%M:%S", time.gmtime(st.st_mtime)),
    }


def _backup_summary() -> dict:
    try:
        files = _backups()
    except OSError:
        files = []
    return {
        "count": len(files),
        "last": _backup_info(files[-1]) if files else None,
        "running": _backup_state["running"],
        "error": _backup_state["error"],
    }


def _run_backup() -> bool:
    """Crea una copia si no hay otra en curso. Devuelve False si ya había una en marcha."""
    if not _backup_lock.acquire(blocking=False):
        return False
    _backup_state.update(running=True, error=None)
    try:
        _backup.run(BACKUP_KEEP)
    except Exception as exc:
        log.exception("Falló la copia de seguridad")
        _backup_state["error"] = str(exc)[:200]
    finally:
        _backup_state["running"] = False
        _backup_lock.release()
    return True


_started = False
_init_tables_base = init_tables


def init_tables(db) -> None:  # noqa: F811  (main.py la llama una vez al arrancar)
    global _started
    _init_tables_base(db)
    ai_engine.init_tables(db)
    db.execute(
        "UPDATE translations SET status = 'error', error = 'Se interrumpió al reiniciar el servidor' "
        "WHERE status = 'running'"
    )
    db.commit()
    if not _started:
        _started = True
        pass  # limpieza con NVIDIA desactivada: solo texto original


@router.get("/system/backups", dependencies=auth)
def list_backups():
    return {**_backup_summary(), "backups": [_backup_info(p) for p in reversed(_backups())]}


@router.post("/system/backups")
def create_backup(db=Depends(get_db), dev=Depends(current_device)):
    if _backup_state["running"]:
        raise HTTPException(status_code=409, detail="Ya hay una copia en curso")
    audit(db, dev["id"], "backup.requested", None)
    db.commit()
    threading.Thread(target=_run_backup, daemon=True, name="backup-manual").start()
    return {"started": True}


@router.get("/system/backups/{name}", dependencies=auth)
def download_backup(name: str):
    files = _backups()
    if name == "latest":
        if not files:
            raise HTTPException(status_code=404, detail="Aún no hay copias")
        path = files[-1]
    else:
        path = next((p for p in files if p.name == name), None)
        if path is None:
            raise HTTPException(status_code=404, detail="Copia no encontrada")
    return FileResponse(path, media_type="application/gzip", filename=path.name)


# ------------------------------------------------- glosario de reemplazos
# Reglas "texto -> reemplazo" por novela, para corregir nombres que la traducción
# automática escribe distinto en cada capítulo. El servidor solo las guarda:
# la app y la web las aplican al mostrar el capítulo; los archivos no se tocan.

GLOSSARY_MAX_RULES = 500


class GlossaryIn(BaseModel):
    source: str = Field(..., max_length=120)
    target: str = Field("", max_length=160)
    ignore_case: bool = False
    whole_word: bool = True


def _glossary_clean(body: GlossaryIn) -> tuple[str, str]:
    source = " ".join(body.source.split())
    target = " ".join(body.target.split())
    if not source:
        raise HTTPException(status_code=422, detail="Escribe el texto que quieres reemplazar")
    if source == target and not body.ignore_case:
        # Con "ignorar mayúsculas" sí tiene sentido: unifica cómo se escribe.
        raise HTTPException(status_code=422, detail="El reemplazo es igual al texto original")
    return source, target


def _glossary_rule(r) -> dict:
    return {
        "id": r["id"],
        "source": r["source"],
        "target": r["target"],
        "ignore_case": bool(r["ignore_case"]),
        "whole_word": bool(r["whole_word"]),
    }


def _glossary_payload(db, novel_id: int) -> dict:
    rows = db.execute(
        "SELECT id, source, target, ignore_case, whole_word, updated_at FROM glossary "
        "WHERE novel_id = ? ORDER BY source COLLATE NOCASE, id",
        (novel_id,),
    ).fetchall()
    return {
        "novel_id": novel_id,
        "updated_at": max((r["updated_at"] for r in rows), default=None),
        "rules": [_glossary_rule(r) for r in rows],
    }


@router.get("/books/{novel_id}/glossary", dependencies=auth)
def get_glossary(novel_id: int, db=Depends(get_db)):
    _novel_or_404(db, novel_id)
    return _glossary_payload(db, novel_id)


@router.post("/books/{novel_id}/glossary")
def add_glossary_rule(novel_id: int, body: GlossaryIn, db=Depends(get_db), dev=Depends(current_device)):
    """Añade una regla; si ya había una con el mismo texto, la actualiza."""
    _novel_or_404(db, novel_id)
    source, target = _glossary_clean(body)
    exists = db.execute(
        "SELECT 1 FROM glossary WHERE novel_id = ? AND source = ?", (novel_id, source)
    ).fetchone()
    if not exists:
        n = db.execute("SELECT COUNT(*) AS n FROM glossary WHERE novel_id = ?", (novel_id,)).fetchone()["n"]
        if n >= GLOSSARY_MAX_RULES:
            raise HTTPException(
                status_code=409, detail=f"El glosario de esta novela ya tiene {GLOSSARY_MAX_RULES} reglas"
            )
    db.execute(
        "INSERT INTO glossary(novel_id, source, target, ignore_case, whole_word) VALUES (?, ?, ?, ?, ?) "
        "ON CONFLICT(novel_id, source) DO UPDATE SET target = excluded.target, "
        "ignore_case = excluded.ignore_case, whole_word = excluded.whole_word, updated_at = datetime('now')",
        (novel_id, source, target, int(body.ignore_case), int(body.whole_word)),
    )
    audit(db, dev["id"], "glossary.saved", f"{novel_id}: {source} -> {target}")
    db.commit()
    return _glossary_payload(db, novel_id)


@router.put("/books/{novel_id}/glossary/{rule_id}")
def update_glossary_rule(
    novel_id: int, rule_id: int, body: GlossaryIn, db=Depends(get_db), dev=Depends(current_device)
):
    source, target = _glossary_clean(body)
    row = db.execute(
        "SELECT id FROM glossary WHERE id = ? AND novel_id = ?", (rule_id, novel_id)
    ).fetchone()
    if not row:
        raise HTTPException(status_code=404, detail="Regla no encontrada")
    clash = db.execute(
        "SELECT 1 FROM glossary WHERE novel_id = ? AND source = ? AND id != ?", (novel_id, source, rule_id)
    ).fetchone()
    if clash:
        raise HTTPException(status_code=409, detail="Ya hay otra regla para ese mismo texto")
    db.execute(
        "UPDATE glossary SET source = ?, target = ?, ignore_case = ?, whole_word = ?, "
        "updated_at = datetime('now') WHERE id = ?",
        (source, target, int(body.ignore_case), int(body.whole_word), rule_id),
    )
    audit(db, dev["id"], "glossary.saved", f"{novel_id}: {source} -> {target}")
    db.commit()
    return _glossary_payload(db, novel_id)


@router.delete("/books/{novel_id}/glossary/{rule_id}")
def delete_glossary_rule(novel_id: int, rule_id: int, db=Depends(get_db), dev=Depends(current_device)):
    cur = db.execute("DELETE FROM glossary WHERE id = ? AND novel_id = ?", (rule_id, novel_id))
    if cur.rowcount == 0:
        raise HTTPException(status_code=404, detail="Regla no encontrada")
    audit(db, dev["id"], "glossary.deleted", f"{novel_id}: {rule_id}")
    db.commit()
    return _glossary_payload(db, novel_id)


def glossary_apply(rules: list[dict], text: str) -> str:
    """Aplica las reglas igual que la app y la web: la más larga gana y en una sola pasada."""
    order = sorted((r for r in rules if r["source"]), key=lambda r: (-len(r["source"]), r["id"]))
    if not order or not text:
        return text
    parts = []
    for r in order:
        body = ""
        for ch in r["source"]:
            if ch.isspace():
                body += r"\s+"
            elif r["ignore_case"] and ch.lower() != ch.upper() and len(ch.lower()) == 1 and len(ch.upper()) == 1:
                body += "[" + re.escape(ch.lower()) + re.escape(ch.upper()) + "]"
            else:
                body += re.escape(ch)
        first, last = r["source"][0], r["source"][-1]
        pre = r"(?<!\w)" if r["whole_word"] and (first.isalnum() or first == "_") else ""
        post = r"(?!\w)" if r["whole_word"] and (last.isalnum() or last == "_") else ""
        parts.append("(" + pre + body + post + ")")
    try:
        rx = re.compile("|".join(parts))
    except re.error:
        return text

    def pick(m):
        for i, r in enumerate(order):
            if m.group(i + 1) is not None:
                return r["target"]
        return m.group(0)

    return rx.sub(pick, text)


# ------------------------------------------------- volver a limpiar un capítulo

def _chapter_or_404(db, chapter_id: int):
    row = db.execute(
        "SELECT c.id, c.novel_id, c.number, c.title, c.file, c.clean_file, c.status, n.categories "
        "FROM chapters c JOIN novels n ON n.id = c.novel_id WHERE c.id = ?",
        (chapter_id,),
    ).fetchone()
    if not row:
        raise HTTPException(status_code=404, detail="Capítulo no encontrado")
    return row


def _drop_translations(db, chapter_id: int) -> None:
    """Las traducciones salen del texto limpio: si este cambia, dejan de valer."""
    for t in db.execute("SELECT file FROM translations WHERE chapter_id = ?", (chapter_id,)).fetchall():
        if t["file"]:
            path = (LIB_DIR / t["file"]).resolve()
            if LIB_DIR.resolve() in path.parents:
                path.unlink(missing_ok=True)
    db.execute("DELETE FROM translations WHERE chapter_id = ?", (chapter_id,))


@router.post("/chapters/{chapter_id}/reclean")
def reclean_chapter(chapter_id: int, db=Depends(get_db), dev=Depends(current_device)):
    """Marca el capítulo como "mal limpiado": vuelve a la cola de limpieza."""
    row = _chapter_or_404(db, chapter_id)
    if row["status"] != "downloaded":
        raise HTTPException(status_code=409, detail="Este capítulo aún no está descargado")
    if row["categories"] == "subida":
        raise HTTPException(status_code=409, detail="Las novelas subidas a mano no pasan por la limpieza")
    db.execute("UPDATE chapters SET clean_file = NULL, clean_quality = NULL WHERE id = ?", (chapter_id,))
    _drop_translations(db, chapter_id)
    audit(db, dev["id"], "chapter.reclean", str(chapter_id))
    engine = ai_engine.get_setting(db, "clean_engine", "local")
    db.commit()
    return {"ok": True, "engine": engine, "had_clean": bool(row["clean_file"])}


# ---------------------------------------------------- traducción de capítulos
# A petición y con NVIDIA: el texto del capítulo se envía a su servicio. La
# traducción se guarda junto al capítulo (<n>.<idioma>.md) y no se repite.

TRANSLATE_LANGS = {
    "es": ("Español", "Spanish"),
    "pt": ("Português", "Portuguese"),
    "fr": ("Français", "French"),
    "it": ("Italiano", "Italian"),
    "de": ("Deutsch", "German"),
    "nl": ("Nederlands", "Dutch"),
    "ru": ("Русский", "Russian"),
    "id": ("Bahasa Indonesia", "Indonesian"),
    "tl": ("Filipino", "Filipino"),
    "vi": ("Tiếng Việt", "Vietnamese"),
    "ja": ("日本語", "Japanese"),
    "ko": ("한국어", "Korean"),
    "zh": ("中文", "Simplified Chinese"),
}
TRANSLATE_SYSTEM = (
    "You are a professional literary translator. Translate the user's web novel passage into "
    "{language}. Rules: translate everything faithfully, without adding, removing or explaining "
    "anything; keep character, place and technique names exactly as written; keep quotation "
    "marks for dialogue; keep the same number of paragraphs, separated by blank lines. "
    "Output ONLY the translation."
)
_translate_progress: dict[tuple[int, str], tuple[int, int]] = {}
_translate_lock = threading.Lock()  # una traducción a la vez


class TranslateIn(BaseModel):
    lang: str = Field(..., max_length=8)
    force: bool = False


def _translation_payload(db, chapter_id: int, lang: str) -> dict:
    t = db.execute(
        "SELECT status, file, title, error, model, updated_at FROM translations "
        "WHERE chapter_id = ? AND lang = ?",
        (chapter_id, lang),
    ).fetchone()
    out = {"chapter_id": chapter_id, "lang": lang, "language": TRANSLATE_LANGS[lang][0], "status": "none"}
    if not t:
        return out
    out.update(status=t["status"], model=t["model"], updated_at=t["updated_at"])
    if t["status"] == "running":
        done, total = _translate_progress.get((chapter_id, lang), (0, 0))
        out.update(done=done, total=total)
    elif t["status"] == "error":
        out["error"] = t["error"]
    elif t["status"] == "done" and t["file"]:
        path = (LIB_DIR / t["file"]).resolve()
        if LIB_DIR.resolve() in path.parents and path.is_file():
            out.update(text=path.read_text(encoding="utf-8"), title=t["title"])
        else:
            out["status"] = "none"
    return out


def _translate_chunk(model: str, system: str, paragraphs: list[str]) -> list[str]:
    source = "\n\n".join(paragraphs)
    for temperature in (0.2, 0.5):
        out = ai_engine.nvidia_chat(model, source, temperature, max_tokens=3500, system=system, timeout=180)
        parts = [p.strip() for p in re.split(r"\n\s*\n", out) if p.strip()]
        if parts:
            return parts
    raise RuntimeError("NVIDIA devolvió una traducción vacía")


def _translate_run(chapter_id: int, lang: str) -> None:
    key = (chapter_id, lang)
    db = ai_engine.connect()
    try:
        with _translate_lock:
            row = _chapter_or_404(db, chapter_id)
            rel = row["clean_file"] or row["file"]
            path = (LIB_DIR / rel).resolve()
            if LIB_DIR.resolve() not in path.parents or not path.is_file():
                raise RuntimeError("El capítulo no tiene texto")
            rules = [dict(r) for r in db.execute(
                "SELECT id, source, target, ignore_case, whole_word FROM glossary WHERE novel_id = ?",
                (row["novel_id"],),
            )]
            paragraphs = ai_engine.paragraphs_of(glossary_apply(rules, path.read_text(encoding="utf-8")))
            if not paragraphs:
                raise RuntimeError("El capítulo no tiene texto")
            title = glossary_apply(rules, row["title"] or f"Chapter {row['number']}")
            system = TRANSLATE_SYSTEM.format(language=TRANSLATE_LANGS[lang][1])
            model = ai_engine.current_model(db)
            if not model:
                raise RuntimeError("No hay ningún modelo de NVIDIA disponible")
            chunks = ai_engine.chunks_of([title] + paragraphs, target=450)
            _translate_progress[key] = (0, len(chunks))
            out: list[str] = []
            for i, chunk in enumerate(chunks):
                try:
                    out.extend(_translate_chunk(model, system, chunk))
                except ai_engine.NvidiaError as exc:
                    if exc.kind != "model_gone":
                        raise
                    model = ai_engine.replace_gone_model(db, model) or ""
                    if not model:
                        raise RuntimeError("El modelo de NVIDIA fue retirado y no hay otro disponible") from exc
                    out.extend(_translate_chunk(model, system, chunk))
                _translate_progress[key] = (i + 1, len(chunks))
            new_title = out[0].lstrip("# ").strip() if len(out) > 1 else title
            body = out[1:] if len(out) > 1 else out
            rel_out = f"{row['novel_id']}/{row['number']}.{lang}.md"
            target = LIB_DIR / rel_out
            tmp = target.with_suffix(".tmp")
            tmp.write_text("\n\n".join(body) + "\n", encoding="utf-8")
            tmp.replace(target)
            db.execute(
                "UPDATE translations SET status = 'done', file = ?, title = ?, error = NULL, model = ?, "
                "updated_at = datetime('now') WHERE chapter_id = ? AND lang = ?",
                (rel_out, new_title[:300], model, chapter_id, lang),
            )
            audit(db, None, "chapter.translated", f"{chapter_id} {lang} nvidia:{model}")
            db.commit()
    except Exception as exc:
        log.warning("No se pudo traducir el capítulo %s a %s: %s", chapter_id, lang, exc)
        detail = getattr(exc, "detail", None) or str(exc) or "Error desconocido"
        try:
            db.execute(
                "UPDATE translations SET status = 'error', error = ?, updated_at = datetime('now') "
                "WHERE chapter_id = ? AND lang = ?",
                (str(detail)[:300], chapter_id, lang),
            )
            db.commit()
        except Exception:
            log.exception("No se pudo anotar el error de traducción")
    finally:
        _translate_progress.pop(key, None)
        db.close()


def _lang_or_422(lang: str) -> str:
    lang = lang.strip().lower()
    if lang not in TRANSLATE_LANGS:
        raise HTTPException(status_code=422, detail="Idioma no disponible")
    return lang


@router.get("/translate/languages", dependencies=auth)
def translate_languages():
    return {
        "configured": bool(ai_engine.load_key()),
        "languages": [{"code": c, "name": n[0]} for c, n in TRANSLATE_LANGS.items()],
    }


@router.get("/chapters/{chapter_id}/translation", dependencies=auth)
def get_translation(chapter_id: int, lang: str = Query(..., max_length=8), db=Depends(get_db)):
    _chapter_or_404(db, chapter_id)
    return _translation_payload(db, chapter_id, _lang_or_422(lang))


@router.post("/chapters/{chapter_id}/translation")
def start_translation(chapter_id: int, body: TranslateIn, db=Depends(get_db), dev=Depends(current_device)):
    lang = _lang_or_422(body.lang)
    row = _chapter_or_404(db, chapter_id)
    if row["status"] != "downloaded":
        raise HTTPException(status_code=409, detail="Este capítulo aún no está descargado")
    if not ai_engine.load_key():
        raise HTTPException(
            status_code=409,
            detail="La traducción usa NVIDIA y el servidor no tiene su clave. Guárdala con: python -m api.ai_engine set-key",
        )
    cur = _translation_payload(db, chapter_id, lang)
    if cur["status"] == "running" or (cur["status"] == "done" and not body.force):
        return cur
    db.execute(
        "INSERT INTO translations(chapter_id, lang, status) VALUES (?, ?, 'running') "
        "ON CONFLICT(chapter_id, lang) DO UPDATE SET status = 'running', error = NULL, "
        "updated_at = datetime('now')",
        (chapter_id, lang),
    )
    audit(db, dev["id"], "chapter.translate", f"{chapter_id} {lang}")
    db.commit()
    _translate_progress[(chapter_id, lang)] = (0, 0)
    threading.Thread(target=_translate_run, args=(chapter_id, lang), daemon=True,
                     name=f"translate-{chapter_id}-{lang}").start()
    return _translation_payload(db, chapter_id, lang)


# ------------------------------------------------------------- motor de IA
# Ajuste "local / NVIDIA" para la limpieza de traducción (ver api/ai_engine.py).

from . import ai_engine  # noqa: E402

router.include_router(ai_engine.router)
