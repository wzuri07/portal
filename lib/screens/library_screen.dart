import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../api/api_client.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/novel_actions.dart';
import '../widgets/series_ui.dart';
import 'book_screen.dart';
import 'bookmarks_screen.dart';
import 'search_screen.dart';
import 'stats_screen.dart';

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key, required this.version, this.onExit});
  final int version;

  /// Vuelve al selector Libros / Videos / Música.
  final VoidCallback? onExit;

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  final _search = TextEditingController();
  List<Map<String, dynamic>> _items = [];
  Map<int, Map<String, dynamic>> _progress = {};
  Map<String, dynamic>? _stats;
  List<Map<String, dynamic>>? _series;
  bool _loading = true;
  bool _uploading = false;
  String? _error;

  /// Falló por conexión y no hay nada guardado que enseñar.
  bool _offlineEmpty = false;
  String? _shelfFilter;
  Timer? _debounce;

  bool get _searching => _search.text.trim().isNotEmpty;

  late final ApiClient _api;

  @override
  void initState() {
    super.initState();
    _api = context.read<AppState>().api;
    _api.online.addListener(_onlineChanged);
    _api.store.revision.addListener(_storeChanged);
    _load();
  }

  void _storeChanged() {
    if (mounted) setState(() {});
  }

  void _onlineChanged() {
    if (!mounted) return;
    // Sin conexión solo se recarga si hay algo guardado que mostrar.
    if (_api.online.value || _api.hasOfflineData) {
      _load();
    } else {
      setState(() {});
    }
  }

  @override
  void didUpdateWidget(covariant LibraryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.version != widget.version) _load();
  }

  @override
  void dispose() {
    _api.online.removeListener(_onlineChanged);
    _api.store.revision.removeListener(_storeChanged);
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (!mounted) return;
    final api = _api;
    setState(() {
      _loading = _items.isEmpty;
      _error = null;
      _offlineEmpty = false;
    });
    try {
      final data = await api.library(q: _search.text.trim());
      if (!mounted) return;
      setState(() {
        _items = data;
        _loading = false;
      });
      if (!_searching) {
        _loadExtras(data);
        _loadSeries();
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _offlineEmpty = e.connection && !api.hasOfflineData;
        _loading = false;
      });
    }
  }

  /// Progreso de cada novela y estadísticas. Si fallan, la biblioteca se ve igual.
  Future<void> _loadExtras(List<Map<String, dynamic>> books) async {
    final api = context.read<AppState>().api;
    final results = await Future.wait([
      for (final b in books.take(50))
        api
            .progress(b['id'] as int)
            .then<Map<String, dynamic>?>((p) => p)
            .catchError((_) => null),
    ]);
    if (!mounted) return;
    final progress = <int, Map<String, dynamic>>{};
    for (var i = 0; i < results.length; i++) {
      final p = results[i];
      if (p != null && p['chapter_id'] != null) {
        progress[books[i]['id'] as int] = p;
      }
    }
    setState(() => _progress = progress);
    // Sin conexión llegan las últimas guardadas (las mismas que ve Perfil).
    Map<String, dynamic>? stats;
    try {
      stats = await api.stats();
    } catch (_) {}
    if (!mounted) return;
    setState(() => _stats = stats);
  }

  /// Series del servidor; si falla (sin conexión o servidor viejo) se ven las novelas sueltas.
  Future<void> _loadSeries() async {
    try {
      final s = await _api.series();
      if (mounted) setState(() => _series = s);
    } catch (_) {}
  }

  Future<void> _changeSort() async {
    final state = context.read<AppState>();
    final v = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Ordenar biblioteca',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                ),
              ),
            ),
            for (final e in sortLabels.entries)
              ListTile(
                leading: Icon(
                  e.key == 'alpha'
                      ? LucideIcons.arrowDownAZ
                      : e.key == 'oldest'
                      ? LucideIcons.history
                      : LucideIcons.sparkles,
                ),
                title: Text(e.value),
                trailing: state.librarySort == e.key
                    ? Icon(LucideIcons.check, color: context.appAccentSoft)
                    : null,
                onTap: () => Navigator.pop(ctx, e.key),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (v != null) await state.setLibrarySort(v);
  }

  Future<void> _createSeries() async {
    if (await createSeriesFlow(context, _items)) _load();
  }

  void _onSearchChanged(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), _load);
  }

  Map<String, dynamic>? get _lastRead {
    Map<String, dynamic>? best;
    String bestAt = '';
    for (final b in _items) {
      final p = _progress[b['id'] as int];
      if (p == null) continue;
      final at = (p['updated_at'] as String?) ?? '';
      if (best == null || at.compareTo(bestAt) > 0) {
        best = b;
        bestAt = at;
      }
    }
    return best;
  }

  void _push(Widget screen) => Navigator.push(
    context,
    MaterialPageRoute(builder: (_) => screen),
  ).then((_) => _load());

  Future<void> _upload() async {
    final app = context.read<AppState>();
    final api = app.api;
    final messenger = ScaffoldMessenger.of(context);
    final List<PlatformFile> files;
    try {
      files = await FilePicker.pickFiles(type: FileType.any);
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text('No se pudo abrir el selector: $e')),
      );
      return;
    }
    if (files.isEmpty || !mounted) return;
    final file = files.first;
    final ext = file.name.contains('.')
        ? file.name.split('.').last.toLowerCase()
        : '';
    if (!['epub', 'docx', 'txt'].contains(ext)) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Formato no admitido: usa EPUB, DOCX o TXT'),
        ),
      );
      return;
    }
    final title = await _askTitle(file.name);
    if (title == null || !mounted) return;
    setState(() => _uploading = true);
    try {
      final bytes = await file.readAsBytes();
      if (bytes.length > 30 * 1024 * 1024) {
        throw ApiException('El archivo supera 30 MB');
      }
      final r = await api.upload(file.name, bytes, title: title);
      final uploadedIdValue = r['novel_id'] ?? r['id'];
      final uploadedId = uploadedIdValue is num
          ? uploadedIdValue.toInt()
          : int.tryParse(uploadedIdValue?.toString() ?? '');
      String? trackingNotice;
      if (uploadedId == null || uploadedId < 1) {
        trackingNotice =
            'El servidor no devolvió el ID; no se pudo clasificar en Subidas.';
        debugPrint(trackingNotice);
      } else {
        try {
          await app.rememberUploadedNovel(uploadedId);
        } catch (error) {
          trackingNotice = 'No se pudo guardar la clasificación: $error';
          debugPrint(trackingNotice);
        }
      }
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            '“${r['title']}” agregada con ${r['chapters']} capítulos'
            '${trackingNotice == null ? '' : '\n$trackingNotice'}',
          ),
        ),
      );
      _load();
    } on ApiException catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            e.status == 404
                ? 'El servidor aún no acepta subidas: instala la actualización web-update.'
                : e.message,
          ),
        ),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text('No se pudo leer el archivo: $e')),
      );
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<String?> _askTitle(String filename) {
    final ctl = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Subir novela'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(filename, style: const TextStyle(color: kMuted)),
            const SizedBox(height: 12),
            TextField(
              controller: ctl,
              decoration: const InputDecoration(
                labelText: 'Título (opcional)',
                hintText: 'Se toma del archivo si lo dejas vacío',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctl.text),
            child: const Text('Subir'),
          ),
        ],
      ),
    );
  }

  String get _greeting {
    final h = DateTime.now().hour;
    if (h < 12) return 'Buenos días';
    if (h < 19) return 'Buenas tardes';
    return 'Buenas noches';
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 12, 0),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _greeting.toUpperCase(),
                      style: const TextStyle(
                        fontSize: 11,
                        letterSpacing: 1.6,
                        fontWeight: FontWeight.w800,
                        color: kSand,
                      ),
                    ),
                    const Text(
                      'Biblioteca',
                      style: TextStyle(
                        fontSize: 30,
                        height: 1.15,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -0.6,
                      ),
                    ),
                    // Racha y semana en una línea (las cifras completas
                    // están en Perfil y en Estadísticas).
                    if (_stats case final stats?)
                      Text(
                        '🔥 ${plural((stats['streak_days'] as num?)?.toInt() ?? 0, 'día', 'días')}'
                        ' · ${(stats['chapters_week'] as num?)?.toInt() ?? 0} caps. esta semana',
                        style: const TextStyle(fontSize: 12, color: kMuted),
                      ),
                  ],
                ),
              ),
              IconButton.filledTonal(
                tooltip: 'Subir novela',
                onPressed: _uploading ? null : _upload,
                icon: const Icon(LucideIcons.fileUp),
              ),
              if (widget.onExit != null)
                IconButton(
                  tooltip: 'Cambiar de sección',
                  icon: const Icon(LucideIcons.layoutGrid),
                  onPressed: widget.onExit,
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
          child: TextField(
            controller: _search,
            onChanged: _onSearchChanged,
            textInputAction: TextInputAction.search,
            onSubmitted: (q) {
              if (q.trim().isEmpty) return;
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => SearchScreen(initialQuery: q.trim()),
                ),
              );
            },
            decoration: InputDecoration(
              hintText: 'Filtrar por título · Enter busca por tema',
              prefixIcon: Icon(
                LucideIcons.search,
                color: context.appAccentSoft,
              ),
              fillColor: kSurface.withValues(alpha: 0.72),
              isDense: true,
            ),
          ),
        ),
        if (_uploading) const LinearProgressIndicator(minHeight: 2),
        Expanded(child: _body()),
      ],
    );
  }

  Widget _body() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_offlineEmpty) return _OfflineEmpty(onRetry: _load);
    if (_error != null) return ErrorRetry(message: _error!, onRetry: _load);

    final last = _searching ? null : _lastRead;
    final appState = context.watch<AppState>();
    final filteredItems = _shelfFilter == null
        ? _items
        : _items.where((book) {
            final id = (book['id'] as num).toInt();
            return appState.profileBooks[id]?['shelf'] == _shelfFilter;
          }).toList();
    final entries = _searching
        ? [for (final b in filteredItems) LibraryEntry.book(b)]
        : buildLibraryEntries(filteredItems, _series, appState.librarySort);
    return RefreshIndicator(
      onRefresh: _load,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          if (!_searching)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (last != null) ...[
                      _ContinueCard(
                        book: last,
                        progress: _progress[last['id'] as int]!,
                        onDone: _load,
                      ),
                      const SizedBox(height: 10),
                    ],
                    // Filtros y accesos en una sola fila deslizable.
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          FilterChip(
                            label: const Text('Todas'),
                            selected: _shelfFilter == null,
                            onSelected: (_) =>
                                setState(() => _shelfFilter = null),
                          ),
                          for (final entry
                              in AppState.profileShelves.entries) ...[
                            const SizedBox(width: 7),
                            FilterChip(
                              label: Text(entry.value),
                              selected: _shelfFilter == entry.key,
                              onSelected: (_) => setState(
                                () => _shelfFilter = _shelfFilter == entry.key
                                    ? null
                                    : entry.key,
                              ),
                            ),
                          ],
                          Container(
                            width: 1,
                            height: 24,
                            margin: const EdgeInsets.symmetric(horizontal: 10),
                            color: kLine,
                          ),
                          _ShortcutChip(
                            icon: LucideIcons.fileSearch,
                            tooltip: 'Buscar por tema',
                            onPressed: () => _push(const SearchScreen()),
                          ),
                          const SizedBox(width: 7),
                          _ShortcutChip(
                            icon: LucideIcons.bookmark,
                            tooltip: 'Marcadores',
                            onPressed: () => _push(const BookmarksScreen()),
                          ),
                          const SizedBox(width: 7),
                          _ShortcutChip(
                            icon: LucideIcons.trendingUp,
                            tooltip: 'Estadísticas',
                            onPressed: () => _push(const StatsScreen()),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        // Título y número juntos; los botones quedan a la derecha.
                        Expanded(
                          child: Row(
                            children: [
                              const Flexible(
                                child: Text(
                                  'Tu biblioteca',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 18,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: context.appAccent.withValues(
                                    alpha: 0.18,
                                  ),
                                  borderRadius: BorderRadius.circular(99),
                                ),
                                child: Text(
                                  '${filteredItems.length}',
                                  style: TextStyle(
                                    color: context.appAccentSoft,
                                    fontWeight: FontWeight.w800,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        TextButton.icon(
                          onPressed: _changeSort,
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                          ),
                          icon: const Icon(LucideIcons.arrowUpDown, size: 18),
                          label: Text(switch (context
                              .watch<AppState>()
                              .librarySort) {
                            'oldest' => 'Antiguas',
                            'alpha' => 'A–Z',
                            _ => 'Recientes',
                          }),
                        ),
                        IconButton(
                          tooltip: 'Crear serie',
                          visualDensity: VisualDensity.compact,
                          onPressed: _items.length < 2 ? null : _createSeries,
                          icon: const Icon(LucideIcons.layers, color: kSand),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          if (filteredItems.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    _searching
                        ? 'No hay novelas que coincidan con este filtro.'
                        : _items.isEmpty
                        ? 'Aún no hay libros. Súbelos con el botón de arriba.'
                        : 'No hay novelas en esta estantería todavía.',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: kMuted),
                  ),
                ),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              sliver: SliverGrid(
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  // Portadas pequeñas (3 por fila) para que se vea la foto de fondo.
                  maxCrossAxisExtent: 130,
                  childAspectRatio: 0.48,
                  crossAxisSpacing: 12,
                  mainAxisSpacing: 14,
                ),
                delegate: SliverChildBuilderDelegate((context, i) {
                  final e = entries[i];
                  if (e.isSeries) {
                    return SeriesCard(
                      entry: e,
                      onChanged: _load,
                      progress: _progress,
                    );
                  }
                  final id = e.book!['id'] as int;
                  return _BookCard(
                    book: e.book!,
                    onReturn: _load,
                    reading: ReadingState.of(
                      e.book!,
                      _progress[id],
                      shelf: appState.profileBooks[id]?['shelf'] as String?,
                    ),
                  );
                }, childCount: entries.length),
              ),
            ),
        ],
      ),
    );
  }
}

/// Continuar leyendo, en una sola fila compacta (≈ 76 dp de alto).
class _ContinueCard extends StatelessWidget {
  const _ContinueCard({
    required this.book,
    required this.progress,
    required this.onDone,
  });
  final Map<String, dynamic> book;
  final Map<String, dynamic> progress;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final id = book['id'] as int;
    final number = (progress['chapter_number'] as num?)?.toInt();
    final total = (book['chapters_total'] as num?)?.toInt() ?? 0;
    final reading = ReadingState.of(book, progress);
    return Glass(
      radius: 12,
      opacity: 0,
      border: false,
      glow: context.appAccent,
      child: Material(
      color: Colors.transparent,
      child: Ink(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              context.appAccent.withValues(alpha: 0.16),
              kSurface.withValues(alpha: 0.5),
            ],
          ),
          border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () async {
            if (unavailableOffline(context, book)) {
              showNotSavedOffline(context);
              return;
            }
            await openReaderAt(
              context,
              novelId: id,
              chapterId: progress['chapter_id'] as int,
              position: (progress['position'] as num?)?.toDouble() ?? 0,
            );
            onDone();
          },
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Row(
              children: [
                SizedBox(
                  width: 40,
                  height: 56,
                  child: BookCover(novelId: id, radius: 7, iconSize: 18),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'CONTINUAR LEYENDO',
                        style: TextStyle(
                          fontSize: 10,
                          height: 1.2,
                          letterSpacing: 1.3,
                          fontWeight: FontWeight.w800,
                          color: context.appAccentSoft,
                        ),
                      ),
                      Text(
                        book['title'] as String? ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 14,
                          height: 1.3,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      Text(
                        number != null
                            ? 'Cap. $number de $total'
                            : plural(total, 'capítulo', 'capítulos'),
                        style: const TextStyle(
                          color: kMuted,
                          fontSize: 12,
                          height: 1.3,
                        ),
                      ),
                      const SizedBox(height: 4),
                      ReadingBar(state: reading),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: context.appAccent,
                    shape: BoxShape.circle,
                    boxShadow: accentGlow(context.appAccent),
                  ),
                  child: Icon(
                    LucideIcons.play,
                    color: kOnAccent,
                    size: 26,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
    );
  }
}

/// Acceso de la fila de filtros: solo icono, con su nombre en el tooltip.
class _ShortcutChip extends StatelessWidget {
  const _ShortcutChip({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });
  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => ActionChip(
    tooltip: tooltip,
    padding: const EdgeInsets.symmetric(horizontal: 4),
    labelPadding: EdgeInsets.zero,
    label: Icon(icon, size: 19, color: context.appAccentSoft),
    onPressed: onPressed,
  );
}

/// Sin conexión, sin lista guardada y sin novelas en el teléfono.
class _OfflineEmpty extends StatelessWidget {
  const _OfflineEmpty({required this.onRetry});
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(LucideIcons.cloudOff, size: 46, color: kCoral),
            const SizedBox(height: 14),
            const Text(
              'No hay conexión con tu servidor',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 8),
            const Text(
              'Conéctate a la red de tu servidor. Para leer sin '
              'conexión, guarda novelas desde su ficha (Guardar para leer '
              'sin conexión).',
              textAlign: TextAlign.center,
              style: TextStyle(color: kMuted, height: 1.4),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: onRetry,
              icon: const Icon(LucideIcons.refreshCw),
              label: const Text('Reintentar'),
            ),
          ],
        ),
      ),
    );
  }
}

class _BookCard extends StatelessWidget {
  const _BookCard({
    required this.book,
    required this.onReturn,
    required this.reading,
  });
  final Map<String, dynamic> book;
  final VoidCallback onReturn;
  final ReadingState reading;

  /// "Cap. 3 de 10", "10 capítulos" o "Terminada", y lo que falta descargar.
  String _caption(int total, int have) {
    if (book['offline'] == true) return '$have en el teléfono';
    final base = reading.finished
        ? 'Terminada'
        : reading.chapter != null
        ? 'Cap. ${reading.chapter} de $total'
        : plural(total, 'capítulo', 'capítulos');
    final missing = total - have;
    return missing > 0 ? '$base · $missing por descargar' : base;
  }

  @override
  Widget build(BuildContext context) {
    final id = book['id'] as int;
    final total = (book['chapters_total'] as num?)?.toInt() ?? 0;
    final have = (book['chapters_downloaded'] as num?)?.toInt() ?? 0;
    final unavailable = unavailableOffline(context, book);
    final title = book['title'] as String? ?? '';
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: unavailable
          ? () => showNotSavedOffline(context)
          : () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => BookScreen(book: book)),
            ).then((_) => onReturn()),
      onLongPress: unavailable
          ? () => showNotSavedOffline(context)
          : () async {
              final change = await showNovelActions(context, book);
              if (change != NovelChange.none) onReturn();
            },
      child: Opacity(
        opacity: unavailable ? 0.45 : 1,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x66000000),
                      blurRadius: 14,
                      offset: Offset(0, 6),
                    ),
                  ],
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    BookCover(novelId: id, radius: 12, title: title),
                    if (context.read<AppState>().api.store.hasNovel(id))
                      Positioned(
                        right: 6,
                        top: 6,
                        child: CircleAvatar(
                          radius: 12,
                          backgroundColor: kBg.withValues(alpha: 0.8),
                          child: Icon(
                            LucideIcons.circleCheck,
                            size: 18,
                            color: context.appAccentSoft,
                          ),
                        ),
                      )
                    else if (unavailable)
                      const Positioned(
                        right: 6,
                        top: 6,
                        child: CloudOffBadge(),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 13,
                height: 1.2,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              _caption(total, have),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                color: reading.finished ? kOk : kMuted,
              ),
            ),
            if (total > 0) ...[
              const SizedBox(height: 6),
              ReadingBar(state: reading),
            ],
          ],
        ),
      ),
    );
  }
}
