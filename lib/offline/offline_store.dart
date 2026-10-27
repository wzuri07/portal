import 'dart:convert';
import 'dart:io';

import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueNotifier, debugPrint;
import 'package:flutter/services.dart' show MethodChannel;

/// Novelas guardadas en el teléfono para leer sin conexión.
///
/// Estructura en disco (carpeta privada de la app):
///   offline/{novela}/meta.json      datos de la novela, lista de capítulos e ids guardados
///   offline/{novela}/{capitulo}.json  texto del capítulo
///   offline/{novela}/cover          portada
///   offline/{novela}/glossary.json  glosario de reemplazos (última copia del servidor)
///   offline/progress.json           último progreso conocido y el que falta enviar al servidor
class OfflineStore {
  OfflineStore._();
  static final OfflineStore instance = OfflineStore._();
  static const _ch = MethodChannel('biblioteca/update');

  Directory? _root;
  final Map<int, _Novel> _novels = {};
  final Map<int, int> _chapterNovel = {}; // capítulo -> novela
  final Set<int> _covers = {}; // novelas con portada guardada
  Map<String, dynamic> _progress = {}; // "novela" -> {chapter_id, position, updated_at, chapter_number?, pending?}

  /// Cambia cada vez que se guarda o se quita algo; las pantallas lo escuchan.
  final ValueNotifier<int> revision = ValueNotifier(0);

  bool get ready => _root != null;
  bool get hasAny => _novels.isNotEmpty;

  /// Cuántas novelas hay guardadas para leer sin conexión.
  int get count => _novels.length;

  Future<void> init() async {
    if (_root != null) return;
    try {
      final path = await _ch.invokeMethod<String>('offlineDir');
      if (path == null) return;
      final root = Directory(path);
      await root.create(recursive: true);
      // El progreso se lee primero: si una novela está dañada no se pierde.
      final p = await _readJson(File('${root.path}/progress.json'));
      if (p is Map) _progress = p.cast<String, dynamic>();
      _root = root;
      await for (final e in root.list()) {
        if (e is! Directory) continue;
        try {
          final id = int.tryParse(
            e.uri.pathSegments.where((s) => s.isNotEmpty).last,
          );
          final metaFile = File('${e.path}/meta.json');
          if (id == null || !await metaFile.exists()) {
            // Carpeta a medias (por ejemplo, un borrado interrumpido): se limpia.
            await e.delete(recursive: true);
            continue;
          }
          final meta = await _readJson(metaFile);
          if (meta is! Map) {
            continue; // no se pudo leer ahora: se deja como está
          }
          final n = _Novel.fromJson(id, meta.cast<String, dynamic>());
          if (n.saved.isEmpty) {
            await e.delete(recursive: true);
            continue;
          }
          _novels[id] = n;
          for (final c in n.saved) {
            _chapterNovel[c] = id;
          }
          if (await File('${e.path}/cover').exists()) _covers.add(id);
        } catch (err) {
          debugPrint('OfflineStore.init ${e.path}: $err');
        }
      }
    } catch (e) {
      debugPrint('OfflineStore.init: $e');
    }
  }

  static Future<dynamic> _readJson(File f) async {
    try {
      if (!await f.exists()) return null;
      return jsonDecode(await f.readAsString());
    } catch (_) {
      return null;
    }
  }

  static Future<void> _writeJson(File f, Object data) async {
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(jsonEncode(data), flush: true);
    await tmp.rename(f.path);
  }

  /// Las escrituras de meta.json y progress.json van una detrás de otra, para
  /// que dos guardados a la vez no se pisen el archivo temporal.
  Future<void> _queue = Future.value();
  Future<void> _serial(Future<void> Function() fn) {
    final next = _queue.then((_) => fn());
    _queue = next.then((_) {}, onError: (_) {});
    return next;
  }

  Directory _dir(int novelId) => Directory('${_root!.path}/$novelId');

  // ---------------------------------------------------------------- consulta

  bool hasNovel(int novelId) => _novels.containsKey(novelId);

  Set<int> savedChapters(int novelId) => _novels[novelId]?.saved ?? const {};

  bool hasChapter(int chapterId) => _chapterNovel.containsKey(chapterId);

  /// Novela a la que pertenece un capítulo guardado.
  int? novelOf(int chapterId) => _chapterNovel[chapterId];

  int bytesOf(int novelId) => _novels[novelId]?.bytes ?? 0;

  int get totalBytes => _novels.values.fold(0, (a, n) => a + n.bytes);

  /// Novelas guardadas con el mismo formato que devuelve /library.
  List<Map<String, dynamic>> novels({String q = ''}) {
    final query = q.trim().toLowerCase();
    final out = <Map<String, dynamic>>[];
    for (final n in _novels.values) {
      final title = (n.book['title'] as String? ?? '').toLowerCase();
      final author = (n.book['author'] as String? ?? '').toLowerCase();
      if (query.isNotEmpty &&
          !title.contains(query) &&
          !author.contains(query)) {
        continue;
      }
      out.add({
        ...n.book,
        'id': n.id,
        'chapters_downloaded': n.saved.length,
        'chapters_total': n.chapters.isEmpty
            ? n.saved.length
            : n.chapters.length,
        'offline': true,
      });
    }
    out.sort(
      (a, b) =>
          (a['title'] as String? ?? '').compareTo(b['title'] as String? ?? ''),
    );
    return out;
  }

  /// Lista de capítulos guardada; sin conexión solo se pueden abrir los que están en el teléfono.
  List<Map<String, dynamic>>? chapters(int novelId) {
    final n = _novels[novelId];
    if (n == null) return null;
    return [
      for (final c in n.chapters)
        {...c, 'status': n.saved.contains(c['id']) ? 'downloaded' : 'pending'},
    ];
  }

  Future<Map<String, dynamic>?> readChapter(int chapterId) async {
    final novelId = _chapterNovel[chapterId];
    if (novelId == null || _root == null) return null;
    final d = await _readJson(File('${_dir(novelId).path}/$chapterId.json'));
    return d is Map ? d.cast<String, dynamic>() : null;
  }

  File? coverFile(int novelId) {
    if (_root == null || !_covers.contains(novelId)) return null;
    return File('${_dir(novelId).path}/cover');
  }

  // ---------------------------------------------------------------- escritura

  /// Guarda (o actualiza) los datos de la novela y su lista de capítulos.
  Future<void> saveNovel(
    Map<String, dynamic> book,
    List<Map<String, dynamic>> chapters,
  ) async {
    if (_root == null) return;
    final id = book['id'] as int;
    final n = _novels[id] ?? _Novel(id);
    n.book = {
      for (final k in const [
        'id',
        'title',
        'author',
        'description',
        'chapters_total',
      ])
        if (book[k] != null) k: book[k],
    };
    n.chapters = [
      for (final c in chapters)
        {'id': c['id'], 'number': c['number'], 'title': c['title']},
    ];
    _novels[id] = n;
    await _dir(id).create(recursive: true);
    await _persist(n);
    revision.value++;
  }

  /// Solo refresca la lista de capítulos de una novela ya guardada.
  Future<void> updateChapterList(
    int novelId,
    List<Map<String, dynamic>> chapters,
  ) async {
    final n = _novels[novelId];
    if (n == null || _root == null) return;
    n.chapters = [
      for (final c in chapters)
        {'id': c['id'], 'number': c['number'], 'title': c['title']},
    ];
    await _persist(n);
  }

  Future<void> saveChapter(
    int novelId,
    Map<String, dynamic> chapter, {
    bool persist = true,
  }) async {
    final n = _novels[novelId];
    if (n == null || _root == null) return;
    final id = chapter['id'] as int;
    final data = jsonEncode({
      'id': id,
      'novel_id': novelId,
      'number': chapter['number'],
      'title': chapter['title'],
      'status': 'downloaded',
      'text': chapter['text'], // solo el texto original
    });
    final f = File('${_dir(novelId).path}/$id.json');
    final before = n.saved.contains(id) && await f.exists()
        ? await f.length()
        : 0;
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(data, flush: true);
    if (!identical(_novels[novelId], n)) {
      // La novela se quitó del teléfono mientras se escribía.
      try {
        await tmp.delete();
      } catch (_) {}
      return;
    }
    await tmp.rename(f.path);
    n.bytes += utf8.encode(data).length - before;
    n.saved.add(id);
    _chapterNovel[id] = novelId;
    if (persist) {
      await _persist(n);
      revision.value++;
    }
  }

  /// Pone al día la copia de un capítulo ya guardado, solo si el texto cambió
  /// (por ejemplo, si el capítulo se volvió a descargar de la página).
  Future<void> refreshChapter(Map<String, dynamic> chapter) async {
    final id = chapter['id'];
    if (id is! int) return;
    final novelId = _chapterNovel[id];
    if (novelId == null || chapter['text'] == null) return;
    final old = await readChapter(id);
    if (old != null && old['text'] == chapter['text']) return;
    await saveChapter(novelId, chapter);
  }

  /// Escribe meta.json; se llama cada varios capítulos durante una descarga larga.
  Future<void> flush(int novelId) async {
    final n = _novels[novelId];
    if (n == null || _root == null) return;
    await _persist(n);
    revision.value++;
  }

  Future<void> saveCover(int novelId, Uint8List bytes) async {
    if (_root == null || !hasNovel(novelId)) return;
    await File('${_dir(novelId).path}/cover').writeAsBytes(bytes, flush: true);
    if (hasNovel(novelId)) _covers.add(novelId);
  }

  Future<void> deleteNovel(int novelId) async {
    final n = _novels.remove(novelId);
    if (n == null || _root == null) return;
    _covers.remove(novelId);
    for (final c in n.saved) {
      _chapterNovel.remove(c);
    }
    try {
      await _dir(novelId).delete(recursive: true);
    } catch (_) {}
    final p = _progress['$novelId'];
    if (p is Map && p['pending'] != true) {
      _progress.remove('$novelId');
      await _saveProgressFile();
    }
    revision.value++;
  }

  /// Guarda la última copia del glosario de una novela guardada.
  Future<void> saveGlossary(int novelId, Object data) => _serial(() async {
    if (_root == null || !hasNovel(novelId)) return;
    await _writeJson(File('${_dir(novelId).path}/glossary.json'), data);
  });

  Future<dynamic> readGlossary(int novelId) async {
    if (_root == null || !hasNovel(novelId)) return null;
    return _readJson(File('${_dir(novelId).path}/glossary.json'));
  }

  /// Quita todas las novelas guardadas. Con [keepPending] se conserva el
  /// progreso leído sin conexión que aún no llegó al servidor; al desvincular
  /// el teléfono se borra todo.
  Future<void> clear({bool keepPending = false}) async {
    final root = _root;
    _novels.clear();
    _chapterNovel.clear();
    _covers.clear();
    if (keepPending) {
      _progress.removeWhere((_, v) => v is! Map || v['pending'] != true);
    } else {
      _progress = {};
    }
    if (root != null) {
      final entries = <FileSystemEntity>[];
      try {
        entries.addAll(await root.list().toList());
      } catch (_) {}
      for (final e in entries) {
        if (keepPending && e is File && e.path.endsWith('progress.json')) {
          continue;
        }
        try {
          await e.delete(recursive: true);
        } catch (_) {
          // Si queda algo a medias se limpia al abrir la app.
        }
      }
      if (keepPending) await _saveProgressFile();
    }
    revision.value++;
  }

  Future<void> _persist(_Novel n) => _serial(() async {
    if (!_novels.containsKey(n.id)) return; // se quitó mientras esperaba
    await _writeJson(File('${_dir(n.id).path}/meta.json'), n.toJson());
  });

  // ----------------------------------------------------------------- progreso

  Map<String, dynamic>? progress(int novelId) {
    final p = _progress['$novelId'];
    return p is Map ? p.cast<String, dynamic>() : null;
  }

  /// Fecha en el mismo formato que usa el servidor (UTC, sin zona).
  static String _stamp(DateTime d) {
    final u = d.toUtc();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${u.year}-${two(u.month)}-${two(u.day)} ${two(u.hour)}:${two(u.minute)}:${two(u.second)}';
  }

  /// Guarda el progreso en el teléfono. [pending]: aún no llegó al servidor.
  /// [updatedAt]: fecha del servidor cuando solo se copia lo que él tiene.
  Future<void> setProgress(
    int novelId,
    int chapterId,
    double position, {
    required bool pending,
    int? chapterNumber,
    String? updatedAt,
  }) async {
    if (_root == null) return;
    int? number = chapterNumber;
    if (number == null) {
      for (final c
          in _novels[novelId]?.chapters ?? const <Map<String, dynamic>>[]) {
        if (c['id'] == chapterId) number = (c['number'] as num?)?.toInt();
      }
    }
    final old = _progress['$novelId'];
    if (!pending &&
        updatedAt != null &&
        old is Map &&
        old['pending'] != true &&
        old['chapter_id'] == chapterId &&
        old['updated_at'] == updatedAt) {
      return; // ya estaba igual
    }
    _progress['$novelId'] = {
      'chapter_id': chapterId,
      'position': position,
      'updated_at': updatedAt ?? _stamp(DateTime.now()),
      'chapter_number': ?number,
      if (pending) 'pending': true,
    };
    await _saveProgressFile();
  }

  /// Progreso leído sin conexión que falta enviar: novela -> {chapter_id, position}
  Map<int, Map<String, dynamic>> pendingProgress() => {
    for (final e in _progress.entries)
      if (e.value is Map && (e.value as Map)['pending'] == true)
        int.parse(e.key): (e.value as Map).cast<String, dynamic>(),
  };

  /// Marca como enviado el progreso de una novela. Con [sent] solo si sigue
  /// siendo el mismo que se envió (pudo guardarse otro más nuevo entretanto).
  Future<void> markSynced(int novelId, {Map<String, dynamic>? sent}) async {
    final p = _progress['$novelId'];
    final same =
        sent == null ||
        (p is Map &&
            p['updated_at'] == sent['updated_at'] &&
            p['chapter_id'] == sent['chapter_id'] &&
            p['position'] == sent['position']);
    if (p is Map && p['pending'] == true && same) {
      p.remove('pending');
      await _saveProgressFile();
    }
  }

  Future<void> _saveProgressFile() => _serial(() async {
    try {
      await _writeJson(File('${_root!.path}/progress.json'), _progress);
    } catch (_) {}
  });
}

class _Novel {
  _Novel(this.id);
  final int id;
  Map<String, dynamic> book = {};
  List<Map<String, dynamic>> chapters = [];
  Set<int> saved = {};
  int bytes = 0;

  factory _Novel.fromJson(int id, Map<String, dynamic> j) {
    final n = _Novel(id);
    n.book = ((j['book'] as Map?) ?? {}).cast<String, dynamic>();
    n.chapters = ((j['chapters'] as List?) ?? [])
        .map((c) => (c as Map).cast<String, dynamic>())
        .toList();
    n.saved = ((j['saved'] as List?) ?? [])
        .map((e) => (e as num).toInt())
        .toSet();
    n.bytes = (j['bytes'] as num?)?.toInt() ?? 0;
    return n;
  }

  Map<String, dynamic> toJson() => {
    'book': book,
    'chapters': chapters,
    'saved': saved.toList(),
    'bytes': bytes,
  };
}

String formatBytes(int b) {
  if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(0)} KB';
  return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
}
