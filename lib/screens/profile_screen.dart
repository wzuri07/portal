import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../api/api_client.dart';
import '../reader/reader_prefs.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'stats_screen.dart';

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  final _name = TextEditingController();
  late final AppState _appState;
  Set<int> _knownUploadedNovelIds = {};
  Set<int> _knownDownloadedNovelIds = {};
  List<Map<String, dynamic>> _books = [];

  /// false mientras no se sabe cuántas novelas hay (ni del servidor ni de la caché).
  bool _booksKnown = false;
  List<Map<String, dynamic>>? _series;

  /// null: aún no hay estadísticas (cargando o sin conexión y sin caché).
  Map<String, dynamic>? _stats;
  final Map<int, Map<String, dynamic>> _progress = {};
  bool _loading = true;
  bool _saving = false;
  int _shelfTab = 0;
  String? _error;

  /// Sin conexión: lo que se ve son los últimos datos guardados.
  bool _offline = false;
  Timer? _reconnect;

  @override
  void initState() {
    super.initState();
    _appState = context.read<AppState>();
    _name.text = _appState.profileName;
    _knownUploadedNovelIds = {..._appState.uploadedNovelIds};
    _appState.addListener(_handleUploadedNovelsChanged);
    _knownDownloadedNovelIds = _readDownloadedNovelIds();
    _appState.offline.addListener(_handleDownloadedNovelsChanged);
    _appState.api.online.addListener(_onlineChanged);
    _load();
  }

  /// Al volver la conexión se recarga sola (con un segundo de margen para no
  /// repetir si la conexión parpadea).
  void _onlineChanged() {
    if (!mounted) return;
    final online = _appState.api.online.value;
    setState(() => _offline = !online);
    _reconnect?.cancel();
    if (online) _reconnect = Timer(const Duration(seconds: 1), _load);
  }

  Set<int> _readDownloadedNovelIds() => {
    for (final book in _appState.api.store.novels())
      (book['id'] as num).toInt(),
  };

  void _handleUploadedNovelsChanged() {
    final uploadedNovelIds = _appState.uploadedNovelIds;
    if (_knownUploadedNovelIds.length == uploadedNovelIds.length &&
        _knownUploadedNovelIds.containsAll(uploadedNovelIds)) {
      return;
    }
    _knownUploadedNovelIds = {...uploadedNovelIds};
    _load();
  }

  void _handleDownloadedNovelsChanged() {
    final downloadedNovelIds = _readDownloadedNovelIds();
    if (_knownDownloadedNovelIds.length == downloadedNovelIds.length &&
        _knownDownloadedNovelIds.containsAll(downloadedNovelIds)) {
      return;
    }
    _knownDownloadedNovelIds = downloadedNovelIds;
    _load();
  }

  @override
  void dispose() {
    _appState.removeListener(_handleUploadedNovelsChanged);
    _appState.offline.removeListener(_handleDownloadedNovelsChanged);
    _appState.api.online.removeListener(_onlineChanged);
    _reconnect?.cancel();
    _name.dispose();
    super.dispose();
  }

  /// Pinta primero lo que haya en la caché (la misma que usa Biblioteca) y
  /// después pide al servidor la biblioteca, las estadísticas y las series a
  /// la vez. El progreso de cada novela llega al final.
  Future<void> _load() async {
    if (!mounted) return;
    _reconnect?.cancel();
    final api = _appState.api;
    final cache = api.cache;
    setState(() {
      if (!_booksKnown && cache.library != null) {
        _books = cache.library!;
        _booksKnown = true;
      }
      _stats ??= cache.stats;
      _series ??= cache.series;
      for (final e in cache.progress.entries) {
        _progress.putIfAbsent(e.key, () => e.value);
      }
      _offline = !api.online.value;
      _loading = true;
      _error = null;
    });
    // Trae los cambios hechos desde la web (nombre, fotos, estanterías, meta)
    // sin esperar: la pantalla se pinta con lo que ya hay.
    unawaited(_appState.syncProfile());
    Future<Object?> attempt(Future<Object?> call) =>
        call.then<Object?>((value) => value, onError: (Object e) => e);
    final results = await Future.wait([
      attempt(api.library()),
      attempt(api.stats()),
      attempt(api.series()),
    ]);
    if (!mounted) return;
    final [books, stats, series] = results;
    String? error;
    for (final r in results) {
      if (r is ApiException && !r.connection) error ??= r.message;
    }
    setState(() {
      if (books is List<Map<String, dynamic>>) {
        _books = books;
        _booksKnown = true;
      }
      if (stats is Map<String, dynamic>) {
        _stats = stats;
      } else if (stats == null) {
        _stats = const {}; // el servidor respondió, pero aún no tiene /stats
      }
      if (series is List<Map<String, dynamic>>) _series = series;
      _offline = !api.online.value;
      _error = error;
      _loading = false;
    });
    if (_booksKnown) await _loadProgress(_books);
  }

  /// Progreso de cada novela. Sin conexión solo se piden los que responden al
  /// momento (novelas guardadas o con progreso en la caché).
  Future<void> _loadProgress(List<Map<String, dynamic>> books) async {
    final api = _appState.api;
    final ids = [
      for (final book in books.take(80))
        if (api.online.value ||
            api.store.hasNovel((book['id'] as num).toInt()) ||
            api.cache.progress.containsKey((book['id'] as num).toInt()))
          (book['id'] as num).toInt(),
    ];
    final results = await Future.wait([
      for (final id in ids)
        api
            .progress(id)
            .then<Map<String, dynamic>?>((value) => value)
            .catchError((_) => null),
    ]);
    if (!mounted) return;
    setState(() {
      for (var index = 0; index < results.length; index++) {
        final value = results[index];
        if (value != null) _progress[ids[index]] = value;
      }
    });
  }

  Future<void> _saveName() async {
    final app = context.read<AppState>();
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _saving = true);
    try {
      await app.setProfileName(_name.text);
      if (!mounted) return;
      _name.text = app.profileName;
      messenger.showSnackBar(
        const SnackBar(content: Text('Nombre de perfil actualizado')),
      );
    } catch (error) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text('No se pudo guardar el nombre: $error')),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _chooseAvatarPhoto() async {
    final messenger = ScaffoldMessenger.of(context);
    final app = context.read<AppState>();
    try {
      final file = await FilePicker.pickFile(type: FileType.image);
      if (file == null || !mounted) return;
      if (await file.length() > 25 * 1024 * 1024) {
        throw const FormatException('La imagen debe pesar menos de 25 MB.');
      }
      await app.setProfileAvatar(await file.readAsBytes(), file.name);
    } catch (error) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text('No se pudo cambiar el avatar: $error')),
      );
    }
  }

  Future<void> _chooseCoverAvatar() async {
    if (_books.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Tu biblioteca todavía está vacía')),
      );
      return;
    }
    final app = context.read<AppState>();
    final novelId = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.all(16),
          children: [
            const Text(
              'Elige una portada',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 12),
            for (final book in _books)
              ListTile(
                leading: BookCover(
                  novelId: (book['id'] as num).toInt(),
                  radius: 6,
                  iconSize: 18,
                ),
                title: Text(book['title'] as String? ?? 'Novela'),
                onTap: () =>
                    Navigator.pop(context, (book['id'] as num).toInt()),
              ),
          ],
        ),
      ),
    );
    if (novelId == null || !mounted) return;
    try {
      await app.setProfileAvatarNovel(novelId);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo usar la portada: $error')),
      );
    }
  }

  Future<void> _editBook(Map<String, dynamic> book) async {
    final app = context.read<AppState>();
    final id = (book['id'] as num).toInt();
    final current = app.profileBooks[id] ?? const <String, dynamic>{};
    final noteController = TextEditingController(
      text: current['note'] as String? ?? '',
    );
    var shelf = current['shelf'] as String? ?? 'pending';
    var rating = (current['rating'] as num?)?.toInt() ?? 0;
    var favorite = current['favorite'] == true;
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text(
            book['title'] as String? ?? 'Novela',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                DropdownButtonFormField<String>(
                  initialValue: shelf,
                  decoration: const InputDecoration(labelText: 'Estantería'),
                  items: [
                    for (final entry in AppState.profileShelves.entries)
                      DropdownMenuItem(
                        value: entry.key,
                        child: Text(entry.value),
                      ),
                  ],
                  onChanged: (value) {
                    if (value != null) setDialogState(() => shelf = value);
                  },
                ),
                const SizedBox(height: 12),
                const Text('Valoración'),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 0,
                  children: [
                    for (var value = 1; value <= 5; value++)
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        onPressed: () => setDialogState(() => rating = value),
                        color: value <= rating ? kWarn : kMuted,
                        icon: Icon(
                          value <= rating ? LucideIcons.star : LucideIcons.star,
                        ),
                      ),
                  ],
                ),
                TextField(
                  controller: noteController,
                  maxLength: 140,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: 'Nota personal',
                    hintText: '¿Qué te pareció?',
                  ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: favorite,
                  onChanged: (value) => setDialogState(() => favorite = value),
                  title: const Text('En mi Top 3'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Guardar'),
            ),
          ],
        ),
      ),
    );
    if (saved == true && mounted) {
      try {
        await app.updateProfileBook(
          id,
          shelf: shelf,
          rating: rating,
          note: noteController.text,
          favorite: favorite,
        );
      } catch (error) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('No se pudo guardar la estantería: $error')),
        );
      }
    }
    noteController.dispose();
  }

  Future<void> _editGoal(int currentGoal) async {
    final controller = TextEditingController(text: '$currentGoal');
    final goal = await showDialog<int>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Meta anual'),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(
            labelText: 'Libros terminados este año',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(context, int.tryParse(controller.text)),
            child: const Text('Guardar'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (goal == null || !mounted) return;
    try {
      await context.read<AppState>().setYearlyBookGoal(goal);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo guardar la meta: $error')),
      );
    }
  }

  Future<void> _editPreferences(AppState app) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: StatefulBuilder(
          builder: (context, setSheetState) => Padding(
            padding: EdgeInsets.fromLTRB(
              20,
              0,
              20,
              MediaQuery.viewInsetsOf(context).bottom + 20,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Preferencias de lectura',
                  style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<String>(
                  initialValue: app.reader.theme,
                  decoration: const InputDecoration(
                    labelText: 'Tema del lector',
                  ),
                  items: [
                    for (final theme in ReaderTheme.all)
                      DropdownMenuItem(
                        value: theme.id,
                        child: Text(theme.label),
                      ),
                  ],
                  onChanged: (value) {
                    if (value == null) return;
                    app.updateReader((prefs) => prefs.theme = value);
                    setSheetState(() {});
                  },
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: app.reader.font,
                  decoration: const InputDecoration(labelText: 'Tipografía'),
                  items: [
                    for (final entry in ReaderPrefs.fonts.entries)
                      DropdownMenuItem(
                        value: entry.key,
                        child: Text(entry.value),
                      ),
                  ],
                  onChanged: (value) {
                    if (value == null) return;
                    app.updateReader((prefs) => prefs.font = value);
                    setSheetState(() {});
                  },
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    const Expanded(child: Text('Tamaño de letra')),
                    Text('${app.reader.fontSize.toInt()} px'),
                  ],
                ),
                Slider(
                  min: 14,
                  max: 28,
                  divisions: 14,
                  value: app.reader.fontSize,
                  onChanged: (value) {
                    app.updateReader(
                      (prefs) => prefs.fontSize = value,
                      save: false,
                    );
                    setSheetState(() {});
                  },
                  onChangeEnd: (_) => app.saveReader(),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final name = app.profileName.trim();
    final stats = _stats ?? const <String, dynamic>{};
    // Cargando sin nada que enseñar: esqueletos. Sin conexión ni caché: aviso.
    final statsState = _stats != null
        ? _DataState.ready
        : _loading
        ? _DataState.loading
        : _DataState.missing;
    final booksState = _booksKnown
        ? _DataState.ready
        : _loading
        ? _DataState.loading
        : _DataState.missing;
    final savedAt = _appState.api.cacheSavedAt;
    final downloadedBooks = _books.where((book) {
      final id = (book['id'] as num).toInt();
      return app.api.store.hasNovel(id);
    }).toList();
    final uploadedBooks = _books.where((book) {
      final id = (book['id'] as num).toInt();
      return app.uploadedNovelIds.contains(id) || _isUploadedBook(book);
    }).toList();
    final shelfBooks = _shelfTab == 0 ? downloadedBooks : uploadedBooks;
    final favorites = shelfBooks.where((book) {
      final id = (book['id'] as num).toInt();
      return app.profileBooks[id]?['favorite'] == true;
    }).toList();
    final finishedThisYear = app.profileBooks.values.where((book) {
      final finishedAt = DateTime.tryParse(book['finishedAt'] as String? ?? '');
      return finishedAt?.year == DateTime.now().year;
    }).length;
    final totalChapters = _totalChapters(stats);
    final heat = ((stats['heat'] as List?) ?? const [])
        .whereType<num>()
        .map((value) => value.toInt())
        .toList();
    final currentStreak = (stats['streak_days'] as num?)?.toInt() ?? 0;
    final bestStreak = (stats['best_streak_days'] as num?)?.toInt();
    final peakHour = (stats['peak_hour'] as num?)?.toInt();
    final top = ((stats['top'] as List?) ?? const [])
        .whereType<Map>()
        .map((entry) => Map<String, dynamic>.from(entry))
        .toList();
    final history =
        _books.where((book) {
          final id = (book['id'] as num).toInt();
          return _progress[id]?['updated_at'] != null;
        }).toList()..sort((a, b) {
          final aDate =
              _progress[(a['id'] as num).toInt()]!['updated_at'] as String;
          final bDate =
              _progress[(b['id'] as num).toInt()]!['updated_at'] as String;
          return bDate.compareTo(aDate);
        });
    final recentReading = history.take(5).toList();
    final achievementList = _achievements(
      totalChapters: totalChapters,
      streak: currentStreak,
      perDay: (stats['per_day'] as List?) ?? const [],
      finishedCount: app.profileBooks.values
          .where((book) => book['shelf'] == 'finished')
          .length,
      series: _series,
      profileBooks: app.profileBooks,
    );

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 30),
        children: [
          const ScreenTitle('Perfil', eyebrow: 'Tu historia como lector'),
          if (_offline &&
              savedAt != null &&
              (_stats != null || _booksKnown)) ...[
            const SizedBox(height: 2),
            Row(
              children: [
                const Icon(LucideIcons.cloudOff, size: 13, color: kMuted),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    'Sin conexión · datos de ${formatAgo(savedAt)}',
                    style: const TextStyle(color: kMuted, fontSize: 12),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 14),
          _ProfileHeader(
            name: name.isEmpty ? 'Lector' : name,
            joinedAt: app.profileJoinedAt,
            novelCount: _books.length,
            novelState: booksState,
            avatarPath: app.profileAvatarPath,
            avatarNovelId: app.profileAvatarNovelId,
            firstBookId: _books.isEmpty
                ? null
                : (_books.first['id'] as num).toInt(),
            nameController: _name,
            saving: _saving,
            onSaveName: _saveName,
            onChoosePhoto: _chooseAvatarPhoto,
            onChooseCover: _chooseCoverAvatar,
            onClearAvatar:
                app.profileAvatarPath == null &&
                    app.profileAvatarNovelId == null
                ? null
                : app.clearProfileAvatar,
          ),
          if (_error != null) ...[
            const SizedBox(height: 10),
            _Notice(
              text: 'Algunas estadísticas no se pudieron cargar. $_error',
            ),
          ],
          const SizedBox(height: 20),
          _SectionTitle(
            title: 'Tu lectura en números',
            action: TextButton.icon(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const StatsScreen()),
              ),
              icon: const Icon(LucideIcons.externalLink, size: 16),
              label: const Text('Ver más'),
            ),
          ),
          _MetricGrid(
            state: statsState,
            metrics: [
              _Metric(
                'Capítulos',
                totalChapters?.toString() ?? '—',
                LucideIcons.bookOpen,
              ),
              _Metric(
                'Tiempo',
                _formatHours((stats['minutes_total'] as num?)?.toInt()),
                LucideIcons.clock,
              ),
              _Metric(
                'Palabras',
                _formatInteger(stats['words_total']),
                LucideIcons.fileText,
              ),
              _Metric(
                'Racha actual',
                plural(currentStreak, 'día', 'días'),
                LucideIcons.flame,
              ),
            ],
          ),
          const SizedBox(height: 9),
          _MetricGrid(
            state: statsState,
            metrics: [
              _Metric(
                'Mejor racha',
                bestStreak == null ? '—' : '$bestStreak días',
                LucideIcons.trophy,
              ),
              _Metric(
                'Hora favorita',
                peakHour == null ? '—' : _formatHour(peakHour),
                LucideIcons.moon,
              ),
            ],
          ),
          if (statsState == _DataState.ready &&
              (stats['words_total'] == null ||
                  bestStreak == null ||
                  peakHour == null)) ...[
            const SizedBox(height: 8),
            const Text(
              'Palabras, mejor racha y hora favorita requieren datos que el servidor todavía no registra.',
              style: TextStyle(color: kMuted, fontSize: 11),
            ),
          ],
          const SizedBox(height: 14),
          _ActivityCard(
            state: statsState,
            values: heat,
            currentStreak: currentStreak,
            bestStreak: bestStreak,
          ),
          const SizedBox(height: 22),
          _SectionTitle(title: 'Estanterías personales'),
          _PersonalBookshelf(
            selectedTab: _shelfTab,
            downloadedBooks: downloadedBooks,
            uploadedBooks: uploadedBooks,
            favorites: favorites,
            profileBooks: app.profileBooks,
            onTabChanged: (index) => setState(() => _shelfTab = index),
            onEdit: _editBook,
          ),
          const SizedBox(height: 22),
          _SectionTitle(
            title: 'Meta de libros terminados',
            action: IconButton(
              tooltip: 'Editar meta',
              onPressed: () => _editGoal(app.yearlyBookGoal),
              icon: const Icon(LucideIcons.pencil),
            ),
          ),
          _GoalCard(
            completed: finishedThisYear,
            goal: app.yearlyBookGoal,
            year: DateTime.now().year,
          ),
          const SizedBox(height: 22),
          const _SectionTitle(title: 'Logros'),
          _AchievementGrid(items: achievementList),
          const SizedBox(height: 22),
          const _SectionTitle(title: 'Apariencia'),
          const _BackgroundPhotoSection(),
          const SizedBox(height: 22),
          const _SectionTitle(title: 'Resumen de lectura'),
          _YearSummary(
            top: top,
            chapters: totalChapters,
            perMonth: (stats['per_month'] as List?) ?? const [],
            completedSeries: _completedSeriesCount(_series, app.profileBooks),
          ),
          const SizedBox(height: 22),
          _SectionTitle(
            title: 'Preferencias de lectura',
            action: TextButton(
              onPressed: () => _editPreferences(app),
              child: const Text('Editar'),
            ),
          ),
          _PreferencesCard(app: app),
          const SizedBox(height: 22),
          const _SectionTitle(title: 'Historial de lectura'),
          if (recentReading.isEmpty)
            const _EmptyCard(
              icon: LucideIcons.history,
              text: 'El historial aparecerá cuando se sincronicen tus avances de lectura.',
            )
          else
            _HistoryCard(books: recentReading, progress: _progress),
        ],
      ),
    );
  }
}

int? _totalChapters(Map<String, dynamic> stats) {
  for (final key in ['chapters_total', 'chapters_read', 'total_chapters']) {
    final value = stats[key];
    if (value is num) return value.toInt();
  }
  final top = stats['top'];
  if (top is List && top.isNotEmpty) {
    return top.fold<int>(
      0,
      (total, entry) => total + ((entry['chapters'] as num?)?.toInt() ?? 0),
    );
  }
  return null;
}

String _formatHours(int? minutes) {
  if (minutes == null || minutes < 1) return '—';
  final hours = minutes / 60;
  return hours >= 10 || minutes % 60 == 0
      ? '${hours.round()} h'
      : '${hours.toStringAsFixed(1)} h';
}

/// Estado de un dato del perfil: listo, cargando (esqueleto) o sin datos.
enum _DataState { ready, loading, missing }

const _missingText = 'Sin datos sin conexión';

/// Rectángulo gris en lugar de un dato que aún está cargando.
class _Skeleton extends StatelessWidget {
  const _Skeleton({this.width, required this.height});
  final double? width;
  final double height;

  @override
  Widget build(BuildContext context) => Container(
    width: width,
    height: height,
    decoration: BoxDecoration(
      color: kFg.withValues(alpha: 0.08),
      borderRadius: BorderRadius.circular(6),
    ),
  );
}

String _formatInteger(dynamic value) =>
    value is num ? value.toInt().toString() : '—';

String _formatHour(int hour) {
  final normalized = hour.clamp(0, 23);
  final suffix = normalized < 12 ? 'a. m.' : 'p. m.';
  final display = normalized % 12 == 0 ? 12 : normalized % 12;
  return '$display $suffix';
}

String _joinedLabel(DateTime? joined) {
  if (joined == null) return 'Lector';
  const months = [
    'enero',
    'febrero',
    'marzo',
    'abril',
    'mayo',
    'junio',
    'julio',
    'agosto',
    'septiembre',
    'octubre',
    'noviembre',
    'diciembre',
  ];
  return 'Lector desde ${months[joined.month - 1]} ${joined.year}';
}

List<_Achievement> _achievements({
  required int? totalChapters,
  required int streak,
  required List perDay,
  required int finishedCount,
  required List<Map<String, dynamic>>? series,
  required Map<int, Map<String, dynamic>> profileBooks,
}) {
  final maxDay = perDay.fold<int>(
    0,
    (max, entry) => entry is List && entry.length > 1 && entry[1] is num
        ? (entry[1] as num).toInt().clamp(max, 1 << 30)
        : max,
  );
  final completedSeries = _completedSeriesCount(series, profileBooks);
  return [
    _Achievement(
      'Primera novela',
      LucideIcons.bookOpen,
      finishedCount >= 1,
      'Termina tu primer libro',
    ),
    _Achievement(
      '100 capítulos',
      LucideIcons.bookOpen,
      (totalChapters ?? 0) >= 100,
      'Lee 100 capítulos',
    ),
    _Achievement(
      'Racha de 7 días',
      LucideIcons.flame,
      streak >= 7,
      'Lee durante siete días seguidos',
    ),
    _Achievement(
      'Maratón',
      LucideIcons.zap,
      maxDay >= 50,
      'Lee 50 capítulos en un día',
    ),
    _Achievement(
      'Saga completa',
      LucideIcons.sparkles,
      completedSeries > 0,
      'Termina todos los libros de una saga',
    ),
  ];
}

int _completedSeriesCount(
  List<Map<String, dynamic>>? series,
  Map<int, Map<String, dynamic>> profileBooks,
) {
  if (series == null) return 0;
  return series.where((entry) {
    final members = entry['books'];
    if (members is! List || members.isEmpty) return false;
    return members.every((member) {
      final id = (member['novel_id'] as num?)?.toInt();
      return id != null && profileBooks[id]?['shelf'] == 'finished';
    });
  }).length;
}

bool _isUploadedBook(Map<String, dynamic> book) {
  if (book['uploaded'] == true ||
      book['is_uploaded'] == true ||
      book['uploaded_from_file'] == true) {
    return true;
  }
  final source = (book['source'] ?? book['origin'])?.toString().toLowerCase();
  return const {
    'upload',
    'uploaded',
    'user_upload',
    'file_upload',
    'manual_upload',
    'file',
    'manual',
  }.contains(source?.trim());
}

class _PersonalBookshelf extends StatelessWidget {
  const _PersonalBookshelf({
    required this.selectedTab,
    required this.downloadedBooks,
    required this.uploadedBooks,
    required this.favorites,
    required this.profileBooks,
    required this.onTabChanged,
    required this.onEdit,
  });

  final int selectedTab;
  final List<Map<String, dynamic>> downloadedBooks;
  final List<Map<String, dynamic>> uploadedBooks;
  final List<Map<String, dynamic>> favorites;
  final Map<int, Map<String, dynamic>> profileBooks;
  final ValueChanged<int> onTabChanged;
  final ValueChanged<Map<String, dynamic>> onEdit;

  @override
  Widget build(BuildContext context) {
    final books = selectedTab == 0 ? downloadedBooks : uploadedBooks;
    final emptyText = selectedTab == 0
        ? 'Las novelas descargadas para leer sin conexión aparecerán aquí.'
        : 'Las novelas que subas a la biblioteca aparecerán aquí.';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<int>(
            showSelectedIcon: false,
            segments: [
              ButtonSegment(
                value: 0,
                icon: const Icon(LucideIcons.circleCheck),
                label: Text('Descargadas · ${downloadedBooks.length}'),
              ),
              ButtonSegment(
                value: 1,
                icon: const Icon(LucideIcons.fileUp),
                label: Text('Subidas · ${uploadedBooks.length}'),
              ),
            ],
            selected: {selectedTab},
            onSelectionChanged: (value) => onTabChanged(value.first),
          ),
        ),
        const SizedBox(height: 10),
        if (favorites.isNotEmpty) ...[
          const _Subheading('Tu Top 3'),
          _BookList(
            books: favorites,
            profileBooks: profileBooks,
            onEdit: onEdit,
            favoriteMode: true,
          ),
          const SizedBox(height: 10),
        ],
        if (books.isEmpty)
          _EmptyCard(icon: LucideIcons.libraryBig, text: emptyText)
        else
          _BookList(
            books: books,
            profileBooks: profileBooks,
            onEdit: onEdit,
            maxVisibleItems: 6,
          ),
      ],
    );
  }
}

class _ProfileHeader extends StatelessWidget {
  const _ProfileHeader({
    required this.name,
    required this.joinedAt,
    required this.novelCount,
    required this.novelState,
    required this.avatarPath,
    required this.avatarNovelId,
    required this.firstBookId,
    required this.nameController,
    required this.saving,
    required this.onSaveName,
    required this.onChoosePhoto,
    required this.onChooseCover,
    required this.onClearAvatar,
  });

  final String name;
  final DateTime? joinedAt;
  final int novelCount;
  final _DataState novelState;
  final String? avatarPath;
  final int? avatarNovelId;
  final int? firstBookId;
  final TextEditingController nameController;
  final bool saving;
  final VoidCallback onSaveName;
  final VoidCallback onChoosePhoto;
  final VoidCallback onChooseCover;
  final VoidCallback? onClearAvatar;

  Future<void> _editName(BuildContext context) async {
    nameController.text = name;
    final save = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Tu nombre'),
        content: TextField(
          controller: nameController,
          autofocus: true,
          maxLength: 40,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'Nombre visible'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Guardar'),
          ),
        ],
      ),
    );
    if (save == true) onSaveName();
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [
              context.appAccent.withValues(alpha: 0.2),
              Theme.of(context).colorScheme.surface,
            ],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Stack(
              children: [
                CircleAvatar(
                  radius: 38,
                  backgroundColor: context.appAccent.withValues(alpha: 0.25),
                  backgroundImage: avatarPath == null
                      ? null
                      : FileImage(File(avatarPath!)),
                  child: avatarPath != null
                      ? null
                      : avatarNovelId != null
                      ? ClipOval(
                          child: SizedBox(
                            width: 76,
                            height: 76,
                            child: BookCover(
                              novelId: avatarNovelId!,
                              radius: 38,
                              iconSize: 24,
                            ),
                          ),
                        )
                      : Text(
                          name.characters.first.toUpperCase(),
                          style: TextStyle(
                            color: context.appAccentSoft,
                            fontSize: 30,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                ),
                Positioned(
                  right: -5,
                  bottom: -5,
                  child: PopupMenuButton<String>(
                    tooltip: 'Cambiar avatar',
                    padding: EdgeInsets.zero,
                    iconSize: 20,
                    onSelected: (value) {
                      if (value == 'photo') onChoosePhoto();
                      if (value == 'cover') onChooseCover();
                      if (value == 'clear') onClearAvatar?.call();
                    },
                    itemBuilder: (context) => [
                      const PopupMenuItem(
                        value: 'photo',
                        child: Text('Elegir foto'),
                      ),
                      PopupMenuItem(
                        value: 'cover',
                        enabled: firstBookId != null,
                        child: const Text('Usar portada de novela'),
                      ),
                      if (onClearAvatar != null)
                        const PopupMenuItem(
                          value: 'clear',
                          child: Text('Quitar imagen'),
                        ),
                    ],
                    child: CircleAvatar(
                      radius: 14,
                      backgroundColor: Theme.of(context).colorScheme.surface,
                      child: Icon(
                        LucideIcons.pencil,
                        size: 15,
                        color: context.appAccentSoft,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 21,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  if (novelState == _DataState.loading)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 2),
                      child: _Skeleton(width: 150, height: 13),
                    )
                  else
                    Text(
                      '${_joinedLabel(joinedAt)} · '
                      '${novelState == _DataState.ready ? plural(novelCount, 'novela', 'novelas') : _missingText}',
                      maxLines: 2,
                      style: const TextStyle(color: kMuted, fontSize: 12),
                    ),
                  const SizedBox(height: 6),
                  InkWell(
                    onTap: saving ? null : () => _editName(context),
                    child: Text(
                      'Editar perfil',
                      style: TextStyle(
                        color: context.appAccentSoft,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({required this.title, this.action});
  final String title;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
          ),
        ),
        ?action,
      ],
    ),
  );
}

class _Metric {
  const _Metric(this.label, this.value, this.icon);
  final String label;
  final String value;
  final IconData icon;
}

class _MetricGrid extends StatelessWidget {
  const _MetricGrid({required this.metrics, this.state = _DataState.ready});
  final List<_Metric> metrics;
  final _DataState state;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      for (var index = 0; index < metrics.length; index++) ...[
        if (index > 0) const SizedBox(width: 8),
        Expanded(
          child: Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    metrics[index].icon,
                    color: context.appAccentSoft,
                    size: 19,
                  ),
                  const SizedBox(height: 8),
                  switch (state) {
                    _DataState.ready => Text(
                      metrics[index].value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    _DataState.loading => const Padding(
                      padding: EdgeInsets.symmetric(vertical: 3),
                      child: _Skeleton(width: 44, height: 16),
                    ),
                    _DataState.missing => const SizedBox(
                      height: 22,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          _missingText,
                          maxLines: 2,
                          style: TextStyle(
                            color: kMuted,
                            fontSize: 9.5,
                            height: 1.1,
                          ),
                        ),
                      ),
                    ),
                  },
                  Text(
                    metrics[index].label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: kMuted, fontSize: 11),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    ],
  );
}

class _ActivityCard extends StatelessWidget {
  const _ActivityCard({
    this.state = _DataState.ready,
    required this.values,
    required this.currentStreak,
    required this.bestStreak,
  });
  final _DataState state;
  final List<int> values;
  final int currentStreak;
  final int? bestStreak;

  @override
  Widget build(BuildContext context) => Card(
    margin: EdgeInsets.zero,
    child: Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Actividad · últimas 13 semanas',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              if (state == _DataState.ready)
                Text(
                  '🔥 ${plural(currentStreak, 'día', 'días')}',
                  style: TextStyle(
                    color: context.appAccentSoft,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          if (state == _DataState.loading)
            const _Skeleton(height: 110)
          else if (state == _DataState.missing)
            const Text(
              _missingText,
              style: TextStyle(color: kMuted, fontSize: 12),
            )
          else if (values.isEmpty)
            const Text(
              'Aún no hay actividad registrada.',
              style: TextStyle(color: kMuted, fontSize: 12),
            )
          else
            LayoutBuilder(
              builder: (context, constraints) {
                const columns = 13;
                const spacing = 4.0;
                final cell = (constraints.maxWidth - spacing * 12) / 13;
                final paddedValues = values.length >= 91
                    ? values.sublist(values.length - 91)
                    : [...List<int>.filled(91 - values.length, 0), ...values];
                final peak = paddedValues.fold<int>(
                  1,
                  (max, value) => value > max ? value : max,
                );
                return Wrap(
                  spacing: spacing,
                  runSpacing: spacing,
                  children: [
                    for (var index = 0; index < columns * 7; index++)
                      Tooltip(
                        message: '${paddedValues[index]} capítulos',
                        child: Container(
                          width: cell,
                          height: cell,
                          decoration: BoxDecoration(
                            color: context.appAccent.withValues(
                              alpha: paddedValues[index] == 0
                                  ? 0.08
                                  : 0.2 + 0.8 * paddedValues[index] / peak,
                            ),
                            borderRadius: BorderRadius.circular(3),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          if (bestStreak case final streak?) ...[
            const SizedBox(height: 9),
            Text(
              'Mejor racha: $streak días',
              style: const TextStyle(color: kMuted, fontSize: 11),
            ),
          ],
        ],
      ),
    ),
  );
}

class _Subheading extends StatelessWidget {
  const _Subheading(this.label);
  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      label,
      style: TextStyle(
        color: context.appAccentSoft,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}

class _BookList extends StatelessWidget {
  const _BookList({
    required this.books,
    required this.profileBooks,
    required this.onEdit,
    this.favoriteMode = false,
    this.maxVisibleItems,
  });
  final List<Map<String, dynamic>> books;
  final Map<int, Map<String, dynamic>> profileBooks;
  final ValueChanged<Map<String, dynamic>> onEdit;
  final bool favoriteMode;
  final int? maxVisibleItems;

  @override
  Widget build(BuildContext context) {
    if (books.isEmpty) return const SizedBox.shrink();
    final visibleBooks = favoriteMode ? books.take(3).toList() : books;
    Widget tile(int index) {
      final book = visibleBooks[index];
      final id = (book['id'] as num).toInt();
      final detail = profileBooks[id] ?? const <String, dynamic>{};
      final rating = (detail['rating'] as num?)?.toInt() ?? 0;
      return ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 12),
        leading: SizedBox(
          width: 42,
          height: 58,
          child: BookCover(novelId: id, radius: 6, iconSize: 18),
        ),
        title: Text(
          book['title'] as String? ?? 'Novela',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 3),
            Text(
              AppState.profileShelves[detail['shelf'] as String? ??
                      'pending'] ??
                  'Pendiente',
              style: TextStyle(color: context.appAccentSoft, fontSize: 11),
            ),
            if (rating > 0)
              Row(
                children: [
                  for (var i = 0; i < rating; i++)
                    Icon(
                      LucideIcons.star,
                      size: 12,
                      color: kWarn.withValues(alpha: 0.9),
                    ),
                ],
              ),
            if ((detail['note'] as String?)?.isNotEmpty == true)
              Text(
                detail['note'] as String,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: kMuted, fontSize: 11),
              ),
          ],
        ),
        trailing: IconButton(
          tooltip: 'Editar estantería, valoración y nota',
          onPressed: () => onEdit(book),
          icon: const Icon(LucideIcons.ellipsis),
        ),
      );
    }

    if (maxVisibleItems != null) {
      final visibleCount = visibleBooks.length.clamp(0, maxVisibleItems!);
      return SizedBox(
        height: visibleCount * 104,
        child: Card(
          margin: EdgeInsets.zero,
          clipBehavior: Clip.antiAlias,
          child: ListView.separated(
            primary: false,
            physics: const ClampingScrollPhysics(),
            itemCount: visibleBooks.length,
            itemBuilder: (context, index) => tile(index),
            separatorBuilder: (_, _) =>
                const Divider(height: 1, indent: 14, endIndent: 14),
          ),
        ),
      );
    }

    return Card(
      margin: EdgeInsets.zero,
      child: Column(
        children: [
          for (var index = 0; index < visibleBooks.length; index++) ...[
            if (index > 0) const Divider(height: 1, indent: 14, endIndent: 14),
            tile(index),
          ],
        ],
      ),
    );
  }
}

class _GoalCard extends StatelessWidget {
  const _GoalCard({
    required this.completed,
    required this.goal,
    required this.year,
  });
  final int completed;
  final int goal;
  final int year;

  @override
  Widget build(BuildContext context) => Card(
    margin: EdgeInsets.zero,
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(LucideIcons.flag, color: context.appAccentSoft),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '$completed de $goal libros · $year',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(99),
            child: LinearProgressIndicator(
              minHeight: 10,
              value: (completed / goal).clamp(0, 1),
            ),
          ),
          const SizedBox(height: 7),
          const Text(
            'Solo cuentan las novelas marcadas como Terminada.',
            style: TextStyle(color: kMuted, fontSize: 11),
          ),
        ],
      ),
    ),
  );
}

class _Achievement {
  const _Achievement(this.title, this.icon, this.earned, this.hint);
  final String title;
  final IconData icon;
  final bool earned;
  final String hint;
}

class _AchievementGrid extends StatelessWidget {
  const _AchievementGrid({required this.items});
  final List<_Achievement> items;

  @override
  Widget build(BuildContext context) => GridView.count(
    crossAxisCount: 2,
    shrinkWrap: true,
    physics: const NeverScrollableScrollPhysics(),
    mainAxisSpacing: 8,
    crossAxisSpacing: 8,
    childAspectRatio: 1.55,
    children: [
      for (final item in items)
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  item.icon,
                  color: item.earned ? context.appAccentSoft : kMuted,
                  size: 23,
                ),
                const SizedBox(height: 6),
                Text(
                  item.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    color: item.earned ? kFg : kMuted,
                    fontSize: 12,
                  ),
                ),
                Text(
                  item.earned ? 'Desbloqueado' : item.hint,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: kMuted, fontSize: 10),
                ),
              ],
            ),
          ),
        ),
    ],
  );
}

class _BackgroundPhotoSection extends StatefulWidget {
  const _BackgroundPhotoSection();

  @override
  State<_BackgroundPhotoSection> createState() =>
      _BackgroundPhotoSectionState();
}

class _BackgroundPhotoSectionState extends State<_BackgroundPhotoSection> {
  bool _changing = false;

  Future<void> _choosePhoto() async {
    final app = context.read<AppState>();
    if (app.backgroundPhotoPaths.length >= AppState.maxBackgroundPhotos) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Ya guardaste el máximo de 7 imágenes')),
      );
      return;
    }
    var saved = 0;
    setState(() => _changing = true);
    try {
      final files = await FilePicker.pickFiles(type: FileType.image);
      if (files.isEmpty || !mounted) return;

      final remaining =
          AppState.maxBackgroundPhotos - app.backgroundPhotoPaths.length;
      if (files.length > remaining) {
        throw FormatException(
          'Solo puedes añadir $remaining imagen${remaining == 1 ? '' : 'es'} más (máximo 7).',
        );
      }
      for (final file in files) {
        if (await file.length() > 25 * 1024 * 1024) {
          throw FormatException(
            '${file.name} supera el límite de 25 MB por imagen.',
          );
        }
      }

      for (final file in files) {
        await app.addBackgroundPhoto(await file.readAsBytes(), file.name);
        saved++;
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Imágenes guardadas y la última quedó como fondo'),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            saved == 0
                ? 'No se pudieron guardar las imágenes: $error'
                : 'Se guardaron $saved imagen${saved == 1 ? '' : 'es'}; '
                      'el resto falló: $error',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _changing = false);
    }
  }

  Future<void> _selectPhoto(int index) async {
    try {
      await context.read<AppState>().selectBackgroundPhoto(index);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo seleccionar la imagen: $error')),
      );
    }
  }

  Future<void> _removePhoto(int index) async {
    try {
      await context.read<AppState>().removeBackgroundPhoto(index);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo quitar la imagen: $error')),
      );
    }
  }

  Future<void> _setRotation(bool enabled) async {
    try {
      await context.read<AppState>().setBackgroundRotation(enabled);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo cambiar la rotación: $error')),
      );
    }
  }

  Future<void> _resetPhoto() async {
    final app = context.read<AppState>();
    setState(() => _changing = true);
    try {
      await app.resetBackgroundPhoto();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Se restauraron la foto y la paleta originales'),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo restaurar el fondo: $error')),
      );
    } finally {
      if (mounted) setState(() => _changing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final colors = Theme.of(context).colorScheme;
    final imagePath = app.backgroundPhotoPath;
    final photoPaths = app.backgroundPhotoPaths;

    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 150,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (imagePath == null)
                  Image.asset('assets/fondo_biblioteca.jpg', fit: BoxFit.cover)
                else
                  Image.file(
                    File(imagePath),
                    fit: BoxFit.cover,
                    errorBuilder: (context, error, stackTrace) => Image.asset(
                      'assets/fondo_biblioteca.jpg',
                      fit: BoxFit.cover,
                    ),
                  ),
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.centerLeft,
                      end: Alignment.centerRight,
                      colors: [
                        kBg.withValues(alpha: 0.82),
                        kBg.withValues(alpha: 0.36),
                        Colors.transparent,
                      ],
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 230),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(
                            LucideIcons.images,
                            color: kFg,
                            size: 22,
                          ),
                          const SizedBox(height: 10),
                          const Text(
                            'Tu biblioteca, a tu estilo',
                            style: TextStyle(
                              color: kFg,
                              fontSize: 17,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            imagePath == null
                                ? 'Fondo original · 0/${AppState.maxBackgroundPhotos} imágenes'
                                : 'Fondo guardado · ${photoPaths.length}/${AppState.maxBackgroundPhotos} imágenes',
                            style: TextStyle(
                              color: kFg.withValues(alpha: 0.84),
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 15, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Colores del tema',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                    for (final color in [
                      colors.primary,
                      colors.secondary,
                      colors.tertiary,
                    ])
                      Padding(
                        padding: const EdgeInsets.only(left: 8),
                        child: Container(
                          width: 23,
                          height: 23,
                          decoration: BoxDecoration(
                            color: color,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: kFg.withValues(alpha: 0.18),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 5),
                Text(
                  'Guarda hasta 7 fondos. El tema adapta sus colores a la imagen activa.',
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: kMuted),
                ),
                if (photoPaths.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  SizedBox(
                    height: 78,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: photoPaths.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 9),
                      itemBuilder: (context, index) {
                        final selected = index == app.backgroundPhotoIndex;
                        return GestureDetector(
                          onTap: () => _selectPhoto(index),
                          child: Container(
                            width: 78,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: selected ? colors.primary : kLine,
                                width: selected ? 2 : 1,
                              ),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                Image.file(
                                  File(photoPaths[index]),
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, _, _) => ColoredBox(
                                    color: kSurface2,
                                    child: Icon(
                                      LucideIcons.imageOff,
                                      color: selected
                                          ? colors.secondary
                                          : kMuted,
                                    ),
                                  ),
                                ),
                                Align(
                                  alignment: Alignment.topRight,
                                  child: GestureDetector(
                                    onTap: () => _removePhoto(index),
                                    child: Container(
                                      margin: const EdgeInsets.all(4),
                                      padding: const EdgeInsets.all(3),
                                      decoration: const BoxDecoration(
                                        color: Color(0xCC121417),
                                        shape: BoxShape.circle,
                                      ),
                                      child: const Icon(
                                        LucideIcons.x,
                                        size: 14,
                                        color: kFg,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: app.rotateBackgroundPhotos,
                  onChanged: photoPaths.length < 2 ? null : _setRotation,
                  title: const Text('Rotar fondos automáticamente'),
                  subtitle: Text(
                    photoPaths.length < 2
                        ? 'Guarda al menos 2 imágenes para activar'
                        : 'Cambian cada 30 minutos',
                    style: const TextStyle(color: kMuted, fontSize: 12),
                  ),
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: _changing ? null : _choosePhoto,
                      icon: _changing
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(LucideIcons.imagePlus),
                      label: Text(
                        _changing
                            ? 'Guardando…'
                            : 'Añadir imagen (${photoPaths.length}/${AppState.maxBackgroundPhotos})',
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed: _changing || photoPaths.isEmpty
                          ? null
                          : _resetPhoto,
                      icon: const Icon(LucideIcons.rotateCcw),
                      label: const Text('Restablecer'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _YearSummary extends StatelessWidget {
  const _YearSummary({
    required this.top,
    required this.chapters,
    required this.perMonth,
    required this.completedSeries,
  });
  final List<Map<String, dynamic>> top;
  final int? chapters;
  final List perMonth;
  final int completedSeries;

  @override
  Widget build(BuildContext context) {
    final busiestMonth = perMonth.fold<String?>(null, (best, item) {
      final month = item is List && item.isNotEmpty
          ? item[0]?.toString()
          : item is Map
          ? item['month']?.toString()
          : null;
      final count = item is List && item.length > 1
          ? item[1]
          : item is Map
          ? item['chapters']
          : null;
      if (month == null || count is! num) return best;
      if (best == null) return month;
      final previous = perMonth.firstWhere((candidate) {
        final key = candidate is List && candidate.isNotEmpty
            ? candidate[0]?.toString()
            : candidate is Map
            ? candidate['month']?.toString()
            : null;
        return key == best;
      });
      final previousCount = previous is List
          ? previous[1] as num
          : previous['chapters'] as num;
      return count > previousCount ? month : best;
    });
    const months = [
      'enero',
      'febrero',
      'marzo',
      'abril',
      'mayo',
      'junio',
      'julio',
      'agosto',
      'septiembre',
      'octubre',
      'noviembre',
      'diciembre',
    ];
    final parsedMonth = busiestMonth == null
        ? null
        : DateTime.tryParse('$busiestMonth-01');
    final peakMonth = parsedMonth == null ? '—' : months[parsedMonth.month - 1];
    return Card(
      margin: EdgeInsets.zero,
      child: Column(
        children: [
          _SummaryRow(
            icon: LucideIcons.bookOpen,
            label: 'Novela más leída',
            value: top.isEmpty ? '—' : top.first['title'] as String? ?? '—',
          ),
          const Divider(height: 1, indent: 16, endIndent: 16),
          _SummaryRow(
            icon: LucideIcons.bookOpen,
            label: 'Capítulos (registrados)',
            value: chapters?.toString() ?? '—',
          ),
          const Divider(height: 1, indent: 16, endIndent: 16),
          _SummaryRow(
            icon: LucideIcons.calendarDays,
            label: 'Mes con más lectura',
            value: peakMonth,
          ),
          const Divider(height: 1, indent: 16, endIndent: 16),
          _SummaryRow(
            icon: LucideIcons.sparkles,
            label: 'Sagas terminadas',
            value: '$completedSeries',
          ),
          if (perMonth.isEmpty)
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 14),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'El mes con más lectura requiere estadísticas mensuales del servidor.',
                  style: TextStyle(color: kMuted, fontSize: 10),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SummaryRow extends StatelessWidget {
  const _SummaryRow({
    required this.icon,
    required this.label,
    required this.value,
  });
  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => ListTile(
    dense: true,
    leading: Icon(icon, color: context.appAccentSoft),
    title: Text(label, style: const TextStyle(fontSize: 12)),
    trailing: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 150),
      child: Text(
        value,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12),
      ),
    ),
  );
}

class _PreferencesCard extends StatelessWidget {
  const _PreferencesCard({required this.app});
  final AppState app;

  @override
  Widget build(BuildContext context) => Card(
    margin: EdgeInsets.zero,
    child: Column(
      children: [
        _SummaryRow(
          icon: LucideIcons.palette,
          label: 'Color de acento',
          value: 'Fondo actual',
        ),
        const Divider(height: 1, indent: 16, endIndent: 16),
        _SummaryRow(
          icon: LucideIcons.contrast,
          label: 'Tema del lector',
          value: app.reader.colors.label,
        ),
        const Divider(height: 1, indent: 16, endIndent: 16),
        _SummaryRow(
          icon: LucideIcons.aLargeSmall,
          label: 'Tamaño de letra',
          value: '${app.reader.fontSize.toInt()} px',
        ),
        const Divider(height: 1, indent: 16, endIndent: 16),
        _SummaryRow(
          icon: LucideIcons.type,
          label: 'Tipografía',
          value: ReaderPrefs.fonts[app.reader.font] ?? 'Serifa',
        ),
      ],
    ),
  );
}

class _HistoryCard extends StatelessWidget {
  const _HistoryCard({required this.books, required this.progress});
  final List<Map<String, dynamic>> books;
  final Map<int, Map<String, dynamic>> progress;

  @override
  Widget build(BuildContext context) => Card(
    margin: EdgeInsets.zero,
    child: Column(
      children: [
        for (var index = 0; index < books.length; index++) ...[
          if (index > 0) const Divider(height: 1, indent: 16, endIndent: 16),
          Builder(
            builder: (context) {
              final book = books[index];
              final id = (book['id'] as num).toInt();
              final saved = progress[id]!;
              final chapterNumber = (saved['chapter_number'] as num?)?.toInt();
              final updatedAt = DateTime.tryParse(
                '${saved['updated_at'] ?? ''}'.replaceFirst(' ', 'T'),
              );
              final date = updatedAt == null
                  ? 'Lectura reciente'
                  : _relativeDate(updatedAt);
              return ListTile(
                leading: Icon(LucideIcons.history, color: context.appAccentSoft),
                title: Text(
                  '$date · ${book['title'] as String? ?? 'Novela'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  chapterNumber == null
                      ? 'Retomar lectura'
                      : 'Capítulo $chapterNumber · Retomar',
                  style: const TextStyle(color: kMuted, fontSize: 12),
                ),
                trailing: const Icon(LucideIcons.play),
                onTap: () {
                  final chapterId = (saved['chapter_id'] as num?)?.toInt();
                  if (chapterId == null) return;
                  openReaderAt(
                    context,
                    novelId: id,
                    chapterId: chapterId,
                    position: (saved['position'] as num?)?.toDouble() ?? 0,
                  );
                },
              );
            },
          ),
        ],
      ],
    ),
  );
}

String _relativeDate(DateTime date) {
  final now = DateTime.now();
  final day = DateTime(date.year, date.month, date.day);
  final today = DateTime(now.year, now.month, now.day);
  final difference = today.difference(day).inDays;
  if (difference == 0) return 'Hoy';
  if (difference == 1) return 'Ayer';
  if (difference < 7) return 'Hace $difference días';
  return '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}';
}

class _EmptyCard extends StatelessWidget {
  const _EmptyCard({required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Card(
    margin: EdgeInsets.zero,
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          Icon(icon, color: context.appAccentSoft),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(color: kMuted, fontSize: 12, height: 1.4),
            ),
          ),
        ],
      ),
    ),
  );
}

class _Notice extends StatelessWidget {
  const _Notice({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: kWarn.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(12),
    ),
    child: Text(text, style: const TextStyle(color: kWarn, fontSize: 12)),
  );
}
