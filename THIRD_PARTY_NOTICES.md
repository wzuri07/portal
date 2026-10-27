# Third-party notices

Portal is original code released under the MIT License (see `LICENSE`).
It bundles or depends on the following third-party work:

| Component | License | Notes |
|---|---|---|
| [Flutter](https://flutter.dev) and the Dart SDK | BSD-3-Clause | Framework |
| [Inter](https://github.com/rsms/inter) typeface | SIL OFL 1.1 | Bundled in `assets/fonts/` — license in `assets/fonts/OFL.txt` |
| [Lucide icons](https://lucide.dev) (`lucide_icons_flutter`) | ISC | Icon set |
| Material icons | Apache-2.0 | Bundled with Flutter |
| `just_audio`, `just_audio_background`, `audio_service` | MIT | Music playback |
| `media_kit` (libmpv) | MIT (wrapper) / LGPL (libmpv) | Video playback, dynamically linked |
| `provider`, `http`, `path_provider`, `file_picker`, `flutter_secure_storage` and other pub.dev packages | MIT / BSD | See `pubspec.yaml` |

The full license texts of every Dart/Flutter package are shown inside the app
(Ajustes → Acerca de → Licencias) through Flutter's `LicensePage`, and can be
listed with `flutter pub deps`.

All images in `assets/` are original artwork made for this project. The launcher
icon is original artwork built on the Lucide `door-open` glyph (ISC license). No third-party logos, trademarks, characters or copyrighted media are
included. Content shown in the app (books, music, videos, cover art) comes
exclusively from the user's own server.
