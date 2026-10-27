import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../api/api_client.dart';
import '../screens/book_screen.dart';
import '../state/app_state.dart';
import '../theme.dart';
import 'common.dart';

/// Elemento de la cuadrícula de la biblioteca: una novela suelta o una serie.
class LibraryEntry {
  LibraryEntry.book(Map<String, dynamic> b)
    : book = b,
      series = null,
      books = [b];
  LibraryEntry.series(this.series, this.books) : book = null;

  final Map<String, dynamic>? book;
  final String? series;

  /// Novelas de la serie en su orden (o la novela suelta).
  final List<Map<String, dynamic>> books;

  bool get isSeries => series != null;
  String get title => series ?? (book!['title'] as String? ?? '');

  String _added(Map<String, dynamic> b) => (b['added_at'] as String?) ?? '';

  String get newestAdded =>
      books.map(_added).reduce((a, b) => a.compareTo(b) >= 0 ? a : b);
  String get oldestAdded =>
      books.map(_added).reduce((a, b) => a.compareTo(b) <= 0 ? a : b);
  int get maxId =>
      books.map((b) => b['id'] as int).reduce((a, b) => a > b ? a : b);
  int get minId =>
      books.map((b) => b['id'] as int).reduce((a, b) => a < b ? a : b);
}

const sortLabels = {
  'newest': 'Más recientes',
  'oldest': 'Más antiguas',
  'alpha': 'Alfabético (A–Z)',
};

/// Agrupa [books] según [series] y ordena el resultado con [sort].
List<LibraryEntry> buildLibraryEntries(
  List<Map<String, dynamic>> books,
  List<Map<String, dynamic>>? series,
  String sort,
) {
  final byId = {for (final b in books) b['id'] as int: b};
  final used = <int>{};
  final entries = <LibraryEntry>[];
  for (final s in series ?? const <Map<String, dynamic>>[]) {
    final members = <Map<String, dynamic>>[];
    for (final m in (s['books'] as List).cast<Map<String, dynamic>>()) {
      final b = byId[(m['novel_id'] as num).toInt()];
      if (b != null && used.add(b['id'] as int)) members.add(b);
    }
    if (members.isNotEmpty) {
      entries.add(LibraryEntry.series(s['name'] as String, members));
    }
  }
  for (final b in books) {
    if (!used.contains(b['id'] as int)) entries.add(LibraryEntry.book(b));
  }
  int cmp(LibraryEntry a, LibraryEntry b) {
    switch (sort) {
      case 'oldest':
        final c = a.oldestAdded.compareTo(b.oldestAdded);
        return c != 0 ? c : a.minId.compareTo(b.minId);
      case 'alpha':
        return a.title.toLowerCase().compareTo(b.title.toLowerCase());
      default:
        final c = b.newestAdded.compareTo(a.newestAdded);
        return c != 0 ? c : b.maxId.compareTo(a.maxId);
    }
  }

  entries.sort(cmp);
  return entries;
}

/// Tarjeta de una serie: portadas apiladas, nombre y número de libros.
/// Con [progress], la barra es la del libro de la saga que se está leyendo.
class SeriesCard extends StatelessWidget {
  const SeriesCard({
    super.key,
    required this.entry,
    required this.onChanged,
    this.progress = const {},
  });
  final LibraryEntry entry;
  final VoidCallback onChanged;
  final Map<int, Map<String, dynamic>> progress;

  @override
  Widget build(BuildContext context) {
    final covers = entry.books.take(3).toList();
    final total = entry.books.fold<int>(
      0,
      (n, b) => n + ((b['chapters_total'] as num?)?.toInt() ?? 0),
    );
    final profileBooks = context.watch<AppState>().profileBooks;
    String? shelfOf(Map<String, dynamic> b) =>
        profileBooks[b['id'] as int]?['shelf'] as String?;
    // El libro de la saga leído más recientemente.
    Map<String, dynamic>? current;
    var currentAt = '';
    for (final b in entry.books) {
      final at = progress[b['id'] as int]?['updated_at'] as String?;
      if (at != null && (current == null || at.compareTo(currentAt) > 0)) {
        current = b;
        currentAt = at;
      }
    }
    final allFinished = entry.books.every((b) => shelfOf(b) == 'finished');
    final reading = allFinished
        ? const ReadingState(finished: true)
        : current == null
        ? const ReadingState()
        : ReadingState.of(
            current,
            progress[current['id'] as int],
            shelf: shelfOf(current),
          );
    final caption = allFinished
        ? 'Serie terminada · ${plural(entry.books.length, 'libro', 'libros')}'
        : current != null && reading.chapter != null
        ? 'Libro ${entry.books.indexOf(current) + 1} · '
              'Cap. ${reading.chapter} de ${current['chapters_total'] ?? 0}'
        : 'Serie · ${plural(entry.books.length, 'libro', 'libros')} · $total cap.';
    // Sin conexión, atenuada si ningún libro de la saga está en el teléfono.
    final unavailable = entry.books.every(
      (b) => unavailableOffline(context, b),
    );
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () async {
        if (unavailable) {
          showNotSavedOffline(context);
          return;
        }
        final changed = await Navigator.push<bool>(
          context,
          MaterialPageRoute(
            builder: (_) =>
                SeriesScreen(name: entry.series!, books: entry.books),
          ),
        );
        if (changed == true) onChanged();
      },
      child: Opacity(
        opacity: unavailable ? 0.45 : 1,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: LayoutBuilder(
                builder: (context, c) {
                  final step = 8.0;
                  final w = c.maxWidth - step * (covers.length - 1);
                  final h = c.maxHeight - step * (covers.length - 1);
                  return Stack(
                    children: [
                      for (var i = covers.length - 1; i >= 0; i--)
                        Positioned(
                          left: step * i,
                          top: step * (covers.length - 1 - i),
                          width: w,
                          height: h,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: kBg, width: 1.5),
                              boxShadow: const [
                                BoxShadow(
                                  color: Color(0x66000000),
                                  blurRadius: 10,
                                  offset: Offset(0, 4),
                                ),
                              ],
                            ),
                            child: BookCover(
                              novelId: covers[i]['id'] as int,
                              radius: 13,
                              title: covers[i]['title'] as String?,
                            ),
                          ),
                        ),
                      if (unavailable)
                        const Positioned(
                          right: 6,
                          top: 6,
                          child: CloudOffBadge(),
                        ),
                      Positioned(
                        left: 8,
                        bottom: 8 + step * 0,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: kBg.withValues(alpha: 0.85),
                            borderRadius: BorderRadius.circular(99),
                            border: Border.all(
                              color: kSand.withValues(alpha: 0.6),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                LucideIcons.layers,
                                size: 14,
                                color: kSand,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                '${entry.books.length}',
                                style: const TextStyle(
                                  color: kSand,
                                  fontWeight: FontWeight.w800,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
            const SizedBox(height: 8),
            Text(
              entry.series!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w700, height: 1.2),
            ),
            const SizedBox(height: 2),
            Text(
              caption,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                color: reading.finished ? kOk : kSand,
              ),
            ),
            const SizedBox(height: 6),
            ReadingBar(state: reading),
          ],
        ),
      ),
    );
  }
}

/// Elige novelas de [books] (con casillas). Devuelve los ids en el orden en que se marcaron.
Future<List<int>?> pickBooks(
  BuildContext context, {
  required List<Map<String, dynamic>> books,
  required String title,
  Set<int> initial = const {},
}) {
  final chosen = <int>[...initial];
  return showModalBottomSheet<List<int>>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setSheet) => SafeArea(
        child: SizedBox(
          height: MediaQuery.of(ctx).size.height * 0.75,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    FilledButton(
                      onPressed: chosen.isEmpty
                          ? null
                          : () => Navigator.pop(ctx, chosen),
                      child: Text('Listo (${chosen.length})'),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: ListView.builder(
                  itemCount: books.length,
                  itemBuilder: (ctx, i) {
                    final b = books[i];
                    final id = b['id'] as int;
                    final on = chosen.contains(id);
                    return CheckboxListTile(
                      value: on,
                      onChanged: (v) => setSheet(
                        () => v == true ? chosen.add(id) : chosen.remove(id),
                      ),
                      secondary: SizedBox(
                        width: 36,
                        height: 52,
                        child: BookCover(novelId: id, radius: 6, iconSize: 16),
                      ),
                      title: Text(
                        b['title'] as String? ?? '',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: on
                          ? Text(
                              'Libro ${chosen.indexOf(id) + 1}',
                              style: TextStyle(
                                color: context.appAccentSoft,
                                fontSize: 12,
                              ),
                            )
                          : null,
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

Future<String?> askSeriesName(
  BuildContext context, {
  String initial = '',
  String title = 'Nueva serie',
}) {
  final ctl = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: ctl,
        autofocus: true,
        textCapitalization: TextCapitalization.sentences,
        decoration: const InputDecoration(
          labelText: 'Nombre de la serie',
          hintText: 'Ej.: Lord of Mysteries',
        ),
        onSubmitted: (v) => Navigator.pop(ctx, v),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, ctl.text),
          child: const Text('Guardar'),
        ),
      ],
    ),
  );
}

/// Flujo "Crear serie": nombre y luego qué novelas entran (en orden de lectura).
Future<bool> createSeriesFlow(
  BuildContext context,
  List<Map<String, dynamic>> books,
) async {
  final api = context.read<AppState>().api;
  final messenger = ScaffoldMessenger.of(context);
  final name = (await askSeriesName(context))?.trim();
  if (name == null || name.isEmpty || !context.mounted) return false;
  final ids = await pickBooks(
    context,
    books: books,
    title: 'Libros de "$name" · márcalos en orden de lectura',
  );
  if (ids == null || ids.isEmpty) return false;
  try {
    await api.saveSeries(name, ids);
    messenger.showSnackBar(
      SnackBar(content: Text('Serie "$name" creada con ${ids.length} libros')),
    );
    return true;
  } on ApiException catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(e.message)));
    return false;
  }
}

/// Desde las acciones de una novela: elegir una serie existente o crear una nueva.
Future<bool> addBookToSeriesFlow(
  BuildContext context,
  Map<String, dynamic> book,
) async {
  final api = context.read<AppState>().api;
  final messenger = ScaffoldMessenger.of(context);
  List<Map<String, dynamic>> existing = const [];
  try {
    existing = await api.series() ?? const [];
  } on ApiException catch (_) {}
  if (!context.mounted) return false;
  final pick = await showModalBottomSheet<String>(
    context: context,
    builder: (ctx) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(
              'Añadir a una serie',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
            ),
          ),
          ListTile(
            leading: const Icon(LucideIcons.plus),
            title: const Text('Serie nueva…'),
            onTap: () => Navigator.pop(ctx, ''),
          ),
          for (final s in existing)
            ListTile(
              leading: const Icon(LucideIcons.layers),
              title: Text(s['name'] as String),
              subtitle: Text(
                plural((s['books'] as List).length, 'libro', 'libros'),
              ),
              onTap: () => Navigator.pop(ctx, s['name'] as String),
            ),
        ],
      ),
    ),
  );
  if (pick == null || !context.mounted) return false;
  var name = pick;
  if (name.isEmpty) {
    name = (await askSeriesName(context))?.trim() ?? '';
    if (name.isEmpty) return false;
  }
  try {
    await api.setBookSeries(book['id'] as int, name);
    messenger.showSnackBar(SnackBar(content: Text('Añadida a "$name"')));
    return true;
  } on ApiException catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(e.message)));
    return false;
  }
}

/// Pantalla de una serie: sus libros en orden, para reordenar, añadir o quitar.
class SeriesScreen extends StatefulWidget {
  const SeriesScreen({super.key, required this.name, required this.books});
  final String name;
  final List<Map<String, dynamic>> books;

  @override
  State<SeriesScreen> createState() => _SeriesScreenState();
}

class _SeriesScreenState extends State<SeriesScreen> {
  late String _name = widget.name;
  late final List<Map<String, dynamic>> _books = [...widget.books];
  bool _changed = false;
  bool _busy = false;

  ApiClient get _api => context.read<AppState>().api;

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _busy = true);
    try {
      await action();
      _changed = true;
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveOrder() => _run(
    () => _api.saveSeries(_name, [for (final b in _books) b['id'] as int]),
  );

  Future<void> _rename() async {
    final n = (await askSeriesName(
      context,
      initial: _name,
      title: 'Renombrar serie',
    ))?.trim();
    if (n == null || n.isEmpty || n == _name) return;
    await _run(() async {
      await _api.renameSeries(_name, n);
      setState(() => _name = n);
    });
  }

  Future<void> _addBooks() async {
    List<Map<String, dynamic>> all;
    try {
      all = await _api.library();
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
      return;
    }
    if (!mounted) return;
    final have = {for (final b in _books) b['id'] as int};
    final others = all.where((b) => !have.contains(b['id'] as int)).toList();
    if (others.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No hay más novelas para añadir')),
      );
      return;
    }
    final ids = await pickBooks(
      context,
      books: others,
      title: 'Añadir a "$_name"',
    );
    if (ids == null || ids.isEmpty) return;
    final added = [
      for (final id in ids) others.firstWhere((b) => b['id'] == id),
    ];
    setState(() => _books.addAll(added));
    await _saveOrder();
  }

  Future<void> _remove(Map<String, dynamic> b) async {
    await _run(() => _api.removeBookSeries(b['id'] as int));
    setState(() => _books.remove(b));
    if (_books.isEmpty && mounted) Navigator.pop(context, true);
  }

  Future<void> _ungroup() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Deshacer serie'),
        content: const Text(
          'Los libros vuelven a aparecer sueltos en la biblioteca. No se borra ninguna novela.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Deshacer'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _run(() => _api.deleteSeries(_name));
    if (mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.pop(context, _changed);
      },
      child: PhotoScaffold(
        appBar: AppBar(
          title: Text(_name, overflow: TextOverflow.ellipsis),
          actions: [
            IconButton(
              tooltip: 'Añadir libros',
              onPressed: _busy ? null : _addBooks,
              icon: const Icon(LucideIcons.bookPlus),
            ),
            PopupMenuButton<String>(
              onSelected: (v) => v == 'rename' ? _rename() : _ungroup(),
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'rename', child: Text('Renombrar serie')),
                PopupMenuItem(value: 'ungroup', child: Text('Deshacer serie')),
              ],
            ),
          ],
          bottom: _busy
              ? const PreferredSize(
                  preferredSize: Size.fromHeight(2),
                  child: LinearProgressIndicator(minHeight: 2),
                )
              : null,
        ),
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Text(
                'Mantén pulsado y arrastra para cambiar el orden de lectura.',
                style: TextStyle(color: kMuted, fontSize: 13),
              ),
            ),
            Expanded(
              child: ReorderableListView.builder(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                itemCount: _books.length,
                onReorderItem: (from, to) {
                  setState(() => _books.insert(to, _books.removeAt(from)));
                  _saveOrder();
                },
                itemBuilder: (context, i) {
                  final b = _books[i];
                  final id = b['id'] as int;
                  final unavailable = unavailableOffline(context, b);
                  return Card(
                    key: ValueKey(id),
                    margin: const EdgeInsets.symmetric(vertical: 5),
                    child: Opacity(
                      opacity: unavailable ? 0.45 : 1,
                      child: ListTile(
                        contentPadding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
                        leading: SizedBox(
                          width: 42,
                          height: 60,
                          child: BookCover(
                            novelId: id,
                            radius: 6,
                            iconSize: 18,
                          ),
                        ),
                        title: Text(
                          b['title'] as String? ?? '',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        subtitle: Text(
                          'Libro ${i + 1} · ${b['chapters_downloaded']}/${b['chapters_total']} capítulos',
                          style: const TextStyle(color: kMuted, fontSize: 12),
                        ),
                        onTap: unavailable
                            ? () => showNotSavedOffline(context)
                            : () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => BookScreen(book: b),
                                ),
                              ),
                        trailing: IconButton(
                          tooltip: 'Quitar de la serie',
                          icon: const Icon(
                            LucideIcons.circleMinus,
                            color: kMuted,
                          ),
                          onPressed: _busy ? null : () => _remove(b),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
