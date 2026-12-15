import argparse
import heapq
import json
import logging
import os
import sys
import threading
import time
import urllib.error
import urllib.request
from array import array
from operator import mul

from .ai import llm
from .db import connect, init_db

log = logging.getLogger("embed")

MODEL = os.environ.get("PL_EMBED_MODEL", "qwen3-embedding:0.6b")
MIN_SCORE = float(os.environ.get("PL_SEM_MIN", "0.0"))
TASK = "Given a question about a novel, retrieve passages from the novel that match it"
MAX_CHARS = 2500

_lock = threading.Lock()
_running = False

_PENDING_CHUNKS = (
    "FROM chunks c WHERE NOT EXISTS "
    "(SELECT 1 FROM chunk_vectors v WHERE v.chunk_id = c.id AND v.model = ?)"
)
_PENDING_NOVELS = (
    "FROM novels n WHERE COALESCE(n.description, '') <> '' AND NOT EXISTS "
    "(SELECT 1 FROM novel_vectors v WHERE v.novel_id = n.id AND v.model = ?)"
)


def _call(texts: list[str]) -> list[list[float]]:
    body = json.dumps({"model": MODEL, "input": texts, "keep_alive": "10m"}).encode()
    req = urllib.request.Request(
        f"{llm.OLLAMA_URL}/api/embed", body, {"Content-Type": "application/json"}
    )
    try:
        with urllib.request.urlopen(req, timeout=600) as resp:
            data = json.load(resp)
    except (urllib.error.URLError, TimeoutError, OSError) as exc:
        raise llm.AIUnavailable(str(exc)) from exc
    vectors = data.get("embeddings") or []
    if len(vectors) != len(texts):
        raise llm.AIUnavailable("Respuesta de embeddings incompleta")
    return vectors


def embed_documents(texts: list[str]) -> list[list[float]]:
    return _call([t[:MAX_CHARS] for t in texts])


def embed_query(query: str) -> list[float]:
    q = query.strip()[:500]
    if "qwen3-embedding" in MODEL:
        q = f"Instruct: {TASK}\nQuery:{q}"
    return _call([q])[0]


def _pack(vec) -> bytes:
    return array("f", vec).tobytes()


def _unpack(blob: bytes) -> array:
    a = array("f")
    a.frombytes(blob)
    return a


def pending_counts(db) -> tuple[int, int]:
    chunks = db.execute(f"SELECT COUNT(*) {_PENDING_CHUNKS}", (MODEL,)).fetchone()[0]
    novels = db.execute(f"SELECT COUNT(*) {_PENDING_NOVELS}", (MODEL,)).fetchone()[0]
    return chunks, novels


def embed_pending(db, batch: int = 4, pause: float = 0.0, progress: bool = False) -> int:
    rows = db.execute(
        f"SELECT n.id, n.title, n.description {_PENDING_NOVELS}", (MODEL,)
    ).fetchall()
    for i in range(0, len(rows), batch):
        part = rows[i : i + batch]
        vecs = embed_documents([f"{r['title']}. {r['description']}" for r in part])
        for r, v in zip(part, vecs):
            db.execute(
                "INSERT OR REPLACE INTO novel_vectors(novel_id, model, vec) VALUES (?, ?, ?)",
                (r["id"], MODEL, _pack(v)),
            )
        db.commit()

    total = db.execute(f"SELECT COUNT(*) {_PENDING_CHUNKS}", (MODEL,)).fetchone()[0]
    done, start = 0, time.time()
    while True:
        part = db.execute(
            f"SELECT c.id, c.text {_PENDING_CHUNKS} ORDER BY c.id LIMIT ?", (MODEL, batch)
        ).fetchall()
        if not part:
            break
        vecs = embed_documents([r["text"] for r in part])
        for r, v in zip(part, vecs):
            db.execute(
                "INSERT OR REPLACE INTO chunk_vectors(chunk_id, model, vec) VALUES (?, ?, ?)",
                (r["id"], MODEL, _pack(v)),
            )
        db.commit()
        done += len(part)
        if progress:
            rate = (time.time() - start) / done
            print(f"  {done}/{total} fragmentos, quedan ~{(total - done) * rate / 60:.0f} min", flush=True)
        if pause:
            time.sleep(pause)
    return done


def kick() -> None:
    """Indexa en segundo plano los fragmentos pendientes (un solo hilo a la vez)."""
    if os.environ.get("PL_EMBED_AUTO", "1") == "0":
        return
    global _running
    with _lock:
        if _running:
            return
        _running = True

    def run() -> None:
        global _running
        conn = connect()
        try:
            embed_pending(conn, pause=0.5)
        except llm.AIUnavailable as exc:
            log.warning("Embeddings no disponibles: %s", exc)
        except Exception:
            log.exception("Falló el indexado semántico")
        finally:
            conn.close()
            with _lock:
                _running = False

    threading.Thread(target=run, daemon=True, name="embed").start()


def _top(db, table: str, key: str, qvec: array, k: int) -> list[tuple[float, int]]:
    cur = db.execute(f"SELECT {key} AS id, vec FROM {table} WHERE model = ?", (MODEL,))

    def scored():
        for row in cur:
            v = _unpack(row["vec"])
            if len(v) == len(qvec):
                yield sum(map(mul, qvec, v)), row["id"]

    return [(s, i) for s, i in heapq.nlargest(k, scored()) if s >= MIN_SCORE]


def search_all(db, query: str, passages: int = 5, novels: int = 3) -> dict:
    qvec = array("f", embed_query(query))
    result = {"consulta": query.strip()[:200], "novelas": [], "pasajes": []}

    top_novels = _top(db, "novel_vectors", "novel_id", qvec, novels)
    if top_novels:
        marks = ",".join("?" * len(top_novels))
        rows = db.execute(
            f"SELECT id, title FROM novels WHERE id IN ({marks})", [i for _, i in top_novels]
        ).fetchall()
        titles = {r["id"]: r["title"] for r in rows}
        result["novelas"] = [
            {"novel_id": i, "titulo": titles[i], "puntuacion": round(s, 3)}
            for s, i in top_novels
            if i in titles
        ]

    top_chunks = _top(db, "chunk_vectors", "chunk_id", qvec, passages * 6)
    if top_chunks:
        marks = ",".join("?" * len(top_chunks))
        rows = db.execute(
            "SELECT c.id, c.chapter_id, c.text, ch.number, ch.title, ch.novel_id, n.title AS novel "
            "FROM chunks c JOIN chapters ch ON ch.id = c.chapter_id "
            "JOIN novels n ON n.id = ch.novel_id "
            f"WHERE c.id IN ({marks})",
            [i for _, i in top_chunks],
        ).fetchall()
        by_id = {r["id"]: r for r in rows}
        seen = set()
        for score, chunk_id in top_chunks:
            r = by_id.get(chunk_id)
            if r is None or r["chapter_id"] in seen:
                continue
            seen.add(r["chapter_id"])
            text = " ".join(r["text"].split())
            result["pasajes"].append(
                {
                    "novela": r["novel"],
                    "novel_id": r["novel_id"],
                    "chapter_id": r["chapter_id"],
                    "capitulo": r["number"],
                    "titulo": r["title"],
                    "fragmento": text[:260] + ("..." if len(text) > 260 else ""),
                    "puntuacion": round(score, 3),
                }
            )
            if len(result["pasajes"]) >= passages:
                break
    return result


def main() -> None:
    ap = argparse.ArgumentParser(prog="api.embed")
    sub = ap.add_subparsers(dest="cmd", required=True)
    ix = sub.add_parser("index")
    ix.add_argument("--batch", type=int, default=4)
    ix.add_argument("--pause", type=float, default=0.5)
    sub.add_parser("stats")
    sp = sub.add_parser("search")
    sp.add_argument("query")
    args = ap.parse_args()

    init_db()
    db = connect()
    if args.cmd == "index":
        chunks, novels = pending_counts(db)
        print(f"Pendientes: {chunks} fragmentos y {novels} novelas (modelo {MODEL}).")
        try:
            embed_pending(db, batch=args.batch, pause=args.pause, progress=True)
        except llm.AIUnavailable as exc:
            sys.exit(f"Ollama no está disponible: {exc}")
        print("Indexado completo.")
    elif args.cmd == "stats":
        chunks, novels = pending_counts(db)
        total = db.execute("SELECT COUNT(*) FROM chunks").fetchone()[0]
        print(f"Fragmentos: {total} (sin vector: {chunks}) | novelas sin vector: {novels} | modelo {MODEL}")
    else:
        res = search_all(db, args.query)
        print("Novelas:")
        for n in res["novelas"]:
            print(f"  {n['puntuacion']:.3f}  {n['titulo']}")
        print("Pasajes:")
        for p in res["pasajes"]:
            print(f"  {p['puntuacion']:.3f}  {p['novela']} cap. {p['capitulo']} ({p['titulo']}): {p['fragmento'][:120]}")


if __name__ == "__main__":
    main()
