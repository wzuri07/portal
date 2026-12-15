"""Limpieza de nombres de canciones (api/music_enrich.py), sin red."""
import pytest

from api.music_enrich import _tipo_album, limpiar_canal, parecido, principal, separar


@pytest.mark.parametrize(
    "titulo, canal, artista, cancion",
    [
        ("Laguna Azul - Marea alta (Official Music Video)", "Laguna Azul Official", "Laguna Azul", "Marea alta"),
        ("Marea alta | Laguna Azul", "Laguna Azul", "Laguna Azul", "Marea alta"),
        ("【Coral】Luz de neón", "Coral", "Coral", "Luz de neón"),
        ("Los Faros「Horizonte」MV", "Los Faros", "Los Faros", "Horizonte"),
        ('Lima Lima "Arena" (Lyric Video)', "Lima Lima", "Lima Lima", "Arena"),
    ],
)
def test_separa_artista_y_cancion(titulo, canal, artista, cancion):
    r = separar(titulo, canal)
    assert (r["artista"], r["cancion"]) == (artista, cancion)


def test_sin_artista_no_inventa():
    r = separar("Faro", "Laguna Azul")
    assert r["artista"] is None and r["cancion"] == "Faro"


def test_quita_ruido_del_titulo():
    assert separar("Arena (feat. Coral) [Official Audio]", "x")["limpio"] == "Arena (feat. Coral)"


@pytest.mark.parametrize(
    "canal, limpio",
    [
        ("Laguna Azul Official", "Laguna Azul"),
        ("Los Faros Official YouTube Channel", "Los Faros"),
        ("CoralMusic", "Coral"),
    ],
)
def test_limpia_nombre_de_canal(canal, limpio):
    assert limpiar_canal(canal) == limpio


def test_artista_principal():
    assert principal("Los Faros feat. Coral") == "Los Faros"
    assert principal("Coral & Lima Lima") == "Coral"


def test_tipo_de_album():
    assert _tipo_album("Horizonte - EP", 2) == ("Horizonte", "ep")
    assert _tipo_album("Arena - Single", 1) == ("Arena", "single")
    assert _tipo_album("Mareas", 10) == ("Mareas", "album")


def test_parecido():
    assert parecido("Laguna Azul", "laguna azul") == 1.0
    assert parecido("Coral", "Lima") < 0.5
