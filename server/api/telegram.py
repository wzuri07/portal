"""Avisos a Telegram (Bot API, sendMessage).

El token y el chat se leen de `server/.env` (TELEGRAM_BOT_TOKEN y
TELEGRAM_CHAT_ID) o del entorno; nunca llegan al navegador ni a los registros.
Si faltan, se avisa en el registro y no se envía nada.
"""

import json
import logging
import os
import re
import urllib.error
import urllib.request
from pathlib import Path

log = logging.getLogger("telegram")

ENV_FILE = Path(__file__).resolve().parent.parent / ".env"
TIMEOUT = 5  # segundos: un fallo de Telegram no debe frenar el emparejamiento
_KEYS = ("TELEGRAM_BOT_TOKEN", "TELEGRAM_CHAT_ID")


def _settings() -> dict[str, str]:
    """Lee solo las claves de Telegram; el entorno manda sobre el archivo."""
    values: dict[str, str] = {}
    try:
        for line in ENV_FILE.read_text(encoding="utf-8").splitlines():
            key, sep, value = line.strip().partition("=")
            key = key.removeprefix("export ").strip()
            if sep and key in _KEYS:
                values[key] = value.strip().strip("'\"")
    except FileNotFoundError:
        pass
    except OSError as exc:
        log.warning("No se pudo leer %s: %s", ENV_FILE, exc.strerror)
    for key in _KEYS:
        if os.environ.get(key):
            values[key] = os.environ[key].strip()
    return values


def configured() -> bool:
    s = _settings()
    return bool(s.get("TELEGRAM_BOT_TOKEN") and s.get("TELEGRAM_CHAT_ID"))


def send(text: str) -> bool:
    """Envía [text] al chat configurado. Devuelve True si Telegram lo aceptó."""
    s = _settings()
    token, chat = s.get("TELEGRAM_BOT_TOKEN"), s.get("TELEGRAM_CHAT_ID")
    if not token or not chat:
        log.warning("Telegram sin configurar: faltan TELEGRAM_BOT_TOKEN o TELEGRAM_CHAT_ID en .env")
        return False
    if not re.fullmatch(r"\d+:[A-Za-z0-9_-]+", token):
        log.warning("TELEGRAM_BOT_TOKEN no tiene el formato esperado")
        return False
    body = json.dumps({"chat_id": chat, "text": text, "disable_web_page_preview": True}).encode()
    req = urllib.request.Request(
        f"https://api.telegram.org/bot{token}/sendMessage",
        data=body,
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=TIMEOUT) as resp:
            ok = json.loads(resp.read() or b"{}").get("ok") is True
            if not ok:
                log.warning("Telegram respondió sin ok")
            return ok
    except urllib.error.HTTPError as exc:
        # Solo el código y la descripción de Telegram: la URL lleva el token.
        detail = ""
        try:
            detail = json.loads(exc.read() or b"{}").get("description", "")
        except Exception:
            pass
        log.warning("Telegram rechazó el mensaje: HTTP %s %s", exc.code, detail[:200])
    except Exception as exc:
        log.warning("No se pudo enviar a Telegram: %s", type(exc).__name__)
    return False


def describe_client(user_agent: str) -> str:
    """'Chrome en Windows', 'App en Android'… a partir del User-Agent."""
    ua = user_agent or ""
    if ua.startswith("Dart/"):
        browser = "App"
    elif "Edg/" in ua:
        browser = "Edge"
    elif "OPR/" in ua or "Opera" in ua:
        browser = "Opera"
    elif "Firefox/" in ua:
        browser = "Firefox"
    elif "SamsungBrowser/" in ua:
        browser = "Samsung Internet"
    elif "Chrome/" in ua or "CriOS/" in ua:
        browser = "Chrome"
    elif "Safari/" in ua:
        browser = "Safari"
    else:
        browser = "Navegador desconocido"
    for needle, name in (
        ("Android", "Android"),
        ("iPhone", "iPhone"),
        ("iPad", "iPad"),
        ("Windows", "Windows"),
        ("Mac OS X", "macOS"),
        ("CrOS", "ChromeOS"),
        ("Linux", "Linux"),
    ):
        if needle in ua:
            return f"{browser} en {name}"
    return browser
