<p align="center"><img src="docs/icon.png" width="96" alt="Portal icon"></p>

<h1 align="center">Portal</h1>
<p align="center"><b>Tu biblioteca privada, en tu propio servidor.</b><br>
<i>Your private library — books, music and video — on a server you own.</i></p>

<p align="center">
  <img alt="Flutter" src="https://img.shields.io/badge/Flutter-3.47-02569B?logo=flutter&logoColor=white">
  <img alt="Platforms" src="https://img.shields.io/badge/platform-Android%20%7C%20iOS%20%7C%20Web-informational">
  <img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-green">
  <a href="https://github.com/wzuri07/portal/actions/workflows/ci.yml"><img alt="CI" src="https://github.com/wzuri07/portal/actions/workflows/ci.yml/badge.svg"></a>
  <a href="https://github.com/wzuri07/portal/releases/latest"><img alt="Latest APK" src="https://img.shields.io/github/v/release/wzuri07/portal?label=APK"></a>
</p>

<p align="center"><b><a href="https://wzuri07.github.io/portal/">▶ Live demo</a></b></p>

<p align="center">
  <img src="docs/screenshots/home.jpg" width="200" alt="Home screen">
  <img src="docs/screenshots/library.jpg" width="200" alt="Library">
  <img src="docs/screenshots/music.jpg" width="200" alt="Music">
  <img src="docs/screenshots/videos.jpg" width="200" alt="Videos">
</p>

---

Portal is a Flutter app (Android, iOS-ready) that connects to a **self-hosted
server** on your home network or VPN. Nothing goes to the cloud: your books,
music and videos stay on your machine and the app streams or downloads them.

## Empezar / Quick start

**1. Servidor / Server** — en cualquier PC o laptop con Docker:

```bash
git clone https://github.com/wzuri07/portal.git
cd portal/server
docker compose up -d --build
docker compose exec portal portal-cli pair   # código de 6 dígitos
```

**2. App** — descarga `Portal-vX.Y.Z.apk` de
[Releases](https://github.com/wzuri07/portal/releases/latest), instálalo y
escribe la dirección del servidor (`http://<ip>:8000`) y el código.

**3. Web** — abre `http://<ip>:8000/web/` en el navegador.

Guía completa del servidor (carpetas, acceso desde fuera de casa, sin Docker):
[`server/README.md`](server/README.md).

### Contenido del repositorio / Repository layout

| Carpeta | Qué es |
|---|---|
| `lib/`, `android/`, `ios/` | La app Flutter |
| `server/` | El servidor (FastAPI + SQLite) y la web, con Docker |
| `docs/` | La demo web de GitHub Pages |
| `.github/workflows/` | Pruebas y compilación automáticas |

## Pruébala sin instalar nada / Try it in your browser

**▶ [Abrir la demo web](https://wzuri07.github.io/portal/)** — no pairing, no server needed.

La demo es la versión web de Portal con datos de ejemplo: clásicos de dominio
público en la biblioteca, música y videos generados para la demo, playlists,
lector, buscador y ajustes. Los cambios que hagas solo viven en tu navegador.

*The demo is Portal's web version running with sample data (public-domain
books, original generated music and video). Nothing you do leaves your browser.*

## Arquitectura / Architecture

```mermaid
flowchart LR
  subgraph Teléfono
    APP["App Portal<br/>(Flutter)"]
    OFF[("Copia sin conexión<br/>libros y canciones")]
  end
  WEB["Navegador<br/>/web/"]
  subgraph Servidor["Tu servidor (Docker)"]
    API["API FastAPI<br/>token por dispositivo"]
    DB[("SQLite")]
    FILES[("data/<br/>library · media")]
    SCAN["Escáner de media<br/>+ datos de canciones"]
  end
  APP -- "HTTP(S) por LAN o VPN" --> API
  WEB --> API
  APP <--> OFF
  API --> DB
  API --> FILES
  SCAN --> FILES
  SCAN -. "iTunes Search" .-> NET(("Internet"))
```

- **Vincular:** el servidor genera un código de 6 dígitos (5 min, un solo uso); la app lo cambia por un token propio que se puede revocar.
- **Libros:** el servidor guarda los capítulos en texto; la app los lee en línea o los descarga para leer sin conexión.
- **Música y videos:** se transmiten tal cual desde `data/media` (con saltos de posición); el escáner los detecta solo.
- Diagrama detallado del código: [GitDiagram](https://gitdiagram.com/wzuri07/portal).

## Features

**Libros / Books**
- Library with covers, shelves (reading / pending / finished / abandoned), series
- Immersive reader: themes, fonts, sizes, volume-key paging, text-to-speech
- Offline reading: download chapters to the phone
- Bookmarks, per-book glossary, reading statistics and yearly summary
- Upload your own books from the phone

**Música / Music**
- Songs, albums and artists, with search, filter and an A–Z index
- Playlists and *Me gusta* (likes), synced with the server
- Full player: seek bar, shuffle, repeat (off / list / one), queue, background
  playback with lock-screen controls
- Download songs for offline listening

**Videos**
- Movies and series with seasons, resume where you left off
- Hardware-accelerated player with subtitles and audio tracks

**More**
- Lock screen with section picker (Books / Videos / Music)
- Glass-style dark theme whose accent color follows your background photo
- Read-only server file browser and server status (CPU, memory, disk)

## Build

Requirements: Flutter 3.47 (the version CI uses), Android SDK; Xcode for iOS.

```bash
flutter pub get
flutter test
flutter run                       # debug on a device/emulator
flutter build apk --release       # Android APK
flutter build appbundle --release # Android App Bundle (Google Play)
flutter build ipa --release       # iOS (on macOS)
```

### Release signing (Android)

Create `android/key.properties` (it is git-ignored):

```properties
storeFile=/absolute/path/to/upload-keystore.jks
storePassword=…
keyAlias=upload
keyPassword=…
```

Without it, release builds are signed with the debug key (testing only).

## Automatización / CI and releases

- **Cada push a `main`** ([`ci.yml`](.github/workflows/ci.yml)): `flutter analyze`,
  `flutter test`, compila el APK (queda como *artifact* 14 días), y prueba el
  servidor con Python y con Docker.
- **Cada etiqueta `v*`** ([`release.yml`](.github/workflows/release.yml)): crea
  una *Release* con `Portal-vX.Y.Z.apk` + `SHA256SUMS.txt` y publica la imagen
  `ghcr.io/wzuri07/portal-server`.

```bash
# sube la versión en pubspec.yaml y luego:
git tag v1.0.1 && git push origin v1.0.1
```

Para que las releases salgan firmadas con tu clave (y se puedan instalar unas
encima de otras), guarda estos secretos en *Settings → Secrets and variables →
Actions*: `ANDROID_KEYSTORE_BASE64` (el `.jks` en base64),
`ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS` y `ANDROID_KEY_PASSWORD`.

### Optional build flags

| Flag | Default | Meaning |
|---|---|---|
| `--dart-define=SELF_UPDATE=true` | off | Let the app download new APKs from your server (publish them with `POST /app/publish`). Also add `REQUEST_INSTALL_PACKAGES` to `AndroidManifest.xml` (see the comment there). **Keep it off for store builds** (Google Play and the App Store don't allow self-updating apps). |
| `--dart-define=DEFAULT_HOST=192.168.1.20` | empty | Server address pre-filled on the pairing screen. |
| `--dart-define=DEVICE_NAME="My phone"` | `Mi teléfono` | Device name pre-filled on the pairing screen. |
| `--dart-define=APP_ID=…` + `appId=…` in `android/gradle.properties` | `io.github.wzuri07.portal` | Build under another application id. |

### Tu propia versión / Your own build

Para añadir pantallas sin tocar el código común, reemplaza
`lib/extensions/register.dart` en tu copia y registra pestañas
(`Extensions.tabs`) o entradas de Ajustes (`Extensions.settings`), definidas
en `lib/edition.dart`. La versión pública no registra nada.

*To add screens without forking the shared code, replace
`lib/extensions/register.dart` in your copy and register extra tabs or
settings entries (see `lib/edition.dart`).*

## Store checklist

- Application id / bundle id: `io.github.wzuri07.portal` — change it if you publish under another account.
- Privacy policy: [`PRIVACY.md`](PRIVACY.md) (host it at a public URL for the store listing).
- Reviewers need a reachable demo server and a pairing code.
- Cleartext HTTP is allowed because self-hosted servers often use `http://` on a LAN/VPN. Prefer HTTPS when you can.

## License

MIT — see [`LICENSE`](LICENSE). Third-party components: [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).
