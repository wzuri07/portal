# Portal — servidor

El servidor de Portal: guarda tus libros, música y videos y los entrega a la
app y a la web. Es una API pequeña en **FastAPI + SQLite**, sin base de datos
externa ni servicios en la nube.

*Portal's server: a small FastAPI + SQLite API that stores your books, music
and videos and serves them to the app and the web page. English summary at the end.*

## Arrancarlo con Docker (recomendado)

```bash
git clone https://github.com/wzuri07/portal.git
cd portal/server
docker compose up -d --build
```

Abre `http://<ip-del-servidor>:8000/web/` en el navegador.

También puedes usar la imagen ya compilada, sin clonar nada:

```bash
docker run -d --name portal -p 8000:8000 -v "$PWD/data:/data" ghcr.io/wzuri07/portal-server:latest
```

## Vincular un teléfono o navegador

Cada dispositivo necesita un código de 6 dígitos (dura 5 minutos y sirve una vez):

```bash
docker compose exec portal python -m api.cli pair
```

En la app Portal escribe la dirección del servidor (`http://<ip>:8000`) y el código.

Otros comandos:

```bash
docker compose exec portal python -m api.cli devices      # dispositivos vinculados
docker compose exec portal python -m api.cli revoke ID    # quitarle el acceso a uno
```

## Dónde van tus archivos

Todo vive en la carpeta `data/` (junto a `docker-compose.yml`):

| Carpeta | Qué guarda |
|---|---|
| `data/media/` | Música y videos. Copia aquí tus archivos; aparecen solos en unos minutos. |
| `data/library/` | Las novelas que subes desde la app o la web (TXT, EPUB, DOCX). |
| `data/library.db` | La base de datos. |
| `data/backups/` | Copias de seguridad (Ajustes → Crear copia). |
| `data/secrets/` | Claves internas del servidor. No la compartas. |

Para que la música y las series se ordenen bien:

```
data/media/
├── musica/Artista/Álbum/01 - Canción.mp3
├── videos/series/Nombre de la serie/Temporada 1/Serie S01E01.mp4
└── videos/Película.mp4
```

Los archivos de audio en cualquier otra carpeta también cuentan como música:
el servidor lee título, artista y álbum de sus etiquetas y, en segundo plano,
completa los datos que falten con el catálogo público de iTunes.

## Acceso desde fuera de casa

El servidor no trae HTTPS ni está pensado para abrirse directo a Internet.
La forma más sencilla y segura es una VPN como [Tailscale](https://tailscale.com):
instálala en el servidor y en el teléfono, y usa la IP que te da Tailscale.
Si prefieres HTTPS, pon delante un proxy (Caddy, `tailscale serve`, nginx).

## Sin Docker

Requiere Python 3.11 o superior.

```bash
cd server
python -m venv .venv && . .venv/bin/activate
pip install -r requirements.txt
export PL_DATA_DIR="$PWD/data"
uvicorn api.main:app --host 0.0.0.0 --port 8000
python -m api.cli pair        # en otra terminal, con el mismo PL_DATA_DIR
```

## Opcional

Copia `.env.example` como `.env` para activar:

- **Telegram**: la web puede mandarte el código de emparejamiento a tu chat.
- **Búsqueda por significado**: con un [Ollama](https://ollama.com) propio.

## Comprobar que funciona

```bash
bash scripts/smoke_test.sh                        # arranca un servidor temporal
bash scripts/smoke_test.sh http://localhost:8000  # prueba el de Docker
```

## Seguridad

- Todas las rutas piden un token de dispositivo, salvo `/health` y el emparejamiento.
- Los intentos fallidos de emparejar se limitan (5 por minuto).
- Los tokens se guardan solo como hash; puedes revocar cualquier dispositivo.

---

## English

```bash
cd server && docker compose up -d --build
docker compose exec portal python -m api.cli pair   # 6-digit pairing code
```

Put music and videos in `data/media/`, upload books from the app or the web
(`http://<server>:8000/web/`). For remote access use a VPN such as Tailscale
or put a TLS reverse proxy in front; don't expose port 8000 directly to the Internet.

## Conexiones salientes / Outgoing connections

El servidor solo sale a Internet para:

- **iTunes Search API** (`itunes.apple.com`): completar título, artista y portada de canciones, cada 10 min y solo para canciones nuevas.
- **Google Books y Open Library**: solo cuando buscas una portada para una novela.
- **Telegram** (`api.telegram.org`): solo si lo configuras en `.env`.
- **Ollama, NVIDIA o Anthropic**: solo si configuras esas funciones opcionales de IA.
