import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:provider/provider.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../api/api_client.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'media_api.dart';
import 'media_common.dart';
import 'media_downloads.dart';

/// Sección Videos: películas y series (anime con temporadas) de tu servidor.
class VideosHome extends StatefulWidget {
  const VideosHome({super.key, required this.onExit});

  /// Vuelve al selector Libros / Videos / Música.
  final VoidCallback onExit;

  @override
  State<VideosHome> createState() => _VideosHomeState();
}

class _VideosHomeState extends State<VideosHome> {
  int _tab = 0;
  Map<String, dynamic>? _data;
  String? _error;
  bool _loading = true;
  late final MediaApi _media = MediaApi(context.read<AppState>().api);
  final _dl = MediaDownloads.instance;

  @override
  void initState() {
    super.initState();
    _dl.init();
    _load();
  }

  Future<Map<String, dynamic>?> _load() async {
    setState(() {
      _loading = _data == null;
      _error = null;
    });
    try {
      final d = await _media.videos();
      if (!mounted) return d;
      setState(() {
        _data = d;
        _loading = false;
      });
      return d;
    } on ApiException catch (e) {
      if (!mounted) return null;
      setState(() {
        _loading = false;
        _error = e.status == 404
            ? 'Tu servidor todavía no tiene la sección de videos.'
            : e.message;
        if (e.connection && _data == null) _tab = 3; // sin conexión: Descargas
      });
      return null;
    }
  }

  void _play(List<Map<String, dynamic>> list, int index) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => VideoPlayerScreen(media: _media, items: list, index: index),
      ),
    );
    _load();
  }

  void _openSeries(Map<String, dynamic> s) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => SeriesScreen(media: _media, series: s, reload: _load),
      ),
    );
    _load();
  }

  /// Película o episodio suelto: lista de reproducción con lo que hay alrededor.
  void _playItem(Map<String, dynamic> it) {
    final data = _data;
    if (data != null && it['series_id'] != null) {
      for (final s in (data['series'] as List).cast<Map<String, dynamic>>()) {
        if (s['id'] != it['series_id']) continue;
        for (final season in (s['seasons'] as List).cast<Map<String, dynamic>>()) {
          final eps = (season['episodes'] as List).cast<Map<String, dynamic>>();
          final i = eps.indexWhere((e) => e['id'] == it['id']);
          if (i >= 0) return _play(eps, i);
        }
      }
    }
    _play([it], 0);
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
            child: Column(
              children: [
                ValueListenableBuilder<bool>(
                  valueListenable: api.online,
                  builder: (_, online, _) => online
                      ? const SizedBox.shrink()
                      : MediaOfflineNote(
                          text: 'Sin conexión · puedes ver lo descargado · toca para reintentar',
                          onRetry: () async {
                            if (await api.probe(force: true)) _load();
                          },
                        ),
                ),
                Expanded(child: _body()),
              ],
            ),
          ),
        ),
        bottomNavigationBar: GlassNavigationBar(
          selectedIndex: _tab,
          onDestinationSelected: (i) => setState(() => _tab = i),
          destinations: const [
            NavigationDestination(
              icon: Icon(LucideIcons.house),
              selectedIcon: Icon(LucideIcons.house),
              label: 'Inicio',
            ),
            NavigationDestination(
              icon: Icon(LucideIcons.clapperboard),
              selectedIcon: Icon(LucideIcons.clapperboard),
              label: 'Series',
            ),
            NavigationDestination(
              icon: Icon(LucideIcons.film),
              selectedIcon: Icon(LucideIcons.film),
              label: 'Películas',
            ),
            NavigationDestination(
              icon: Icon(LucideIcons.circleArrowDown),
              selectedIcon: Icon(LucideIcons.circleArrowDown),
              label: 'Descargas',
            ),
          ],
        ),
      ),
    );
  }

  Widget _header(String title) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 12, 8, 8),
    child: Row(
      children: [
        Expanded(child: ScreenTitle(title, eyebrow: 'Videos')),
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
    final data = _data;
    if (data == null) {
      return Column(
        children: [
          _header('Videos'),
          Expanded(child: ErrorRetry(message: _error ?? 'No se pudo cargar', onRetry: _load)),
        ],
      );
    }
    final series = (data['series'] as List).cast<Map<String, dynamic>>();
    final movies = (data['movies'] as List).cast<Map<String, dynamic>>();
    return RefreshIndicator(
      onRefresh: _load,
      child: switch (_tab) {
        1 => _seriesGrid(series),
        2 => _moviesGrid(movies),
        _ => _homeTab(data, series),
      },
    );
  }

  Widget _empty(String text) => ListView(
    children: [
      _header('Videos'),
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 60, 24, 0),
        child: Column(
          children: [
            const Icon(LucideIcons.clapperboard, size: 48, color: kMuted),
            const SizedBox(height: 12),
            Text(text, textAlign: TextAlign.center, style: const TextStyle(color: kMuted)),
          ],
        ),
      ),
    ],
  );

  Widget _homeTab(Map<String, dynamic> data, List<Map<String, dynamic>> series) {
    final cont = (data['continue'] as List).cast<Map<String, dynamic>>();
    final recent = (data['recent'] as List).cast<Map<String, dynamic>>();
    if (recent.isEmpty) {
      return _empty(
        'Todavía no hay videos.\nEn la PC, pon tus archivos en '
        'la carpeta de videos de tu servidor.',
      );
    }
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        _header('Videos'),
        if (cont.isNotEmpty) ...[
          _rowTitle('Continuar viendo'),
          _landscapeRow(cont),
        ],
        _rowTitle('Agregados recientemente'),
        _landscapeRow(recent),
        if (series.isNotEmpty) ...[
          _rowTitle('Series'),
          SizedBox(
            height: 210,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: series.length,
              separatorBuilder: (_, _) => const SizedBox(width: 12),
              itemBuilder: (_, i) => SizedBox(width: 120, child: _posterCard(series[i])),
            ),
          ),
        ],
      ],
    );
  }

  Widget _rowTitle(String t) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
    child: Text(t, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
  );

  Widget _landscapeRow(List<Map<String, dynamic>> items) => SizedBox(
    height: 150,
    child: ListView.separated(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      itemCount: items.length,
      separatorBuilder: (_, _) => const SizedBox(width: 12),
      itemBuilder: (_, i) => SizedBox(width: 200, child: _landscapeCard(items[i])),
    ),
  );

  String _label(Map<String, dynamic> it) {
    if (it['kind'] == 'episode') {
      final ep = it['episode'];
      return '${it['series']} · ${ep != null ? 'E${ep.toString().padLeft(2, '0')}' : it['title']}';
    }
    return '${it['title']}';
  }

  Widget _landscapeCard(Map<String, dynamic> it) {
    final p = it['progress'] as Map<String, dynamic>?;
    final dur = (it['duration'] as num?) ?? 0;
    final frac = p != null && dur > 0 ? (p['position'] as num) / dur : null;
    final id = it['id'] as int;
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => _playItem(it),
      onLongPress: () => _itemMenu(it),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 16 / 9,
            child: Stack(
              fit: StackFit.expand,
              children: [
                MediaImage(
                  url: it['has_thumb'] == true ? _media.thumbUrl(id) : null,
                  headers: _media.headers,
                ),
                if (frac != null)
                  Positioned(left: 6, right: 6, bottom: 6, child: WatchBar(value: frac.toDouble())),
                const Center(
                  child: Icon(LucideIcons.circlePlay, size: 36, color: Colors.white70),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Text(_label(it), maxLines: 1, overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600)),
          Text(fmtDuration(it['duration'] as num?),
              style: const TextStyle(fontSize: 12, color: kMuted)),
        ],
      ),
    );
  }

  Widget _posterCard(Map<String, dynamic> s) => InkWell(
    borderRadius: BorderRadius.circular(8),
    onTap: () => _openSeries(s),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AspectRatio(
          aspectRatio: 2 / 3,
          child: MediaImage(
            url: s['has_poster'] == true ? _media.posterUrl(s['id'] as String) : null,
            headers: _media.headers,
            icon: LucideIcons.clapperboard,
          ),
        ),
        const SizedBox(height: 6),
        Text('${s['title']}', maxLines: 1, overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w600)),
        Text(plural(s['episodes'] as int, 'episodio', 'episodios'),
            style: const TextStyle(fontSize: 12, color: kMuted)),
      ],
    ),
  );

  Widget _seriesGrid(List<Map<String, dynamic>> series) {
    if (series.isEmpty) {
      return _empty('No hay series. Pon cada serie en Para subir\\Series\\<Nombre>\\Temporada 1.');
    }
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(child: _header('Series')),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          sliver: SliverGrid.builder(
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              mainAxisSpacing: 14,
              crossAxisSpacing: 12,
              childAspectRatio: 0.52,
            ),
            itemCount: series.length,
            itemBuilder: (_, i) => _posterCard(series[i]),
          ),
        ),
      ],
    );
  }

  Widget _moviesGrid(List<Map<String, dynamic>> movies) {
    if (movies.isEmpty) return _empty('No hay películas. Ponlas en Para subir\\Peliculas.');
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(child: _header('Películas')),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          sliver: SliverGrid.builder(
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              mainAxisSpacing: 14,
              crossAxisSpacing: 12,
              childAspectRatio: 1.15,
            ),
            itemCount: movies.length,
            itemBuilder: (_, i) => _landscapeCard(movies[i]),
          ),
        ),
      ],
    );
  }

  Widget _downloadsTab() => ListenableBuilder(
    listenable: _dl,
    builder: (context, _) {
      final items = _dl.items(music: false);
      return ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          _header('Descargas'),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text(
              items.isEmpty
                  ? 'No hay videos en el teléfono. Usa ⋮ › Descargar al teléfono en un episodio o película.'
                  : '${plural(items.length, 'video', 'videos')} · ${fmtBytes(_dl.bytes(music: false))} en el teléfono',
              style: const TextStyle(color: kMuted),
            ),
          ),
          for (final it in items)
            ListTile(
              leading: SizedBox(
                width: 96,
                child: AspectRatio(
                  aspectRatio: 16 / 9,
                  child: MediaImage(localPath: _dl.localImage(it['id'] as int), radius: 6),
                ),
              ),
              title: Text(_label(it), maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text('${fmtDuration(it['duration'] as num?)} · ${fmtBytes(it['size'] as num?)}'),
              onTap: () => _play(items, items.indexOf(it)),
              trailing: IconButton(
                icon: const Icon(LucideIcons.ellipsisVertical),
                onPressed: () => _itemMenu(it),
              ),
            ),
        ],
      );
    },
  );

  Future<void> _itemMenu(Map<String, dynamic> it) => videoItemMenu(
    context,
    media: _media,
    item: it,
    label: _label(it),
    onChanged: _load,
  );
}

/// Menú ⋮ de un episodio o película (también lo usa la ficha de serie).
Future<void> videoItemMenu(
  BuildContext context, {
  required MediaApi media,
  required Map<String, dynamic> item,
  required String label,
  required Future<void> Function() onChanged,
}) {
  final dl = MediaDownloads.instance;
  final id = item['id'] as int;
  final messenger = ScaffoldMessenger.of(context);
  return showMediaMenu(
    context,
    title: label,
    downloaded: dl.has(id),
    downloading: dl.isDownloading(id),
    extra: [
      MediaMenuAction(
        LucideIcons.folderInput,
        'Mover a…',
        () async {
          final ok = await showMoveVideoDialog(context, media: media, item: item);
          if (ok == true) await onChanged();
        },
      ),
    ],
    onDownload: () async {
      messenger.showSnackBar(SnackBar(content: Text('Descargando «$label»…')));
      await dl.download(media, item);
      final err = dl.errors[id];
      messenger.showSnackBar(
        SnackBar(content: Text(err ?? '«$label» ya está en el teléfono')),
      );
    },
    onCancel: () => dl.cancel(id),
    onRemoveLocal: () => dl.remove(id),
    onDeleteServer: () async {
      if (!await confirmServerDelete(
        context,
        what: label,
        bytes: (item['size'] as num?)?.toInt() ?? 0,
      )) {
        return;
      }
      try {
        final freed = await media.deleteItem(id);
        messenger.showSnackBar(
          SnackBar(content: Text('Eliminado · se liberaron ${fmtBytes(freed)}')),
        );
        await onChanged();
      } on ApiException catch (e) {
        messenger.showSnackBar(SnackBar(content: Text(e.message)));
      }
    },
  );
}

/// Diálogo para cambiar serie, temporada y/o convertir película ↔ episodio.
/// Devuelve true si se guardó algún cambio.
Future<bool?> showMoveVideoDialog(
  BuildContext context, {
  required MediaApi media,
  required Map<String, dynamic> item,
}) {
  return showDialog<bool>(
    context: context,
    builder: (ctx) => _MoveVideoDialog(media: media, item: item),
  );
}

class _MoveVideoDialog extends StatefulWidget {
  const _MoveVideoDialog({required this.media, required this.item});
  final MediaApi media;
  final Map<String, dynamic> item;

  @override
  State<_MoveVideoDialog> createState() => _MoveVideoDialogState();
}

class _MoveVideoDialogState extends State<_MoveVideoDialog> {
  late String _kind;
  late final TextEditingController _seriesCtrl;
  late final TextEditingController _seasonCtrl;
  late final TextEditingController _titleCtrl;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _kind = (widget.item['kind'] as String?) ?? 'movie';
    _seriesCtrl = TextEditingController(text: widget.item['series'] as String? ?? '');
    _seasonCtrl = TextEditingController(
      text: '${(widget.item['season'] as num?)?.toInt() ?? 1}',
    );
    _titleCtrl = TextEditingController(text: widget.item['title'] as String? ?? '');
  }

  @override
  void dispose() {
    _seriesCtrl.dispose();
    _seasonCtrl.dispose();
    _titleCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final id = widget.item['id'] as int;
    final series = _seriesCtrl.text.trim();
    final season = int.tryParse(_seasonCtrl.text.trim());
    final title = _titleCtrl.text.trim();
    if (_kind == 'episode' && series.isEmpty) {
      setState(() => _error = 'Escribe el nombre de la serie');
      return;
    }
    setState(() { _saving = true; _error = null; });
    try {
      await widget.media.moveItem(
        id,
        kind: _kind,
        series: _kind == 'episode' ? series : null,
        season: _kind == 'episode' ? (season ?? 1) : null,
        title: title.isEmpty ? null : title,
      );
      if (mounted) Navigator.pop(context, true);
    } on ApiException catch (e) {
      if (mounted) setState(() { _saving = false; _error = e.message; });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Mover a…'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'episode', label: Text('Serie')),
                ButtonSegment(value: 'movie',   label: Text('Película')),
              ],
              selected: {_kind},
              onSelectionChanged: (v) => setState(() => _kind = v.first),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _titleCtrl,
              decoration: const InputDecoration(labelText: 'Título (opcional)'),
            ),
            if (_kind == 'episode') ...[
              const SizedBox(height: 12),
              TextField(
                controller: _seriesCtrl,
                decoration: const InputDecoration(labelText: 'Nombre de la serie'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _seasonCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Temporada'),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: const TextStyle(color: kBad)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: _saving
              ? const SizedBox(width: 18, height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Text('Guardar'),
        ),
      ],
    );
  }
}

/// Ficha de una serie: temporadas y episodios.
class SeriesScreen extends StatefulWidget {
  const SeriesScreen({
    super.key,
    required this.media,
    required this.series,
    required this.reload,
  });
  final MediaApi media;
  final Map<String, dynamic> series;
  final Future<Map<String, dynamic>?> Function() reload;

  @override
  State<SeriesScreen> createState() => _SeriesScreenState();
}

class _SeriesScreenState extends State<SeriesScreen> {
  late Map<String, dynamic> _s = widget.series;
  int _seasonIndex = 0;
  final _dl = MediaDownloads.instance;

  List<Map<String, dynamic>> get _seasons =>
      (_s['seasons'] as List).cast<Map<String, dynamic>>();

  List<Map<String, dynamic>> get _episodes => _seasons.isEmpty
      ? const []
      : (_seasons[_seasonIndex.clamp(0, _seasons.length - 1)]['episodes'] as List)
            .cast<Map<String, dynamic>>();

  Future<void> _refresh() async {
    final d = await widget.reload();
    if (!mounted || d == null) return;
    final match = (d['series'] as List).cast<Map<String, dynamic>>().where(
      (x) => x['id'] == _s['id'],
    );
    if (match.isEmpty) {
      Navigator.pop(context); // ya no queda nada de la serie
      return;
    }
    setState(() {
      _s = match.first;
      _seasonIndex = _seasonIndex.clamp(0, _seasons.length - 1);
    });
  }

  Future<void> _play(int index) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => VideoPlayerScreen(media: widget.media, items: _episodes, index: index),
      ),
    );
    _refresh();
  }

  String _epLabel(Map<String, dynamic> e) {
    final n = e['episode'];
    final t = '${e['title']}';
    final code = n != null ? 'E${n.toString().padLeft(2, '0')}' : '';
    return t.startsWith('Episodio') || code.isEmpty ? (code.isEmpty ? t : code) : '$code · $t';
  }

  /// Siguiente episodio por ver de la temporada elegida.
  int _nextIndex() {
    final eps = _episodes;
    final started = eps.indexWhere((e) {
      final p = e['progress'] as Map<String, dynamic>?;
      return p != null && p['watched'] != true && (p['position'] as num) > 5;
    });
    if (started >= 0) return started;
    final unwatched = eps.indexWhere((e) {
      final p = e['progress'] as Map<String, dynamic>?;
      return p == null || p['watched'] != true;
    });
    return unwatched >= 0 ? unwatched : 0;
  }

  Future<void> _seasonMenu() async {
    final season = _seasons[_seasonIndex]['season'] as int;
    final eps = _episodes;
    final seasonBytes = eps.fold<int>(0, (s, e) => s + ((e['size'] as num?)?.toInt() ?? 0));
    final messenger = ScaffoldMessenger.of(context);
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(LucideIcons.download),
              title: Text('Descargar temporada $season al teléfono'),
              subtitle: Text('${plural(eps.length, 'episodio', 'episodios')} · ${fmtBytes(seasonBytes)}'),
              onTap: () {
                Navigator.pop(ctx);
                _dl.downloadAll(widget.media, eps);
              },
            ),
            ListTile(
              leading: const Icon(LucideIcons.smartphone),
              title: Text('Quitar temporada $season del teléfono'),
              onTap: () {
                Navigator.pop(ctx);
                for (final e in eps) {
                  _dl.remove(e['id'] as int);
                }
              },
            ),
            ListTile(
              leading: const Icon(LucideIcons.trash2, color: kBad),
              title: Text('Eliminar temporada $season del servidor', style: const TextStyle(color: kBad)),
              onTap: () => _deleteServer(ctx, messenger, season: season, count: eps.length, bytes: seasonBytes),
            ),
            if (_seasons.length > 1)
              ListTile(
                leading: const Icon(LucideIcons.trash2, color: kBad),
                title: const Text('Eliminar la serie entera del servidor', style: TextStyle(color: kBad)),
                onTap: () => _deleteServer(ctx, messenger,
                    count: _s['episodes'] as int, bytes: (_s['bytes'] as num).toInt()),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Future<void> _deleteServer(
    BuildContext sheet,
    ScaffoldMessengerState messenger, {
    int? season,
    required int count,
    required int bytes,
  }) async {
    Navigator.pop(sheet);
    final what = season == null ? '${_s['title']}' : '${_s['title']} · temporada $season';
    if (!await confirmServerDelete(context, what: what, bytes: bytes, count: count)) return;
    try {
      final freed = await widget.media.deleteSeries(_s['id'] as String, season: season);
      messenger.showSnackBar(SnackBar(content: Text('Eliminado · se liberaron ${fmtBytes(freed)}')));
      await _refresh();
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final eps = _episodes;
    final next = eps.isEmpty ? 0 : _nextIndex();
    final nextEp = eps.isEmpty ? null : eps[next];
    final started = nextEp != null &&
        ((nextEp['progress'] as Map?)?['position'] as num? ?? 0) > 5;
    return PhotoScaffold(
      appBar: AppBar(
        title: Text('${_s['title']}'),
        actions: [
          IconButton(icon: const Icon(LucideIcons.ellipsisVertical), onPressed: _seasonMenu),
        ],
      ),
      body: ListenableBuilder(
        listenable: _dl,
        builder: (context, _) => ListView(
          padding: const EdgeInsets.only(bottom: 32),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  SizedBox(
                    width: 110,
                    child: AspectRatio(
                      aspectRatio: 2 / 3,
                      child: MediaImage(
                        url: _s['has_poster'] == true ? widget.media.posterUrl(_s['id'] as String) : null,
                        headers: widget.media.headers,
                        icon: LucideIcons.clapperboard,
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${plural(_seasons.length, 'temporada', 'temporadas')} · '
                          '${plural(_s['episodes'] as int, 'episodio', 'episodios')}',
                          style: const TextStyle(color: kMuted),
                        ),
                        Text(fmtBytes(_s['bytes'] as num?), style: const TextStyle(color: kMuted)),
                        const SizedBox(height: 12),
                        if (nextEp != null)
                          FilledButton.icon(
                            style: FilledButton.styleFrom(backgroundColor: kCoral, foregroundColor: Colors.white),
                            onPressed: () => _play(next),
                            icon: const Icon(LucideIcons.play),
                            label: Text(
                              '${started ? 'Continuar' : 'Ver'} ${nextEp['episode'] != null ? 'E${nextEp['episode'].toString().padLeft(2, '0')}' : ''}',
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (_seasons.length > 1)
              SizedBox(
                height: 44,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  itemCount: _seasons.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 8),
                  itemBuilder: (_, i) => ChoiceChip(
                    label: Text('Temporada ${_seasons[i]['season']}'),
                    selected: i == _seasonIndex,
                    onSelected: (_) => setState(() => _seasonIndex = i),
                  ),
                ),
              ),
            for (var i = 0; i < eps.length; i++) _episodeTile(eps[i], i),
          ],
        ),
      ),
    );
  }

  Widget _episodeTile(Map<String, dynamic> e, int i) {
    final id = e['id'] as int;
    final p = e['progress'] as Map<String, dynamic>?;
    final dur = (e['duration'] as num?) ?? 0;
    final watched = p?['watched'] == true;
    final frac = p != null && dur > 0 && !watched ? (p['position'] as num) / dur : null;
    return InkWell(
      onTap: () => _play(i),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: [
            SizedBox(
              width: 128,
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    MediaImage(
                      url: e['has_thumb'] == true ? widget.media.thumbUrl(id) : null,
                      headers: widget.media.headers,
                      localPath: _dl.localImage(id),
                      radius: 6,
                    ),
                    if (frac != null)
                      Positioned(left: 4, right: 4, bottom: 4, child: WatchBar(value: frac.toDouble())),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_epLabel(e), maxLines: 2, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      Text(fmtDuration(dur), style: const TextStyle(fontSize: 12, color: kMuted)),
                      if (watched) ...[
                        const SizedBox(width: 6),
                        const Icon(LucideIcons.circleCheck, size: 14, color: kOk),
                      ],
                      const SizedBox(width: 6),
                      DownloadBadge(downloaded: _dl.has(id), progress: _dl.progressOf(id)),
                    ],
                  ),
                ],
              ),
            ),
            IconButton(
              icon: const Icon(LucideIcons.ellipsisVertical),
              onPressed: () => videoItemMenu(
                context,
                media: widget.media,
                item: e,
                label: '${_s['title']} · ${_epLabel(e)}',
                onChanged: _refresh,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Reproductor de video (media_kit = motor mpv). Reproduce MKV, MP4, HEVC,
/// varias pistas de audio y subtítulos ASS con estilo. Pide el archivo al
/// servidor por partes (Range), o lo abre del teléfono si está descargado.
class VideoPlayerScreen extends StatefulWidget {
  const VideoPlayerScreen({
    super.key,
    required this.media,
    required this.items,
    required this.index,
  });
  final MediaApi media;
  final List<Map<String, dynamic>> items;
  final int index;

  @override
  State<VideoPlayerScreen> createState() => _VideoPlayerScreenState();
}

class _VideoPlayerScreenState extends State<VideoPlayerScreen> {
  late final Player _player = Player();
  late final VideoController _controller = VideoController(_player);
  late int _index = widget.index;
  Map<String, dynamic>? _details;
  bool _defaultsApplied = false;
  Timer? _saveTimer;
  Timer? _nextTimer;
  int _nextCountdown = 0;
  final List<StreamSubscription> _subs = [];

  Map<String, dynamic> get _item => widget.items[_index];
  bool get _hasNext => _index + 1 < widget.items.length;

  @override
  void initState() {
    super.initState();
    SystemChrome.setPreferredOrientations([]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _subs.add(_player.stream.tracks.listen((_) => _applyDefaults()));
    _subs.add(_player.stream.completed.listen((done) {
      if (done) _onCompleted();
    }));
    _saveTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (_player.state.playing) _saveProgress();
    });
    _open();
  }

  Future<void> _open() async {
    _nextTimer?.cancel();
    setState(() {
      _nextCountdown = 0;
      _defaultsApplied = false;
      _details = null;
    });
    final id = _item['id'] as int;
    final local = MediaDownloads.instance.localPath(id);
    final p = _item['progress'] as Map<String, dynamic>?;
    final dur = (_item['duration'] as num?)?.toDouble() ?? 0;
    var start = (p?['position'] as num?)?.toDouble() ?? 0;
    if (p?['watched'] == true || start < 5 || (dur > 0 && start > dur - 10)) start = 0;
    await _player.open(
      Media(
        local ?? widget.media.streamUrl(id),
        httpHeaders: local == null ? widget.media.headers : null,
        start: Duration(seconds: start.round()),
      ),
    );
    try {
      final d = await widget.media.item(id);
      if (mounted) setState(() => _details = d);
      _applyDefaults();
    } catch (_) {
      // Sin conexión (video descargado): se usan las pistas del archivo.
    }
  }

  /// Audio japonés y subtítulos en español si existen (lo normal en anime).
  Future<void> _applyDefaults() async {
    if (_defaultsApplied) return;
    final tracks = _player.state.tracks;
    final audio = tracks.audio.where((t) => t.id != 'auto' && t.id != 'no').toList();
    if (audio.isEmpty) return;
    _defaultsApplied = true;
    bool isLang(String? l, List<String> codes) =>
        l != null && codes.any((c) => l.toLowerCase().startsWith(c));
    final jp = audio.where((t) => isLang(t.language, ['ja', 'jpn']));
    if (jp.isNotEmpty) await _player.setAudioTrack(jp.first);
    final subs = tracks.subtitle.where((t) => t.id != 'auto' && t.id != 'no').toList();
    final es = subs.where((t) => isLang(t.language, ['es', 'spa']));
    if (es.isNotEmpty) {
      await _player.setSubtitleTrack(es.first);
      return;
    }
    // Subtítulos sueltos (.srt/.ass subidos junto al video).
    final ext = _externalSubs();
    if (ext.isNotEmpty) {
      final pick = ext.firstWhere(
        (s) => isLang(s['lang'] as String?, ['es', 'spa']),
        orElse: () => ext.first,
      );
      await _loadExternal(pick);
    } else if (subs.isNotEmpty) {
      await _player.setSubtitleTrack(subs.first);
    }
  }

  List<Map<String, dynamic>> _externalSubs() =>
      ((_details?['subs_list'] as List?) ?? const [])
          .cast<Map<String, dynamic>>()
          .where((s) => s['embedded'] == false && (s['ass'] == true || s['vtt'] == true))
          .toList();

  Future<void> _loadExternal(Map<String, dynamic> s) async {
    try {
      final t = await widget.media.ticket();
      final ext = s['ass'] == true ? 'ass' : 'vtt';
      final url = widget.media.withTicket(
        widget.media.subUrl(_item['id'] as int, s['n'] as int, ext),
        t,
      );
      await _player.setSubtitleTrack(
        SubtitleTrack.uri(url, title: '${s['title'] ?? s['lang']}', language: s['lang'] as String?),
      );
    } catch (_) {}
  }

  Future<void> _saveProgress() async {
    final pos = _player.state.position.inMilliseconds / 1000;
    final dur = _player.state.duration.inMilliseconds / 1000;
    if (dur <= 0) return;
    try {
      await widget.media.saveProgress(_item['id'] as int, pos, dur);
    } catch (_) {
      // Sin conexión: no pasa nada, se guardará la próxima vez.
    }
  }

  void _onCompleted() {
    _saveProgress();
    if (!_hasNext) return;
    setState(() => _nextCountdown = 8);
    _nextTimer?.cancel();
    _nextTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      if (_nextCountdown <= 1) {
        t.cancel();
        _goNext();
      } else {
        setState(() => _nextCountdown--);
      }
    });
  }

  Future<void> _goNext() async {
    _nextTimer?.cancel();
    if (!_hasNext) return;
    await _saveProgress();
    setState(() => _index++);
    await _open();
  }

  Future<void> _tracksSheet() async {
    final tracks = _player.state.tracks;
    final current = _player.state.track;
    final audio = tracks.audio.where((t) => t.id != 'auto' && t.id != 'no').toList();
    final subs = tracks.subtitle.where((t) => t.id != 'auto').toList();
    final ext = _externalSubs();
    String name(String? title, String? lang, String fallback) =>
        [title, lang].where((x) => x != null && x.isNotEmpty).join(' · ').ifEmpty(fallback);
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 4),
              child: Text('Audio', style: TextStyle(fontWeight: FontWeight.w800)),
            ),
            for (final (i, a) in audio.indexed)
              ListTile(
                leading: Icon(a == current.audio ? LucideIcons.circleDot : LucideIcons.circle),
                title: Text(name(a.title, a.language, 'Pista ${i + 1}')),
                onTap: () {
                  Navigator.pop(ctx);
                  _player.setAudioTrack(a);
                },
              ),
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 12, 20, 4),
              child: Text('Subtítulos', style: TextStyle(fontWeight: FontWeight.w800)),
            ),
            for (final (i, s) in subs.indexed)
              ListTile(
                leading: Icon(s == current.subtitle ? LucideIcons.circleDot : LucideIcons.circle),
                title: Text(s.id == 'no' ? 'Sin subtítulos' : name(s.title, s.language, 'Subtítulos ${i + 1}')),
                onTap: () {
                  Navigator.pop(ctx);
                  _player.setSubtitleTrack(s);
                },
              ),
            for (final s in ext)
              ListTile(
                leading: const Icon(LucideIcons.captions),
                title: Text('${s['title'] ?? s['lang']} (archivo aparte)'),
                onTap: () {
                  Navigator.pop(ctx);
                  _loadExternal(s);
                },
              ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _nextTimer?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    _saveProgress().whenComplete(() {});
    _player.dispose();
    SystemChrome.setPreferredOrientations([]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  String get _title {
    final it = _item;
    if (it['kind'] == 'episode') {
      final ep = it['episode'];
      return '${it['series']}${ep != null ? ' · E${ep.toString().padLeft(2, '0')}' : ''}';
    }
    return '${it['title']}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = MaterialVideoControlsThemeData(
      seekBarPositionColor: kCoral,
      seekBarThumbColor: kCoral,
      topButtonBar: [
        MaterialCustomButton(
          icon: const Icon(LucideIcons.arrowLeft),
          onPressed: () => Navigator.maybePop(context),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            _title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700),
          ),
        ),
        MaterialCustomButton(
          icon: const Icon(LucideIcons.captions),
          onPressed: _tracksSheet,
        ),
      ],
      bottomButtonBar: [
        const MaterialPositionIndicator(),
        const Spacer(),
        if (_hasNext)
          MaterialCustomButton(
            icon: const Icon(LucideIcons.skipForward),
            onPressed: _goNext,
          ),
      ],
    );
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          MaterialVideoControlsTheme(
            normal: theme,
            fullscreen: theme,
            child: Video(controller: _controller, controls: MaterialVideoControls),
          ),
          if (_nextCountdown > 0 && _hasNext)
            Positioned(
              right: 24,
              bottom: 90,
              child: Material(
                color: Colors.black87,
                borderRadius: BorderRadius.circular(10),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      FilledButton.icon(
                        style: FilledButton.styleFrom(backgroundColor: kCoral, foregroundColor: Colors.white),
                        onPressed: _goNext,
                        icon: const Icon(LucideIcons.skipForward),
                        label: Text('Siguiente: E${(widget.items[_index + 1]['episode'] ?? _index + 2).toString().padLeft(2, '0')} ($_nextCountdown)'),
                      ),
                      const SizedBox(width: 8),
                      TextButton(
                        onPressed: () {
                          _nextTimer?.cancel();
                          setState(() => _nextCountdown = 0);
                        },
                        child: const Text('Cancelar'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}
