"""Cada sesión de pruebas usa una carpeta de datos temporal y nunca sale a Internet."""
import os
import sys
import tempfile
from pathlib import Path

import pytest

os.environ["PL_DATA_DIR"] = tempfile.mkdtemp(prefix="portal-test-")
os.environ["PL_EMBED_AUTO"] = "0"
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from api import music_enrich  # noqa: E402

music_enrich.start_background = lambda *a, **k: None  # sin consultas a iTunes


@pytest.fixture(scope="session")
def client():
    from fastapi.testclient import TestClient

    from api.main import app

    with TestClient(app) as c:
        yield c


@pytest.fixture(scope="session")
def auth(client):
    """Cabecera de un dispositivo recién vinculado."""
    from api import pairing
    from api.db import connect

    conn = connect()
    code = pairing.create_code(conn)
    conn.commit()
    r = client.post("/auth/pair", json={"code": code, "device_name": "pytest"})
    assert r.status_code == 200, r.text
    return {"Authorization": f"Bearer {r.json()['token']}"}
