import os
import sqlite3
from pathlib import Path

DATA_DIR = Path(os.environ.get("PL_DATA_DIR", Path.home() / "private-library" / "data"))
DB_PATH = DATA_DIR / "library.db"
LIB_DIR = DATA_DIR / "library"

SCHEMA = """
CREATE TABLE IF NOT EXISTS devices (
    id INTEGER PRIMARY KEY,
    name TEXT NOT NULL,
    token_hash TEXT UNIQUE NOT NULL,
    created_at TEXT NOT NULL DEFAULT (datetime('now')),
    last_seen TEXT,
    revoked_at TEXT
);
CREATE TABLE IF NOT EXISTS pairing_codes (
    id INTEGER PRIMARY KEY,
    code_hash TEXT UNIQUE NOT NULL,
    expires_at TEXT NOT NULL,
    used_at TEXT
);
CREATE TABLE IF NOT EXISTS sources (
    id INTEGER PRIMARY KEY,
    name TEXT UNIQUE NOT NULL,
    base_url TEXT
);
CREATE TABLE IF NOT EXISTS novels (
    id INTEGER PRIMARY KEY,
    title TEXT NOT NULL,
    author TEXT,
    cover_path TEXT,
    description TEXT,
    source_id INTEGER REFERENCES sources(id),
    original_url TEXT,
    categories TEXT,
    tags TEXT,
    added_at TEXT NOT NULL DEFAULT (datetime('now'))
);
CREATE TABLE IF NOT EXISTS chapters (
    id INTEGER PRIMARY KEY,
    novel_id INTEGER NOT NULL REFERENCES novels(id) ON DELETE CASCADE,
    number INTEGER NOT NULL,
    title TEXT,
    file TEXT,
    status TEXT NOT NULL DEFAULT 'pending'
        CHECK (status IN ('pending', 'downloaded', 'error')),
    UNIQUE (novel_id, number)
);
CREATE INDEX IF NOT EXISTS idx_chapters_novel ON chapters(novel_id, number);
CREATE TABLE IF NOT EXISTS downloads (
    id INTEGER PRIMARY KEY,
    novel_id INTEGER REFERENCES novels(id) ON DELETE CASCADE,
    status TEXT NOT NULL DEFAULT 'queued',
    total INTEGER NOT NULL DEFAULT 0,
    done INTEGER NOT NULL DEFAULT 0,
    error TEXT,
    created_at TEXT NOT NULL DEFAULT (datetime('now')),
    updated_at TEXT NOT NULL DEFAULT (datetime('now'))
);
CREATE TABLE IF NOT EXISTS reading_progress (
    novel_id INTEGER PRIMARY KEY REFERENCES novels(id) ON DELETE CASCADE,
    chapter_id INTEGER NOT NULL REFERENCES chapters(id) ON DELETE CASCADE,
    position REAL NOT NULL DEFAULT 0,
    updated_at TEXT NOT NULL DEFAULT (datetime('now'))
);
CREATE TABLE IF NOT EXISTS conversations (
    id INTEGER PRIMARY KEY,
    device_id INTEGER REFERENCES devices(id) ON DELETE SET NULL,
    created_at TEXT NOT NULL DEFAULT (datetime('now'))
);
CREATE TABLE IF NOT EXISTS messages (
    id INTEGER PRIMARY KEY,
    conversation_id INTEGER NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
    role TEXT NOT NULL CHECK (role IN ('user', 'assistant')),
    content TEXT NOT NULL,
    tool TEXT,
    created_at TEXT NOT NULL DEFAULT (datetime('now'))
);
CREATE TABLE IF NOT EXISTS chunks (
    id INTEGER PRIMARY KEY,
    chapter_id INTEGER NOT NULL REFERENCES chapters(id) ON DELETE CASCADE,
    idx INTEGER NOT NULL,
    text TEXT NOT NULL,
    UNIQUE (chapter_id, idx)
);
CREATE VIRTUAL TABLE IF NOT EXISTS chunks_fts USING fts5(
    text, content='chunks', content_rowid='id',
    tokenize='porter unicode61 remove_diacritics 2'
);
CREATE TRIGGER IF NOT EXISTS chunks_ai AFTER INSERT ON chunks BEGIN
    INSERT INTO chunks_fts(rowid, text) VALUES (new.id, new.text);
END;
CREATE TRIGGER IF NOT EXISTS chunks_ad AFTER DELETE ON chunks BEGIN
    INSERT INTO chunks_fts(chunks_fts, rowid, text) VALUES ('delete', old.id, old.text);
END;
CREATE TABLE IF NOT EXISTS chunk_vectors (
    chunk_id INTEGER PRIMARY KEY REFERENCES chunks(id) ON DELETE CASCADE,
    model TEXT NOT NULL,
    vec BLOB NOT NULL
);
CREATE TABLE IF NOT EXISTS novel_vectors (
    novel_id INTEGER PRIMARY KEY REFERENCES novels(id) ON DELETE CASCADE,
    model TEXT NOT NULL,
    vec BLOB NOT NULL
);
CREATE TABLE IF NOT EXISTS audit_log (
    id INTEGER PRIMARY KEY,
    ts TEXT NOT NULL DEFAULT (datetime('now')),
    device_id INTEGER,
    action TEXT NOT NULL,
    detail TEXT
);

CREATE VIRTUAL TABLE IF NOT EXISTS novels_fts USING fts5(
    title, author, description, content='novels', content_rowid='id'
);
CREATE TRIGGER IF NOT EXISTS novels_ai AFTER INSERT ON novels BEGIN
    INSERT INTO novels_fts(rowid, title, author, description)
    VALUES (new.id, new.title, new.author, new.description);
END;
CREATE TRIGGER IF NOT EXISTS novels_ad AFTER DELETE ON novels BEGIN
    INSERT INTO novels_fts(novels_fts, rowid, title, author, description)
    VALUES ('delete', old.id, old.title, old.author, old.description);
END;
CREATE TRIGGER IF NOT EXISTS novels_au AFTER UPDATE ON novels BEGIN
    INSERT INTO novels_fts(novels_fts, rowid, title, author, description)
    VALUES ('delete', old.id, old.title, old.author, old.description);
    INSERT INTO novels_fts(rowid, title, author, description)
    VALUES (new.id, new.title, new.author, new.description);
END;
"""


def connect() -> sqlite3.Connection:
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(DB_PATH, timeout=10, check_same_thread=False)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA journal_mode=WAL")
    conn.execute("PRAGMA foreign_keys=ON")
    return conn


def init_db() -> None:
    conn = connect()
    try:
        conn.executescript(SCHEMA)
        conn.commit()
        cols = {r[1] for r in conn.execute("PRAGMA table_info(novels)")}
        if "description_original" not in cols:
            conn.execute("ALTER TABLE novels ADD COLUMN description_original TEXT")
            conn.commit()
        ccols = {r[1] for r in conn.execute("PRAGMA table_info(chapters)")}
        for name, typ in (("clean_file", "TEXT"), ("clean_quality", "REAL")):
            if name not in ccols:
                conn.execute(f"ALTER TABLE chapters ADD COLUMN {name} {typ}")
        conn.commit()
    finally:
        conn.close()
