import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../api/api_client.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'media_api.dart';
import 'media_common.dart';
import 'media_downloads.dart';
import 'music_screens.dart';

// =====================================================================
// Playlists (guardadas en el servidor, iguales en la app y la web)
// =====================================================================

/// Playlists del servidor y «Tus me gusta». Única para toda la app: así el
/// corazón y «Agregar a playlist» se ven igual en cualquier pantalla.
class PlaylistStore extends ChangeNotifier {
  PlaylistStore._();
  static final PlaylistStore instance = PlaylistStore._();
  static const liked = 'liked';

  List<Map<String, dynamic>> lists = const [];
  MediaApi? _media;

  Map<String, dynamic>? byId(String id) {
    for (final p in lists) {
      if (p['id'] == id) return p;
    }
    return null;
  }

  List<int> tracksOf(String id) => ((byId(id)?['tracks'] as List?) ?? const []).cast<int>();
  bool isLiked(int trackId) => tracksOf(liked).contains(trackId);

  /// Las del usuario (sin «Tus me gusta»), las editadas más recientes primero.
  List<Map<String, dynamic>> get own {
    final l = lists.where((p) => p['system'] != true).toList();
    l.sort((a, b) => '${b['updated']}'.compareTo('${a['updated']}'));
    return l;
  }

  Future<void> load(MediaApi media) async {
    _media = media;
    try {
      final d = await media.api.send('GET', '/media/playlists');
      lists = (d as List).cast<Map<String, dynamic>>();
    } on ApiException catch (e) {
      // Servidor sin playlists todavía (404) o sin conexión: se queda lo que había.
      if (e.status == 404) lists = const [];
    }
    notifyListeners();
  }

  void _put(Map<String, dynamic> p) {
    final i = lists.indexWhere((x) => x['id'] == p['id']);
    lists = [...lists];
    if (i < 0) {
      lists.add(p);
    } else {
      lists[i] = p;
    }
    notifyListeners();
  }

  Future<Map<String, dynamic>> create(String name, {List<int> tracks = const []}) async {
    final p = await _media!.api.send('POST', '/media/playlists', body: {'name': name, 'tracks': tracks})
        as Map<String, dynamic>;
    _put(p);
    return p;
  }

  Future<int> add(String id, List<int> trackIds) async {
    final p = await _media!.api.send('POST', '/media/playlists/$id/tracks', body: {'ids': trackIds})
        as Map<String, dynamic>;
    _put(p);
    return (p['added'] as num?)?.toInt() ?? 0;
  }

  Future<void> remove(String id, int trackId) async {
    _put(await _media!.api.send('DELETE', '/media/playlists/$id/tracks/$trackId') as Map<String, dynamic>);
  }

  Future<void> edit(String id, {String? name, List<int>? tracks}) async {
    _put(await _media!.api.send('PATCH', '/media/playlists/$id', body: {'name': ?name, 'tracks': ?tracks})
        as Map<String, dynamic>);
  }

  Future<void> delete(String id) async {
    await _media!.api.send('DELETE', '/media/playlists/$id');
    lists = lists.where((p) => p['id'] != id).toList();
    notifyListeners();
  }

  Future<bool> toggleLike(int trackId) async {
    if (isLiked(trackId)) {
      await remove(liked, trackId);
      return false;
    }
    await add(liked, [trackId]);
    return true;
  }
}

/// Portada de una playlist: corazón para «Tus me gusta», mosaico de 4
/// portadas si hay suficientes, la primera portada o un icono si está vacía.
class PlaylistCover extends StatelessWidget {
  const PlaylistCover({super.key, required this.playlist, required this.media, this.lib, this.radius = 6});
  final Map<String, dynamic> playlist;
  final MediaApi media;
  final MusicLib? lib;
  final double radius;

  @override
  Widget build(BuildContext context) {
    if (playlist['id'] == PlaylistStore.liked) {
      return LayoutBuilder(
        builder: (context, box) => DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(radius),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [const Color(0xFF4B2BD6), context.appAccent],
            ),
          ),
          child: Center(child: Icon(Icons.favorite_rounded, color: Colors.white, size: box.maxWidth * 0.4)),
        ),
      );
    }
    final ids = ((playlist['tracks'] as List?) ?? const []).cast<int>();
    final covers = <int>[];
    for (final id in ids) {
      final t = lib?.byId[id];
      if (t == null || t['has_cover'] != true) continue;
      // Una portada por álbum, para que el mosaico no repita la misma imagen
      if (covers.any((c) => lib!.byId[c]?['album_id'] == t['album_id'])) continue;
      covers.add(id);
      if (covers.length == 4) break;
    }
    Widget img(int id) => MediaImage(
      url: media.coverUrl(id),
      headers: media.headers,
      localPath: MediaDownloads.instance.localImage(id),
      icon: LucideIcons.music,
      radius: 0,
    );
    Widget child;
    if (covers.length == 4) {
      child = Column(
        children: [
          for (final r in [0, 2])
            Expanded(
              child: Row(children: [for (final c in [0, 1]) Expanded(child: img(covers[r + c]))]),
            ),
        ],
      );
    } else if (covers.isNotEmpty) {
      child = img(covers.first);
    } else {
      child = const ColoredBox(color: kSurface2, child: Center(child: Icon(LucideIcons.listMusic, color: kMuted)));
    }
    return ClipRRect(borderRadius: BorderRadius.circular(radius), child: child);
  }
}

/// Pide un nombre y crea la playlist. Devuelve la nueva o null.
Future<Map<String, dynamic>?> createPlaylistDialog(BuildContext context, {List<int> tracks = const []}) async {
  final name = await askText(context, title: 'Nueva playlist', hint: 'Nombre', initial: 'Mi playlist n.° ${PlaylistStore.instance.own.length + 1}', action: 'Crear');
  if (name == null || name.trim().isEmpty) return null;
  try {
    return await PlaylistStore.instance.create(name.trim(), tracks: tracks);
  } on ApiException catch (e) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    return null;
  }
}

Future<String?> askText(
  BuildContext context, {
  required String title,
  String hint = '',
  String initial = '',
  String action = 'Guardar',
}) {
  final c = TextEditingController(text: initial);
  c.selection = TextSelection(baseOffset: 0, extentOffset: initial.length);
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: c,
        autofocus: true,
        maxLength: 80,
        decoration: InputDecoration(hintText: hint),
        onSubmitted: (v) => Navigator.pop(ctx, v),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
        FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: Text(action)),
      ],
    ),
  );
}

/// «Agregar a playlist»: nueva playlist o una existente (marca las que ya la tienen).
Future<void> addToPlaylistSheet(BuildContext context, MediaApi media, MusicLib? lib, List<int> trackIds) {
  final store = PlaylistStore.instance;
  final messenger = ScaffoldMessenger.of(context);
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      maxChildSize: 0.92,
      builder: (ctx, scroll) => ListenableBuilder(
        listenable: store,
        builder: (ctx, _) {
          final lists = [?store.byId(PlaylistStore.liked), ...store.own];
          return ListView(
            controller: scroll,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text('Agregar a playlist', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
              ),
              ListTile(
                leading: const SizedBox(
                  width: 48,
                  height: 48,
                  child: DecoratedBox(
                    decoration: BoxDecoration(color: kSurface2, borderRadius: BorderRadius.all(Radius.circular(6))),
                    child: Icon(LucideIcons.plus),
                  ),
                ),
                title: const Text('Nueva playlist', style: TextStyle(fontWeight: FontWeight.w700)),
                onTap: () async {
                  Navigator.pop(ctx);
                  final p = await createPlaylistDialog(context, tracks: trackIds);
                  if (p != null) messenger.showSnackBar(SnackBar(content: Text('Agregada a «${p['name']}»')));
                },
              ),
              for (final p in lists)
                Builder(
                  builder: (_) {
                    final ids = ((p['tracks'] as List?) ?? const []).cast<int>();
                    final all = trackIds.every(ids.contains);
                    return ListTile(
                      leading: SizedBox(width: 48, height: 48, child: PlaylistCover(playlist: p, media: media, lib: lib)),
                      title: Text('${p['name']}', maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text(plural(ids.length, 'canción', 'canciones')),
                      trailing: all ? Icon(LucideIcons.circleCheck, color: context.appAccent) : null,
                      onTap: all
                          ? null
                          : () async {
                              Navigator.pop(ctx);
                              try {
                                final n = await store.add(p['id'] as String, trackIds);
                                messenger.showSnackBar(SnackBar(
                                  content: Text(n == 0 ? 'Ya estaba en «${p['name']}»' : 'Agregada a «${p['name']}»'),
                                ));
                              } on ApiException catch (e) {
                                messenger.showSnackBar(SnackBar(content: Text(e.message)));
                              }
                            },
                    );
                  },
                ),
              const SizedBox(height: 16),
            ],
          );
        },
      ),
    ),
  );
}

// ---------------------------------------------------------------------
// Hoja de opciones de una canción (estilo apps de música)
// ---------------------------------------------------------------------

/// Hoja de opciones: cabecera con portada, título y artista, y debajo las
/// acciones. [playlistId]: si se abre desde una playlist, ofrece quitarla.
Future<void> showTrackSheet(
  BuildContext context, {
  required MediaApi media,
  required Map<String, dynamic> track,
  required Future<void> Function() onChanged,
  MusicLib? lib,
  String? playlistId,
  void Function(Map<String, dynamic> album)? onOpenAlbum,
  void Function(Map<String, dynamic> artist)? onOpenArtist,
}) {
  final dl = MediaDownloads.instance;
  final store = PlaylistStore.instance;
  final mp = MusicPlayer.instance;
  final id = track['id'] as int;
  final label = '${track['title']}';
  final messenger = ScaffoldMessenger.of(context);
  final album = lib?.albumById[track['album_id']];
  final artist = lib?.artistOf(track);
  final playlist = playlistId == null ? null : store.byId(playlistId);
  void say(String s) => messenger.showSnackBar(SnackBar(content: Text(s)));

  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) {
      Widget action(IconData icon, String text, VoidCallback? onTap, {Color? color}) => ListTile(
        leading: Icon(icon, color: color),
        title: Text(text, style: TextStyle(color: color, fontSize: 16)),
        onTap: onTap == null
            ? null
            : () {
                Navigator.pop(ctx);
                onTap();
              },
      );
      final liked = store.isLiked(id);
      return ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.85),
        child: SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 56,
                        height: 56,
                        child: MediaImage(
                          url: track['has_cover'] == true ? media.coverUrl(id) : null,
                          headers: media.headers,
                          localPath: dl.localImage(id),
                          icon: LucideIcons.music,
                          radius: 4,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(label, maxLines: 2, overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                            const SizedBox(height: 2),
                            Text('${track['artist'] ?? ''}', maxLines: 1, overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: kMuted)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                const SizedBox(height: 4),
                action(
                  liked ? Icons.favorite_rounded : LucideIcons.heart,
                  liked ? 'Quitar de Tus me gusta' : 'Me gusta',
                  () async {
                    try {
                      final on = await store.toggleLike(id);
                      say(on ? 'Agregada a Tus me gusta' : 'Quitada de Tus me gusta');
                    } on ApiException catch (e) {
                      say(e.message);
                    }
                  },
                  color: liked ? context.appAccent : null,
                ),
                action(LucideIcons.circlePlus, 'Agregar a playlist', () => addToPlaylistSheet(context, media, lib, [id])),
                if (playlist != null && playlist['system'] != true)
                  action(LucideIcons.circleMinus, 'Eliminar de esta playlist', () async {
                    try {
                      await store.remove(playlistId!, id);
                      say('Quitada de «${playlist['name']}»');
                    } on ApiException catch (e) {
                      say(e.message);
                    }
                  }),
                action(LucideIcons.listStart, 'Reproducir a continuación', () async {
                  if (await mp.playNext(media, track)) say('«$label» sonará a continuación');
                }),
                action(LucideIcons.listPlus, 'Agregar a la fila', () async {
                  if (await mp.addToQueue(media, track)) say('«$label» agregada a la fila');
                }),
                if (mp.current != null) action(LucideIcons.listMusic, 'Ir a la fila', () => showQueue(context, media)),
                if (album != null && onOpenAlbum != null)
                  action(LucideIcons.disc3, 'Ir al álbum', () => onOpenAlbum(album)),
                if (artist != null && onOpenArtist != null)
                  action(LucideIcons.micVocal, 'Ir al artista', () => onOpenArtist(artist)),
                if (dl.isDownloading(id))
                  action(LucideIcons.x, 'Cancelar descarga', () => dl.cancel(id))
                else if (dl.has(id))
                  action(LucideIcons.smartphone, 'Quitar del teléfono', () => dl.remove(id))
                else
                  action(LucideIcons.circleArrowDown, 'Descargar al teléfono', () async {
                    await dl.download(media, track);
                    say(dl.errors[id] ?? '«$label» ya está en el teléfono');
                  }),
                action(LucideIcons.trash2, 'Eliminar del servidor', () async {
                  if (!await confirmServerDelete(context, what: label, bytes: (track['size'] as num?)?.toInt() ?? 0)) {
                    return;
                  }
                  try {
                    final freed = await media.deleteItem(id);
                    say('Eliminado · se liberaron ${fmtBytes(freed)}');
                    await onChanged();
                  } on ApiException catch (e) {
                    say(e.message);
                  }
                }, color: kBad),
                const SizedBox(height: 8),
              ],
            ),
          ),
        ),
      );
    },
  );
}

// ---------------------------------------------------------------------
// Tarjetas de la zona de playlists (arriba en Canciones)
// ---------------------------------------------------------------------

/// Tarjeta compacta (portada + nombre), como los accesos rápidos de inicio.
class PlaylistChip extends StatelessWidget {
  const PlaylistChip({super.key, required this.title, required this.leading, required this.onTap});
  final String title;
  final Widget leading;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: kSurface2.withValues(alpha: 0.72),
    borderRadius: BorderRadius.circular(6),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      child: Row(
        children: [
          SizedBox(width: 56, height: 56, child: leading),
          const SizedBox(width: 10),
          Expanded(
            child: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5, height: 1.2)),
          ),
          const SizedBox(width: 6),
        ],
      ),
    ),
  );
}

/// Zona de playlists: «Tus me gusta», las tuyas y «Crear playlist», en dos columnas.
class PlaylistsArea extends StatelessWidget {
  const PlaylistsArea({super.key, required this.media, required this.lib, required this.onChanged});
  final MediaApi media;
  final MusicLib lib;
  final Future<void> Function() onChanged;

  void _open(BuildContext context, Map<String, dynamic> p) => Navigator.push(
    context,
    MaterialPageRoute(builder: (_) => PlaylistScreen(media: media, lib: lib, playlistId: p['id'] as String, onChanged: onChanged)),
  );

  @override
  Widget build(BuildContext context) {
    final store = PlaylistStore.instance;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final liked = store.byId(PlaylistStore.liked);
        final own = store.own;
        const max = 6; // con más, «Ver todas»
        final shown = own.take(liked == null ? max - 1 : max - 2).toList();
        final tiles = <Widget>[
          if (liked != null)
            PlaylistChip(
              title: 'Tus me gusta',
              leading: PlaylistCover(playlist: liked, media: media, lib: lib, radius: 0),
              onTap: () => _open(context, liked),
            ),
          for (final p in shown)
            PlaylistChip(
              title: '${p['name']}',
              leading: PlaylistCover(playlist: p, media: media, lib: lib, radius: 0),
              onTap: () => _open(context, p),
            ),
          if (own.length > shown.length)
            PlaylistChip(
              title: 'Ver todas (${own.length})',
              leading: const ColoredBox(color: kSurface2, child: Icon(LucideIcons.libraryBig)),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => AllPlaylistsScreen(media: media, lib: lib, onChanged: onChanged)),
              ),
            ),
          PlaylistChip(
            title: 'Crear playlist',
            leading: const ColoredBox(color: kSurface2, child: Icon(LucideIcons.plus)),
            onTap: () async {
              final p = await createPlaylistDialog(context);
              if (p != null && context.mounted) _open(context, p);
            },
          ),
        ];
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: GridView.count(
            crossAxisCount: 2,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            padding: EdgeInsets.zero,
            mainAxisSpacing: 8,
            crossAxisSpacing: 8,
            childAspectRatio: 3.1,
            children: tiles,
          ),
        );
      },
    );
  }
}

/// Todas las playlists (cuando no caben en la zona de arriba).
class AllPlaylistsScreen extends StatelessWidget {
  const AllPlaylistsScreen({super.key, required this.media, required this.lib, required this.onChanged});
  final MediaApi media;
  final MusicLib lib;
  final Future<void> Function() onChanged;

  @override
  Widget build(BuildContext context) {
    final store = PlaylistStore.instance;
    return PhotoScaffold(
      appBar: AppBar(title: const Text('Tus playlists')),
      body: ListenableBuilder(
        listenable: store,
        builder: (context, _) {
          final lists = [?store.byId(PlaylistStore.liked), ...store.own];
          return ListView(
            children: [
              ListTile(
                leading: const SizedBox(
                  width: 56,
                  height: 56,
                  child: DecoratedBox(
                    decoration: BoxDecoration(color: kSurface2, borderRadius: BorderRadius.all(Radius.circular(6))),
                    child: Icon(LucideIcons.plus),
                  ),
                ),
                title: const Text('Crear playlist', style: TextStyle(fontWeight: FontWeight.w700)),
                onTap: () => createPlaylistDialog(context),
              ),
              for (final p in lists)
                ListTile(
                  leading: SizedBox(width: 56, height: 56, child: PlaylistCover(playlist: p, media: media, lib: lib)),
                  title: Text('${p['name']}', maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text('Playlist · ${plural(((p['tracks'] as List?) ?? const []).length, 'canción', 'canciones')}'),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => PlaylistScreen(media: media, lib: lib, playlistId: p['id'] as String, onChanged: onChanged),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

// ---------------------------------------------------------------------
// Pantalla de una playlist
// ---------------------------------------------------------------------

class PlaylistScreen extends StatefulWidget {
  const PlaylistScreen({
    super.key,
    required this.media,
    required this.lib,
    required this.playlistId,
    required this.onChanged,
  });
  final MediaApi media;
  final MusicLib lib;
  final String playlistId;
  final Future<void> Function() onChanged;

  @override
  State<PlaylistScreen> createState() => _PlaylistScreenState();
}

class _PlaylistScreenState extends State<PlaylistScreen> {
  final _store = PlaylistStore.instance;
  final _dl = MediaDownloads.instance;
  String _q = '';
  String _orden = 'propio';

  void _openAlbum(Map<String, dynamic> a) => Navigator.push(
    context,
    MaterialPageRoute(
      builder: (_) => AlbumScreen(media: widget.media, lib: widget.lib, album: a, onChanged: widget.onChanged),
    ),
  );

  void _openArtist(Map<String, dynamic> ar) => Navigator.push(
    context,
    MaterialPageRoute(
      builder: (_) => ArtistScreen(media: widget.media, lib: widget.lib, artist: ar, onChanged: widget.onChanged),
    ),
  );

  Future<void> _menu(Map<String, dynamic> p, List<Map<String, dynamic>> tracks) async {
    final messenger = ScaffoldMessenger.of(context);
    final mp = MusicPlayer.instance;
    final system = p['system'] == true;
    await showMediaMenu(
      context,
      title: '${p['name']}',
      extra: [
        MediaMenuAction(LucideIcons.listPlus, 'Agregar a la fila', () async {
          for (final t in tracks) {
            await mp.addToQueue(widget.media, t);
          }
          messenger.showSnackBar(const SnackBar(content: Text('Playlist agregada a la fila')));
        }),
        if (!system)
          MediaMenuAction(LucideIcons.pencil, 'Cambiar nombre', () async {
            final n = await askText(context, title: 'Cambiar nombre', initial: '${p['name']}');
            if (n == null || n.trim().isEmpty) return;
            try {
              await _store.edit(p['id'] as String, name: n.trim());
            } on ApiException catch (e) {
              messenger.showSnackBar(SnackBar(content: Text(e.message)));
            }
          }),
        if (!system)
          MediaMenuAction(LucideIcons.trash2, 'Borrar playlist', () async {
            final ok = await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: const Text('Borrar playlist'),
                content: Text('Se borra «${p['name']}». Las canciones siguen en tu música.'),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
                  FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Borrar')),
                ],
              ),
            );
            if (ok != true) return;
            try {
              await _store.delete(p['id'] as String);
              if (mounted) Navigator.pop(context);
            } on ApiException catch (e) {
              messenger.showSnackBar(SnackBar(content: Text(e.message)));
            }
          }),
      ],
      allDownloaded: tracks.isNotEmpty && tracks.every((t) => _dl.has(t['id'] as int)),
      onDownload: tracks.isEmpty ? null : () => _dl.downloadAll(widget.media, tracks),
      onRemoveLocal: () {
        for (final t in tracks) {
          _dl.remove(t['id'] as int);
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final mp = MusicPlayer.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([_store, _dl]),
      builder: (context, _) {
        final p = _store.byId(widget.playlistId);
        if (p == null) {
          return const PhotoScaffold(body: Center(child: Text('Esta playlist ya no existe')));
        }
        final all = [
          for (final id in ((p['tracks'] as List?) ?? const []).cast<int>())
            if (widget.lib.byId[id] != null) widget.lib.byId[id]!,
        ];
        final q = _q.trim().toLowerCase();
        var tracks = q.isEmpty
            ? all
            : all.where((t) => '${t['title']} ${t['artist']} ${t['album']}'.toLowerCase().contains(q)).toList();
        if (_orden != 'propio') {
          tracks = [...tracks];
          final k = _orden;
          tracks.sort((a, b) => '${a[k]}'.toLowerCase().compareTo('${b[k]}'.toLowerCase()));
        }
        final name = '${p['name']}';
        final allDown = all.isNotEmpty && all.every((t) => _dl.has(t['id'] as int));
        return PhotoScaffold(
          appBar: AppBar(),
          body: Column(
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.only(bottom: 16),
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
                      child: Row(
                        children: [
                          Expanded(
                            child: TextField(
                              onChanged: (v) => setState(() => _q = v),
                              decoration: const InputDecoration(
                                isDense: true,
                                prefixIcon: Icon(LucideIcons.search, size: 20),
                                hintText: 'Buscar en la playlist',
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          PopupMenuButton<String>(
                            tooltip: 'Ordenar',
                            initialValue: _orden,
                            onSelected: (o) => setState(() => _orden = o),
                            itemBuilder: (_) => const [
                              PopupMenuItem(value: 'propio', child: Text('Orden de la playlist')),
                              PopupMenuItem(value: 'title', child: Text('Título')),
                              PopupMenuItem(value: 'artist', child: Text('Artista')),
                              PopupMenuItem(value: 'album', child: Text('Álbum')),
                            ],
                            child: const Padding(
                              padding: EdgeInsets.all(10),
                              child: Icon(LucideIcons.arrowDownUp, size: 20),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),
                    Center(
                      child: Container(
                        width: 200,
                        height: 200,
                        decoration: const BoxDecoration(
                          boxShadow: [BoxShadow(color: Color(0x88000000), blurRadius: 30, offset: Offset(0, 12))],
                        ),
                        child: PlaylistCover(playlist: p, media: widget.media, lib: widget.lib, radius: 8),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
                      child: Text(name, style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w800)),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
                      child: Text(
                        [plural(all.length, 'canción', 'canciones'), if (all.isNotEmpty) totalLength(all)].join(' · '),
                        style: const TextStyle(color: kMuted),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 8, 16, 8),
                      child: Row(
                        children: [
                          IconButton(
                            tooltip: allDown ? 'Descargada' : 'Descargar',
                            icon: Icon(allDown ? LucideIcons.circleCheck : LucideIcons.circleArrowDown,
                                color: allDown ? context.appAccent : null),
                            onPressed: allDown || all.isEmpty ? null : () => _dl.downloadAll(widget.media, all),
                          ),
                          IconButton(icon: const Icon(LucideIcons.ellipsisVertical), onPressed: () => _menu(p, all)),
                          const Spacer(),
                          if (tracks.isNotEmpty) ...[
                            ShuffleButton(onPressed: () => mp.playList(widget.media, tracks, shuffle: true, from: name)),
                            const SizedBox(width: 4),
                            PlayCircle(size: 56, onPressed: () => mp.playList(widget.media, tracks, from: name)),
                          ],
                        ],
                      ),
                    ),
                    if (all.isEmpty)
                      const Padding(
                        padding: EdgeInsets.fromLTRB(24, 24, 24, 0),
                        child: Text(
                          'Todavía no hay canciones. En cualquier canción toca ⋮ › Agregar a playlist.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: kMuted),
                        ),
                      ),
                    for (var i = 0; i < tracks.length; i++)
                      TrackTile(
                        media: widget.media,
                        lib: widget.lib,
                        track: tracks[i],
                        playlistId: widget.playlistId,
                        onTap: () => mp.playList(widget.media, tracks, start: i, from: name),
                        onChanged: widget.onChanged,
                        onOpenAlbum: _openAlbum,
                        onOpenArtist: _openArtist,
                      ),
                  ],
                ),
              ),
              MiniPlayer(media: widget.media, lib: widget.lib),
              SizedBox(height: MediaQuery.paddingOf(context).bottom),
            ],
          ),
        );
      },
    );
  }
}

// ---------------------------------------------------------------------
// Índice A–Z al costado de la lista
// ---------------------------------------------------------------------

/// Letra con la que se agrupa un texto: A–Z (sin tildes) o # para el resto
/// (números, japonés, coreano…), que van al final como en las apps de música.
String indexLetter(String s) {
  final t = s.trim();
  if (t.isEmpty) return '#';
  const from = 'ÁÀÂÄÃÅÉÈÊËÍÌÎÏÓÒÔÖÕÚÙÛÜÑÇáàâäãåéèêëíìîïóòôöõúùûüñç';
  const to = 'AAAAAAEEEEIIIIOOOOOUUUUNCaaaaaaeeeeiiiiooooouuuunc';
  var c = t[0];
  final i = from.indexOf(c);
  if (i >= 0) c = to[i];
  c = c.toUpperCase();
  return RegExp(r'^[A-Z]$').hasMatch(c) ? c : '#';
}

/// Compara para ordenar por letras: A–Z primero, luego lo demás.
int compareIndexed(String a, String b) {
  final la = indexLetter(a), lb = indexLetter(b);
  if (la != lb) {
    if (la == '#') return 1;
    if (lb == '#') return -1;
    return la.compareTo(lb);
  }
  return a.toLowerCase().compareTo(b.toLowerCase());
}

/// Barra vertical de letras: tocar o arrastrar salta a esa letra.
class AlphabetBar extends StatefulWidget {
  const AlphabetBar({super.key, required this.available, required this.onLetter});
  final Set<String> available;
  final ValueChanged<String> onLetter;

  static const letters = ['A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'I', 'J', 'K', 'L', 'M', 'N', 'O', 'P', 'Q', 'R', 'S', 'T', 'U', 'V', 'W', 'X', 'Y', 'Z', '#'];

  @override
  State<AlphabetBar> createState() => _AlphabetBarState();
}

class _AlphabetBarState extends State<AlphabetBar> {
  String? _active;

  void _at(double dy, double h) {
    final i = (dy / h * AlphabetBar.letters.length).floor().clamp(0, AlphabetBar.letters.length - 1);
    final l = AlphabetBar.letters[i];
    if (l == _active) return;
    setState(() => _active = l);
    widget.onLetter(l);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => Stack(
      clipBehavior: Clip.none,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onVerticalDragStart: (d) => _at(d.localPosition.dy, box.maxHeight),
          onVerticalDragUpdate: (d) => _at(d.localPosition.dy, box.maxHeight),
          onVerticalDragEnd: (_) => setState(() => _active = null),
          onTapDown: (d) => _at(d.localPosition.dy, box.maxHeight),
          onTapUp: (_) => setState(() => _active = null),
          child: Container(
            width: 26,
            decoration: BoxDecoration(
              color: kSurface2.withValues(alpha: _active != null ? 0.85 : 0.55),
              borderRadius: BorderRadius.circular(13),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                for (final l in AlphabetBar.letters)
                  Text(
                    l,
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: l == _active
                          ? context.appAccent
                          : widget.available.contains(l)
                          ? kFg
                          : kMuted.withValues(alpha: 0.45),
                    ),
                  ),
              ],
            ),
          ),
        ),
        // Letra grande mientras se arrastra
        if (_active != null)
          Positioned(
            right: 40,
            top: (AlphabetBar.letters.indexOf(_active!) + 0.5) / AlphabetBar.letters.length * box.maxHeight - 32,
            child: Container(
              width: 64,
              height: 64,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: context.appAccent, borderRadius: BorderRadius.circular(32)),
              child: Text(_active!, style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w800, color: Colors.black)),
            ),
          ),
      ],
    ),
  );
}

/// Corazón de «Tus me gusta» (reproductor completo).
class LikeButton extends StatelessWidget {
  const LikeButton({super.key, required this.trackId});
  final int trackId;

  @override
  Widget build(BuildContext context) {
    final store = PlaylistStore.instance;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final on = store.isLiked(trackId);
        return IconButton(
          tooltip: on ? 'Quitar de Tus me gusta' : 'Me gusta',
          icon: Icon(on ? Icons.favorite_rounded : LucideIcons.heart, color: on ? context.appAccent : null),
          onPressed: () async {
            try {
              await store.toggleLike(trackId);
            } on ApiException catch (e) {
              if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
            }
          },
        );
      },
    );
  }
}
