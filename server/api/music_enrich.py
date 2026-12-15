"""Buscador de datos de canciones (corre en segundo plano dentro del servidor).

Muchas canciones llegan de YouTube: el "artista" es el canal ("amazarashi
Official YouTube Channel", "Atlantic Records") y el título trae ruido
("(Official Music Video)", "【MV】", "| OP de ..."). Para cada canción sin
revisar:

1. Limpia el título y separa artista / canción (" - ", 『』, 「」, " / ").
2. Busca en el catálogo público de iTunes (sin cuenta, sin clave) y acepta
   el resultado solo si el título y el artista se parecen de verdad.
3. Escribe en la ficha <archivo>.info.json: título, artista, artista
   principal, álbum, tipo (álbum / sencillo / EP), número de pista, año,
   género y portada (<archivo>.cover.jpg). Lo original queda en "orig".
4. Si no hay coincidencia, se queda con la versión limpia (sin inventar).

Las canciones que ya traían buenos datos (álbum real, artista que no es un
canal) solo se limpian. Una ficha con "lock": true no se toca nunca.

Uso manual en el servidor:
  .venv/bin/python -m api.music_enrich            # procesa lo pendiente
  .venv/bin/python -m api.music_enrich --probar   # muestra qué haría, sin escribir
  .venv/bin/python -m api.music_enrich --todo     # vuelve a revisar todas
"""
from __future__ import annotations

import argparse
import difflib
import json
import os
import re
import sys
import threading
import time
import unicodedata
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

from .media_scan import AUDIO_EXT, MEDIA_DIR, scan

VERSION = 1
UA = "PrivateLibrary/1.0 (biblioteca privada; uso personal)"
PAUSA = 3.2  # iTunes permite ~20 consultas por minuto
SIN_ALBUM = {"", "sin álbum", "sin album", "unknown album", "desconocido"}

# --------------------------------------------------------------- limpieza

_RUIDO = (
    r"official|oficial|video|vídeo|videoclip|\bmv\b|m/v|music\s*video|lyrics?|letra|"
    r"audio|visuali[sz]er|\b4k\b|\bhd\b|\bhq\b|remaster(?:ed)?|upgrade|\bfull\b|"
    r"\bver\.?|version|\bop\b|\bed\b|opening|ending|anime|tv\s*size|"
    r"公式|歌詞|映像|リリック|主題歌|エンディング|オープニング|テーマ|コラボ|"
    r"sub(?:titulado|s)?\b|español|english|romaji|traducci[oó]n|"
    r"the first take|live|ライブ|mtv|session|clip|officiel|offisiell|musikkvideo|testo|youtube edit|"
    r"fan\s*made|kan_rom|translation|lyrics?&|\bpv\b|eng\s*sub"
)
_ANIME = re.compile(r"アニメ|anime|劇場版|映画|主題歌|テーマ|opening|ending|\bop\b|\bed\b|worlds 20", re.I)
_RUIDO_RE = re.compile(_RUIDO, re.I)
# Bloques entre paréntesis/corchetes; si traen ruido, se quitan enteros.
_BLOQUE = re.compile(r"[\(\[【（〔][^\)\]】）〕]*[\)\]】）〕]")
_COLA = re.compile(
    r"\s*[-–—|｜/]?\s*(?:official\s+)?(?:music\s+video|lyric\s+video|lyrics?\s+video|video\s+oficial|"
    r"official\s+(?:music\s+)?(?:video|audio|mv)|music\s*video|(?:anime\s+|animation\s+)?mv|lyrics|audio|visuali[sz]er|"
    r"official|music\s*clip|-?music\s*clip-?)\s*$",
    re.I,
)
_CJK = re.compile(r"[぀-ヿ㐀-鿿가-힯]")
_CANAL = re.compile(
    r"\s*(official\s+youtube\s+channel|official\s+channel|youtube\s+channel|official\s+youtube|"
    r"official|oficial|channel|vevo|公式チャンネル|チャンネル|公式)\s*$",
    re.I,
)
_SELLO = re.compile(
    r"records|label|music japan|entertainment|animation|the first take|lyric|crunchyroll|avex|"
    r"fueled by ramen|aniplex|アニプレックス|アニメ|space shower|toho|sony|universal|warner|"
    r"orchard|\btv\b|terminal|liverary|tracks|vibe|music$|^music|mightynime|megaanime|"
    r"latinhype|dream music|vim music|^k$|official channel",
    re.I,
)


def _nfkc(s: str) -> str:
    return unicodedata.normalize("NFKC", s or "").replace("‬", "").replace("　", " ").strip()


def _sin_ruido(s: str) -> str:
    """Quita bloques con ruido, colas tipo 'Official Video' y lo que va tras '|'."""
    s = _nfkc(s)
    s = re.split(r"\s[|｜┃]\s?|[｜┃]", s)[0]
    s = _BLOQUE.sub(lambda m: " " if _RUIDO_RE.search(m.group(0)) else m.group(0), s)
    for _ in range(3):
        s2 = _COLA.sub("", s).strip(" -–—/|")
        if s2 == s:
            break
        s = s2
    s = re.sub(r"\s{2,}", " ", s).strip(" -–—/|·")
    s = re.sub(r",?\s*with lyrics\b|\s+ver\.?$", "", s, flags=re.I).strip()
    s = s.strip('"“”')
    return s


def limpiar_canal(c: str | None) -> str:
    c = _nfkc(c or "")
    c = re.split(r"\s*[/／]\s*", c)[0] if re.search(r"[/／]", c) else c
    for _ in range(2):
        c = _CANAL.sub("", c).strip(" -–—")
    if re.fullmatch(r"[A-Z][A-Za-z]+Music", c) or re.fullmatch(r"[A-Z][a-z]+[A-Z][A-Za-z]*Music", c):
        c = c[:-5]
    c = re.sub(r"videos$|TV$", "", c) if re.search(r"[a-z](videos|TV)$", c) else c
    return c.strip()


def es_sello(c: str | None) -> bool:
    return bool(c) and bool(_SELLO.search(c))


def norm(s: str | None) -> str:
    s = _nfkc(s or "").lower()
    s = re.sub(r"\(feat\.?[^)]*\)|\bfeat\.?.*$|\bft\.?.*$", "", s)
    s = s.replace("&", " and ")
    return re.sub(r"[^\w぀-ヿ㐀-鿿가-힯]+", "", s)


def parecido(a: str | None, b: str | None) -> float:
    x, y = norm(a), norm(b)
    if not x or not y:
        return 0.0
    if x == y:
        return 1.0
    if len(x) >= 3 and len(y) >= 3 and (x in y or y in x):
        return 0.9 if min(len(x), len(y)) / max(len(x), len(y)) > 0.4 else 0.75
    return difflib.SequenceMatcher(None, x, y).ratio()


def _pre(t: str) -> str:
    """Quita bloques con ruido y colas tipo ' / TVアニメ「…」OPテーマ' antes de separar."""
    t = _nfkc(t)
    t = _BLOQUE.sub(lambda m: " " if _RUIDO_RE.search(m.group(0)) or _ANIME.search(m.group(0)) else m.group(0), t)
    partes = re.split(r"\s+/\s+|\s*[|｜]\s*", t)
    while len(partes) > 1 and (_ANIME.search(partes[-1]) or not _sin_ruido(partes[-1])):
        partes.pop()
    t = " / ".join(partes)
    t = re.sub(r"\s-[^-]{2,40}-\s*$", lambda m: "" if _RUIDO_RE.search(m.group(0)) else m.group(0), t)
    t = re.sub(r"\s*[×x]\s*(?:TV\s*)?(?:anime|アニメ).*$", "", t, flags=re.I)
    return re.sub(r"\s{2,}", " ", t).strip()


def _quitar_alias(cancion: str, alias: list[str]) -> str:
    """'LOSER , Kenshi Yonezu' → 'LOSER' (el nombre del artista metido en el título)."""
    for a in alias:
        if len(a) >= 4:
            cancion = re.sub(r"\s*[\(\[（][^\)\]）]*" + re.escape(a) + r"[^\)\]）]*[\)\]）]", "", cancion, flags=re.I)
            i = cancion.lower().find(a.lower())
            if i > 2 and cancion[:i].strip(" ,-–—/|('\"“”【["):
                cancion = cancion[:i]
    return cancion.strip(" ,-–—/|'\"“”")


def separar(titulo: str, canal: str, alias: list[str] | None = None) -> dict:
    """Devuelve {limpio, artista?, cancion} a partir del título original."""
    alias = [a for a in (alias or []) if a] + ([canal] if canal else [])
    r = _separar(_pre(titulo), canal, alias)
    if r["cancion"]:
        r["cancion"] = _quitar_alias(r["cancion"], alias) or r["cancion"]
        r["cancion"] = re.sub(r"^['\"“‘](.+)['\"”’]$", r"\1", r["cancion"])
    return r


def _es_de(x: str, alias: list[str]) -> bool:
    return any(parecido(x, a) >= 0.6 for a in alias)


def _separar(t: str, canal: str, alias: list[str]) -> dict:
    # 『canción』 o 「canción」 con el artista delante: lo más fiable
    m = re.match(r"^(.*?)\s*[『「](.+?)[』」](.*)$", t)
    if m and _sin_ruido(m.group(1)) and not _RUIDO_RE.fullmatch(_sin_ruido(m.group(1)) or "x"):
        art = _sin_ruido(m.group(1))
        return {"limpio": _sin_ruido(f"{art} {m.group(2)}"), "artista": art, "cancion": _sin_ruido(m.group(2))}
    limpio = _sin_ruido(t)
    # Artista "Canción"
    m = re.match(r'^(.+?)\s*["“](.+?)["”]?\s*$', limpio)
    if m and _es_de(m.group(1), alias):
        return {"limpio": limpio, "artista": m.group(1).strip(), "cancion": m.group(2).strip()}
    # 【imase】NIGHT DANCER
    m = re.match(r"^[【\[]([^】\]]+)[】\]]\s*(.+)$", limpio)
    if m and _es_de(m.group(1), alias):
        return {"limpio": limpio, "artista": m.group(1).strip(), "cancion": m.group(2).strip()}
    # "LiSA 愛錠": el título empieza con el nombre del artista
    for a in sorted(alias, key=len, reverse=True):
        if len(a) >= 2 and limpio.lower().startswith(a.lower() + " ") and len(limpio) > len(a) + 1:
            resto = limpio[len(a):].strip(" -–—:/")
            if resto and not re.match(r"^[-–—]", limpio[len(a):].strip()):
                return {"limpio": limpio, "artista": limpio[: len(a)], "cancion": resto}
    # Separadores débiles (':' y '/' pegado): solo si un lado es el artista conocido
    for sep in (r":\s+", r"(?<=\S)/(?=\S)"):
        partes = re.split(sep, limpio, maxsplit=1)
        if len(partes) == 2:
            a, b = partes[0].strip(), partes[1].strip()
            if _es_de(a, alias):
                return {"limpio": limpio, "artista": a, "cancion": _sin_ruido(b)}
            if _es_de(b, alias):
                return {"limpio": limpio, "artista": b, "cancion": _sin_ruido(a)}
    for sep in (r"\s+[-–—]\s+", r"\s+/\s+", r"\s*-\s*(?=\S)"):
        partes = re.split(sep, limpio, maxsplit=1)
        if len(partes) == 2 and partes[0].strip() and partes[1].strip():
            a, b = _sin_ruido(partes[0]), _sin_ruido(partes[1])
            # ¿Qué lado es el artista? El que se parezca al canal; si no, el izquierdo.
            if max([parecido(b, x) for x in alias] + [0]) > max([parecido(a, x) for x in alias] + [0]) + 0.15:
                a, b = b, a
            return {"limpio": limpio, "artista": a, "cancion": b.strip('"“”')}
    return {"limpio": limpio, "artista": None, "cancion": limpio}


# --------------------------------------------------------------- iTunes

def _get(url: str, timeout: int = 20) -> bytes:
    """GET con 3 intentos (la red del servidor a veces tarda en despertar)."""
    err = None
    for i in range(3):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": UA})
            with urllib.request.urlopen(req, timeout=timeout) as r:
                return r.read()
        except urllib.error.HTTPError as e:
            if e.code in (403, 429):  # límite de iTunes: esperar más
                time.sleep(60)
            err = e
        except Exception as e:
            err = e
        time.sleep(3 * (i + 1))
    raise err


def _itunes(term: str, country: str) -> list[dict]:
    q = urllib.parse.urlencode({"term": term[:200], "entity": "song", "limit": 10, "country": country})
    return json.loads(_get(f"https://itunes.apple.com/search?{q}").decode("utf-8")).get("results", [])


_MALOS = re.compile(r"karaoke|tribute|instrumental|made famous|in the style|cover version|lullaby|piano version|8[- ]bit", re.I)


def puntuar(res: dict, sep: dict, canal: str, original: str, duracion: float | None) -> float:
    cancion = sep["cancion"] or sep["limpio"]
    t = max(parecido(res.get("trackName"), cancion), parecido(res.get("trackCensoredName"), cancion))
    # Títulos en japonés: la tienda los da en romaji; se compara también con lo que va entre paréntesis
    for extra in re.findall(r"[\(（]([^)）]+)[\)）]", original):
        t = max(t, parecido(res.get("trackName"), extra))
    cands = [x for x in (sep.get("artista"), canal) if x]
    a = max([parecido(res.get("artistName"), c) for c in cands] + [0.0])
    if norm(res.get("artistName")) and norm(res.get("artistName"))[:12] in norm(original + " " + canal):
        a = max(a, 0.85)
    for parte in re.split(r",|&|\band\b|feat\.?|×", res.get("artistName") or ""):
        if parte.strip():
            a = max(a, max([parecido(parte, c) for c in cands] + [0.0]) * 0.95)
    s = 0.6 * t + 0.4 * a
    if t < 0.6 or a < 0.55:
        s -= 0.5
    if _MALOS.search(f"{res.get('collectionName')} {res.get('trackName')} {res.get('artistName')}") and not _MALOS.search(original):
        s -= 0.4
    ms = res.get("trackTimeMillis")
    if ms and duracion:
        d = abs(ms / 1000 - duracion)
        s += 0.05 if d < 8 else (-0.1 if d > 90 else 0)
    return s


def buscar(sep: dict, canal: str, original: str, duracion: float | None) -> tuple[dict | None, float]:
    terms = []
    if sep.get("artista"):
        terms.append(f"{sep['artista']} {sep['cancion']}")
    elif canal and not es_sello(canal):
        terms.append(f"{canal} {sep['cancion']}")
    terms.append(sep["limpio"])
    paises = ("US", "JP") if _CJK.search(original) else ("US",)
    mejor, ms = None, 0.0
    vistos = set()
    for term in terms:
        for pais in paises:
            if (term, pais) in vistos:
                continue
            vistos.add((term, pais))
            try:
                res = _itunes(term, pais)
            except Exception as e:  # sin red o límite: se reintenta en la próxima vuelta
                raise RuntimeError(f"iTunes: {e}") from e
            finally:
                time.sleep(PAUSA)
            for r in res:
                if r.get("kind") != "song":
                    continue
                p = puntuar(r, sep, canal, original, duracion)
                if p > ms:
                    mejor, ms = r, p
            if ms >= 0.8:
                return mejor, ms
    return (mejor, ms) if ms >= 0.62 else (None, ms)


# --------------------------------------------------------------- ficha

def _tipo_album(nombre: str, n_pistas: int | None) -> tuple[str, str]:
    m = re.search(r"\s+-\s+(Single|EP)$", nombre or "")
    if m:
        return nombre[: m.start()], "single" if m.group(1) == "Single" else "ep"
    if n_pistas and n_pistas <= 3:
        return nombre, "single"
    if n_pistas and n_pistas <= 6:
        return nombre, "ep"
    return nombre, "album"


def principal(artistas: str) -> str:
    return re.split(r"\s*(?:,|&|\bfeat\.?|\bft\.?|×| x |\band\b)\s*", artistas or "", maxsplit=1)[0].strip() or artistas


def _descargar(url: str, destino: Path) -> bool:
    try:
        data = _get(url, timeout=30)
        if len(data) < 2000:
            return False
        tmp = destino.with_suffix(".part")
        tmp.write_bytes(data)
        os.replace(tmp, destino)
        return True
    except Exception:
        return False


def _portada_incrustada(f: Path, destino: Path) -> bool:
    """La miniatura que yt-dlp mete dentro del mp3/m4a (si mutagen está)."""
    try:
        import mutagen  # noqa: F401
        from mutagen import File as MF
        m = MF(str(f))
        data = None
        if m is None:
            return False
        tags = getattr(m, "tags", None)
        if tags is not None and hasattr(tags, "getall"):
            for apic in tags.getall("APIC"):
                data = apic.data
                break
        if data is None and tags is not None and "covr" in tags:
            data = bytes(tags["covr"][0])
        if data is None and hasattr(m, "pictures") and m.pictures:
            data = m.pictures[0].data
        if not data or len(data) < 2000:
            return False
        destino.write_bytes(data)
        return True
    except Exception:
        return False


def _ahora() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def _necesita(info: dict, todo: bool) -> bool:
    if info.get("kind") != "music" or info.get("lock"):
        return False
    e = info.get("enrich") or {}
    if todo or e.get("v", 0) < VERSION:
        return True
    # Sin coincidencia: se reintenta una vez por semana
    if e.get("src") == "limpio":
        try:
            return (datetime.now(timezone.utc) - datetime.fromisoformat(e["at"])).days >= 7
        except Exception:
            return True
    return False


def procesar(f: Path, info: dict, probar: bool = False) -> dict:
    o = info.get("orig") or {k: info.get(k) for k in ("title", "artist", "album", "album_artist", "year", "genre", "track", "cover")}
    titulo, artista_tag, album_tag = o.get("title") or f.stem, o.get("artist") or "", o.get("album") or ""
    canal = limpiar_canal(artista_tag)
    buenos = (album_tag.strip().lower() not in SIN_ALBUM and not es_sello(artista_tag)
              and not _RUIDO_RE.search(titulo) and not re.search(r"\s[-–—]\s", titulo))
    nuevo = dict(info)
    nuevo["orig"] = o
    if buenos:
        nuevo["artist"] = artista_tag
        nuevo["album_artist"] = principal(o.get("album_artist") or artista_tag)
        nuevo.setdefault("album_type", "album")
        nuevo["enrich"] = {"v": VERSION, "src": "etiquetas", "at": _ahora()}
        return nuevo
    alias = [limpiar_canal(x) for x in re.split(r"\s*(?:,|/|／)\s*|\s{2,}", artista_tag) if x.strip()]
    sep = separar(titulo, canal, alias)
    res, score = buscar(sep, canal, titulo, info.get("duration"))
    if res:
        album, tipo = _tipo_album(res.get("collectionName") or "", res.get("trackCount"))
        t = res.get("trackName") or sep["cancion"]
        # Si el original está en japonés/coreano y la tienda lo da en romaji, se deja el original.
        if _CJK.search(sep["cancion"] or "") and not _CJK.search(t):
            t = sep["cancion"]
        artista = res.get("artistName") or sep.get("artista") or canal
        nuevo.update(
            title=t, artist=artista, album_artist=principal(artista), album=album or t, album_type=tipo,
            track=res.get("trackNumber"), disc=res.get("discNumber"),
            year=_int_year(res.get("releaseDate")) or o.get("year"), genre=res.get("primaryGenreName") or o.get("genre"),
        )
        nuevo["enrich"] = {"v": VERSION, "src": "itunes", "score": round(score, 2), "at": _ahora(),
                           "track_id": res.get("trackId")}
        art = (res.get("artworkUrl100") or "").replace("100x100bb", "600x600bb")
        if art and not probar:
            dest = f.with_name(f.name + ".cover.jpg")
            if _descargar(art, dest):
                nuevo["cover"] = dest.name
    else:
        artista = sep.get("artista") or (canal if canal and not es_sello(canal) else (canal or "Desconocido"))
        cancion = sep["cancion"] or sep["limpio"] or titulo
        nuevo.update(title=cancion, artist=artista, album_artist=principal(artista), album=cancion,
                     album_type="single", track=1, disc=1)
        nuevo["enrich"] = {"v": VERSION, "src": "limpio", "score": round(score, 2), "at": _ahora()}
    # Portada propia: la de la tienda, o la miniatura incrustada; nunca la de la carpeta (es de otra canción).
    if not probar and nuevo.get("cover") in (None, "cover.jpg", o.get("cover")):
        dest = f.with_name(f.name + ".cover.jpg")
        if dest.is_file() or _portada_incrustada(f, dest):
            nuevo["cover"] = dest.name
    return nuevo


def _int_year(s) -> int | None:
    try:
        return int(str(s)[:4])
    except (TypeError, ValueError):
        return None


def _escribir(side: Path, info: dict) -> None:
    tmp = side.with_name(side.name + ".tmp")
    tmp.write_text(json.dumps(info, ensure_ascii=False, indent=1), encoding="utf-8")
    os.replace(tmp, side)


def pendientes(todo: bool = False) -> list[tuple[Path, Path, dict]]:
    out = []
    base = MEDIA_DIR / "musica"
    if not base.is_dir():
        return out
    for f in sorted(base.rglob("*")):
        if f.suffix.lower() not in AUDIO_EXT or not f.is_file():
            continue
        side = f.with_name(f.name + ".info.json")
        try:
            info = json.loads(side.read_text(encoding="utf-8")) if side.is_file() else {"kind": "music", "title": f.stem}
        except (ValueError, OSError):
            continue
        info.setdefault("kind", "music")
        if _necesita(info, todo):
            out.append((f, side, info))
    return out


_estado = {"corriendo": False, "hechas": 0, "pendientes": 0, "ultima": None, "error": None}
_lock = threading.Lock()


def estado() -> dict:
    return dict(_estado)


def ejecutar(todo: bool = False, probar: bool = False, limite: int | None = None, verbose: bool = False) -> dict:
    if not _lock.acquire(blocking=False):
        return {"ocupado": True}
    try:
        lista = pendientes(todo)[: limite or None]
        _estado.update(corriendo=True, hechas=0, pendientes=len(lista), error=None)
        cambios = 0
        for f, side, info in lista:
            try:
                nuevo = procesar(f, info, probar=probar)
            except RuntimeError as e:  # sin red: se deja para la próxima vuelta
                _estado["error"] = str(e)
                if verbose:
                    print("pausa:", e, file=sys.stderr)
                break
            except Exception as e:
                if verbose:
                    print("error con", f.name, e, file=sys.stderr)
                continue
            _estado["hechas"] += 1
            if verbose:
                e = nuevo.get("enrich", {})
                print(f"[{e.get('src')} {e.get('score', '')}] {info.get('orig', info).get('title')!r} "
                      f"→ {nuevo.get('artist')} — {nuevo.get('title')} · {nuevo.get('album')} ({nuevo.get('album_type')}, {nuevo.get('year')})",
                      flush=True)
            if not probar:
                _escribir(side, nuevo)
                cambios += 1
                if cambios % 25 == 0:
                    scan()
        if cambios:
            scan()
        _estado["ultima"] = _ahora()
        return {"revisadas": _estado["hechas"], "escritas": cambios, "error": _estado["error"]}
    finally:
        _estado["corriendo"] = False
        _lock.release()


def start_background(intervalo_min: int = 10) -> None:
    """Hilo del servidor: cada pocos minutos busca canciones nuevas sin revisar."""
    def bucle():
        time.sleep(60)
        while True:
            try:
                if pendientes():
                    ejecutar()
            except Exception as e:  # nunca debe tumbar el servidor
                _estado["error"] = str(e)
            time.sleep(intervalo_min * 60)

    threading.Thread(target=bucle, name="music-enrich", daemon=True).start()


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--probar", action="store_true")
    ap.add_argument("--todo", action="store_true")
    ap.add_argument("--limite", type=int)
    a = ap.parse_args()
    print(json.dumps(ejecutar(todo=a.todo, probar=a.probar, limite=a.limite, verbose=True), ensure_ascii=False))
