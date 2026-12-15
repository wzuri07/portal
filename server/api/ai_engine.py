"""Motor de IA seleccionable para la limpieza de traducción.

- "local" (principal): la PC limpia los capítulos con Ollama (tools/clean_worker.py).
- "nvidia" (opcional): este servidor los limpia llamando a la API de NVIDIA
  (build.nvidia.com, compatible con OpenAI). El texto de los capítulos sale de la red.

La clave de NVIDIA se guarda solo en el servidor: variable PL_NVIDIA_API_KEY o el
archivo data/secrets/nvidia.key (permisos 600). Para guardarla sin que quede en el
historial ni en un chat:

    python -m api.ai_engine set-key      # la pide sin mostrarla
    python -m api.ai_engine status
    python -m api.ai_engine test
"""
import argparse
import getpass
import json
import logging
import os
import re
import sys
import threading
import time

import requests
from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field

from . import embed, rag
from .auth import audit, current_device, get_db
from .db import DATA_DIR, LIB_DIR, connect, init_db

log = logging.getLogger("ai_engine")

NVIDIA_URL = os.environ.get("PL_NVIDIA_URL", "https://integrate.api.nvidia.com/v1")
# Sin modelo fijo: NVIDIA retira modelos con frecuencia. Si no hay uno elegido (o el
# elegido fue retirado), se toma el primero disponible de esta lista de preferencias.
DEFAULT_MODEL = os.environ.get("PL_NVIDIA_MODEL", "")
MODEL_PREFERENCE = (
    "nemotron-3-super", "nemotron-3-ultra", "mistral-large", "llama-4", "llama-3.3-70b",
    "deepseek-v4", "glm-5", "qwen3", "nemotron", "llama", "mistral", "instruct",
)
KEY_FILE = DATA_DIR / "secrets" / "nvidia.key"
PAIRS_FILE = DATA_DIR / "pairs-nvidia.jsonl"
MIN_INTERVAL = float(os.environ.get("PL_NVIDIA_MIN_INTERVAL", "3.0"))  # s entre peticiones (~20/min)
START_DELAY = float(os.environ.get("PL_AI_WORKER_DELAY", "90"))
LOOP_SECONDS = float(os.environ.get("PL_AI_WORKER_LOOP", "60"))

SYSTEM = (
    "You are an expert editor of machine-translated web novels. Rewrite the passage into "
    "fluent, natural English. Rules: keep every event, detail and line of dialogue; do not "
    "add, remove or explain anything; keep character and place names exactly as written; "
    "where the text offers alternatives like 'region/place', pick the one that fits; fix "
    "grammar, word order, pronouns and tenses; keep quotation marks for dialogue. Keep the "
    "same number of paragraphs, separated by blank lines. Output ONLY the rewritten text."
)
PREAMBLES = ("here is", "here's", "sure", "certainly", "okay", "rewritten")
CJK = re.compile("[　-〿㐀-䶿一-鿿＀-￯]")

router = APIRouter(prefix="/settings/ai", tags=["ai-settings"], dependencies=[Depends(current_device)])


# ------------------------------------------------------------------ ajustes

def init_tables(db) -> None:
    db.execute("CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value TEXT)")
    db.commit()


def get_setting(db, key: str, default: str) -> str:
    row = db.execute("SELECT value FROM settings WHERE key = ?", (key,)).fetchone()
    return row["value"] if row and row["value"] is not None else default


def set_setting(db, key: str, value: str) -> None:
    db.execute(
        "INSERT INTO settings(key, value) VALUES (?, ?) "
        "ON CONFLICT(key) DO UPDATE SET value = excluded.value",
        (key, value),
    )


def load_key() -> str | None:
    key = os.environ.get("PL_NVIDIA_API_KEY", "").strip()
    if key:
        return key
    try:
        return KEY_FILE.read_text(encoding="utf-8").strip() or None
    except OSError:
        return None


# ------------------------------------------------------------- cliente NVIDIA

class NvidiaError(Exception):
    def __init__(self, kind: str, message: str, retry_after: float = 0):
        super().__init__(message)
        self.kind = kind  # bad_key | rate_limited | error
        self.retry_after = retry_after


_last_call = 0.0
_call_lock = threading.Lock()


def nvidia_chat(model: str, user: str, temperature: float = 0.2, max_tokens: int = 1200,
                system: str = SYSTEM, timeout: int = 120) -> str:
    key = load_key()
    if not key:
        raise NvidiaError("no_key", "No hay clave de NVIDIA en el servidor")
    global _last_call
    with _call_lock:  # una petición a la vez y con pausa: el nivel gratuito limita el ritmo
        wait = MIN_INTERVAL - (time.monotonic() - _last_call)
        if wait > 0:
            time.sleep(wait)
        try:
            r = requests.post(
                f"{NVIDIA_URL}/chat/completions",
                headers={"Authorization": f"Bearer {key}", "Accept": "application/json"},
                json={
                    "model": model,
                    "messages": [{"role": "system", "content": system}, {"role": "user", "content": user}],
                    "temperature": temperature,
                    "max_tokens": max_tokens,
                    "stream": False,
                },
                timeout=timeout,
            )
        except requests.RequestException as exc:
            raise NvidiaError("error", f"No se pudo conectar con NVIDIA: {exc}") from exc
        finally:
            _last_call = time.monotonic()
    if r.status_code in (401, 403):
        raise NvidiaError("bad_key", "NVIDIA rechazó la clave (401/403)")
    if r.status_code == 429:
        try:
            retry = float(r.headers.get("Retry-After", "60"))
        except ValueError:
            retry = 60
        raise NvidiaError("rate_limited", "Límite de peticiones de NVIDIA alcanzado", min(retry, 600))
    if r.status_code in (404, 410):
        raise NvidiaError("model_gone", f"El modelo '{model}' ya no está disponible en NVIDIA (retirado o inexistente)")
    if r.status_code >= 400:
        raise NvidiaError("error", f"NVIDIA respondió {r.status_code}: {r.text[:160]}")
    try:
        return (r.json()["choices"][0]["message"]["content"] or "").strip()
    except (ValueError, KeyError, IndexError, TypeError) as exc:
        raise NvidiaError("error", "Respuesta de NVIDIA con formato inesperado") from exc


_models_cache: tuple[float, list[str]] = (0.0, [])
_models_retry_at = 0.0
_MODELS_TIMEOUT = 5
_MODELS_RETRY_AFTER = 120


def nvidia_models() -> list[str]:
    global _models_cache, _models_retry_at
    now = time.time()
    if now - _models_cache[0] < 3600 and _models_cache[1]:
        return _models_cache[1]
    if now < _models_retry_at:
        return _models_cache[1]
    key = load_key()
    if not key:
        return []
    try:
        r = requests.get(f"{NVIDIA_URL}/models", headers={"Authorization": f"Bearer {key}"},
                         timeout=_MODELS_TIMEOUT)
        ids = sorted(m["id"] for m in r.json().get("data", []) if isinstance(m.get("id"), str)) if r.ok else None
    except (requests.RequestException, ValueError, KeyError, TypeError):
        ids = None
    if ids is None:
        _models_retry_at = now + _MODELS_RETRY_AFTER
        return _models_cache[1]
    skip = ("embed", "rerank", "vision", "whisper", "tts", "guard", "ocr", "parakeet", "clip", "nv-", "bge", "e5",
            "coder", "code", "safety", "reward", "detect", "audio", "speech", "image", "video")
    ids = [i for i in ids if not any(s in i.lower() for s in skip)]
    if ids:
        _models_cache = (now, ids)
    return ids


def pick_model(exclude: str = "") -> str | None:
    """Mejor modelo de chat disponible según MODEL_PREFERENCE (None si no hay lista)."""
    ids = [m for m in nvidia_models() if m != exclude]
    for pref in MODEL_PREFERENCE:
        for m in ids:
            if pref in m.lower():
                return m
    return ids[0] if ids else None


def current_model(db) -> str:
    """Modelo elegido en Ajustes; si no hay ninguno, elige uno disponible y lo guarda."""
    model = get_setting(db, "nvidia_model", DEFAULT_MODEL)
    if not model:
        model = pick_model() or ""
        if model:
            set_setting(db, "nvidia_model", model)
            db.commit()
    return model


def replace_gone_model(db, gone: str) -> str | None:
    """El modelo fue retirado: pasa al siguiente disponible y lo deja guardado."""
    global _models_cache, _models_retry_at
    _models_cache = (0.0, [])
    _models_retry_at = 0.0
    new = pick_model(exclude=gone)
    if new:
        set_setting(db, "nvidia_model", new)
        db.commit()
        log.warning("Modelo de NVIDIA '%s' retirado; se usa '%s'", gone, new)
    return new


# -------------------------------------------------------- limpieza de capítulos

def paragraphs_of(text: str) -> list[str]:
    # Sin las líneas [[img:ID]] de las ilustraciones: no se traducen.
    parts = [p.strip() for p in re.split(r"\n\s*\n", text) if p.strip() and not re.fullmatch(r"\[\[img:\d+\]\]", p.strip())]
    if parts and parts[0].startswith("# "):
        parts = parts[1:]
    return parts


def chunks_of(paragraphs: list[str], target: int = 170) -> list[list[str]]:
    chunks, cur, words = [], [], 0
    for p in paragraphs:
        cur.append(p)
        words += len(p.split())
        if words >= target:
            chunks.append(cur)
            cur, words = [], 0
    if cur:
        chunks.append(cur)
    return chunks


def clean_chunk(model: str, paragraphs: list[str]) -> tuple[list[str], bool]:
    """Devuelve (párrafos, ok). Si la respuesta no pasa las comprobaciones, conserva el original."""
    source = "\n\n".join(paragraphs)
    words_in = max(len(source.split()), 1)
    for temperature in (0.2, 0.5):
        out = nvidia_chat(model, source, temperature)
        if out.lower().startswith(PREAMBLES) or CJK.search(out):
            continue
        parts = [p.strip() for p in re.split(r"\n\s*\n", out) if p.strip()]
        ratio = len(out.split()) / words_in
        if len(parts) == len(paragraphs) and 0.6 <= ratio <= 1.5:
            return parts, True
    return paragraphs, False


def clean_chapter(db, model: str, row) -> float:
    path = (LIB_DIR / row["file"]).resolve()
    if LIB_DIR.resolve() not in path.parents or not path.is_file():
        raise RuntimeError("capítulo sin archivo")
    paragraphs = paragraphs_of(path.read_text(encoding="utf-8"))
    if not paragraphs:
        raise RuntimeError("capítulo sin texto")
    out, good, chunks = [], 0, chunks_of(paragraphs)
    for chunk in chunks:
        parts, ok = clean_chunk(model, chunk)
        out.extend(parts)
        good += ok
        if ok:
            try:
                with open(PAIRS_FILE, "a", encoding="utf-8") as f:
                    f.write(json.dumps({"input": "\n\n".join(chunk), "output": "\n\n".join(parts)},
                                       ensure_ascii=False) + "\n")
            except OSError:
                pass
    quality = round(good / len(chunks), 3)
    title = row["title"] or f"Chapter {row['number']}"
    rel = f"{row['novel_id']}/{row['number']}.clean.md"
    target = LIB_DIR / rel
    tmp = target.with_suffix(".tmp")
    tmp.write_text(f"# {title}\n\n" + "\n\n".join(out) + "\n", encoding="utf-8")
    tmp.replace(target)
    db.execute("UPDATE chapters SET clean_file = ?, clean_quality = ? WHERE id = ?", (rel, quality, row["id"]))
    audit(db, None, "chapter.cleaned", f"{row['id']} q={quality:.2f} nvidia:{model}")
    db.commit()
    try:
        rag.index_chapter(db, row["id"])
        embed.kick()
    except Exception:
        log.warning("No se pudo reindexar el capítulo %s", row["id"], exc_info=True)
    return quality


# Estado del proceso de limpieza en la nube (visible en Ajustes)
state = {"state": "idle", "last_error": None, "cleaned": 0, "current": None, "paused_until": 0.0}
_PENDING_SQL = (
    "SELECT c.id, c.novel_id, c.number, c.title, c.file FROM chapters c "
    "JOIN novels n ON n.id = c.novel_id LEFT JOIN sources s ON s.id = n.source_id "
    "WHERE c.status = 'downloaded' AND c.clean_file IS NULL AND c.file IS NOT NULL "
    "AND COALESCE(n.categories, '') != 'subida' AND COALESCE(s.name, '') != 'manual' "
    "ORDER BY c.novel_id, c.number LIMIT 5"
)


def _worker() -> None:
    time.sleep(START_DELAY)
    fails: dict[int, int] = {}
    while True:
        try:
            db = connect()
            try:
                engine = get_setting(db, "clean_engine", "local")
                model = current_model(db) if engine == "nvidia" and load_key() else ""
                if engine != "nvidia":
                    state.update(state="idle", current=None)
                elif not load_key():
                    state.update(state="no_key", current=None, last_error="Falta la clave de NVIDIA en el servidor")
                elif time.time() < state["paused_until"]:
                    pass
                else:
                    rows = [r for r in db.execute(_PENDING_SQL) if fails.get(r["id"], 0) < 3]
                    if not rows:
                        state.update(state="ok", current=None)
                    for row in rows:
                        if get_setting(db, "clean_engine", "local") != "nvidia":
                            break
                        state.update(state="working", current=f"novela {row['novel_id']} cap. {row['number']}")
                        try:
                            clean_chapter(db, model, row)
                            state.update(state="ok", last_error=None, cleaned=state["cleaned"] + 1)
                        except NvidiaError as exc:
                            if exc.kind == "model_gone":
                                new = replace_gone_model(db, model)
                                if new:
                                    model = new
                                    state.update(state="ok", last_error=f"Modelo retirado; ahora se usa {new}")
                                    break  # reintenta en la siguiente vuelta con el modelo nuevo
                                exc.kind = "error"
                            pause = {"rate_limited": max(exc.retry_after, 60), "bad_key": 3600}.get(exc.kind, 900)
                            state.update(state=exc.kind, last_error=str(exc), current=None,
                                         paused_until=time.time() + pause)
                            log.warning("Limpieza con NVIDIA en pausa %ss: %s", int(pause), exc)
                            break
                        except Exception as exc:
                            fails[row["id"]] = fails.get(row["id"], 0) + 1
                            log.warning("No se pudo limpiar el capítulo %s: %s", row["id"], exc)
                    else:
                        if rows:
                            continue  # puede haber más pendientes: sigue sin esperar
            finally:
                db.close()
        except Exception:
            log.exception("Error en la limpieza con NVIDIA")
        time.sleep(LOOP_SECONDS)


_started = False


def start() -> None:
    global _started
    if not _started:
        _started = True
        threading.Thread(target=_worker, daemon=True, name="nvidia-clean").start()


# ----------------------------------------------------------------------- rutas

def _claude_summary() -> dict:
    from . import claude_engine
    u = claude_engine.usage()
    return {
        "configured": claude_engine.has_key(),
        "model": claude_engine.MODEL,
        "tokens_used": u["input"] + u["output"],
        "token_cap": claude_engine.TOKEN_CAP,
    }


def _summary(db) -> dict:
    engine = get_setting(db, "clean_engine", "local")
    configured = load_key() is not None
    pending = db.execute(
        "SELECT COUNT(*) AS n FROM chapters c "
        "JOIN novels n ON n.id = c.novel_id LEFT JOIN sources s ON s.id = n.source_id "
        "WHERE c.status = 'downloaded' AND c.clean_file IS NULL "
        "AND COALESCE(n.categories, '') != 'subida' AND COALESCE(s.name, '') != 'manual'"
    ).fetchone()["n"]
    nv_state = state["state"]
    if not configured:
        nv_state = "no_key"
    elif nv_state == "no_key":
        nv_state = "idle"  # la clave se acaba de guardar; el proceso aún no ha dado otra vuelta
    if configured and engine != "nvidia" and nv_state == "idle":
        nv_state = "ready"
    return {
        "clean_engine": engine,
        "polish_engine": get_setting(db, "polish_engine", "nvidia"),
        "claude": _claude_summary(),
        "pending_chapters": pending,
        "nvidia": {
            "configured": configured,
            "model": current_model(db) if configured else "",
            "state": nv_state,  # ready | ok | working | no_key | bad_key | rate_limited | error
            "last_error": state["last_error"],
            "current": state["current"],
            "cleaned_since_start": state["cleaned"],
            "paused_seconds": max(0, int(state["paused_until"] - time.time())),
        },
        # La PC debe limpiar si es el motor elegido o si NVIDIA no puede (respaldo).
        "local_should_run": engine == "local" or nv_state in ("no_key", "bad_key", "error"),
    }


class AiSettingsIn(BaseModel):
    clean_engine: str | None = Field(None, pattern="^(local|nvidia)$")
    polish_engine: str | None = Field(None, pattern="^(nvidia|claude)$")
    nvidia_model: str | None = Field(None, min_length=3, max_length=120, pattern=r"^[\w./:\-]+$")


@router.get("")
def get_ai_settings(db=Depends(get_db)):
    return _summary(db)


@router.put("")
def put_ai_settings(body: AiSettingsIn, db=Depends(get_db), dev=Depends(current_device)):
    if body.clean_engine == "nvidia" and not load_key():
        raise HTTPException(status_code=409, detail="Primero guarda la clave de NVIDIA en el servidor "
                                                    "(python -m api.ai_engine set-key)")
    if body.clean_engine:
        set_setting(db, "clean_engine", body.clean_engine)
    if body.nvidia_model:
        set_setting(db, "nvidia_model", body.nvidia_model)
    if body.polish_engine:
        from . import claude_engine
        if body.polish_engine == "claude" and not claude_engine.has_key():
            raise HTTPException(status_code=409, detail="Primero guarda la clave de Anthropic en el servidor "
                                                        "(python -m api.claude_engine set-key)")
        set_setting(db, "polish_engine", body.polish_engine)
        audit(db, dev["id"], "ai.polish_engine", body.polish_engine)
    audit(db, dev["id"], "ai.settings", f"engine={body.clean_engine} model={body.nvidia_model}")
    db.commit()
    state.update(paused_until=0.0, last_error=None)  # un cambio manual reintenta enseguida
    if state["state"] in ("bad_key", "rate_limited", "error", "no_key"):
        state["state"] = "idle"
    return _summary(db)


@router.get("/models")
def get_models():
    return {"models": nvidia_models(), "default": pick_model() or ""}


@router.post("/test")
def test_nvidia(db=Depends(get_db)):
    model = current_model(db)
    if not model:
        return {"ok": False, "kind": "error", "detail": "No se pudo obtener la lista de modelos de NVIDIA", "model": ""}
    t0 = time.time()
    try:
        try:
            out = nvidia_chat(model, "He go to market yesterday and buy three apple.", 0.2, 60, timeout=60)
        except NvidiaError as exc:
            if exc.kind != "model_gone":
                raise
            new = replace_gone_model(db, model)
            if not new:
                raise
            model = new
            out = nvidia_chat(model, "He go to market yesterday and buy three apple.", 0.2, 60, timeout=60)
    except NvidiaError as exc:
        return {"ok": False, "kind": exc.kind, "detail": str(exc), "model": model}
    return {"ok": True, "model": model, "seconds": round(time.time() - t0, 1), "sample": out[:200]}


# -------------------------------------------------------------- línea de comandos

def _cli() -> None:
    ap = argparse.ArgumentParser(prog="api.ai_engine")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("set-key")
    sub.add_parser("remove-key")
    sub.add_parser("status")
    sub.add_parser("test")
    sub.add_parser("models")
    sm = sub.add_parser("set-model")
    sm.add_argument("model")
    args = ap.parse_args()
    init_db()
    db = connect()
    init_tables(db)
    if args.cmd == "set-key":
        key = getpass.getpass("Pega la clave de NVIDIA (no se muestra): ").strip()
        if not key.startswith("nvapi-") or len(key) < 20:
            sys.exit("Eso no parece una clave de NVIDIA (deben empezar por nvapi-). No se guardó nada.")
        KEY_FILE.parent.mkdir(parents=True, exist_ok=True)
        KEY_FILE.parent.chmod(0o700)
        KEY_FILE.write_text(key + "\n", encoding="utf-8")
        KEY_FILE.chmod(0o600)
        print(f"Clave guardada en {KEY_FILE} (solo legible por este usuario).")
    elif args.cmd == "remove-key":
        KEY_FILE.unlink(missing_ok=True)
        set_setting(db, "clean_engine", "local")
        db.commit()
        print("Clave eliminada; el motor de limpieza vuelve a ser local.")
    elif args.cmd == "status":
        s = _summary(db)
        print(f"Motor de limpieza: {s['clean_engine']} | pendientes: {s['pending_chapters']}")
        print(f"NVIDIA: clave {'guardada' if s['nvidia']['configured'] else 'NO guardada'} | modelo {s['nvidia']['model'] or '(se elige solo)'}")
    elif args.cmd == "models":
        ids = nvidia_models()
        if not ids:
            sys.exit("No se pudo obtener la lista (¿clave guardada y con conexión?).")
        chosen = get_setting(db, "nvidia_model", DEFAULT_MODEL)
        for m in ids:
            print(("* " if m == chosen else "  ") + m)
        print(f"\n{len(ids)} modelos de chat. Recomendado ahora: {pick_model()}")
    elif args.cmd == "set-model":
        set_setting(db, "nvidia_model", args.model)
        db.commit()
        print(f"Modelo guardado: {args.model}")
    else:
        model = current_model(db)
        if not model:
            sys.exit("No se pudo obtener la lista de modelos de NVIDIA.")
        try:
            try:
                out = nvidia_chat(model, "He go to market yesterday and buy three apple.", 0.2, 60)
            except NvidiaError as exc:
                if exc.kind != "model_gone":
                    raise
                print(f"{exc}. Buscando otro…")
                model = replace_gone_model(db, model)
                if not model:
                    raise
                out = nvidia_chat(model, "He go to market yesterday and buy three apple.", 0.2, 60)
            print(f"Modelo: {model}\nRespuesta: {out}")
        except NvidiaError as exc:
            sys.exit(f"Falló ({exc.kind}): {exc}")


if __name__ == "__main__":
    _cli()
