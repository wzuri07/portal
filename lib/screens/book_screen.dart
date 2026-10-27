import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../api/api_client.dart';
import '../offline/offline_downloader.dart';
import '../offline/offline_store.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/novel_actions.dart';
import 'reader_screen.dart';

class BookScreen extends StatefulWidget {
  const BookScreen({super.key, required this.book});
  final Map<String, dynamic> book;

  @override
  State<BookScreen> createState() => _BookScreenState();
}

class _BookScreenState extends State<BookScreen> {
  late final AppState _state;
  List<Map<String, dynamic>> _chapters = [];
  Map<String, dynamic>? _progress;
  bool _loading = true;
  String? _error;

  int get _novelId => widget.book['id'] as int;
  ApiClient get _api => _state.api;
  OfflineDownloader get _dl => _state.offline;
  OfflineStore get _store => _state.api.store;

  @override
  void initState() {
    super.initState();
    _state = context.read<AppState>();
    _dl.addListener(_changed);
    _store.revision.addListener(_changed);
    _api.online.addListener(_onlineChanged);
    _load();
  }

  @override
  void dispose() {
    _dl.removeListener(_changed);
    _store.revision.removeListener(_changed);
    _api.online.removeListener(_onlineChanged);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _onlineChanged() {
    if (!mounted) return;
    // Sin conexión solo se recarga si esta novela está en el teléfono.
    if (_api.online.value || _store.hasNovel(_novelId)) {
      _load();
    } else {
      setState(() {});
    }
  }

  Future<void> _load() async {
    if (!mounted) return;
    try {
      final data = await _api.chapters(_novelId);
      Map<String, dynamic>? progress;
      try {
        progress = await _api.progress(_novelId);
      } on ApiException {
        progress = null;
      }
      if (!mounted) return;
      setState(() {
        _chapters = data;
        _progress = progress;
        _loading = false;
        _error = null;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        // Si ya había una lista en pantalla se conserva.
        if (_chapters.isEmpty) _error = e.message;
        _loading = false;
      });
    }
  }

  Future<void> _refreshProgress() async {
    try {
      final p = await _api.progress(_novelId);
      if (mounted) setState(() => _progress = p);
    } on ApiException {
      // Sin conexión: se mantiene el progreso anterior.
    }
  }

  int get _resumeIndex {
    if (_progress != null) {
      final i = _chapters.indexWhere(
        (c) => c['id'] == _progress!['chapter_id'],
      );
      if (i >= 0) return i;
    }
    return _chapters.indexWhere((c) => c['status'] == 'downloaded');
  }

  bool get _hasProgress =>
      _progress != null &&
      _chapters.any((c) => c['id'] == _progress!['chapter_id']);

  void _open(int index, {double position = 0}) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ReaderScreen(
          novelId: _novelId,
          chapters: _chapters,
          index: index,
          initialPosition: position,
          book: widget.book,
        ),
      ),
    ).then((_) => _refreshProgress());
  }

  // ------------------------------------------------------- sin conexión

  /// Capítulos que el servidor ya tiene, en orden.
  List<int> get _available => [
    for (final c in _chapters)
      if (c['status'] == 'downloaded') c['id'] as int,
  ];

  void _save(List<int> ids) {
    final messenger = ScaffoldMessenger.of(context);
    unawaited(
      _dl.save(widget.book, _chapters, ids).then((job) {
        if (job == null ||
            job.total == 0 ||
            job.error != null ||
            job.cancelledByUser) {
          return;
        }
        final ok = job.done - job.skipped;
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              '${plural(ok, 'capítulo guardado', 'capítulos guardados')} en el teléfono'
              '${job.skipped > 0 ? ' · ${job.skipped} no se pudieron guardar' : ''}',
            ),
          ),
        );
      }),
    );
  }

  Future<void> _askSave() async {
    final all = _available;
    if (all.isEmpty) return;
    final resume = _hasProgress ? _resumeIndex : -1;
    final from = resume > 0
        ? [
            for (final c in _chapters.skip(resume))
              if (c['status'] == 'downloaded') c['id'] as int,
          ]
        : <int>[];
    final base = from.isNotEmpty ? from : all;
    final next = base.length > 100 ? base.take(100).toList() : <int>[];

    final ids = await showModalBottomSheet<List<int>>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: Text(
                'Los capítulos se guardan en este teléfono para leerlos sin conexión. '
                'Deja la app abierta mientras se guardan.',
                style: TextStyle(color: kMuted, fontSize: 13),
              ),
            ),
            ListTile(
              leading: const Icon(LucideIcons.library),
              title: const Text('Toda la novela'),
              subtitle: Text(plural(all.length, 'capítulo', 'capítulos')),
              onTap: () => Navigator.pop(ctx, all),
            ),
            if (from.isNotEmpty)
              ListTile(
                leading: const Icon(LucideIcons.play),
                title: const Text('Desde donde voy'),
                subtitle: Text(
                  'Del capítulo ${_chapters[resume]['number']} en adelante · '
                  '${plural(from.length, 'capítulo', 'capítulos')}',
                ),
                onTap: () => Navigator.pop(ctx, from),
              ),
            if (next.isNotEmpty)
              ListTile(
                leading: const Icon(LucideIcons.listOrdered),
                title: const Text('Los próximos 100'),
                subtitle: Text(
                  from.isNotEmpty
                      ? 'A partir del capítulo ${_chapters[resume]['number']}'
                      : 'Los primeros 100 capítulos',
                ),
                onTap: () => Navigator.pop(ctx, next),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (ids != null && ids.isNotEmpty && mounted) _save(ids);
  }

  Future<void> _confirmRemove() async {
    final offline = !_api.online.value;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Quitar del teléfono'),
        content: Text(
          'Se borran los capítulos guardados en este teléfono. La novela sigue en el servidor.'
          '${offline ? '\n\nAhora no hay conexión: no podrás abrirla hasta volver a conectar.' : ''}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kBad),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Quitar'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _dl.remove(_novelId);
    if (offline && mounted) Navigator.pop(context);
  }

  Widget _offlineCard() {
    final job = _dl.job(_novelId);
    final saved = _store.savedChapters(_novelId);
    final available = _available;
    final missing = available.where((id) => !saved.contains(id)).length;

    Widget child;
    if (job != null && job.running) {
      child = Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
        child: Row(
          children: [
            Icon(LucideIcons.download, color: context.appAccentSoft),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Guardando en el teléfono · ${job.done} de ${job.total}',
                  ),
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(99),
                    child: LinearProgressIndicator(
                      value: job.total > 0 ? job.done / job.total : null,
                      minHeight: 5,
                      backgroundColor: kLine,
                    ),
                  ),
                ],
              ),
            ),
            TextButton(
              onPressed: () => _dl.cancel(_novelId),
              child: const Text('Parar'),
            ),
          ],
        ),
      );
    } else if (job != null && job.error != null) {
      child = Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(LucideIcons.circleAlert, color: kWarn),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(
                    'Se detuvo con ${plural(saved.length, 'capítulo guardado', 'capítulos guardados')}. '
                    '${job.error}',
                  ),
                ),
              ],
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => _dl.cancel(_novelId),
                  child: const Text('Cerrar'),
                ),
                TextButton(
                  onPressed: () => _save(available),
                  child: const Text('Continuar'),
                ),
              ],
            ),
          ],
        ),
      );
    } else if (_store.hasNovel(_novelId) && saved.isNotEmpty) {
      child = Column(
        children: [
          ListTile(
            leading: const Icon(LucideIcons.circleCheck, color: kOk),
            title: const Text('Guardada en el teléfono'),
            subtitle: Text(
              '${plural(saved.length, 'capítulo', 'capítulos')} · ${formatBytes(_store.bytesOf(_novelId))}'
              '${missing > 0 ? ' · faltan $missing' : ''}',
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 8, bottom: 4),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: _confirmRemove,
                  child: const Text('Quitar'),
                ),
                if (missing > 0)
                  TextButton(
                    onPressed: () => _save(available),
                    child: Text('Guardar los $missing que faltan'),
                  ),
              ],
            ),
          ),
        ],
      );
    } else {
      if (available.isEmpty) return const SizedBox.shrink();
      child = ListTile(
        leading: Icon(
          LucideIcons.circleArrowDown,
          color: context.appAccentSoft,
        ),
        title: const Text('Guardar para leer sin conexión'),
        subtitle: const Text('Los capítulos quedan en este teléfono'),
        trailing: const Icon(LucideIcons.chevronRight),
        onTap: _askSave,
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Card(
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        child: child,
      ),
    );
  }

  // ------------------------------------------------------------ pantalla

  @override
  Widget build(BuildContext context) {
    final book = widget.book;
    final resume = _resumeIndex;
    final resumeLabel = _hasProgress && resume >= 0
        ? 'Continuar cap. ${_chapters[resume]['number']}'
        : 'Leer';
    final saved = _store.savedChapters(_novelId);

    return PhotoScaffold(
      appBar: AppBar(
        title: Text(book['title'] as String? ?? ''),
        actions: [
          IconButton(
            icon: const Icon(LucideIcons.ellipsisVertical),
            tooltip: 'Más opciones',
            onPressed: () async {
              final nav = Navigator.of(context);
              final change = await showNovelActions(context, book);
              if (!mounted) return;
              if (change == NovelChange.deleted) {
                nav.pop();
              } else if (change == NovelChange.cover) {
                setState(() {});
              }
            },
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? ErrorRetry(
              message: _error!,
              onRetry: () {
                setState(() {
                  _loading = true;
                  _error = null;
                });
                _load();
              },
            )
          : ListView.builder(
              itemCount: _chapters.length + 1,
              itemBuilder: (context, i) {
                if (i == 0) {
                  return Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: 96,
                              height: 140,
                              child: EditableCover(
                                book: book,
                                onChanged: () => setState(() {}),
                              ),
                            ),
                            const SizedBox(width: 16),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    book['title'] as String? ?? '',
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleLarge,
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    book['author'] as String? ??
                                        'Autor desconocido',
                                  ),
                                  const SizedBox(height: 4),
                                  Text('${_chapters.length} capítulos'),
                                  const SizedBox(height: 12),
                                  FilledButton.icon(
                                    onPressed: resume < 0
                                        ? null
                                        : () => _open(
                                            resume,
                                            position: _hasProgress
                                                ? (_progress!['position']
                                                          as num)
                                                      .toDouble()
                                                : 0,
                                          ),
                                    icon: const Icon(LucideIcons.bookOpen),
                                    label: Text(resumeLabel),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        if ((book['description'] as String?)?.isNotEmpty ??
                            false) ...[
                          const SizedBox(height: 16),
                          Text(
                            book['description'] as String,
                            maxLines: 5,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                        _offlineCard(),
                        const SizedBox(height: 8),
                        const Divider(),
                      ],
                    ),
                  );
                }
                final c = _chapters[i - 1];
                final ready = c['status'] == 'downloaded';
                final onPhone = saved.contains(c['id']);
                return ListTile(
                  enabled: ready,
                  title: Text('${c['number']}. ${c['title'] ?? ''}'),
                  trailing: onPhone
                      ? const Icon(
                          LucideIcons.circleCheck,
                          size: 20,
                          color: kOk,
                        )
                      : Icon(
                          ready
                              ? LucideIcons.circleCheck
                              : LucideIcons.cloudOff,
                          size: 20,
                        ),
                  onTap: ready ? () => _open(i - 1) : null,
                );
              },
            ),
    );
  }
}
