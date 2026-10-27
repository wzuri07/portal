import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'media_api.dart';

/// Canciones y videos descargados al teléfono para verlos sin conexión.
///
/// Se guardan en la carpeta privada de la app (`…/media/<id>.<ext>`) junto con
/// su imagen (`<id>.jpg`) y un índice JSON con los datos del servidor.
/// Una descarga cortada se reanuda donde quedó (cabecera Range).
class MediaDownloads extends ChangeNotifier {
  MediaDownloads._();
  static final MediaDownloads instance = MediaDownloads._();

  Directory? _dir;
  final Map<int, Map<String, dynamic>> _index = {};
  final Map<int, double> _progress = {};
  final Map<int, http.Client> _clients = {};
  final Map<int, String> errors = {};
  Future<void>? _loading;

  Future<void> init() => _loading ??= _load();

  Future<void> _load() async {
    final base = await getApplicationSupportDirectory();
    final dir = Directory('${base.path}/media');
    await dir.create(recursive: true);
    _dir = dir;
    final f = File('${dir.path}/index.json');
    if (await f.exists()) {
      try {
        final data = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
        for (final e in data.entries) {
          final item = (e.value as Map).cast<String, dynamic>();
          if (File(item['file'] as String).existsSync()) {
            _index[int.parse(e.key)] = item;
          }
        }
      } catch (_) {
        // Índice dañado: se empieza de cero (los archivos sueltos se ignoran).
      }
    }
    notifyListeners();
  }

  Future<void> _save() async {
    final dir = _dir;
    if (dir == null) return;
    final f = File('${dir.path}/index.json');
    await f.writeAsString(
      jsonEncode({for (final e in _index.entries) '${e.key}': e.value}),
      flush: true,
    );
  }

  bool has(int id) => _index.containsKey(id);
  bool isDownloading(int id) => _progress.containsKey(id);
  double? progressOf(int id) => _progress[id];
  String? localPath(int id) => _index[id]?['file'] as String?;

  String? localImage(int id) {
    final p = _index[id]?['image'] as String?;
    return p != null && File(p).existsSync() ? p : null;
  }

  /// Datos guardados del servidor (para mostrar sin conexión).
  Map<String, dynamic>? itemOf(int id) => _index[id]?['item'] as Map<String, dynamic>?;

  List<Map<String, dynamic>> items({required bool music}) {
    final list = _index.values
        .map((e) => (e['item'] as Map).cast<String, dynamic>())
        .where((i) => (i['kind'] == 'music') == music)
        .toList();
    list.sort((a, b) => '${a['series'] ?? ''}${a['album'] ?? ''}${a['title']}'
        .toLowerCase()
        .compareTo('${b['series'] ?? ''}${b['album'] ?? ''}${b['title']}'.toLowerCase()));
    return list;
  }

  int bytes({bool? music}) => _index.values
      .where((e) => music == null || ((e['item'] as Map)['kind'] == 'music') == music)
      .fold(0, (s, e) => s + ((e['bytes'] as num?)?.toInt() ?? 0));

  /// Descarga varios (temporada, álbum) uno detrás de otro.
  Future<void> downloadAll(MediaApi api, List<Map<String, dynamic>> items) async {
    for (final i in items) {
      final id = i['id'] as int;
      if (has(id) || isDownloading(id)) continue;
      await download(api, i);
    }
  }

  Future<void> download(MediaApi api, Map<String, dynamic> item) async {
    await init();
    final id = item['id'] as int;
    if (has(id) || isDownloading(id)) return;
    final dir = _dir!;
    final ext = (item['ext'] as String?) ?? 'bin';
    final part = File('${dir.path}/$id.$ext.part');
    final done = File('${dir.path}/$id.$ext');
    errors.remove(id);
    _progress[id] = 0;
    notifyListeners();
    final client = http.Client();
    _clients[id] = client;
    IOSink? sink;
    try {
      var have = await part.exists() ? await part.length() : 0;
      final req = http.Request('GET', Uri.parse(api.downloadUrl(id)))
        ..headers.addAll(api.headers);
      if (have > 0) req.headers['Range'] = 'bytes=$have-';
      final res = await client.send(req).timeout(const Duration(seconds: 30));
      if (res.statusCode == 200) {
        have = 0; // el servidor mandó el archivo entero
      } else if (res.statusCode != 206) {
        throw HttpException('El servidor respondió ${res.statusCode}');
      }
      final total = have + (res.contentLength ?? 0);
      sink = part.openWrite(mode: have > 0 ? FileMode.append : FileMode.write);
      var got = have;
      var lastNotify = DateTime.now();
      await for (final chunk in res.stream) {
        sink.add(chunk);
        got += chunk.length;
        if (total > 0 &&
            DateTime.now().difference(lastNotify) > const Duration(milliseconds: 300)) {
          _progress[id] = got / total;
          lastNotify = DateTime.now();
          notifyListeners();
        }
      }
      await sink.flush();
      await sink.close();
      sink = null;
      await part.rename(done.path);
      // Imagen para la lista sin conexión (miniatura o portada).
      String? image;
      final imgUrl = item['kind'] == 'music'
          ? (item['has_cover'] == true ? api.coverUrl(id) : null)
          : (item['has_thumb'] == true ? api.thumbUrl(id) : null);
      if (imgUrl != null) {
        try {
          final r = await client
              .get(Uri.parse(imgUrl), headers: api.headers)
              .timeout(const Duration(seconds: 20));
          if (r.statusCode == 200) {
            final f = File('${dir.path}/$id.jpg');
            await f.writeAsBytes(r.bodyBytes, flush: true);
            image = f.path;
          }
        } catch (_) {}
      }
      _index[id] = {
        'file': done.path,
        'image': image,
        'bytes': await done.length(),
        'saved_at': DateTime.now().toIso8601String(),
        'item': item,
      };
      await _save();
    } on FileSystemException catch (e) {
      errors[id] = e.osError?.errorCode == 28
          ? 'No hay espacio en el teléfono'
          : 'No se pudo guardar el archivo';
    } catch (e) {
      // Cancelado o sin conexión: el .part queda para reanudar más tarde.
      if (_clients.containsKey(id)) errors[id] = 'Se cortó la descarga: $e';
    } finally {
      try {
        await sink?.close();
      } catch (_) {}
      _clients.remove(id)?.close();
      _progress.remove(id);
      notifyListeners();
    }
  }

  void cancel(int id) {
    final c = _clients.remove(id);
    c?.close();
    errors.remove(id);
    notifyListeners();
  }

  /// Quita la copia del teléfono (el servidor no se toca).
  Future<void> remove(int id) async {
    cancel(id);
    final e = _index.remove(id);
    final dir = _dir;
    for (final p in [e?['file'], e?['image']]) {
      if (p is String) {
        try {
          await File(p).delete();
        } catch (_) {}
      }
    }
    if (dir != null) {
      for (final f in dir.listSync().whereType<File>()) {
        if (f.uri.pathSegments.last.startsWith('$id.') && f.path.endsWith('.part')) {
          try {
            f.deleteSync();
          } catch (_) {}
        }
      }
    }
    await _save();
    notifyListeners();
  }
}
