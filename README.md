<p align="center"><img src="docs/icon.png" width="96" alt="Portal icon"></p>

<h1 align="center">Portal</h1>
<p align="center"><b>Tu biblioteca privada, en tu propio servidor.</b><br>
<i>Your private library — books, music and video — on a server you own.</i></p>

<p align="center">
  <img alt="Flutter" src="https://img.shields.io/badge/Flutter-3.38-02569B?logo=flutter&logoColor=white">
  <img alt="Platforms" src="https://img.shields.io/badge/platform-Android%20%7C%20iOS%20%7C%20Web-informational">
  <img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-green">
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

> The server is a separate project and is **not included** in this repository.
> Portal talks to it over a small HTTP/JSON API (`/library`, `/books`,
> `/media`, `/profile`, …) using a token obtained with a one-time pairing code.

## Pruébala sin instalar nada / Try it in your browser

**▶ [Abrir la demo web](https://wzuri07.github.io/portal/)** — no pairing, no server needed.

La demo es la versión web de Portal con datos de ejemplo: clásicos de dominio
público en la biblioteca, música y videos generados para la demo, playlists,
lector, buscador y ajustes. Los cambios que hagas solo viven en tu navegador.

*The demo is Portal's web version running with sample data (public-domain
books, original generated music and video). Nothing you do leaves your browser.*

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

Requirements: Flutter 3.38+ (Dart 3.10+), Android SDK; Xcode for iOS.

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

### Optional build flags

| Flag | Default | Meaning |
|---|---|---|
| `--dart-define=SELF_UPDATE=true` | off | Let the app download new APKs from your server. **Keep it off for store builds** (Google Play and the App Store don't allow self-updating apps). |

## Store checklist

- Application id / bundle id: `io.github.wzuri07.portal` — change it if you publish under another account.
- Privacy policy: [`PRIVACY.md`](PRIVACY.md) (host it at a public URL for the store listing).
- Reviewers need a reachable demo server and a pairing code.
- Cleartext HTTP is allowed because self-hosted servers often use `http://` on a LAN/VPN. Prefer HTTPS when you can.

## License

MIT — see [`LICENSE`](LICENSE). Third-party components: [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).
