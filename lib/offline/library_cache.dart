import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:path_provider/path_provider.dart';

/// Última biblioteca vista con conexión, para enseñar algo cuando no la hay.
///
/// Guarda en `library_cache.json` (directorio de soporte de la app) la última
/// respuesta correcta de /library (sin filtro), /stats, /series y el progreso
/// de cada novela, con la hora en que se guardó. No sirve para leer: solo las
/// novelas guardadas con [OfflineStore] tienen el texto en el teléfono.
class LibraryCache {
  File? _file;
  List<Map<String, dynamic>>? _library;
  Map<String, dynamic>? _stats;
  List<Map<String, dynamic>>? _series;
  final Map<int, Map<String, dynamic>> _progress = {};
  DateTime? _savedAt;
  Timer? _writeTimer;
  Future<void> _writing = Future.value();

  List<Map<String, dynamic>>? get library => _library;
  Map<String, dynamic>? get stats => _stats;
  List<Map<String, dynamic>>? get series => _series;
  Map<int, Map<String, dynamic>> get progress => Map.unmodifiable(_progress);
  DateTime? get savedAt => _savedAt;

  /// Lee la caché una vez al arrancar. Si falla, se empieza vacía.
  Future<void> init() async {
    if (_file != null) return;
    try {
      final dir = await getApplicationSupportDirectory();
      final file = File('${dir.path}/library_cache.json');
      _file = file;
      if (!await file.exists()) return;
      final data = jsonDecode(await file.readAsString());
      if (data is! Map) return;
      _library = _maps(data['library']);
      final stats = data['stats'];
      _stats = stats is Map ? stats.cast<String, dynamic>() : null;
      _series = _maps(data['series']);
      final progress = data['progress'];
      if (progress is Map) {
        for (final e in progress.entries) {
          final id = int.tryParse('${e.key}');
          if (id != null && e.value is Map) {
            _progress[id] = (e.value as Map).cast<String, dynamic>();
          }
        }
      }
      _savedAt = DateTime.tryParse(data['saved_at'] as String? ?? '');
    } catch (e) {
      debugPrint('LibraryCache.init: $e');
    }
  }

  static List<Map<String, dynamic>>? _maps(dynamic d) => d is List
      ? [
          for (final e in d)
            if (e is Map) e.cast<String, dynamic>(),
        ]
      : null;

  void setLibrary(List<Map<String, dynamic>> books) {
    _library = [for (final b in books) Map<String, dynamic>.of(b)];
    _touch();
  }

  void setStats(Map<String, dynamic> stats) {
    _stats = Map<String, dynamic>.of(stats);
    _touch();
  }

  void setSeries(List<Map<String, dynamic>> series) {
    _series = [for (final s in series) Map<String, dynamic>.of(s)];
    _touch();
  }

  /// [progress] null: la novela aún no se empezó.
  void setProgress(int novelId, Map<String, dynamic>? progress) {
    if (progress == null || progress['chapter_id'] == null) {
      if (_progress.remove(novelId) != null) _touch(stamp: false);
      return;
    }
    _progress[novelId] = Map<String, dynamic>.of(progress);
    _touch(stamp: false);
  }

  /// Borra todo (al desvincular el teléfono).
  Future<void> clear() async {
    _writeTimer?.cancel();
    _writeTimer = null;
    _library = null;
    _stats = null;
    _series = null;
    _progress.clear();
    _savedAt = null;
    final file = _file;
    await _writing;
    if (file == null) return;
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  /// Datos para pruebas, sin tocar el disco.
  @visibleForTesting
  void seed({
    List<Map<String, dynamic>>? library,
    Map<String, dynamic>? stats,
    List<Map<String, dynamic>>? series,
    Map<int, Map<String, dynamic>>? progress,
    DateTime? savedAt,
  }) {
    _library = library;
    _stats = stats;
    _series = series;
    _progress
      ..clear()
      ..addAll(progress ?? const {});
    _savedAt = savedAt ?? DateTime.now();
  }

  /// Las respuestas llegan en ráfaga (el progreso de 50 novelas): se escribe
  /// una sola vez, un momento después de la última.
  void _touch({bool stamp = true}) {
    if (stamp) _savedAt = DateTime.now();
    if (_file == null) return;
    _writeTimer?.cancel();
    _writeTimer = Timer(const Duration(seconds: 1), () {
      _writeTimer = null;
      _writing = _writing.then((_) => _write()).catchError((_) {});
    });
  }

  Future<void> _write() async {
    final file = _file;
    if (file == null || _library == null && _stats == null) return;
    final data = jsonEncode({
      'saved_at': (_savedAt ?? DateTime.now()).toIso8601String(),
      'library': ?_library,
      'stats': ?_stats,
      'series': ?_series,
      'progress': {for (final e in _progress.entries) '${e.key}': e.value},
    });
    try {
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(data, flush: true);
      await tmp.rename(file.path);
    } catch (e) {
      debugPrint('LibraryCache.write: $e');
    }
  }
}
