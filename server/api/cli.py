import argparse

from . import pairing, telegram
from .db import LIB_DIR, connect, init_db


def cmd_pair(_):
    conn = connect()
    code = pairing.create_code(conn)
    conn.commit()
    print(f"Código de emparejamiento ({pairing.TTL_MINUTES} min, un solo uso): {code}")
    if telegram.configured():
        telegram.send(pairing.message(code, "generado en el servidor"))


def cmd_devices(_):
    conn = connect()
    for r in conn.execute("SELECT id, name, created_at, last_seen, revoked_at FROM devices"):
        estado = "REVOCADO" if r["revoked_at"] else "activo"
        print(f"{r['id']}  {r['name']}  {estado}  visto: {r['last_seen']}")


def cmd_revoke(args):
    conn = connect()
    conn.execute(
        "UPDATE devices SET revoked_at = datetime('now') WHERE id = ? AND revoked_at IS NULL",
        (args.id,),
    )
    conn.commit()
    print("Revocado.")


def cmd_seed(_):
    conn = connect()
    if conn.execute("SELECT 1 FROM novels WHERE title = 'Novela de prueba'").fetchone():
        print("Ya existe la novela de prueba.")
        return
    conn.execute("INSERT OR IGNORE INTO sources(name, base_url) VALUES ('manual', NULL)")
    source_id = conn.execute("SELECT id FROM sources WHERE name = 'manual'").fetchone()["id"]
    cur = conn.execute(
        "INSERT INTO novels(title, author, description, source_id, categories) "
        "VALUES ('Novela de prueba', 'Autor de prueba', "
        "'Novela ficticia para probar la biblioteca.', ?, 'prueba')",
        (source_id,),
    )
    novel_id = cur.lastrowid
    folder = LIB_DIR / str(novel_id)
    folder.mkdir(parents=True, exist_ok=True)
    for n in (1, 2, 3):
        rel = f"{novel_id}/{n}.md"
        (LIB_DIR / rel).write_text(
            f"# Capítulo {n}\n\nEste es el texto de prueba del capítulo {n}.\n", encoding="utf-8"
        )
        conn.execute(
            "INSERT INTO chapters(novel_id, number, title, file, status) "
            "VALUES (?, ?, ?, ?, 'downloaded')",
            (novel_id, n, f"Capítulo {n}", rel),
        )
    conn.commit()
    print("Novela de prueba creada con 3 capítulos.")


def main():
    parser = argparse.ArgumentParser(prog="api.cli")
    sub = parser.add_subparsers(dest="cmd", required=True)
    sub.add_parser("init").set_defaults(fn=lambda _: (init_db(), print("Base de datos lista.")))
    sub.add_parser("pair").set_defaults(fn=cmd_pair)
    sub.add_parser("devices").set_defaults(fn=cmd_devices)
    sub.add_parser("seed").set_defaults(fn=cmd_seed)
    rev = sub.add_parser("revoke")
    rev.add_argument("id", type=int)
    rev.set_defaults(fn=cmd_revoke)
    args = parser.parse_args()
    init_db()
    args.fn(args)


if __name__ == "__main__":
    main()
