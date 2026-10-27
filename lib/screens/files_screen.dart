import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../api/api_client.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'file_downloads.dart';

const _imageExt = {'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp'};

// Sin pedir el texto: el servidor respondería 415 igualmente.
const _binaryExt = {
  'gz',
  'tgz',
  'zip',
  'xz',
  'bz2',
  'zst',
  '7z',
  'tar',
  'db',
  'sqlite',
  'so',
  'pyc',
  'apk',
  'jar',
  'bin',
  'iso',
  'img',
  'deb',
  'pdf',
  'epub',
  'docx',
  'mp3',
  'mp4',
  'mkv',
  'ico',
  'woff',
  'woff2',
  'ttf',
  'otf',
  'gguf',
};

String _ext(String name) {
  final i = name.lastIndexOf('.');
  return i <= 0 ? '' : name.substring(i + 1).toLowerCase();
}

enum _Sort { name, date, size }

/// Explorador de archivos del servidor, de solo lectura.
class FilesScreen extends StatefulWidget {
  const FilesScreen({super.key, required this.active});

  /// true cuando es la pestaña visible (el botón atrás sube de carpeta).
  final bool active;

  @override
  State<FilesScreen> createState() => _FilesScreenState();
}

class _FilesScreenState extends State<FilesScreen> {
  List<Map<String, dynamic>> _shortcuts = [];
  Map<String, dynamic>? _dir;
  String? _error;
  bool _loading = false;
  bool _missing = false;
  bool _started = false;
  _Sort _sort = _Sort.name;
  bool _showHidden = false;

  /// Rutas marcadas; si no está vacío, la pantalla está en modo selección.
  final Set<String> _selected = {};
  late final FileDownloads _downloads;

  ApiClient get _api => context.read<AppState>().api;

  String? get _parent => _dir?['parent'] as String?;

  bool get _selecting => _selected.isNotEmpty;

  @override
  void didUpdateWidget(FilesScreen old) {
    super.didUpdateWidget(old);
    _startOnce();
  }

  @override
  void initState() {
    super.initState();
    _downloads = FileDownloads(context.read<AppState>().api);
    _startOnce();
  }

  @override
  void dispose() {
    _downloads.dispose();
    super.dispose();
  }

  /// Se carga la primera vez que se abre la pestaña, no al arrancar la app.
  void _startOnce() {
    if (!widget.active || _started) return;
    _started = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _start();
    });
  }

  Future<void> _start() async {
    _started = true;
    setState(() {
      _loading = true;
      _error = null;
      _missing = false;
    });
    try {
      final s = await _api.fileShortcuts();
      if (!mounted) return;
      if (s == null) {
        setState(() {
          _missing = true;
          _loading = false;
        });
        return;
      }
      _shortcuts = s;
      await _open(_dir?['path'] as String? ?? '/', initial: true);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    }
  }

  /// Abre una carpeta. Si falla se queda en la actual y lo avisa.
  Future<void> _open(String path, {bool initial = false}) async {
    setState(() => _loading = true);
    try {
      final d = await _api.listFiles(path);
      if (!mounted) return;
      setState(() {
        _dir = d;
        _error = null;
        _loading = false;
        _selected.clear();
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        if (initial || _dir == null) _error = e.message;
      });
      if (!initial && _dir != null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  void _up() {
    final p = _parent;
    if (p != null && !_loading) _open(p);
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !widget.active || (!_selecting && _parent == null),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_selecting) {
          setState(_selected.clear);
        } else {
          _up();
        }
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: _selecting ? 64 : 82,
            child: _selecting ? _selectionBar() : _titleBar(),
          ),
          Expanded(child: _body()),
          if (_selecting) _actionBar(),
          FileDownloadsPanel(downloads: _downloads),
        ],
      ),
    );
  }

  Widget _titleBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 0),
      child: Row(
        children: [
          const Expanded(
            child: ScreenTitle('Archivos', eyebrow: 'Servidor · solo lectura'),
          ),
          if (_dir != null)
            PopupMenuButton<Object>(
              icon: const Icon(LucideIcons.arrowUpDown),
              tooltip: 'Ordenar y filtrar',
              onSelected: (v) => setState(() {
                if (v is _Sort) {
                  _sort = v;
                } else {
                  _showHidden = !_showHidden;
                  _selected.removeWhere(
                    (p) => p.split('/').last.startsWith('.'),
                  );
                }
              }),
              itemBuilder: (_) => [
                for (final (s, label) in [
                  (_Sort.name, 'Por nombre'),
                  (_Sort.date, 'Por fecha (recientes primero)'),
                  (_Sort.size, 'Por tamaño (grandes primero)'),
                ])
                  CheckedPopupMenuItem(
                    value: s,
                    checked: _sort == s,
                    child: Text(label),
                  ),
                const PopupMenuDivider(),
                CheckedPopupMenuItem(
                  value: 'hidden',
                  checked: _showHidden,
                  child: const Text('Mostrar ocultos'),
                ),
              ],
            ),
          IconButton(
            icon: const Icon(LucideIcons.refreshCw),
            tooltip: 'Actualizar',
            onPressed: _loading
                ? null
                : (_dir == null
                      ? _start
                      : () => _open(_dir!['path'] as String)),
          ),
        ],
      ),
    );
  }

  Widget _selectionBar() {
    final all = _visible().length;
    return Container(
      color: kSurface2,
      padding: const EdgeInsets.fromLTRB(4, 8, 8, 0),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(LucideIcons.x),
            tooltip: 'Cerrar selección',
            onPressed: () => setState(_selected.clear),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              _selected.length == 1
                  ? '1 seleccionado'
                  : '${_selected.length} seleccionados',
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
            ),
          ),
          TextButton.icon(
            icon: const Icon(LucideIcons.listChecks),
            label: const Text('Seleccionar todo'),
            onPressed: _selected.length == all
                ? null
                : () => setState(
                    () => _selected.addAll(
                      _visible().map((e) => e['path'] as String),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _actionBar() {
    return Container(
      decoration: const BoxDecoration(
        color: kSurface2,
        border: Border(top: BorderSide(color: kLine)),
      ),
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          for (final (icon, label, action) in [
            (LucideIcons.download, 'Descargar', _download),
            (LucideIcons.copy, 'Copiar ruta', _copyPaths),
            (LucideIcons.info, 'Detalles', _details),
          ])
            Expanded(
              child: TextButton(
                onPressed: action,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon),
                    const SizedBox(height: 2),
                    Text(label, style: const TextStyle(fontSize: 12)),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Entradas de la carpeta actual, filtradas y ordenadas (carpetas siempre primero).
  List<Map<String, dynamic>> _visible() {
    final dir = _dir;
    if (dir == null) return [];
    final list = (dir['entries'] as List)
        .cast<Map<String, dynamic>>()
        .where((e) => _showHidden || !(e['name'] as String).startsWith('.'))
        .toList();
    int byName(Map<String, dynamic> a, Map<String, dynamic> b) =>
        (a['name'] as String).toLowerCase().compareTo(
          (b['name'] as String).toLowerCase(),
        );
    list.sort((a, b) {
      final dirs = (a['type'] == 'dir' ? 0 : 1) - (b['type'] == 'dir' ? 0 : 1);
      if (dirs != 0) return dirs;
      switch (_sort) {
        case _Sort.name:
          return byName(a, b);
        case _Sort.date:
          // Fechas ISO en UTC: el orden de texto es el orden de tiempo.
          final c = ((b['modified'] as String?) ?? '').compareTo(
            (a['modified'] as String?) ?? '',
          );
          return c != 0 ? c : byName(a, b);
        case _Sort.size:
          final c = ((b['size'] as num?) ?? -1).compareTo(
            (a['size'] as num?) ?? -1,
          );
          return c != 0 ? c : byName(a, b);
      }
    });
    return list;
  }

  void _toggle(String path) => setState(() {
    if (!_selected.remove(path)) _selected.add(path);
  });

  List<Map<String, dynamic>> _selectedEntries() =>
      _visible().where((e) => _selected.contains(e['path'])).toList();

  void _copyPaths() {
    final paths = _selectedEntries().map((e) => e['path'] as String).toList();
    Clipboard.setData(ClipboardData(text: paths.join('\n')));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          paths.length == 1 ? 'Ruta copiada' : '${paths.length} rutas copiadas',
        ),
      ),
    );
  }

  void _details() {
    final entries = _selectedEntries();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: kSurface,
      builder: (_) => _DetailsSheet(api: _api, entries: entries),
    );
  }

  /// Un archivo se descarga tal cual; varios o carpetas, en un .zip.
  Future<void> _download() async {
    final entries = _selectedEntries();
    if (entries.isEmpty) return;
    final single = entries.length == 1 && entries.first['type'] == 'file';
    final String name;
    if (single) {
      name = entries.first['name'] as String;
    } else if (entries.length == 1) {
      name = '${entries.first['name']}.zip';
    } else {
      final n = DateTime.now();
      String two(int v) => v.toString().padLeft(2, '0');
      name =
          'archivos-${n.year}${two(n.month)}${two(n.day)}-${two(n.hour)}${two(n.minute)}.zip';
    }
    final messenger = ScaffoldMessenger.of(context);
    setState(_selected.clear);
    final d = await _downloads.start(
      entries.map((e) => e['path'] as String).toList(),
      name,
      zip: !single,
      size: single ? (entries.first['size'] as num?)?.toInt() : null,
    );
    // El resultado reemplaza al aviso anterior en vez de esperar a que se cierre.
    messenger.hideCurrentSnackBar();
    if (d.error != null) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('No se pudo descargar «${d.name}»: ${d.error}'),
          backgroundColor: kBad,
          duration: const Duration(seconds: 8),
        ),
      );
    } else {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            '«${d.savedPath!.split('/').last}» guardado en Descargas',
          ),
        ),
      );
    }
  }

  Widget _body() {
    if (_missing) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'El servidor todavía no tiene el explorador de archivos.\n'
            'Actualiza el servidor para usar esta sección.',
            textAlign: TextAlign.center,
            style: TextStyle(color: kMuted),
          ),
        ),
      );
    }
    if (_dir == null) {
      if (_error != null) return ErrorRetry(message: _error!, onRetry: _start);
      return const Center(child: CircularProgressIndicator());
    }
    final entries = _visible();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_shortcuts.isNotEmpty) _shortcutBar(),
        _pathBar(),
        SizedBox(
          height: 2,
          child: _loading ? const LinearProgressIndicator() : null,
        ),
        Expanded(
          child: entries.isEmpty
              ? Center(
                  child: Text(
                    (_dir!['entries'] as List).isEmpty
                        ? 'Carpeta vacía'
                        : 'Solo hay archivos ocultos',
                    style: const TextStyle(color: kMuted),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.only(bottom: 16),
                  itemCount:
                      entries.length + (_dir!['truncated'] == true ? 1 : 0),
                  itemBuilder: (context, i) {
                    if (i == entries.length) {
                      return const Padding(
                        padding: EdgeInsets.all(16),
                        child: Text(
                          'Hay más entradas de las que se pueden mostrar.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: kMuted),
                        ),
                      );
                    }
                    return _tile(entries[i]);
                  },
                ),
        ),
      ],
    );
  }

  static const _shortcutIcons = {
    'Biblioteca': LucideIcons.library,
    'Registros': LucideIcons.receiptText,
    'Copias de seguridad': LucideIcons.archive,
    'Código': LucideIcons.code,
  };

  Widget _shortcutBar() {
    return SizedBox(
      height: 44,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        children: [
          for (final s in _shortcuts)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ActionChip(
                avatar: Icon(
                  _shortcutIcons[s['name']] ?? LucideIcons.folder,
                  size: 18,
                  color: context.appAccentSoft,
                ),
                label: Text(s['name'] as String),
                backgroundColor: kSurface,
                side: const BorderSide(color: kLine),
                onPressed: _loading ? null : () => _open(s['path'] as String),
              ),
            ),
        ],
      ),
    );
  }

  /// Ruta actual: cada parte se puede tocar para volver a ella.
  Widget _pathBar() {
    final path = _dir!['path'] as String;
    final parts = path.split('/').where((p) => p.isNotEmpty).toList();
    final crumbs = <Widget>[];
    for (var i = -1; i < parts.length; i++) {
      final target = i < 0 ? '/' : '/${parts.sublist(0, i + 1).join('/')}';
      final last = i == parts.length - 1;
      if (i >= 0) {
        crumbs.add(const Icon(LucideIcons.chevronRight, size: 16, color: kMuted));
      }
      crumbs.add(
        InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: last || _loading ? null : () => _open(target),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            child: Text(
              i < 0 ? '/' : parts[i],
              style: TextStyle(
                color: last ? kFg : context.appAccentSoft,
                fontWeight: last ? FontWeight.w600 : FontWeight.normal,
              ),
            ),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 12, 0),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(LucideIcons.arrowUp),
            tooltip: 'Subir',
            onPressed: _parent == null || _loading ? null : _up,
          ),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              reverse: true, // se ve el final de la ruta
              child: Row(children: crumbs),
            ),
          ),
        ],
      ),
    );
  }

  Widget _tile(Map<String, dynamic> e) {
    final type = e['type'] as String;
    final name = e['name'] as String;
    final readable = e['readable'] != false;
    final icon = switch (type) {
      'dir' => LucideIcons.folder,
      'file' when _imageExt.contains(_ext(name)) => LucideIcons.image,
      'file' => LucideIcons.file,
      _ => LucideIcons.circleHelp,
    };
    final info = [
      if (type == 'file') formatSize((e['size'] as num?)?.toInt()),
      formatServerDate(e['modified'] as String?),
      if (e['link'] == true) 'enlace',
      if (!readable) 'sin permiso',
    ].where((s) => s.isNotEmpty).join(' · ');
    final path = e['path'] as String;
    final selected = _selected.contains(path);
    return ListTile(
      dense: true,
      selected: selected,
      selectedTileColor: context.appAccent.withValues(alpha: 0.18),
      leading: selected
          ? Icon(LucideIcons.circleCheck, color: context.appAccentSoft)
          : Icon(
              icon,
              color: !readable
                  ? kMuted
                  : (type == 'dir' ? context.appAccentSoft : kFg),
            ),
      title: Text(
        name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: readable ? kFg : kMuted),
      ),
      subtitle: info.isEmpty
          ? null
          : Text(info, style: const TextStyle(color: kMuted)),
      trailing: type == 'dir' && !_selecting
          ? const Icon(LucideIcons.chevronRight, color: kMuted)
          : null,
      onLongPress: _loading ? null : () => _toggle(path),
      onTap: _loading
          ? null
          : () {
              if (_selecting) {
                _toggle(path);
              } else if (type == 'dir') {
                _open(path);
              } else {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => FileViewerScreen(entry: e)),
                );
              }
            },
    );
  }
}

/// Detalles de lo seleccionado: tamaño, fecha, permisos y propietario.
class _DetailsSheet extends StatefulWidget {
  const _DetailsSheet({required this.api, required this.entries});
  final ApiClient api;
  final List<Map<String, dynamic>> entries;

  @override
  State<_DetailsSheet> createState() => _DetailsSheetState();
}

class _DetailsSheetState extends State<_DetailsSheet> {
  static const _max = 50;
  late final Future<List<Object>> _stats;

  @override
  void initState() {
    super.initState();
    // Uno a uno: el servidor recorre las carpetas para sumar su tamaño.
    _stats = () async {
      final out = <Object>[];
      for (final e in widget.entries.take(_max)) {
        try {
          out.add(await widget.api.fileStat(e['path'] as String));
        } on ApiException catch (err) {
          out.add('${e['name']}: ${err.message}');
        }
      }
      return out;
    }();
  }

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      maxChildSize: 0.92,
      builder: (context, controller) => FutureBuilder<List<Object>>(
        future: _stats,
        builder: (context, snap) {
          if (!snap.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final stats = snap.data!;
          final ok = stats.whereType<Map<String, dynamic>>().toList();
          int sizeOf(Map<String, dynamic> s) =>
              ((s['size'] ?? s['total_size'] ?? 0) as num).toInt();
          final partial = ok.any(
            (s) => s['type'] == 'dir' && s['complete'] == false,
          );
          return ListView(
            controller: controller,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            children: [
              if (widget.entries.length > 1) ...[
                Text(
                  '${widget.entries.length} elementos',
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Total: ${partial ? 'al menos ' : ''}${formatSize(ok.fold<int>(0, (t, s) => t + sizeOf(s)))}'
                  '${widget.entries.length > _max ? ' (de los primeros $_max)' : ''}',
                  style: const TextStyle(color: kMuted),
                ),
                const SizedBox(height: 12),
              ],
              for (final s in stats)
                s is Map<String, dynamic> ? _card(s) : _failed(s as String),
            ],
          );
        },
      ),
    );
  }

  Widget _failed(String text) => Card(
    child: Padding(
      padding: const EdgeInsets.all(14),
      child: Text(text, style: const TextStyle(color: kBad)),
    ),
  );

  Widget _card(Map<String, dynamic> s) {
    final isDir = s['type'] == 'dir';
    final String size;
    if (isDir) {
      final files = (s['total_files'] as num?)?.toInt() ?? 0;
      size =
          '${s['complete'] == false ? 'al menos ' : ''}${formatSize((s['total_size'] as num?)?.toInt() ?? 0)}'
          ' en ${plural(files, 'archivo', 'archivos')}';
    } else {
      final b = (s['size'] as num?)?.toInt();
      size = b == null
          ? '-'
          : '${formatSize(b)}${b >= 1024 ? ' ($b bytes)' : ''}';
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  isDir ? LucideIcons.folder : LucideIcons.file,
                  size: 20,
                  color: isDir ? context.appAccentSoft : kFg,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    s['name'] as String,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            _row(
              'Tipo',
              isDir ? 'Carpeta' : (s['type'] == 'file' ? 'Archivo' : 'Otro'),
            ),
            _row('Tamaño', size),
            if (isDir && (s['unreadable_dirs'] as num? ?? 0) > 0)
              _row(
                'Aviso',
                '${s['unreadable_dirs']} subcarpetas sin permiso no se cuentan',
              ),
            _row('Modificado', formatServerDate(s['modified'] as String?)),
            _row('Permisos', '${s['mode']} (${s['octal']})'),
            _row('Propietario', '${s['owner']}:${s['group']}'),
            if (s['readable'] == false)
              _row('Lectura', 'El servidor no tiene permiso'),
            if (s['link_from'] != null)
              _row('Enlace', '${s['link_from']} → ${s['path']}'),
            _row('Ruta', s['path'] as String),
          ],
        ),
      ),
    );
  }

  Widget _row(String label, String value) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 100,
          child: Text(label, style: const TextStyle(color: kMuted)),
        ),
        Expanded(child: SelectableText(value)),
      ],
    ),
  );
}

/// Visor de un archivo: texto, imagen o solo sus datos.
class FileViewerScreen extends StatefulWidget {
  const FileViewerScreen({super.key, required this.entry});
  final Map<String, dynamic> entry;

  @override
  State<FileViewerScreen> createState() => _FileViewerScreenState();
}

class _FileViewerScreenState extends State<FileViewerScreen> {
  Map<String, dynamic>? _text;
  String? _error;
  bool _loading = false;
  bool _notText = false;

  Map<String, dynamic> get _e => widget.entry;
  String get _name => _e['name'] as String;
  bool get _isImage => _e['type'] == 'file' && _imageExt.contains(_ext(_name));

  @override
  void initState() {
    super.initState();
    if (_e['type'] != 'file' ||
        _binaryExt.contains(_ext(_name)) ||
        _e['readable'] == false) {
      _notText = true;
    } else if (!_isImage) {
      _load();
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final t = await context.read<AppState>().api.readFile(
        _e['path'] as String,
      );
      if (!mounted) return;
      setState(() {
        _text = t;
        _loading = false;
      });
    } on ApiException catch (err) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        if (err.status == 415) {
          _notText = true;
        } else {
          _error = err.message;
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return PhotoScaffold(
      appBar: AppBar(title: Text(_name, overflow: TextOverflow.ellipsis)),
      body: _isImage ? _image() : _content(),
    );
  }

  Widget _info({String? note}) {
    final size = (_e['size'] as num?)?.toInt();
    return Card(
      margin: const EdgeInsets.all(16),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _name,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 12),
            _row(
              'Tamaño',
              size == null
                  ? '-'
                  : '${formatSize(size)}${size >= 1024 ? ' ($size bytes)' : ''}',
            ),
            _row('Modificado', formatServerDate(_e['modified'] as String?)),
            _row('Ruta', _e['path'] as String),
            if (note != null) ...[
              const SizedBox(height: 12),
              Text(note, style: const TextStyle(color: kMuted)),
            ],
          ],
        ),
      ),
    );
  }

  Widget _row(String label, String value) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 96,
          child: Text(label, style: const TextStyle(color: kMuted)),
        ),
        Expanded(child: SelectableText(value)),
      ],
    ),
  );

  Widget _content() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) return ErrorRetry(message: _error!, onRetry: _load);
    if (_notText || _text == null) {
      return ListView(
        children: [
          _info(
            note: _e['readable'] == false
                ? 'El servidor no tiene permiso para leer este archivo.'
                : 'Este tipo de archivo no se puede mostrar.',
          ),
        ],
      );
    }
    final lines = (_text!['text'] as String).split('\n');
    final truncated = _text!['truncated'] == true;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          color: kSurface,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Text(
            [
              formatSize((_text!['size'] as num?)?.toInt()),
              formatServerDate(_text!['modified'] as String?),
              plural(lines.length, 'línea', 'líneas'),
              if (truncated) 'se muestran los primeros 512 KB',
            ].join(' · '),
            style: TextStyle(fontSize: 12, color: truncated ? kWarn : kMuted),
          ),
        ),
        Expanded(
          child: SelectionArea(
            child: ListView.builder(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
              itemCount: lines.length,
              itemBuilder: (context, i) => Text(
                lines[i],
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 12.5,
                  height: 1.35,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _image() {
    final api = context.read<AppState>().api;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: InteractiveViewer(
            maxScale: 8,
            child: Center(
              child: Image.network(
                api.fileDownloadUrl(_e['path'] as String),
                headers: api.authHeaders,
                loadingBuilder: (context, child, progress) => progress == null
                    ? child
                    : const Center(child: CircularProgressIndicator()),
                errorBuilder: (context, error, stack) => const Padding(
                  padding: EdgeInsets.all(24),
                  child: Text(
                    'No se pudo cargar la imagen.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: kMuted),
                  ),
                ),
              ),
            ),
          ),
        ),
        Container(
          color: kSurface,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Text(
            [
              formatSize((_e['size'] as num?)?.toInt()),
              formatServerDate(_e['modified'] as String?),
            ].where((s) => s.isNotEmpty).join(' · '),
            style: const TextStyle(fontSize: 12, color: kMuted),
          ),
        ),
      ],
    );
  }
}
