import argparse
import sqlite3
import tarfile
import time

from .db import DATA_DIR, LIB_DIR, connect, init_db

BACKUP_DIR = DATA_DIR / "backups"


def run(keep: int) -> None:
    init_db()
    BACKUP_DIR.mkdir(parents=True, exist_ok=True)
    BACKUP_DIR.chmod(0o700)
    stamp = time.strftime("%Y%m%d-%H%M%S")
    snapshot = BACKUP_DIR / f"library-{stamp}.db"

    # Copia consistente aunque la API esté escribiendo (API de backup de SQLite).
    src = connect()
    dst = sqlite3.connect(snapshot)
    try:
        src.backup(dst)
    finally:
        dst.close()
        src.close()

    archive = BACKUP_DIR / f"pl-backup-{stamp}.tar.gz"
    with tarfile.open(archive, "w:gz") as tar:
        tar.add(snapshot, arcname="library.db")
        if LIB_DIR.exists():
            tar.add(LIB_DIR, arcname="library")
    snapshot.unlink()
    archive.chmod(0o600)

    existing = sorted(BACKUP_DIR.glob("pl-backup-*.tar.gz"))
    # keep <= 0 significa "no conservar ninguna": con slicing normal, [:-0] no borra nada.
    stale = existing[:-keep] if keep > 0 else existing
    for old in stale:
        old.unlink()
    size_mb = archive.stat().st_size / 1e6
    print(f"Copia creada: {archive.name} ({size_mb:.1f} MB). Se conservan {keep}.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(prog="api.backup")
    parser.add_argument("--keep", type=int, default=7)
    run(parser.parse_args().keep)
