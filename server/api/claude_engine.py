import argparse
import getpass
import json
import logging
import os
import sys
import threading
import time
import urllib.error
import urllib.request

from .db import DATA_DIR

log = logging.getLogger("claude")

API_URL = "https://api.anthropic.com/v1/messages"
API_VERSION = "2023-06-01"
MODEL = os.environ.get("PL_CLAUDE_MODEL", "claude-sonnet-5-5")
TOKEN_CAP = int(os.environ.get("PL_CLAUDE_TOKEN_CAP", "1000000"))
SECRETS_DIR = DATA_DIR / "secrets"
KEY_FILE = SECRETS_DIR / "anthropic.key"
USAGE_FILE = DATA_DIR / "claude-usage.json"

_lock = threading.Lock()


class ClaudeUnavailable(Exception):
    """No se pudo usar Claude (clave, red, límite o error del servicio)."""


class ClaudeNoKey(ClaudeUnavailable):
    pass


class ClaudeBudget(ClaudeUnavailable):
    pass


def _read_key() -> str | None:
    try:
        key = KEY_FILE.read_text(encoding="utf-8").strip()
    except OSError:
        return None
    return key or None


def has_key() -> bool:
    return _read_key() is not None


def usage() -> dict:
    month = time.strftime("%Y-%m")
    try:
        data = json.loads(USAGE_FILE.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        data = {}
    if data.get("month") != month:
        data = {"month": month, "input": 0, "output": 0, "requests": 0}
    return data


def _record(tokens_in: int, tokens_out: int) -> None:
    with _lock:
        data = usage()
        data["input"] += tokens_in
        data["output"] += tokens_out
        data["requests"] += 1
        tmp = USAGE_FILE.with_suffix(".tmp")
        tmp.write_text(json.dumps(data), encoding="utf-8")
        os.chmod(tmp, 0o600)
        tmp.replace(USAGE_FILE)


def _error_detail(exc: urllib.error.HTTPError) -> str:
    try:
        body = json.loads(exc.read().decode("utf-8", "replace"))
        return str(body.get("error", {}).get("message", ""))[:160]
    except Exception:
        return ""


def _retry_after(exc: urllib.error.HTTPError) -> int:
    try:
        return max(1, min(int(float(exc.headers.get("retry-after", "5"))), 30))
    except (TypeError, ValueError):
        return 5


def ask(system: str, user: str, *, max_tokens: int = 800,
        model: str | None = None, timeout: int = 90) -> str:
    key = _read_key()
    if not key:
        raise ClaudeNoKey("No hay clave de Anthropic guardada en el servidor")
    used = usage()
    if used["input"] + used["output"] >= TOKEN_CAP:
        raise ClaudeBudget(f"Se alcanzó el tope mensual de {TOKEN_CAP:,} tokens")

    body = json.dumps({
        "model": model or MODEL,
        "max_tokens": max_tokens,
        "system": system,
        "messages": [{"role": "user", "content": user}],
    }).encode()
    req = urllib.request.Request(
        API_URL, body,
        {"x-api-key": key, "anthropic-version": API_VERSION, "content-type": "application/json"},
    )
    data = None
    for attempt in range(3):
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                data = json.load(resp)
            break
        except urllib.error.HTTPError as exc:
            if exc.code in (401, 403):
                raise ClaudeUnavailable("Anthropic rechazó la clave") from exc
            if exc.code in (429, 500, 502, 503, 529) and attempt < 2:
                time.sleep(_retry_after(exc))
                continue
            raise ClaudeUnavailable(f"Anthropic respondió {exc.code}: {_error_detail(exc)}") from exc
        except (urllib.error.URLError, TimeoutError, OSError) as exc:
            if attempt < 2:
                time.sleep(3)
                continue
            raise ClaudeUnavailable("No se pudo conectar con Anthropic") from exc
    if data is None:
        raise ClaudeUnavailable("Sin respuesta de Anthropic")

    u = data.get("usage") or {}
    _record(int(u.get("input_tokens", 0)), int(u.get("output_tokens", 0)))
    if data.get("stop_reason") == "max_tokens":
        raise ClaudeUnavailable("La respuesta de Claude se cortó por el límite de tokens")
    blocks = data.get("content") or []
    return "".join(b.get("text", "") for b in blocks if b.get("type") == "text").strip()


def _cmd_set_key() -> None:
    SECRETS_DIR.mkdir(parents=True, exist_ok=True)
    os.chmod(SECRETS_DIR, 0o700)
    key = getpass.getpass("Clave de Anthropic (no se muestra): ").strip()
    if not key.startswith("sk-ant-") or len(key) < 40:
        sys.exit("No parece una clave de Anthropic (debe empezar por sk-ant-). No se guardó nada.")
    fd = os.open(KEY_FILE, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(key + "\n")
    os.chmod(KEY_FILE, 0o600)
    print(f"Clave guardada en {KEY_FILE} (permisos 600).")


def _cmd_test() -> None:
    try:
        reply = ask("Responde solo con la palabra: ok", "ping", max_tokens=10)
    except ClaudeUnavailable as exc:
        sys.exit(f"Falló: {exc}")
    u = usage()
    print(f"Respuesta: {reply!r} | modelo {MODEL} | uso del mes: {u['input']} entrada + {u['output']} salida")


def _cmd_status() -> None:
    u = usage()
    print(f"Clave: {'sí' if has_key() else 'no'} | modelo {MODEL}")
    print(f"Mes {u['month']}: {u['requests']} peticiones, {u['input']} tokens de entrada, "
          f"{u['output']} de salida (tope {TOKEN_CAP:,})")


def _cmd_remove_key() -> None:
    try:
        KEY_FILE.unlink()
        print("Clave borrada.")
    except FileNotFoundError:
        print("No había clave guardada.")


def main() -> None:
    ap = argparse.ArgumentParser(prog="api.claude_engine")
    ap.add_argument("cmd", choices=["set-key", "test", "status", "remove-key"])
    cmd = ap.parse_args().cmd
    {"set-key": _cmd_set_key, "test": _cmd_test,
     "status": _cmd_status, "remove-key": _cmd_remove_key}[cmd]()


if __name__ == "__main__":
    main()
