"""Explorador de archivos de solo lectura para la app (paso 1).

Rutas (todas exigen token de dispositivo):
  GET /files/shortcuts      atajos: biblioteca, registros, copias, código
  GET /files/list?path=     entradas de una carpeta, carpetas primero
  GET /files/read?path=     texto de un archivo, hasta READ_LIMIT bytes
  GET /files/download?path= el archivo tal cual
  GET /files/stat?path=     permisos, propietario y tamaño (carpetas: total)
  GET /files/zip?path=a&path=b  varias rutas o carpetas en un .zip en streaming

Nada de aquí escribe en disco. La ruta pedida se normaliza y se resuelven los
enlaces simbólicos antes de compararla con la lista de exclusión; lo excluido
responde 404 igual que lo que no existe, y no aparece en los listados.
"""
import mimetypes
import os
import stat
import time
import zipfile
from datetime import datetime, timezone
from fnmatch import fnmatchcase
from pathlib import Path
from urllib.parse import quote

from fastapi import APIRouter, Depends, HTTPException, Query
from fastapi.responses import FileResponse, StreamingResponse

try:
    import grp
    import pwd
except ImportError:  # Windows (solo en las pruebas)
    grp = pwd = None

from .auth import audit, current_device, get_db
from .db import DATA_DIR, LIB_DIR

router = APIRouter(prefix="/files", tags=["files"], dependencies=[Depends(current_device)])

READ_LIMIT = 512 * 1024
MAX_ENTRIES = 5000
ZIP_LIMIT = int(os.environ.get("PL_FILES_ZIP_LIMIT", 2 * 1024**3))  # tamaño total sin comprimir
ZIP_MAX_FILES = 50000
ZIP_MAX_PATHS = 200
STAT_MAX_SCAN = 20000  # entradas que recorre "Detalles" de una carpeta
CHUNK = 256 * 1024
HOME = Path.home()
SERVER_DIR = Path(__file__).resolve().parent.parent

# Carpetas y archivos que no se muestran ni se leen (con todo lo que contengan).
EXCLUDED_PATHS = [
    "/proc", "/sys", "/dev", "/root",
    "/etc/shadow", "/etc/shadow-", "/etc/gshadow", "/etc/gshadow-",
    "/etc/sudoers", "/etc/sudoers.d", "/etc/ssh", "/var/lib/tailscale",
    HOME / ".ssh", HOME / ".gnupg", HOME / ".biblioteca",
    HOME / "server-panel" / "data",  # contraseña y sesiones del panel
    DATA_DIR / "secrets",
    # La base de datos guarda los hashes de los tokens de los dispositivos.
    DATA_DIR / "library.db", DATA_DIR / "library.db-wal",
    DATA_DIR / "library.db-shm", DATA_DIR / "library.db-journal",
]
# Nombres excluidos estén donde estén (se comparan con cada parte de la ruta).
EXCLUDED_NAMES = [
    ".ssh", ".gnupg", ".env", ".env.*", ".netrc", ".pgpass", ".git-credentials",
    "*.key", "*.pem", "*.p12", "*.pfx", "id_rsa*", "id_dsa*", "id_ecdsa*", "id_ed25519*",
    "*_history", "*publish-token*",
]
# Rutas extra separadas por ":" (opcional, en la unidad de systemd).
EXCLUDED_PATHS += [p for p in os.environ.get("PL_FILES_EXCLUDE", "").split(":") if p]


def _real(p) -> Path:
    return Path(os.path.realpath(p))


_EXCLUDED = {Path(os.path.normpath(p)) for p in EXCLUDED_PATHS} | {_real(p) for p in EXCLUDED_PATHS}


def is_excluded(p: Path) -> bool:
    if any(p == e or e in p.parents for e in _EXCLUDED):
        return True
    return any(fnmatchcase(part, pat) for part in p.parts for pat in EXCLUDED_NAMES)


def resolve(raw: str) -> Path:
    """Normaliza la ruta, sigue los enlaces y comprueba la exclusión."""
    if "\x00" in raw:
        raise HTTPException(status_code=400, detail="Ruta no válida")
    normal = Path(os.path.normpath(os.path.join("/", raw or "/")))
    real = _real(normal)
    if is_excluded(normal) or is_excluded(real) or not os.path.lexists(real):
        raise HTTPException(status_code=404, detail="No existe")
    return real


def _iso(ts: float) -> str:
    return datetime.fromtimestamp(ts, timezone.utc).isoformat(timespec="seconds")


def list_entries(d: Path) -> dict:
    if not d.is_dir():
        raise HTTPException(status_code=400, detail="No es una carpeta")
    try:
        it = os.scandir(d)
    except PermissionError:
        raise HTTPException(status_code=403, detail="Sin permiso para abrir esta carpeta")
    entries = []
    truncated = False
    with it:
        for e in it:
            full = d / e.name
            try:
                if is_excluded(full) or is_excluded(_real(full)):
                    continue
            except OSError:
                continue
            if len(entries) >= MAX_ENTRIES:
                truncated = True
                break
            try:
                st = os.stat(full)  # sigue el enlace
            except OSError:
                st = None  # enlace roto o sin permiso
            if st is None:
                kind = "other"
            elif stat.S_ISDIR(st.st_mode):
                kind = "dir"
            elif stat.S_ISREG(st.st_mode):
                kind = "file"
            else:
                kind = "other"
            entries.append({
                "name": e.name,
                "path": str(full),
                "type": kind,
                "size": st.st_size if st is not None and kind == "file" else None,
                "modified": _iso(st.st_mtime) if st is not None else None,
                "link": e.is_symlink(),
                "readable": os.access(full, os.R_OK),
            })
    entries.sort(key=lambda x: (x["type"] != "dir", x["name"].casefold()))
    return {
        "path": str(d),
        "parent": str(d.parent) if d.parent != d else None,
        "entries": entries,
        "truncated": truncated,
    }


def read_text(f: Path) -> dict:
    if not f.is_file():
        raise HTTPException(status_code=400, detail="No es un archivo")
    try:
        with open(f, "rb") as fh:
            data = fh.read(READ_LIMIT + 1)
            st = os.fstat(fh.fileno())
    except PermissionError:
        raise HTTPException(status_code=403, detail="Sin permiso para leer este archivo")
    truncated = len(data) > READ_LIMIT
    data = data[:READ_LIMIT]
    if b"\x00" in data[:8192]:
        raise HTTPException(status_code=415, detail="No es un archivo de texto")
    text = data.decode("utf-8", errors="replace")
    # Un corte a mitad de carácter deja un solo símbolo de reemplazo al final.
    if text.count("�") > 2 + len(text) // 100:
        raise HTTPException(status_code=415, detail="No es un archivo de texto")
    return {
        "path": str(f),
        "size": st.st_size,
        "modified": _iso(st.st_mtime),
        "truncated": truncated,
        "text": text,
    }


def walk_tree(top: Path, errors: list):
    """Archivos normales bajo [top] como (ruta, real, stat).

    No entra en enlaces a carpetas (evita bucles) ni en lo excluido; lo excluido
    tampoco se cuenta ni se nombra. Las carpetas que no se pueden abrir van a [errors].
    """
    def onerror(e):
        errors.append(f"{e.filename}: {e.strerror or e}")

    for root, dirs, files in os.walk(top, onerror=onerror, followlinks=False):
        here = Path(root)
        dirs[:] = sorted(d for d in dirs if not (here / d).is_symlink() and not is_excluded(here / d))
        for name in sorted(files):
            p = here / name
            try:
                real = _real(p)
                if is_excluded(p) or is_excluded(real):
                    continue
                st = os.stat(real)
            except OSError:
                continue  # enlace roto
            if stat.S_ISREG(st.st_mode):  # sin tuberías ni sockets: leerlos bloquearía
                yield p, real, st


def _owner(st) -> tuple[str, str]:
    try:
        user = pwd.getpwuid(st.st_uid).pw_name if pwd else str(st.st_uid)
    except KeyError:
        user = str(st.st_uid)
    try:
        group = grp.getgrgid(st.st_gid).gr_name if grp else str(st.st_gid)
    except KeyError:
        group = str(st.st_gid)
    return user, group


def stat_info(p: Path) -> dict:
    st = os.stat(p)
    user, group = _owner(st)
    kind = "dir" if stat.S_ISDIR(st.st_mode) else "file" if stat.S_ISREG(st.st_mode) else "other"
    info = {
        "path": str(p),
        "name": p.name or "/",
        "type": kind,
        "size": st.st_size if kind == "file" else None,
        "modified": _iso(st.st_mtime),
        "mode": stat.filemode(st.st_mode),
        "octal": "%04o" % (st.st_mode & 0o7777),
        "owner": user,
        "group": group,
        "readable": os.access(p, os.R_OK),
    }
    if kind == "dir":
        # Total con las mismas reglas que el .zip, con tope para no colgar el servidor.
        errors: list = []
        total = files = 0
        complete = True
        for _, _, fst in walk_tree(p, errors):
            files += 1
            total += fst.st_size
            if files >= STAT_MAX_SCAN:
                complete = False
                break
        info.update(total_size=total, total_files=files, complete=complete and not errors,
                    unreadable_dirs=len(errors))
    return info


def collect_zip(paths: list[Path]) -> tuple[list[tuple[Path, str]], list[str], int]:
    """Lista (real, nombre en el zip), omitidos y tamaño total. 413 si se pasa del límite."""
    items: list[tuple[Path, str]] = []
    skipped: list[str] = []
    used: set[str] = set()
    total = 0

    def add(real: Path, st, arc: str):
        nonlocal total
        if not os.access(real, os.R_OK):
            skipped.append(f"{arc}: sin permiso")
            return
        items.append((real, arc))
        total += st.st_size
        if total > ZIP_LIMIT:
            raise HTTPException(status_code=413, detail=(
                f"La selección ocupa más de {ZIP_LIMIT // 1024**2} MB, el máximo para un .zip"))
        if len(items) > ZIP_MAX_FILES:
            raise HTTPException(status_code=413, detail=f"Más de {ZIP_MAX_FILES} archivos en la selección")

    for top in paths:
        base = top.name or "raiz"
        name, n = base, 1
        while name in used:  # dos elegidos con el mismo nombre
            n += 1
            name = f"{base} ({n})"
        used.add(name)
        if top.is_dir():
            errors: list = []
            for p, real, st in walk_tree(top, errors):
                add(real, st, f"{name}/{p.relative_to(top).as_posix()}")
            skipped += [f"carpeta sin permiso: {e}" for e in errors]
        elif top.is_file():
            add(top, os.stat(top), name)
    return items, skipped, total


class _Pipe:
    """Destino sin posicionamiento: zipfile escribe aquí y el generador lo vacía."""

    def __init__(self):
        self.buf = bytearray()

    def write(self, b) -> int:
        self.buf += b
        return len(b)

    def flush(self):
        pass

    def take(self) -> bytes:
        out = bytes(self.buf)
        self.buf.clear()
        return out


def zip_stream(items: list[tuple[Path, str]], skipped: list[str]):
    """Genera el .zip a trozos, sin compresión (el servidor tiene poca CPU)."""
    pipe = _Pipe()
    with zipfile.ZipFile(pipe, "w", zipfile.ZIP_STORED, allowZip64=True) as zf:
        for real, arc in items:
            try:
                src = open(real, "rb")  # antes de empezar la entrada: un fallo no deja medio archivo
            except OSError as e:
                skipped.append(f"{arc}: {e.strerror or e}")
                continue
            with src:
                info = zipfile.ZipInfo.from_file(real, arc, strict_timestamps=False)
                with zf.open(info, "w", force_zip64=True) as dst:
                    while chunk := src.read(CHUNK):
                        dst.write(chunk)
                        if len(pipe.buf) >= CHUNK:
                            yield pipe.take()
            yield pipe.take()
        if skipped:
            zf.writestr("_OMITIDOS.txt", "No se pudieron incluir:\n" + "\n".join(skipped) + "\n")
    yield pipe.take()


@router.get("/shortcuts")
def shortcuts():
    items = [
        ("Biblioteca", LIB_DIR),
        ("Registros", Path("/var/log")),
        ("Copias de seguridad", DATA_DIR / "backups"),
        ("Código", SERVER_DIR),
    ]
    return [{"name": n, "path": str(_real(p))} for n, p in items if Path(p).is_dir()]


@router.get("/list")
def list_dir(path: str = Query("/", max_length=4096)):
    return list_entries(resolve(path))


@router.get("/read")
def read_file(path: str = Query(..., max_length=4096), db=Depends(get_db), dev=Depends(current_device)):
    f = resolve(path)
    result = read_text(f)
    audit(db, dev["id"], "files.read", str(f))
    db.commit()
    return result


@router.get("/download")
def download(path: str = Query(..., max_length=4096), db=Depends(get_db), dev=Depends(current_device)):
    f = resolve(path)
    if not f.is_file():
        raise HTTPException(status_code=400, detail="No es un archivo")
    try:
        open(f, "rb").close()
    except PermissionError:
        raise HTTPException(status_code=403, detail="Sin permiso para leer este archivo")
    audit(db, dev["id"], "files.download", str(f))
    db.commit()
    media = mimetypes.guess_type(f.name)[0] or "application/octet-stream"
    return FileResponse(f, media_type=media, filename=f.name)


@router.get("/stat")
def file_stat(path: str = Query(..., max_length=4096)):
    real = resolve(path)
    info = stat_info(real)
    normal = os.path.normpath(os.path.join("/", path or "/"))
    if str(real) != normal:
        info["link_from"] = normal  # se llegó por un enlace simbólico
    return info


@router.get("/zip")
def zip_files(path: list[str] = Query(..., max_length=4096), db=Depends(get_db), dev=Depends(current_device)):
    if not path or len(path) > ZIP_MAX_PATHS:
        raise HTTPException(status_code=400, detail=f"Elige entre 1 y {ZIP_MAX_PATHS} elementos")
    tops = [resolve(p) for p in path]
    items, skipped, total = collect_zip(tops)
    if not items:
        raise HTTPException(status_code=403, detail="No hay nada que se pueda leer en la selección")
    name = (tops[0].name or "raiz") if len(tops) == 1 else "archivos-" + time.strftime("%Y%m%d-%H%M")
    audit(db, dev["id"], "files.zip", f"{len(items)} archivos, {total} bytes: {', '.join(map(str, tops))[:500]}")
    db.commit()
    return StreamingResponse(
        zip_stream(items, skipped),
        media_type="application/zip",
        headers={
            "Content-Disposition": f"attachment; filename*=UTF-8''{quote(name + '.zip')}",
            "X-Total-Size": str(total),
            "X-Files-Count": str(len(items)),
            "X-Files-Skipped": str(len(skipped)),
        },
    )
