import json
import os
import urllib.error
import urllib.request

OLLAMA_URL = os.environ.get("PL_OLLAMA_URL", "http://127.0.0.1:11434")
MODEL = os.environ.get("PL_AI_MODEL", "qwen3:1.7b")


class AIUnavailable(Exception):
    """Ollama no responde o el modelo no está disponible."""


def chat(messages, *, fmt=None, temperature=0.0, max_tokens=200, timeout=300) -> str:
    body = {
        "model": MODEL,
        "stream": False,
        "messages": messages,
        "keep_alive": "30m",
        "options": {"temperature": temperature, "num_predict": max_tokens},
    }
    if "qwen3" in MODEL:
        body["think"] = False
    if fmt is not None:
        body["format"] = fmt
    req = urllib.request.Request(
        f"{OLLAMA_URL}/api/chat",
        json.dumps(body).encode(),
        {"Content-Type": "application/json"},
    )
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            data = json.load(resp)
    except (urllib.error.URLError, TimeoutError, OSError) as exc:
        raise AIUnavailable(str(exc)) from exc
    return (data.get("message", {}).get("content") or "").strip()
