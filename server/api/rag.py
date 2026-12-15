import argparse
import logging
import re

from .db import LIB_DIR, connect, init_db

log = logging.getLogger("rag")

_IMG_LINE = re.compile(r"\[\[img:\d+\]\]")
TARGET_WORDS = 180
MAX_PASSAGES = 5
_WORD = re.compile(r"\w+")
STOP = {
    "a", "an", "and", "the", "of", "in", "on", "to", "is", "are", "was", "where", "who",
    "what", "de", "la", "el", "los", "las", "en", "que", "un", "una", "con", "por",
    "donde", "dónde", "quien", "quién", "capitulo", "capítulo", "aparece", "busca",
}

_SQL = """
SELECT c.chapter_id, ch.number, ch.title, ch.novel_id, n.title AS novel,
       snippet(chunks_fts, 0, '[', ']', ' ... ', 28) AS snip
FROM chunks_fts
JOIN chunks c ON c.id = chunks_fts.rowid
JOIN chapters ch ON ch.id = c.chapter_id
JOIN novels n ON n.id = ch.novel_id
WHERE chunks_fts MATCH ?
ORDER BY bm25(chunks_fts)
LIMIT ?
"""


def chunk_text(text: str) -> list[str]:
    # Las líneas [[img:ID]] son ilustraciones, no texto que buscar.
    paragraphs = [p.strip() for p in re.split(r"\n\s*\n", text) if p.strip() and not _IMG_LINE.fullmatch(p.strip())]
    if paragraphs and paragraphs[0].startswith("# "):
        paragraphs = paragraphs[1:]
    chunks: list[str] = []
    current: list[str] = []
    words = 0
    for p in paragraphs:
        current.append(p)
        words += len(p.split())
        if words >= TARGET_WORDS:
            chunks.append("\n".join(current))
            current, words = [], 0
    if current:
        chunks.append("\n".join(current))
    return chunks


def index_chapter(db, chapter_id: int) -> int:
    row = db.execute(
        "SELECT file, clean_file, status FROM chapters WHERE id = ?", (chapter_id,)
    ).fetchone()
    db.execute("DELETE FROM chunks WHERE chapter_id = ?", (chapter_id,))
    count = 0
    if row and row["status"] == "downloaded" and row["file"]:
        path = (LIB_DIR / (row["clean_file"] or row["file"])).resolve()
        if LIB_DIR.resolve() in path.parents and path.is_file():
            for i, chunk in enumerate(chunk_text(path.read_text(encoding="utf-8"))):
                db.execute(
                    "INSERT INTO chunks(chapter_id, idx, text) VALUES (?, ?, ?)",
                    (chapter_id, i, chunk),
                )
                count += 1
    db.commit()
    return count


def reindex_all(db) -> None:
    ids = [
        r["id"]
        for r in db.execute("SELECT id FROM chapters WHERE status = 'downloaded' ORDER BY id")
    ]
    total = 0
    for n, chapter_id in enumerate(ids, 1):
        total += index_chapter(db, chapter_id)
        if n % 50 == 0:
            print(f"  {n}/{len(ids)} capítulos...")
    print(f"Indexados {len(ids)} capítulos en {total} fragmentos.")


def _keywords(query: str) -> list[str]:
    words = _WORD.findall(query.lower())[:8]
    return [w for w in words if len(w) > 1 and w not in STOP] or words


def search(db, query: str, limit: int = MAX_PASSAGES) -> list[dict]:
    words = _keywords(query)
    if not words:
        return []
    rows = []
    for joiner in (" AND ", " OR "):
        match = joiner.join('"%s"' % w for w in words)
        rows = db.execute(_SQL, (match, limit * 4)).fetchall()
        if rows:
            break
    results, seen = [], set()
    for r in rows:
        if r["chapter_id"] in seen:
            continue
        seen.add(r["chapter_id"])
        results.append(
            {
                "novela": r["novel"],
                "novel_id": r["novel_id"],
                "chapter_id": r["chapter_id"],
                "capitulo": r["number"],
                "titulo": r["title"],
                "fragmento": " ".join(r["snip"].split()),
            }
        )
        if len(results) >= limit:
            break
    return results


def main() -> None:
    parser = argparse.ArgumentParser(prog="api.rag")
    sub = parser.add_subparsers(dest="cmd", required=True)
    sub.add_parser("reindex")
    s = sub.add_parser("search")
    s.add_argument("query")
    args = parser.parse_args()
    init_db()
    db = connect()
    if args.cmd == "reindex":
        reindex_all(db)
    else:
        for r in search(db, args.query):
            print(f"- {r['novela']} cap. {r['capitulo']} ({r['titulo']}): {r['fragmento']}")


if __name__ == "__main__":
    main()
