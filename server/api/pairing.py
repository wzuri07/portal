"""Códigos de emparejamiento: 6 cifras, un solo uso, caducan a los 5 minutos.

Los usan la línea de órdenes (`python -m api.cli pair`) y la petición desde el
navegador (`POST /auth/pair/request`, que manda el código a Telegram).
Solo se guarda la huella (hash) del código, nunca el código.
"""

import secrets
import sqlite3

from .auth import sha

TTL_MINUTES = 5
MAX_ACTIVE = 5  # códigos sin usar y sin caducar a la vez


def active_count(conn) -> int:
    return conn.execute(
        "SELECT COUNT(*) AS n FROM pairing_codes "
        "WHERE used_at IS NULL AND expires_at > datetime('now')"
    ).fetchone()["n"]


def create_code(conn) -> str:
    """Crea y guarda un código nuevo. El llamador hace el commit."""
    # Los caducados ya no sirven para nada; los usados se quedan en audit_log.
    conn.execute(
        "DELETE FROM pairing_codes WHERE used_at IS NOT NULL OR expires_at <= datetime('now')"
    )
    for _ in range(10):
        code = f"{secrets.randbelow(10**6):06d}"
        try:
            conn.execute(
                "INSERT INTO pairing_codes(code_hash, expires_at) "
                f"VALUES (?, datetime('now', '+{TTL_MINUTES} minutes'))",
                (sha(code),),
            )
            return code
        except sqlite3.IntegrityError:
            continue  # coincide con otro código activo: se prueba otro
    raise RuntimeError("No se pudo generar un código de emparejamiento")


def message(code: str, device: str) -> str:
    """Texto del aviso de Telegram (el mismo para la web y para la línea de órdenes)."""
    return (
        "Nuevo emparejamiento 🔑\n"
        f"• Código: {code} (Expira en {TTL_MINUTES} min)\n"
        f"• Dispositivo: {device}"
    )


def discard(conn, code: str) -> None:
    """Invalida un código que no llegó a su destino."""
    conn.execute(
        "UPDATE pairing_codes SET used_at = datetime('now') WHERE code_hash = ? AND used_at IS NULL",
        (sha(code),),
    )
