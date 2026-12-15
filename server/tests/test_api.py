"""La API de punta a punta con TestClient: vincular, permisos, novelas y playlists."""


def test_health_es_publico(client):
    assert client.get("/health").json()["status"] == "ok"


def test_sin_token_no_entra(client):
    assert client.get("/library").status_code == 401
    assert client.get("/library", headers={"Authorization": "Bearer falso"}).status_code == 401


def test_codigo_falso_no_vincula(client):
    r = client.post("/auth/pair", json={"code": "000000", "device_name": "x"})
    assert r.status_code in (403, 429)


def test_codigo_sirve_una_sola_vez(client):
    from api import pairing
    from api.db import connect

    conn = connect()
    code = pairing.create_code(conn)
    conn.commit()
    assert client.post("/auth/pair", json={"code": code, "device_name": "a"}).status_code == 200
    assert client.post("/auth/pair", json={"code": code, "device_name": "b"}).status_code in (403, 429)


def test_subir_y_leer_novela(client, auth):
    txt = "Capítulo 1\nHabía una vez.\n\nCapítulo 2\nFin.\n".encode()
    r = client.post("/uploads?title=Prueba", headers={**auth, "x-filename": "prueba.txt"}, content=txt)
    assert r.status_code == 200, r.text
    nid = r.json()["novel_id"]
    caps = client.get(f"/books/{nid}/chapters", headers=auth).json()
    assert [c["number"] for c in caps] == [1, 2]
    cap = client.get(f"/chapters/{caps[0]['id']}", headers=auth).json()
    assert "Había una vez" in cap["text"]


def test_formato_no_admitido(client, auth):
    r = client.post("/uploads", headers={**auth, "x-filename": "virus.exe"}, content=b"x")
    assert r.status_code == 400


def test_playlists(client, auth):
    lists = client.get("/media/playlists", headers=auth).json()
    liked = next(p for p in lists if p["id"] == "liked")
    assert liked["system"] and liked["name"] == "Tus me gusta"
    r = client.post("/media/playlists", headers=auth, json={"name": "Para estudiar", "tracks": []})
    assert r.status_code == 200
    pid = r.json()["id"]
    r = client.patch(f"/media/playlists/{pid}", headers=auth, json={"name": "Para leer"})
    assert r.json()["name"] == "Para leer"
    assert client.delete("/media/playlists/liked", headers=auth).status_code == 400
    assert client.delete(f"/media/playlists/{pid}", headers=auth).status_code == 200
