"""Escáner de música y videos (data/media).

Recorre data/media, lee la ficha <archivo>.info.json que prepara la PC
(media/subir_media.py) y actualiza la tabla media_items. Borra las filas de
archivos que ya no existen. Un archivo raro no detiene el escaneo.

Uso en el servidor:  .venv/bin/python -m api.media_scan
"""
import json
import re
import sys
from pathlib import Path

from .db import DATA_DIR, connect

MEDIA_DIR = DATA_DIR / "media"
VIDEO_EXT = {".mp4", ".m4v", ".mkv", ".webm", ".avi", ".mov"}
AUDIO_EXT = {".mp3", ".m4a", ".aac", ".flac", ".ogg", ".opus", ".wav"}
MIME = {
    ".mp4": "video/mp4", ".m4v": "video/mp4", ".mkv": "video/x-matroska", ".webm": "video/webm",
    ".avi": "video/x-msvideo", ".mov": "video/quicktime",
    ".mp3": "audio/mpeg", ".m4a": "audio/mp4", ".aac": "audio/aac", ".flac": "audio/flac",
    ".ogg": "audio/ogg", ".opus": "audio/ogg", ".wav": "audio/wav",
}

SCHEMA = """
CREATE TABLE IF NOT EXISTS media_items (
    id INTEGER PRIMARY KEY,
    path TEXT UNIQUE NOT NULL,
    kind TEXT NOT NULL,
    title TEXT, artist TEXT, album TEXT, album_artist TEXT,
    track INTEGER, disc INTEGER, year INTEGER, genre TEXT,
    series TEXT, season INTEGER, episode INTEGER,
    duration REAL, size INTEGER, mime TEXT, web_ok INTEGER NOT NULL DEFAULT 0,
    info_json TEXT,
    added_at TEXT NOT NULL DEFAULT (datetime('now'))
);
CREATE INDEX IF NOT EXISTS media_items_kind ON media_items(kind);
CREATE TABLE IF NOT EXISTS media_progress (
    item_id INTEGER PRIMARY KEY REFERENCES media_items(id) ON DELETE CASCADE,
    position REAL NOT NULL DEFAULT 0,
    duration REAL NOT NULL DEFAULT 0,
    watched INTEGER NOT NULL DEFAULT 0,
    updated_at TEXT NOT NULL DEFAULT (datetime('now'))
);
"""

_EP_PATTERNS = [
    r"[Ss]\d{1,2}[ ._-]*[Ee](\d{1,4})",
    r"\b\d{1,2}x(\d{1,4})\b",
    r"\s-\s(\d{1,4})\b",
    r"第\s*(\d{1,4})\s*[話话集]",
    r"\b[Ee](?:[Pp]|pisodio)?[ ._]?(\d{1,4})\b",
    r"\[(\d{1,4})\]",
    r"^(\d{1,4})\b",
]


def ensure_tables(db) -> None:
    db.executescript(SCHEMA)
    db.commit()


def episode_number(name: str) -> int | None:
    stem = Path(name).stem
    for pat in _EP_PATTERNS:
        m = re.search(pat, stem)
        if m:
            try:
                return int(m.group(1))
            except ValueError:
                continue
    return None


def season_number(folder: str) -> int | None:
    m = re.search(r"(?:temporada|season|s)\s*0*(\d{1,3})", folder, re.I)
    return int(m.group(1)) if m else None


def _guess(rel: Path) -> dict:
    """Datos mínimos cuando falta la ficha: salen de las carpetas y del nombre."""
    parts = rel.parts
    low = tuple(p.lower() for p in parts)
    info: dict = {"title": rel.stem}
    if low[0] in ("musica", "música", "music") or rel.suffix.lower() in AUDIO_EXT:
        info["kind"] = "music"
        if len(parts) >= 4:
            info["artist"], info["album"] = parts[1], parts[2]
        m = re.match(r"^(\d{1,3})\s*[-._ ]\s*(.+)$", rel.stem)
        if m:
            info["track"], info["title"] = int(m.group(1)), m.group(2)
    elif len(parts) >= 3 and low[:2] == ("videos", "series"):
        info["kind"] = "episode"
        info["series"] = parts[2]
        info["season"] = season_number(parts[3]) if len(parts) >= 5 else 1
        info["episode"] = episode_number(rel.name)
    else:
        info["kind"] = "movie"
    return info


def _tags(f: Path) -> dict:
    """Título, artista, álbum, pista, año y duración guardados dentro del archivo de audio."""
    try:
        from mutagen import File as MF
        m = MF(f, easy=True)
    except Exception:
        return {}
    if m is None:
        return {}
    out: dict = {}
    for key, name in (("title", "title"), ("artist", "artist"), ("album", "album"),
                      ("albumartist", "album_artist"), ("genre", "genre")):
        v = (m.get(key) or [None])[0] if hasattr(m, "get") else None
        if v:
            out[name] = str(v)[:300]
    for key, name in (("tracknumber", "track"), ("discnumber", "disc"), ("date", "year")):
        v = (m.get(key) or [None])[0] if hasattr(m, "get") else None
        if v:
            n = re.match(r"\d+", str(v))
            if n:
                out[name] = int(n.group())
    if getattr(m, "info", None) and getattr(m.info, "length", None):
        out["duration"] = round(float(m.info.length), 2)
    return out


def _int(v):
    try:
        return int(v) if v is not None and v != "" else None
    except (TypeError, ValueError):
        return None


def scan(db=None, verbose: bool = False) -> dict:
    own = db is None
    if own:
        db = connect()
    try:
        ensure_tables(db)
        MEDIA_DIR.mkdir(parents=True, exist_ok=True)
        root = MEDIA_DIR.resolve()
        seen: set[str] = set()
        errors = 0
        for f in sorted(MEDIA_DIR.rglob("*")):
            try:
                rel = f.relative_to(MEDIA_DIR)
                if any(p.startswith(".") for p in rel.parts) or not f.is_file() or f.is_symlink():
                    continue
                ext = f.suffix.lower()
                if ext not in VIDEO_EXT and ext not in AUDIO_EXT:
                    continue
                if root not in f.resolve().parents:
                    continue
                info = _guess(rel)
                if ext in AUDIO_EXT:
                    info.update(_tags(f))
                side = f.with_name(f.name + ".info.json")
                if side.is_file():
                    try:
                        info.update(json.loads(side.read_text(encoding="utf-8")))
                    except (ValueError, OSError) as e:
                        print("ficha ilegible:", side, e, file=sys.stderr)
                kind = info.get("kind") or ("music" if ext in AUDIO_EXT else "movie")
                if kind not in ("music", "movie", "episode"):
                    kind = "music" if ext in AUDIO_EXT else "movie"
                web_ok = info.get("web_ok")
                if web_ok is None:
                    web_ok = ext in (".mp3", ".m4a", ".aac", ".flac", ".ogg", ".opus", ".wav", ".mp4", ".m4v", ".webm")
                row = (
                    kind, str(info.get("title") or f.stem)[:300], info.get("artist"), info.get("album"),
                    info.get("album_artist"), _int(info.get("track")), _int(info.get("disc")),
                    _int(info.get("year")), info.get("genre"), info.get("series"),
                    _int(info.get("season")), _int(info.get("episode")),
                    float(info.get("duration") or 0) or None, f.stat().st_size, MIME.get(ext, "application/octet-stream"),
                    1 if web_ok else 0, json.dumps(info, ensure_ascii=False),
                )
                key = rel.as_posix()
                seen.add(key)
                db.execute(
                    "INSERT INTO media_items(path, kind, title, artist, album, album_artist, track, disc, year, genre,"
                    " series, season, episode, duration, size, mime, web_ok, info_json)"
                    " VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)"
                    " ON CONFLICT(path) DO UPDATE SET kind=excluded.kind, title=excluded.title,"
                    " artist=excluded.artist, album=excluded.album, album_artist=excluded.album_artist,"
                    " track=excluded.track, disc=excluded.disc, year=excluded.year, genre=excluded.genre,"
                    " series=excluded.series, season=excluded.season, episode=excluded.episode,"
                    " duration=excluded.duration, size=excluded.size, mime=excluded.mime,"
                    " web_ok=excluded.web_ok, info_json=excluded.info_json",
                    (key, *row),
                )
            except Exception as e:  # un archivo raro no debe parar el escaneo
                errors += 1
                print("error con", f, e, file=sys.stderr)
        gone = [r["id"] for r in db.execute("SELECT id, path FROM media_items") if r["path"] not in seen]
        for i in gone:
            db.execute("DELETE FROM media_items WHERE id = ?", (i,))
        db.commit()
        res = {
            r["kind"]: {"n": r["n"], "bytes": r["b"] or 0}
            for r in db.execute("SELECT kind, COUNT(*) n, SUM(size) b FROM media_items GROUP BY kind")
        }
        summary = {
            "canciones": res.get("music", {}).get("n", 0),
            "peliculas": res.get("movie", {}).get("n", 0),
            "episodios": res.get("episode", {}).get("n", 0),
            "gb": round(sum(v["bytes"] for v in res.values()) / 1e9, 2),
            "quitados": len(gone),
            "errores": errors,
        }
        if verbose:
            print(json.dumps(summary, ensure_ascii=False))
        return summary
    finally:
        if own:
            db.close()


if __name__ == "__main__":
    scan(verbose=True)
