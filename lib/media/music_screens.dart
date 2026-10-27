import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'media_api.dart';
import 'media_common.dart';
import 'media_downloads.dart';
import 'playlists.dart';

// =====================================================================
// Reproductor
// =====================================================================

/// Orden aleatorio que respeta «Reproducir a continuación»: lo insertado
/// queda justo después de la canción que suena (no en un lugar al azar).
class _OrdenCola extends ShuffleOrder {
  final _rand = Random();
  @override
  final List<int> indices = [];

  /// Índice (en la lista) de la canción que suena; lo fija el reproductor.
  int? actual;

  @override
  void shuffle({int? initialIndex}) {
    if (indices.length <= 1) return;
    indices.shuffle(_rand);
    if (initialIndex == null) return;
    indices.remove(initialIndex);
    indices.insert(0, initialIndex);
  }

  @override
  void insert(int index, int count) {
    for (var i = 0; i < indices.length; i++) {
      if (indices[i] >= index) indices[i] += count;
    }
    var a = actual;
    if (a != null && a >= index) a += count;
    final at = a == null ? indices.length : indices.indexOf(a) + 1;
    indices.insertAll(at.clamp(0, indices.length), List.generate(count, (i) => index + i));
  }

  @override
  void removeRange(int start, int end) {
    final n = end - start;
    indices.removeWhere((i) => i >= start && i < end);
    for (var i = 0; i < indices.length; i++) {
      if (indices[i] >= end) indices[i] -= n;
    }
  }

  @override
  void clear() => indices.clear();
}

/// Reproductor de música único de la app (just_audio = ExoPlayer de Android).
/// Sigue sonando con la pantalla apagada y tiene controles en la notificación
/// y la pantalla de bloqueo (just_audio_background).
///
/// Funciona como una app de música normal: al tocar una canción de una lista
/// se carga la lista entera y sigue con la siguiente; aleatorio y repetir
/// (no / toda la lista / una) se mantienen entre listas.
class MusicPlayer {
  MusicPlayer._() {
    player.currentIndexStream.listen((i) => _orden.actual = i);
  }
  static final MusicPlayer instance = MusicPlayer._();

  final AudioPlayer player = AudioPlayer();
  final _orden = _OrdenCola();

  /// De dónde viene lo que suena («Tus canciones», un álbum, un artista).
  final ValueNotifier<String?> origen = ValueNotifier(null);

  /// Datos del servidor de la canción que suena (o null).
  Map<String, dynamic>? get current => itemOf(player.sequenceState.currentSource);

  static Map<String, dynamic>? itemOf(IndexedAudioSource? s) {
    final tag = s?.tag;
    if (tag is! MediaItem) return null;
    return tag.extras?['item'] as Map<String, dynamic>?;
  }

  bool get hasNext => player.hasNext || (player.loopMode == LoopMode.all && player.sequence.isNotEmpty);

  Future<AudioSource?> _source(MediaApi media, Map<String, dynamic> t, String? ticket) async {
    final dl = MediaDownloads.instance;
    final id = t['id'] as int;
    final local = dl.localPath(id);
    final img = dl.localImage(id);
    final art = img != null
        ? Uri.file(img)
        : (t['has_cover'] == true && ticket != null
              ? Uri.parse(media.withTicket(media.coverUrl(id), ticket))
              : null);
    final tag = MediaItem(
      // Id único por entrada: la misma canción puede estar dos veces en la cola.
      id: '$id-${DateTime.now().microsecondsSinceEpoch}-${_rand.nextInt(1 << 20)}',
      title: '${t['title']}',
      artist: t['artist'] as String?,
      album: t['album'] as String?,
      artUri: art,
      duration: t['duration'] == null
          ? null
          : Duration(milliseconds: ((t['duration'] as num) * 1000).round()),
      extras: {'item': t},
    );
    if (local != null) return AudioSource.file(local, tag: tag);
    // La URL lleva el ticket (?t=) en vez de la cabecera Bearer: con cabeceras,
    // just_audio pasa por un proxy en 127.0.0.1 que Android bloquea.
    if (ticket != null) {
      return AudioSource.uri(Uri.parse(media.withTicket(media.streamUrl(id), ticket)), tag: tag);
    }
    return null;
  }

  static final _rand = Random();

  Future<String?> _ticket(MediaApi media) async {
    try {
      return await media.ticket();
    } catch (_) {
      return null;
    }
  }

  /// Carga [tracks] y empieza por [start]. [shuffle]: null = deja el modo
  /// aleatorio como estaba (como en las apps de música), true/false = lo fija.
  Future<void> playList(
    MediaApi media,
    List<Map<String, dynamic>> tracks, {
    int start = 0,
    bool? shuffle,
    String? from,
  }) async {
    if (tracks.isEmpty) return;
    final ticket = await _ticket(media);
    final sources = <AudioSource>[];
    var first = 0;
    for (var i = 0; i < tracks.length; i++) {
      final s = await _source(media, tracks[i], ticket);
      if (s == null) continue;
      if (i == start) first = sources.length;
      sources.add(s);
    }
    if (sources.isEmpty) return; // sin conexión y nada descargado
    final on = shuffle ?? player.shuffleModeEnabled;
    // «Aleatorio» sin canción elegida: empieza por una al azar.
    if (on && shuffle == true && start == 0) first = _rand.nextInt(sources.length);
    try {
      _orden.actual = first;
      await player.setAudioSources(sources, initialIndex: first, shuffleOrder: _orden);
      await player.setShuffleModeEnabled(on);
      if (on) await player.shuffle();
      origen.value = from;
      unawaited(player.play());
    } catch (e) {
      debugPrint('No se pudo reproducir: $e');
    }
  }

  /// «Reproducir a continuación»: justo después de la que suena.
  Future<bool> playNext(MediaApi media, Map<String, dynamic> t) async {
    if (player.sequence.isEmpty) {
      await playList(media, [t]);
      return true;
    }
    final s = await _source(media, t, await _ticket(media));
    if (s == null) return false;
    final i = player.currentIndex ?? -1;
    _orden.actual = player.currentIndex;
    await player.insertAudioSource(i + 1, s);
    return true;
  }

  /// «Añadir a la cola»: al final de lo que queda por sonar.
  Future<bool> addToQueue(MediaApi media, Map<String, dynamic> t) async {
    if (player.sequence.isEmpty) {
      await playList(media, [t]);
      return true;
    }
    final s = await _source(media, t, await _ticket(media));
    if (s == null) return false;
    _orden.actual = null; // con aleatorio, al final del orden
    await player.addAudioSource(s);
    _orden.actual = player.currentIndex;
    return true;
  }

  Future<void> next() async {
    if (player.hasNext) return player.seekToNext();
    if (player.loopMode == LoopMode.all && player.sequence.isNotEmpty) {
      final first = player.shuffleModeEnabled ? player.shuffleIndices.first : 0;
      await player.seek(Duration.zero, index: first);
    }
  }

  /// Como en las apps de música: si ya pasaron 3 s, vuelve al inicio.
  Future<void> previous() async {
    if (player.position > const Duration(seconds: 3) || !player.hasPrevious) {
      return player.seek(Duration.zero);
    }
    return player.seekToPrevious();
  }

  Future<void> toggleShuffle() async {
    final on = !player.shuffleModeEnabled;
    if (on) await player.shuffle();
    await player.setShuffleModeEnabled(on);
  }

  Future<void> cycleRepeat() => player.setLoopMode(switch (player.loopMode) {
    LoopMode.off => LoopMode.all,
    LoopMode.all => LoopMode.one,
    LoopMode.one => LoopMode.off,
  });
}

/// Abre el reproductor completo deslizándolo desde abajo.
Future<void> openMusicPlayer(BuildContext context, MediaApi media) => Navigator.of(context).push(
  PageRouteBuilder(
    transitionDuration: const Duration(milliseconds: 320),
    reverseTransitionDuration: const Duration(milliseconds: 260),
    pageBuilder: (_, _, _) => MusicPlayerScreen(media: media),
    transitionsBuilder: (_, a, _, child) => SlideTransition(
      position: Tween(begin: const Offset(0, 1), end: Offset.zero)
          .animate(CurvedAnimation(parent: a, curve: Curves.easeOutCubic)),
      child: child,
    ),
  ),
);

// =====================================================================
// Biblioteca de música (datos del servidor, compartidos entre pantallas)
// =====================================================================

class MusicLib {
  MusicLib(this.data);
  final Map<String, dynamic> data;

  late final List<Map<String, dynamic>> tracks =
      ((data['tracks'] as List?) ?? const []).cast<Map<String, dynamic>>();
  late final List<Map<String, dynamic>> albums =
      ((data['albums'] as List?) ?? const []).cast<Map<String, dynamic>>();
  late final List<Map<String, dynamic>> artists =
      ((data['artists'] as List?) ?? const []).cast<Map<String, dynamic>>();
  late final Map<int, Map<String, dynamic>> byId = {for (final t in tracks) t['id'] as int: t};
  late final Map<String, Map<String, dynamic>> albumById = {for (final a in albums) a['id'] as String: a};
  late final Map<String, Map<String, dynamic>> artistByName = {
    for (final a in artists) (a['name'] as String).toLowerCase(): a,
  };

  List<Map<String, dynamic>> albumTracks(Map<String, dynamic> a) => [
    for (final i in (a['tracks'] as List).cast<int>())
      if (byId[i] != null) byId[i]!,
  ];

  /// Canciones del artista (propias y colaboraciones), las propias primero.
  List<Map<String, dynamic>> artistTracks(Map<String, dynamic> ar) {
    final ids = <int>{...((ar['tracks'] as List?) ?? const []).cast<int>()};
    for (final aid in (ar['albums'] as List).cast<String>()) {
      final a = albumById[aid];
      if (a != null) ids.addAll((a['tracks'] as List).cast<int>());
    }
    return [for (final i in ids) if (byId[i] != null) byId[i]!];
  }

  int? artistImage(Map<String, dynamic> ar) {
    for (final aid in (ar['albums'] as List).cast<String>()) {
      final c = albumById[aid]?['cover_item'];
      if (c != null) return c as int;
    }
    return null;
  }

  Map<String, dynamic>? artistOf(Map<String, dynamic> t) =>
      artistByName['${t['album_artist'] ?? t['artist'] ?? ''}'.toLowerCase()];
}

String albumTypeLabel(String? t) => switch (t) {
  'single' => 'Sencillo',
  'ep' => 'EP',
  _ => 'Álbum',
};

String totalLength(List<Map<String, dynamic>> ts) {
  final s = ts.fold<num>(0, (a, t) => a + ((t['duration'] as num?) ?? 0));
  final m = (s / 60).round();
  return m >= 60 ? '${m ~/ 60} h ${m % 60} min' : '$m min';
}

// =====================================================================
// Sección Música
// =====================================================================

/// Sección Música: canciones, álbumes y artistas de tu servidor.
class MusicHome extends StatefulWidget {
  const MusicHome({super.key, required this.onExit});
  final VoidCallback onExit;

  @override
  State<MusicHome> createState() => _MusicHomeState();
}

enum _Orden { recientes, titulo, artista, album }

class _MusicHomeState extends State<MusicHome> {
  int _tab = 0;
  MusicLib? _lib;
  String? _error;
  bool _loading = true;
  late final MediaApi _media = MediaApi(context.read<AppState>().api);
  final _dl = MediaDownloads.instance;
  final _mp = MusicPlayer.instance;
  final _search = TextEditingController();
  String _q = '';
  _Orden _orden = _Orden.recientes;
  String _albumFilter = 'todos';

  /// Filtro de Canciones: todas, solo descargadas o solo las que te gustan.
  String _show = 'todas';
  final _scroll = ScrollController();
  double _listStart = 0; // dónde empieza la lista dentro del scroll
  static const _rowH = 72.0;

  @override
  void initState() {
    super.initState();
    _dl.init();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = _lib == null;
      _error = null;
    });
    try {
      unawaited(PlaylistStore.instance.load(_media));
      final d = await _media.music();
      if (!mounted) return;
      setState(() {
        _lib = MusicLib(d);
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.status == 404 ? 'Tu servidor todavía no tiene la sección de música.' : e.message;
        if (e.connection && _lib == null) _tab = 3;
      });
    }
  }

  Future<void> _openAlbum(Map<String, dynamic> a) async {
    final lib = _lib;
    if (lib == null) return;
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => AlbumScreen(media: _media, lib: lib, album: a, onChanged: _load)),
    );
  }

  Future<void> _openArtist(Map<String, dynamic> ar) async {
    final lib = _lib;
    if (lib == null) return;
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => ArtistScreen(media: _media, lib: lib, artist: ar, onChanged: _load)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final api = context.read<AppState>().api;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_tab != 0) {
          setState(() => _tab = 0);
        } else {
          widget.onExit();
        }
      },
      child: Scaffold(
        extendBody: true,
        backgroundColor: Colors.transparent,
        body: PhotoBackground(
          imagePath: context.select<AppState, String?>((s) => s.backgroundPhotoPath),
          child: SafeArea(
            bottom: false,
            child: Column(
              children: [
                ValueListenableBuilder<bool>(
                  valueListenable: api.online,
                  builder: (_, online, _) => online
                      ? const SizedBox.shrink()
                      : MediaOfflineNote(
                          text: 'Sin conexión · puedes oír lo descargado · toca para reintentar',
                          onRetry: () async {
                            if (await api.probe(force: true)) _load();
                          },
                        ),
                ),
                Expanded(child: _body()),
                MiniPlayer(media: _media, lib: _lib),
                // Espacio de la barra de navegación de cristal (extendBody)
                SizedBox(height: 72 + MediaQuery.paddingOf(context).bottom),
              ],
            ),
          ),
        ),
        bottomNavigationBar: GlassNavigationBar(
          selectedIndex: _tab,
          onDestinationSelected: (i) => setState(() => _tab = i),
          destinations: const [
            NavigationDestination(icon: Icon(LucideIcons.music), label: 'Canciones'),
            NavigationDestination(icon: Icon(LucideIcons.disc3), label: 'Álbumes'),
            NavigationDestination(icon: Icon(LucideIcons.micVocal), label: 'Artistas'),
            NavigationDestination(icon: Icon(LucideIcons.circleArrowDown), label: 'Descargas'),
          ],
        ),
      ),
    );
  }

  Widget _header(String title, {List<Widget> actions = const []}) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 12, 8, 8),
    child: Row(
      children: [
        Expanded(child: ScreenTitle(title, eyebrow: 'Música')),
        ...actions,
        IconButton(
          tooltip: 'Cambiar de sección',
          icon: const Icon(LucideIcons.layoutGrid),
          onPressed: widget.onExit,
        ),
      ],
    ),
  );

  Widget _body() {
    if (_tab == 3) return _downloadsTab();
    if (_loading) return const Center(child: CircularProgressIndicator());
    final lib = _lib;
    if (lib == null) {
      return Column(
        children: [
          _header('Música'),
          Expanded(child: ErrorRetry(message: _error ?? 'No se pudo cargar', onRetry: _load)),
        ],
      );
    }
    if (lib.tracks.isEmpty) {
      return ListView(
        children: [
          _header('Música'),
          const Padding(
            padding: EdgeInsets.fromLTRB(24, 60, 24, 0),
            child: Column(
              children: [
                Icon(LucideIcons.listMusic, size: 48, color: kMuted),
                SizedBox(height: 12),
                Text(
                  'Todavía no hay música.\nEn la PC, pon tus canciones en '
                  'la carpeta de música de tu servidor.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: kMuted),
                ),
              ],
            ),
          ),
        ],
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: switch (_tab) {
        1 => _albumsGrid(lib),
        2 => _artistsGrid(lib),
        _ => _songsList(lib),
      },
    );
  }

  // ------------------------------------------------------------ canciones

  String _key(Map<String, dynamic> t) => switch (_orden) {
    _Orden.artista => '${t['artist'] ?? ''}',
    _Orden.album => '${t['album'] ?? ''}',
    _ => '${t['title'] ?? ''}',
  };

  List<Map<String, dynamic>> _songs(MusicLib lib) {
    final q = _q.trim().toLowerCase();
    final store = PlaylistStore.instance;
    final liked = _show == 'megusta' ? store.tracksOf(PlaylistStore.liked).toSet() : const <int>{};
    var list = lib.tracks.where((t) {
      if (q.isNotEmpty && !'${t['title']} ${t['artist']} ${t['album']}'.toLowerCase().contains(q)) return false;
      if (_show == 'descargadas' && !_dl.has(t['id'] as int)) return false;
      if (_show == 'megusta' && !liked.contains(t['id'])) return false;
      return true;
    }).toList();
    switch (_orden) {
      case _Orden.recientes:
        list.sort((a, b) => '${b['added_at']}${b['id']}'.compareTo('${a['added_at']}${a['id']}'));
      case _Orden.titulo:
      case _Orden.artista:
      case _Orden.album:
        list.sort((a, b) {
          final c = compareIndexed(_key(a), _key(b));
          return c != 0 ? c : '${a['title']}'.toLowerCase().compareTo('${b['title']}'.toLowerCase());
        });
    }
    return list;
  }

  /// Salta a la primera canción de esa letra (o la siguiente que exista).
  void _jumpTo(String letter, List<Map<String, dynamic>> songs) {
    const order = AlphabetBar.letters;
    var i = -1;
    for (var k = order.indexOf(letter); k < order.length && i < 0; k++) {
      i = songs.indexWhere((t) => indexLetter(_key(t)) == order[k]);
    }
    if (i < 0) i = songs.length - 1;
    final pos = _scroll.position;
    _scroll.jumpTo((_listStart + i * _rowH).clamp(0.0, pos.maxScrollExtent));
  }

  Future<void> _filterSheet() => showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) {
        void pick(VoidCallback f) {
          setState(f);
          set(() {});
        }

        Widget chip(String label, bool on, VoidCallback f) => Padding(
          padding: const EdgeInsets.only(right: 8, bottom: 8),
          child: ChoiceChip(label: Text(label), selected: on, showCheckmark: false, onSelected: (_) => pick(f)),
        );
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Mostrar', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
                const SizedBox(height: 10),
                Wrap(children: [
                  chip('Todas', _show == 'todas', () => _show = 'todas'),
                  chip('Me gusta', _show == 'megusta', () => _show = 'megusta'),
                  chip('Descargadas', _show == 'descargadas', () => _show = 'descargadas'),
                ]),
                const SizedBox(height: 12),
                const Text('Ordenar por', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
                const SizedBox(height: 10),
                Wrap(children: [
                  for (final (o, label) in const [
                    (_Orden.recientes, 'Agregadas recientemente'),
                    (_Orden.titulo, 'Título (A–Z)'),
                    (_Orden.artista, 'Artista (A–Z)'),
                    (_Orden.album, 'Álbum (A–Z)'),
                  ])
                    chip(label, _orden == o, () => _orden = o),
                ]),
              ],
            ),
          ),
        );
      },
    ),
  );

  Widget _songsList(MusicLib lib) {
    final songs = _songs(lib);
    final from = _q.isNotEmpty
        ? 'Búsqueda «$_q»'
        : switch (_show) {
            'megusta' => 'Tus me gusta',
            'descargadas' => 'Descargas',
            _ => 'Tus canciones',
          };
    final filtered = _show != 'todas' || _orden != _Orden.recientes;
    final alpha = _orden != _Orden.recientes && songs.length > 12;
    return ListenableBuilder(
      listenable: Listenable.merge([_dl, PlaylistStore.instance]),
      builder: (context, _) => Stack(
        children: [
          CustomScrollView(
            controller: _scroll,
            slivers: [
              SliverToBoxAdapter(child: _header('Canciones')),
              if (_q.isEmpty) SliverToBoxAdapter(child: PlaylistsArea(media: _media, lib: lib, onChanged: _load)),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 8, 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _search,
                          onChanged: (v) => setState(() => _q = v),
                          textInputAction: TextInputAction.search,
                          decoration: InputDecoration(
                            isDense: true,
                            prefixIcon: const Icon(LucideIcons.search, size: 20),
                            hintText: 'Buscar canción, artista o álbum',
                            suffixIcon: _q.isEmpty
                                ? null
                                : IconButton(
                                    icon: const Icon(LucideIcons.x, size: 18),
                                    onPressed: () => setState(() {
                                      _search.clear();
                                      _q = '';
                                    }),
                                  ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      IconButton(
                        tooltip: 'Filtrar y ordenar',
                        onPressed: _filterSheet,
                        icon: Badge(
                          isLabelVisible: filtered,
                          smallSize: 8,
                          backgroundColor: context.appAccent,
                          child: const Icon(LucideIcons.slidersHorizontal),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 8, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          [
                            plural(songs.length, 'canción', 'canciones'),
                            switch (_orden) {
                              _Orden.recientes => 'recientes',
                              _Orden.titulo => 'por título',
                              _Orden.artista => 'por artista',
                              _Orden.album => 'por álbum',
                            },
                          ].join(' · '),
                          style: const TextStyle(color: kMuted),
                        ),
                      ),
                      if (songs.isNotEmpty) ...[
                        ShuffleButton(onPressed: () => _mp.playList(_media, songs, shuffle: true, from: from)),
                        const SizedBox(width: 4),
                        PlayCircle(onPressed: () => _mp.playList(_media, songs, from: from)),
                        SizedBox(width: alpha ? 30 : 8),
                      ],
                    ],
                  ),
                ),
              ),
              if (songs.isEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(24, 32, 24, 0),
                    child: Text(
                      switch (_show) {
                        'megusta' => 'Todavía no hay canciones en Tus me gusta. Toca ⋮ › Me gusta en una canción.',
                        'descargadas' => 'No hay canciones descargadas en el teléfono.',
                        _ => 'No hay canciones que coincidan.',
                      },
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: kMuted),
                    ),
                  ),
                ),
              SliverLayoutBuilder(
                builder: (context, c) {
                  _listStart = c.precedingScrollExtent;
                  return SliverPadding(
                padding: EdgeInsets.only(right: alpha ? 26 : 0),
                sliver: SliverFixedExtentList.builder(
                  itemExtent: _rowH,
                  itemCount: songs.length,
                  itemBuilder: (_, i) => TrackTile(
                    media: _media,
                    lib: lib,
                    track: songs[i],
                    onTap: () => _mp.playList(_media, songs, start: i, from: from),
                    onChanged: _load,
                    onOpenAlbum: _openAlbum,
                    onOpenArtist: _openArtist,
                  ),
                ),
              );
                },
              ),
              const SliverToBoxAdapter(child: SizedBox(height: 16)),
            ],
          ),
          if (alpha)
            // La barra empieza donde empieza la lista y sube con ella al hacer scroll
            ListenableBuilder(
              listenable: _scroll,
              builder: (context, _) => Positioned(
                right: 4,
                top: (_listStart - (_scroll.hasClients ? _scroll.offset : 0)).clamp(8.0, 400.0),
                bottom: 12,
                child: AlphabetBar(
                  available: {for (final t in songs) indexLetter(_key(t))},
                  onLetter: (l) => _jumpTo(l, songs),
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------ álbumes

  Widget _albumsGrid(MusicLib lib) {
    final albums = lib.albums.where((a) {
      final single = a['type'] == 'single' || a['type'] == 'ep';
      return switch (_albumFilter) {
        'albumes' => !single,
        'sencillos' => single,
        _ => true,
      };
    }).toList();
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(child: _header('Álbumes')),
        SliverToBoxAdapter(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Row(
              children: [
                for (final (k, label) in const [('todos', 'Todos'), ('albumes', 'Álbumes'), ('sencillos', 'Sencillos y EP')])
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(label),
                      selected: _albumFilter == k,
                      showCheckmark: false,
                      onSelected: (_) => setState(() => _albumFilter = k),
                    ),
                  ),
              ],
            ),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          sliver: SliverGrid.builder(
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 200,
              mainAxisSpacing: 16,
              crossAxisSpacing: 12,
              childAspectRatio: 0.76,
            ),
            itemCount: albums.length,
            itemBuilder: (_, i) => AlbumCard(media: _media, album: albums[i], onTap: () => _openAlbum(albums[i])),
          ),
        ),
      ],
    );
  }

  // ------------------------------------------------------------ artistas

  Widget _artistsGrid(MusicLib lib) {
    final q = _q.trim().toLowerCase();
    final artists = lib.artists.where((a) => q.isEmpty || '${a['name']}'.toLowerCase().contains(q)).toList();
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(child: _header('Artistas')),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
          sliver: SliverGrid.builder(
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 130,
              mainAxisSpacing: 14,
              crossAxisSpacing: 8,
              childAspectRatio: 0.74,
            ),
            itemCount: artists.length,
            itemBuilder: (_, i) {
              final ar = artists[i];
              final img = lib.artistImage(ar);
              final n = lib.artistTracks(ar).length;
              return InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => _openArtist(ar),
                child: Column(
                  children: [
                    AspectRatio(
                      aspectRatio: 1,
                      child: ClipOval(
                        child: MediaImage(
                          url: img != null ? _media.coverUrl(img) : null,
                          headers: _media.headers,
                          icon: LucideIcons.micVocal,
                          radius: 0,
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text('${ar['name']}', maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center,
                        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                    Text(plural(n, 'canción', 'canciones'),
                        style: const TextStyle(fontSize: 11, color: kMuted)),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  // ------------------------------------------------------------ descargas

  Widget _downloadsTab() => ListenableBuilder(
    listenable: _dl,
    builder: (context, _) {
      final items = _dl.items(music: true);
      return CustomScrollView(
        slivers: [
          SliverToBoxAdapter(child: _header('Descargas')),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      items.isEmpty
                          ? 'No hay canciones en el teléfono. Usa ⋮ › Descargar al teléfono en una canción o álbum.'
                          : '${plural(items.length, 'canción', 'canciones')} · ${fmtBytes(_dl.bytes(music: true))}',
                      style: const TextStyle(color: kMuted),
                    ),
                  ),
                  if (items.isNotEmpty) ...[
                    ShuffleButton(onPressed: () => _mp.playList(_media, items, shuffle: true, from: 'Descargas')),
                    PlayCircle(onPressed: () => _mp.playList(_media, items, from: 'Descargas')),
                  ],
                ],
              ),
            ),
          ),
          SliverList.builder(
            itemCount: items.length,
            itemBuilder: (_, i) => TrackTile(
              media: _media,
              lib: _lib,
              track: items[i],
              onTap: () => _mp.playList(_media, items, start: i, from: 'Descargas'),
              onChanged: _load,
              onOpenAlbum: _openAlbum,
              onOpenArtist: _openArtist,
            ),
          ),
        ],
      );
    },
  );
}

// =====================================================================
// Piezas comunes
// =====================================================================

/// Botón redondo grande de reproducir, con el brillo del acento.
class PlayCircle extends StatelessWidget {
  const PlayCircle({super.key, required this.onPressed, this.size = 52, this.playing = false});
  final VoidCallback? onPressed;
  final double size;
  final bool playing;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(shape: BoxShape.circle, boxShadow: accentGlow(context.appAccent)),
    child: SizedBox(
      width: size,
      height: size,
      child: IconButton.filled(
        padding: EdgeInsets.zero,
        style: IconButton.styleFrom(
          shape: const CircleBorder(),
          backgroundColor: context.appAccent,
          foregroundColor: Colors.black,
        ),
        iconSize: size * 0.46,
        tooltip: playing ? 'Pausa' : 'Reproducir',
        icon: Icon(playing ? LucideIcons.pause : LucideIcons.play, fill: 1),
        onPressed: onPressed,
      ),
    ),
  );
}

class ShuffleButton extends StatelessWidget {
  const ShuffleButton({super.key, required this.onPressed});
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: 'Aleatorio',
    icon: const Icon(LucideIcons.shuffle),
    onPressed: onPressed,
  );
}

class AlbumCard extends StatelessWidget {
  const AlbumCard({super.key, required this.media, required this.album, required this.onTap, this.showArtist = true});
  final MediaApi media;
  final Map<String, dynamic> album;
  final VoidCallback onTap;
  final bool showArtist;

  @override
  Widget build(BuildContext context) {
    final cover = album['cover_item'] as int?;
    final year = album['year'];
    final sub = [
      albumTypeLabel(album['type'] as String?),
      if (showArtist) '${album['artist']}' else if (year != null) '$year',
    ].join(' · ');
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 1,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 14, offset: Offset(0, 6))],
              ),
              child: MediaImage(
                url: cover != null ? media.coverUrl(cover) : null,
                headers: media.headers,
                icon: LucideIcons.disc3,
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text('${album['title']}', maxLines: 1, overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w700)),
          Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: kMuted)),
        ],
      ),
    );
  }
}

/// Barras animadas junto a la canción que suena.
class _Equalizer extends StatefulWidget {
  const _Equalizer({required this.color, required this.animate});
  final Color color;
  final bool animate;

  @override
  State<_Equalizer> createState() => _EqualizerState();
}

class _EqualizerState extends State<_Equalizer> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 900));

  @override
  void initState() {
    super.initState();
    if (widget.animate) _c.repeat();
  }

  @override
  void didUpdateWidget(covariant _Equalizer old) {
    super.didUpdateWidget(old);
    if (widget.animate && !_c.isAnimating) _c.repeat();
    if (!widget.animate && _c.isAnimating) _c.stop();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _c,
    builder: (_, _) => Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        for (var i = 0; i < 3; i++)
          Container(
            width: 3,
            margin: const EdgeInsets.symmetric(horizontal: 1),
            height: 4 + 10 * (0.5 + 0.5 * sin((_c.value * 2 * pi) + i * 2.1)).abs(),
            decoration: BoxDecoration(color: widget.color, borderRadius: BorderRadius.circular(1)),
          ),
      ],
    ),
  );
}

/// Fila de una canción, con su menú ⋮.
class TrackTile extends StatelessWidget {
  const TrackTile({
    super.key,
    required this.media,
    required this.track,
    required this.onTap,
    required this.onChanged,
    this.lib,
    this.number,
    this.onOpenAlbum,
    this.onOpenArtist,
    this.playlistId,
  });
  final MediaApi media;
  final MusicLib? lib;
  final Map<String, dynamic> track;

  /// Si la lista es una playlist, la hoja ofrece «Eliminar de esta playlist».
  final String? playlistId;
  final VoidCallback onTap;
  final Future<void> Function() onChanged;

  /// Si se da, muestra el número de pista en vez de la portada (vista de álbum).
  final int? number;
  final void Function(Map<String, dynamic> album)? onOpenAlbum;
  final void Function(Map<String, dynamic> artist)? onOpenArtist;

  @override
  Widget build(BuildContext context) {
    final dl = MediaDownloads.instance;
    final id = track['id'] as int;
    final mp = MusicPlayer.instance;
    return StreamBuilder<SequenceState>(
      stream: mp.player.sequenceStateStream,
      builder: (context, _) {
        final current = mp.current?['id'] == id;
        final accent = context.appAccent;
        Widget leading;
        if (number != null) {
          leading = SizedBox(
            width: 28,
            child: Center(
              child: current
                  ? StreamBuilder<bool>(
                      stream: mp.player.playingStream,
                      builder: (_, s) => _Equalizer(color: accent, animate: s.data ?? false),
                    )
                  : Text('$number', style: const TextStyle(color: kMuted)),
            ),
          );
        } else {
          leading = SizedBox(
            width: 46,
            height: 46,
            child: Stack(
              fit: StackFit.expand,
              children: [
                MediaImage(
                  url: track['has_cover'] == true ? media.coverUrl(id) : null,
                  headers: media.headers,
                  localPath: dl.localImage(id),
                  icon: LucideIcons.music,
                  radius: 4,
                ),
                if (current)
                  DecoratedBox(
                    decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(4)),
                    child: Center(
                      child: StreamBuilder<bool>(
                        stream: mp.player.playingStream,
                        builder: (_, s) => _Equalizer(color: accent, animate: s.data ?? false),
                      ),
                    ),
                  ),
              ],
            ),
          );
        }
        return ListTile(
          contentPadding: const EdgeInsets.only(left: 16, right: 4),
          leading: leading,
          title: Text(
            '${track['title']}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: current ? accent : null, fontWeight: FontWeight.w600),
          ),
          subtitle: Row(
            children: [
              if (dl.has(id) || dl.progressOf(id) != null) ...[
                DownloadBadge(downloaded: dl.has(id), progress: dl.progressOf(id)),
                const SizedBox(width: 4),
              ],
              Flexible(
                child: Text(
                  '${track['artist'] ?? 'Desconocido'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          onTap: onTap,
          onLongPress: () => _menu(context),
          trailing: IconButton(
            icon: const Icon(LucideIcons.ellipsisVertical),
            onPressed: () => _menu(context),
          ),
        );
      },
    );
  }

  Future<void> _menu(BuildContext context) => showTrackSheet(
    context,
    media: media,
    track: track,
    lib: lib,
    playlistId: playlistId,
    onChanged: onChanged,
    onOpenAlbum: onOpenAlbum,
    onOpenArtist: onOpenArtist,
  );
}

// =====================================================================
// Álbum
// =====================================================================

class AlbumScreen extends StatefulWidget {
  const AlbumScreen({
    super.key,
    required this.media,
    required this.lib,
    required this.album,
    required this.onChanged,
  });
  final MediaApi media;
  final MusicLib lib;
  final Map<String, dynamic> album;
  final Future<void> Function() onChanged;

  @override
  State<AlbumScreen> createState() => _AlbumScreenState();
}

class _AlbumScreenState extends State<AlbumScreen> {
  late List<Map<String, dynamic>> _tracks = widget.lib.albumTracks(widget.album);
  final _dl = MediaDownloads.instance;

  Future<void> _changed() async {
    await widget.onChanged();
    try {
      final d = await widget.media.music();
      final ids = <int>{};
      for (final a in (d['albums'] as List).cast<Map<String, dynamic>>()) {
        if (a['id'] == widget.album['id']) ids.addAll((a['tracks'] as List).cast<int>());
      }
      if (!mounted) return;
      if (ids.isEmpty) {
        Navigator.pop(context);
        return;
      }
      setState(() => _tracks = _tracks.where((t) => ids.contains(t['id'])).toList());
    } catch (_) {}
  }

  void _openArtist(Map<String, dynamic> ar) => Navigator.push(
    context,
    MaterialPageRoute(
      builder: (_) => ArtistScreen(media: widget.media, lib: widget.lib, artist: ar, onChanged: widget.onChanged),
    ),
  );

  Future<void> _menu() async {
    final messenger = ScaffoldMessenger.of(context);
    final bytes = _tracks.fold<int>(0, (s, t) => s + ((t['size'] as num?)?.toInt() ?? 0));
    final allDown = _tracks.every((t) => _dl.has(t['id'] as int));
    final mp = MusicPlayer.instance;
    await showMediaMenu(
      context,
      title: '${widget.album['title']} · ${widget.album['artist']}',
      extra: [
        MediaMenuAction(LucideIcons.listPlus, 'Añadir a la cola', () async {
          for (final t in _tracks) {
            await mp.addToQueue(widget.media, t);
          }
          messenger.showSnackBar(const SnackBar(content: Text('Álbum añadido a la cola')));
        }),
      ],
      allDownloaded: allDown,
      downloadLabel: 'Descargar al teléfono',
      onDownload: () => _dl.downloadAll(widget.media, _tracks),
      onRemoveLocal: () {
        for (final t in _tracks) {
          _dl.remove(t['id'] as int);
        }
      },
      onDeleteServer: () async {
        if (!await confirmServerDelete(context, what: '${widget.album['title']}', bytes: bytes, count: _tracks.length)) {
          return;
        }
        try {
          final freed = await widget.media.deleteAlbum(widget.album['id'] as String);
          messenger.showSnackBar(SnackBar(content: Text('Eliminado · se liberaron ${fmtBytes(freed)}')));
          await _changed();
        } on ApiException catch (e) {
          messenger.showSnackBar(SnackBar(content: Text(e.message)));
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final a = widget.album;
    final cover = a['cover_item'] as int?;
    final mp = MusicPlayer.instance;
    final artist = widget.lib.artistByName['${a['artist']}'.toLowerCase()];
    final from = '${a['title']}';
    final allDown = _tracks.isNotEmpty && _tracks.every((t) => _dl.has(t['id'] as int));
    return PhotoScaffold(
      appBar: AppBar(),
      body: Column(
        children: [
          Expanded(
            child: ListenableBuilder(
              listenable: _dl,
              builder: (context, _) => ListView(
                padding: const EdgeInsets.only(bottom: 16),
                children: [
                  Center(
                    child: Container(
                      width: 230,
                      height: 230,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(8),
                        boxShadow: const [BoxShadow(color: Color(0x88000000), blurRadius: 30, offset: Offset(0, 12))],
                      ),
                      child: MediaImage(
                        url: cover != null ? widget.media.coverUrl(cover) : null,
                        headers: widget.media.headers,
                        icon: LucideIcons.disc3,
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
                    child: Text('${a['title']}', style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 4, 20, 0),
                    child: TextButton.icon(
                      style: TextButton.styleFrom(
                        foregroundColor: kFg,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        alignment: Alignment.centerLeft,
                      ),
                      onPressed: artist == null ? null : () => _openArtist(artist),
                      icon: const Icon(LucideIcons.micVocal, size: 16),
                      label: Text('${a['artist']}', style: const TextStyle(fontWeight: FontWeight.w700)),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: Text(
                      [
                        albumTypeLabel(a['type'] as String?),
                        if (a['year'] != null) '${a['year']}',
                        plural(_tracks.length, 'canción', 'canciones'),
                        totalLength(_tracks),
                      ].join(' · '),
                      style: const TextStyle(color: kMuted, fontSize: 13),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 8, 16, 8),
                    child: Row(
                      children: [
                        IconButton(
                          tooltip: allDown ? 'Descargado' : 'Descargar',
                          icon: Icon(
                            allDown ? LucideIcons.circleCheck : LucideIcons.circleArrowDown,
                            color: allDown ? context.appAccent : null,
                          ),
                          onPressed: allDown ? null : () => _dl.downloadAll(widget.media, _tracks),
                        ),
                        IconButton(icon: const Icon(LucideIcons.ellipsisVertical), onPressed: _menu),
                        const Spacer(),
                        ShuffleButton(onPressed: () => mp.playList(widget.media, _tracks, shuffle: true, from: from)),
                        const SizedBox(width: 4),
                        PlayCircle(size: 56, onPressed: () => mp.playList(widget.media, _tracks, from: from)),
                      ],
                    ),
                  ),
                  for (var i = 0; i < _tracks.length; i++)
                    TrackTile(
                      media: widget.media,
                      lib: widget.lib,
                      track: _tracks[i],
                      number: (_tracks[i]['track'] as int?) ?? i + 1,
                      onTap: () => mp.playList(widget.media, _tracks, start: i, from: from),
                      onChanged: _changed,
                      onOpenArtist: _openArtist,
                    ),
                ],
              ),
            ),
          ),
          MiniPlayer(media: widget.media, lib: widget.lib),
          SizedBox(height: MediaQuery.paddingOf(context).bottom),
        ],
      ),
    );
  }
}

// =====================================================================
// Artista
// =====================================================================

class ArtistScreen extends StatefulWidget {
  const ArtistScreen({
    super.key,
    required this.media,
    required this.lib,
    required this.artist,
    required this.onChanged,
  });
  final MediaApi media;
  final MusicLib lib;
  final Map<String, dynamic> artist;
  final Future<void> Function() onChanged;

  @override
  State<ArtistScreen> createState() => _ArtistScreenState();
}

class _ArtistScreenState extends State<ArtistScreen> {
  bool _all = false;

  void _openAlbum(Map<String, dynamic> a) => Navigator.push(
    context,
    MaterialPageRoute(
      builder: (_) => AlbumScreen(media: widget.media, lib: widget.lib, album: a, onChanged: widget.onChanged),
    ),
  );

  Widget _row(String title, List<Map<String, dynamic>> albums) {
    if (albums.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 10),
          child: Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
        ),
        SizedBox(
          height: 196,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: albums.length,
            separatorBuilder: (_, _) => const SizedBox(width: 12),
            itemBuilder: (_, i) => SizedBox(
              width: 140,
              child: AlbumCard(media: widget.media, album: albums[i], showArtist: false, onTap: () => _openAlbum(albums[i])),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final lib = widget.lib;
    final ar = widget.artist;
    final name = '${ar['name']}';
    final tracks = lib.artistTracks(ar);
    final own = [for (final id in (ar['albums'] as List).cast<String>()) if (lib.albumById[id] != null) lib.albumById[id]!];
    own.sort((a, b) => ((b['year'] as int?) ?? 0).compareTo((a['year'] as int?) ?? 0));
    final albums = own.where((a) => a['type'] == 'album').toList();
    final singles = own.where((a) => a['type'] != 'album').toList();
    final ownIds = own.map((a) => a['id']).toSet();
    final appears = <String, Map<String, dynamic>>{};
    for (final t in tracks) {
      final a = lib.albumById[t['album_id']];
      if (a != null && !ownIds.contains(a['id'])) appears[a['id'] as String] = a;
    }
    final img = lib.artistImage(ar);
    final mp = MusicPlayer.instance;
    final shown = _all ? tracks : tracks.take(5).toList();
    return PhotoScaffold(
      appBar: AppBar(),
      body: Column(
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.only(bottom: 16),
              children: [
                Center(
                  child: Container(
                    width: 170,
                    height: 170,
                    decoration: const BoxDecoration(
                      shape: BoxShape.circle,
                      boxShadow: [BoxShadow(color: Color(0x88000000), blurRadius: 30, offset: Offset(0, 12))],
                    ),
                    child: ClipOval(
                      child: MediaImage(
                        url: img != null ? widget.media.coverUrl(img) : null,
                        headers: widget.media.headers,
                        icon: LucideIcons.micVocal,
                        radius: 0,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Text(name, textAlign: TextAlign.center, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w900)),
                Text(
                  '${plural(tracks.length, 'canción', 'canciones')} · ${plural(own.length, 'lanzamiento', 'lanzamientos')}',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: kMuted),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      ShuffleButton(onPressed: () => mp.playList(widget.media, tracks, shuffle: true, from: name)),
                      const SizedBox(width: 4),
                      PlayCircle(size: 56, onPressed: () => mp.playList(widget.media, tracks, from: name)),
                    ],
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.fromLTRB(20, 8, 20, 4),
                  child: Text('Canciones', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                ),
                for (var i = 0; i < shown.length; i++)
                  TrackTile(
                    media: widget.media,
                    lib: lib,
                    track: shown[i],
                    onTap: () => mp.playList(widget.media, tracks, start: i, from: name),
                    onChanged: widget.onChanged,
                    onOpenAlbum: _openAlbum,
                  ),
                if (tracks.length > 5)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        onPressed: () => setState(() => _all = !_all),
                        child: Text(_all ? 'Ver menos' : 'Ver todas (${tracks.length})'),
                      ),
                    ),
                  ),
                _row('Álbumes', albums),
                _row('Sencillos y EP', singles),
                _row('Aparece en', appears.values.toList()),
              ],
            ),
          ),
          MiniPlayer(media: widget.media, lib: lib),
          SizedBox(height: MediaQuery.paddingOf(context).bottom),
        ],
      ),
    );
  }
}

// =====================================================================
// Mini reproductor
// =====================================================================

/// Barra con la canción que suena: desliza a los lados para cambiar de
/// canción; tócala para abrir el reproductor completo. Línea de progreso abajo.
class MiniPlayer extends StatelessWidget {
  const MiniPlayer({super.key, required this.media, this.lib});
  final MediaApi media;
  final MusicLib? lib;

  @override
  Widget build(BuildContext context) {
    final mp = MusicPlayer.instance;
    return StreamBuilder<SequenceState>(
      stream: mp.player.sequenceStateStream,
      builder: (context, _) {
        final t = mp.current;
        if (t == null) return const SizedBox.shrink();
        final id = t['id'] as int;
        return Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
          child: GestureDetector(
            onHorizontalDragEnd: (d) {
              final v = d.primaryVelocity ?? 0;
              if (v < -250) mp.next();
              if (v > 250) mp.previous();
            },
            onVerticalDragEnd: (d) {
              if ((d.primaryVelocity ?? 0) < -250) openMusicPlayer(context, media);
            },
            child: Glass(
              radius: 12,
              opacity: 0.78,
              color: kSurface2,
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: () => openMusicPlayer(context, media),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(8, 8, 4, 6),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 42,
                              height: 42,
                              child: MediaImage(
                                url: t['has_cover'] == true ? media.coverUrl(id) : null,
                                headers: media.headers,
                                localPath: MediaDownloads.instance.localImage(id),
                                icon: LucideIcons.music,
                                radius: 6,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: AnimatedSwitcher(
                                duration: const Duration(milliseconds: 220),
                                layoutBuilder: (cur, prev) => Stack(
                                  alignment: Alignment.centerLeft,
                                  children: [...prev, ?cur],
                                ),
                                child: Column(
                                  key: ValueKey(t['id']),
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text('${t['title']}', maxLines: 1, overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontWeight: FontWeight.w700)),
                                    Text('${t['artist'] ?? ''}', maxLines: 1, overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 12, color: kMuted)),
                                  ],
                                ),
                              ),
                            ),
                            StreamBuilder<PlayerState>(
                              stream: mp.player.playerStateStream,
                              builder: (context, s) {
                                final st = s.data;
                                final loading = st?.processingState == ProcessingState.loading ||
                                    st?.processingState == ProcessingState.buffering;
                                final playing = st?.playing ?? false;
                                if (loading && playing) {
                                  return const SizedBox(
                                    width: 48,
                                    height: 48,
                                    child: Padding(
                                      padding: EdgeInsets.all(14),
                                      child: CircularProgressIndicator(strokeWidth: 2),
                                    ),
                                  );
                                }
                                return IconButton(
                                  iconSize: 28,
                                  tooltip: playing ? 'Pausa' : 'Reproducir',
                                  icon: Icon(playing ? LucideIcons.pause : LucideIcons.play, fill: 1),
                                  onPressed: playing ? mp.player.pause : mp.player.play,
                                );
                              },
                            ),
                            IconButton(
                              tooltip: 'Siguiente',
                              icon: const Icon(LucideIcons.skipForward, fill: 1),
                              onPressed: mp.hasNext ? mp.next : null,
                            ),
                          ],
                        ),
                      ),
                      _MiniProgress(fallback: t['duration'] as num?),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _MiniProgress extends StatelessWidget {
  const _MiniProgress({this.fallback});
  final num? fallback;

  @override
  Widget build(BuildContext context) {
    final p = MusicPlayer.instance.player;
    return StreamBuilder<Duration>(
      stream: p.positionStream,
      builder: (context, s) {
        final dur = p.duration?.inMilliseconds ?? ((fallback ?? 0) * 1000).round();
        final v = dur <= 0 ? 0.0 : ((s.data?.inMilliseconds ?? 0) / dur).clamp(0.0, 1.0);
        return Padding(
          padding: const EdgeInsets.fromLTRB(10, 0, 10, 2),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: LinearProgressIndicator(
              value: v,
              minHeight: 2,
              backgroundColor: Colors.white.withValues(alpha: 0.14),
              color: kFg,
            ),
          ),
        );
      },
    );
  }
}

// =====================================================================
// Reproductor completo
// =====================================================================

class MusicPlayerScreen extends StatelessWidget {
  const MusicPlayerScreen({super.key, required this.media});
  final MediaApi media;

  @override
  Widget build(BuildContext context) {
    final mp = MusicPlayer.instance;
    final p = mp.player;
    return GestureDetector(
      // Deslizar hacia abajo cierra, como en las apps de música
      onVerticalDragEnd: (d) {
        if ((d.primaryVelocity ?? 0) > 400) Navigator.pop(context);
      },
      child: PhotoScaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: 'Cerrar',
            icon: const Icon(LucideIcons.chevronDown, size: 30),
            onPressed: () => Navigator.pop(context),
          ),
          centerTitle: true,
          title: ValueListenableBuilder<String?>(
            valueListenable: mp.origen,
            builder: (_, o, _) => Column(
              children: [
                const Text('REPRODUCIENDO DESDE',
                    style: TextStyle(fontSize: 10, letterSpacing: 1.4, fontWeight: FontWeight.w700, color: kMuted)),
                Text(o ?? 'Tu música', maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
              ],
            ),
          ),
          actions: [
            IconButton(
              tooltip: 'Cola',
              icon: const Icon(LucideIcons.listMusic),
              onPressed: () => showQueue(context, media),
            ),
          ],
        ),
        body: StreamBuilder<SequenceState>(
          stream: p.sequenceStateStream,
          builder: (context, _) {
            final t = mp.current;
            if (t == null) return const Center(child: Text('No suena nada'));
            final id = t['id'] as int;
            final local = MediaDownloads.instance.localImage(id);
            return LayoutBuilder(
              builder: (context, box) {
                final side = min(box.maxWidth - 48, box.maxHeight * 0.48);
                return Padding(
                  padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
                  child: Column(
                    children: [
                      const Spacer(),
                      // Deslizar la portada a los lados cambia de canción
                      GestureDetector(
                        onHorizontalDragEnd: (d) {
                          final v = d.primaryVelocity ?? 0;
                          if (v < -250) mp.next();
                          if (v > 250) mp.previous();
                        },
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 250),
                          child: Container(
                            key: ValueKey(t['id']),
                            width: side,
                            height: side,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(10),
                              boxShadow: const [BoxShadow(color: Color(0x99000000), blurRadius: 40, offset: Offset(0, 16))],
                            ),
                            child: local != null
                                ? ClipRRect(
                                    borderRadius: BorderRadius.circular(10),
                                    child: Image.file(File(local), fit: BoxFit.cover),
                                  )
                                : MediaImage(
                                    url: t['has_cover'] == true ? media.coverUrl(id) : null,
                                    headers: media.headers,
                                    icon: LucideIcons.music,
                                    radius: 10,
                                  ),
                          ),
                        ),
                      ),
                      const Spacer(),
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('${t['title']}', maxLines: 1, overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
                                const SizedBox(height: 2),
                                Text('${t['artist'] ?? ''}', maxLines: 1, overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(color: kMuted, fontSize: 15)),
                              ],
                            ),
                          ),
                          LikeButton(trackId: id),
                          _DownloadToggle(media: media, track: t),
                        ],
                      ),
                      const SizedBox(height: 12),
                      SeekBar(fallback: t['duration'] as num?),
                      const SizedBox(height: 4),
                      const _Controls(),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Text(
                            [if (t['album'] != null) '${t['album']}', if (t['year'] != null) '${t['year']}'].join(' · '),
                            style: const TextStyle(color: kMuted, fontSize: 12),
                          ),
                          const Spacer(),
                          IconButton(
                            tooltip: 'Cola',
                            icon: const Icon(LucideIcons.listMusic, size: 20),
                            onPressed: () => showQueue(context, media),
                          ),
                        ],
                      ),
                    ],
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }
}

class _DownloadToggle extends StatelessWidget {
  const _DownloadToggle({required this.media, required this.track});
  final MediaApi media;
  final Map<String, dynamic> track;

  @override
  Widget build(BuildContext context) {
    final dl = MediaDownloads.instance;
    final id = track['id'] as int;
    return ListenableBuilder(
      listenable: dl,
      builder: (context, _) {
        final p = dl.progressOf(id);
        if (p != null) {
          return SizedBox(
            width: 48,
            height: 48,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: CircularProgressIndicator(strokeWidth: 2, value: p > 0 ? p : null),
            ),
          );
        }
        final has = dl.has(id);
        return IconButton(
          tooltip: has ? 'En el teléfono' : 'Descargar al teléfono',
          icon: Icon(has ? LucideIcons.circleCheck : LucideIcons.circleArrowDown,
              color: has ? context.appAccent : null),
          onPressed: has ? null : () => dl.download(media, track),
        );
      },
    );
  }
}

/// Barra de progreso: se arrastra sin cortar el sonido y salta al soltar.
/// Muestra lo cargado (búfer) en gris claro, tiempo transcurrido y total.
class SeekBar extends StatefulWidget {
  const SeekBar({super.key, this.fallback});
  final num? fallback;

  @override
  State<SeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends State<SeekBar> {
  double? _drag;

  @override
  Widget build(BuildContext context) {
    final p = MusicPlayer.instance.player;
    return StreamBuilder<Duration>(
      stream: p.positionStream,
      builder: (context, s) {
        final dur = p.duration ?? Duration(milliseconds: ((widget.fallback ?? 0) * 1000).round());
        final max = dur.inMilliseconds.toDouble();
        final pos = (s.data ?? Duration.zero).inMilliseconds.toDouble().clamp(0.0, max <= 0 ? 0.0 : max);
        final buf = p.bufferedPosition.inMilliseconds.toDouble().clamp(0.0, max <= 0 ? 0.0 : max);
        final value = _drag ?? pos;
        return Column(
          children: [
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 4,
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
                thumbShape: RoundSliderThumbShape(enabledThumbRadius: _drag != null ? 8 : 6),
                activeTrackColor: kFg,
                thumbColor: kFg,
                inactiveTrackColor: Colors.white.withValues(alpha: 0.18),
                secondaryActiveTrackColor: Colors.white.withValues(alpha: 0.32),
              ),
              child: Slider(
                value: value,
                secondaryTrackValue: buf,
                max: max <= 0 ? 1 : max,
                onChangeStart: max <= 0 ? null : (v) => setState(() => _drag = v),
                onChanged: max <= 0 ? null : (v) => setState(() => _drag = v),
                onChangeEnd: max <= 0
                    ? null
                    : (v) {
                        p.seek(Duration(milliseconds: v.round()));
                        setState(() => _drag = null);
                      },
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(fmtDuration(value / 1000, clock: true), style: const TextStyle(fontSize: 12, color: kMuted)),
                  Text(
                    _drag != null
                        ? '-${fmtDuration((max - value) / 1000, clock: true)}'
                        : fmtDuration(max / 1000, clock: true),
                    style: const TextStyle(fontSize: 12, color: kMuted),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Aleatorio · anterior · reproducir · siguiente · repetir (no / todo / una).
class _Controls extends StatelessWidget {
  const _Controls();

  @override
  Widget build(BuildContext context) {
    final mp = MusicPlayer.instance;
    final p = mp.player;
    final accent = context.appAccent;
    Widget dot(bool on) => AnimatedOpacity(
      opacity: on ? 1 : 0,
      duration: const Duration(milliseconds: 150),
      child: Container(width: 4, height: 4, decoration: BoxDecoration(color: accent, shape: BoxShape.circle)),
    );
    return StreamBuilder<SequenceState>(
      stream: p.sequenceStateStream,
      builder: (context, _) => Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          StreamBuilder<bool>(
            stream: p.shuffleModeEnabledStream,
            builder: (context, s) {
              final on = s.data ?? false;
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: on ? 'Aleatorio activado' : 'Aleatorio',
                    icon: Icon(LucideIcons.shuffle, color: on ? accent : kFg),
                    onPressed: mp.toggleShuffle,
                  ),
                  dot(on),
                ],
              );
            },
          ),
          IconButton(
            iconSize: 34,
            tooltip: 'Anterior',
            icon: const Icon(LucideIcons.skipBack, fill: 1),
            onPressed: mp.previous,
          ),
          StreamBuilder<PlayerState>(
            stream: p.playerStateStream,
            builder: (context, s) {
              final playing = s.data?.playing ?? false;
              final loading = s.data?.processingState == ProcessingState.loading ||
                  s.data?.processingState == ProcessingState.buffering;
              return Stack(
                alignment: Alignment.center,
                children: [
                  PlayCircle(size: 72, playing: playing, onPressed: playing ? p.pause : p.play),
                  if (loading && playing)
                    const SizedBox(width: 80, height: 80, child: CircularProgressIndicator(strokeWidth: 2)),
                ],
              );
            },
          ),
          IconButton(
            iconSize: 34,
            tooltip: 'Siguiente',
            icon: const Icon(LucideIcons.skipForward, fill: 1),
            onPressed: mp.hasNext ? mp.next : null,
          ),
          StreamBuilder<LoopMode>(
            stream: p.loopModeStream,
            builder: (context, l) {
              final mode = l.data ?? LoopMode.off;
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: switch (mode) {
                      LoopMode.off => 'Repetir',
                      LoopMode.all => 'Repitiendo la lista',
                      LoopMode.one => 'Repitiendo esta canción',
                    },
                    icon: Icon(
                      mode == LoopMode.one ? LucideIcons.repeat1 : LucideIcons.repeat,
                      color: mode == LoopMode.off ? kFg : accent,
                    ),
                    onPressed: mp.cycleRepeat,
                  ),
                  dot(mode != LoopMode.off),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

// =====================================================================
// Cola
// =====================================================================

/// «A continuación»: lo que va a sonar. Toca para saltar, desliza para quitar.
Future<void> showQueue(BuildContext context, MediaApi media) => showModalBottomSheet(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (ctx) => DraggableScrollableSheet(
    expand: false,
    initialChildSize: 0.75,
    maxChildSize: 0.95,
    builder: (ctx, scroll) => _QueueView(media: media, scroll: scroll),
  ),
);

class _QueueView extends StatelessWidget {
  const _QueueView({required this.media, required this.scroll});
  final MediaApi media;
  final ScrollController scroll;

  @override
  Widget build(BuildContext context) {
    final mp = MusicPlayer.instance;
    final p = mp.player;
    return StreamBuilder<SequenceState>(
      stream: p.sequenceStateStream,
      builder: (context, _) {
        final st = p.sequenceState;
        final seq = st.sequence;
        final cur = st.currentIndex;
        if (seq.isEmpty || cur == null) return const Center(child: Text('La cola está vacía'));
        // Orden real de reproducción (con aleatorio, el barajado)
        final order = st.shuffleModeEnabled ? st.shuffleIndices : List.generate(seq.length, (i) => i);
        final pos = order.indexOf(cur);
        final next = pos < 0 ? <int>[] : order.sublist(pos + 1);
        final wrap = p.loopMode == LoopMode.all ? order.sublist(0, max(0, pos)) : <int>[];
        Widget tile(int index, {bool now = false}) {
          final t = MusicPlayer.itemOf(seq[index]) ?? const {};
          final id = t['id'] as int? ?? -1;
          final row = ListTile(
            leading: SizedBox(
              width: 42,
              height: 42,
              child: MediaImage(
                url: t['has_cover'] == true ? media.coverUrl(id) : null,
                headers: media.headers,
                localPath: MediaDownloads.instance.localImage(id),
                icon: LucideIcons.music,
                radius: 4,
              ),
            ),
            title: Text('${t['title'] ?? ''}', maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontWeight: FontWeight.w600, color: now ? context.appAccent : null)),
            subtitle: Text('${t['artist'] ?? ''}', maxLines: 1, overflow: TextOverflow.ellipsis),
            trailing: now ? null : const Icon(LucideIcons.gripVertical, color: kMuted, size: 18),
            onTap: now ? null : () => p.seek(Duration.zero, index: index),
          );
          if (now) return row;
          return Dismissible(
            key: ValueKey(seq[index].tag is MediaItem ? (seq[index].tag as MediaItem).id : index),
            direction: DismissDirection.endToStart,
            background: Container(
              alignment: Alignment.centerRight,
              padding: const EdgeInsets.only(right: 24),
              color: kBad.withValues(alpha: 0.3),
              child: const Icon(LucideIcons.trash2),
            ),
            onDismissed: (_) => p.removeAudioSourceAt(index),
            child: row,
          );
        }

        return ListView(
          controller: scroll,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 4),
              child: Text('Sonando', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
            ),
            tile(cur, now: true),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      next.isEmpty && wrap.isEmpty
                          ? 'No hay nada más en la cola'
                          : 'A continuación${mp.origen.value != null ? ' · ${mp.origen.value}' : ''}',
                      style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                    ),
                  ),
                  if (next.isNotEmpty)
                    Text(plural(next.length + wrap.length, 'canción', 'canciones'),
                        style: const TextStyle(color: kMuted, fontSize: 12)),
                ],
              ),
            ),
            for (final i in next) tile(i),
            if (wrap.isNotEmpty) ...[
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 12, 20, 4),
                child: Text('Al repetir la lista', style: TextStyle(color: kMuted, fontWeight: FontWeight.w700)),
              ),
              for (final i in wrap) tile(i),
            ],
            const SizedBox(height: 24),
          ],
        );
      },
    );
  }
}
