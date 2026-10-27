import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../api/api_client.dart';
import '../theme.dart';

/// Carpeta pública de descargas. Desde Android 11 la app puede crear archivos
/// aquí sin pedir permisos (solo los suyos: no puede pisar los de otras apps).
const downloadsDir = '/storage/emulated/0/Download';

String formatSize(int? b) {
  if (b == null) return '';
  if (b < 1024) return '$b B';
  if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(0)} KB';
  if (b < 1024 * 1024 * 1024) {
    return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(b / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
}

class FileDownload {
  FileDownload(this.name);
  final String name;
  int received = 0;
  int? total;
  String? savedPath;
  String? error;
  int skipped = 0;
  bool get running => savedPath == null && error == null;

  double? get fraction {
    final t = total;
    if (t == null || t <= 0) return null;
    return (received / t).clamp(0.0, 1.0);
  }
}

/// Descargas del explorador al teléfono, con su progreso.
class FileDownloads extends ChangeNotifier {
  FileDownloads(this.api);
  final ApiClient api;
  final List<FileDownload> items = [];
  bool _disposed = false;

  /// Carpeta de destino (las pruebas la cambian por una temporal).
  @visibleForTesting
  static String directory = downloadsDir;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  // Una descarga puede terminar después de cerrar la pantalla (al desvincular).
  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  void dismiss(FileDownload d) {
    items.remove(d);
    notifyListeners();
  }

  /// Crea el archivo sin pisar nada: «nombre (2).ext» si ya existe.
  static Future<File> _create(String name) async {
    final safe = name.replaceAll(RegExp(r'[/\\:*?"<>|\x00-\x1f]'), '_');
    final dot = safe.lastIndexOf('.');
    final base = dot > 0 ? safe.substring(0, dot) : safe;
    final ext = dot > 0 ? safe.substring(dot) : '';
    await Directory(directory).create(recursive: true);
    for (var n = 1; n < 100; n++) {
      final f = File('$directory/${n == 1 ? safe : '$base ($n)$ext'}');
      try {
        await f.create(exclusive: true);
        return f;
      } on FileSystemException {
        // Ya existe (quizá de otra app, que no vemos): se prueba el siguiente nombre.
      }
    }
    throw const FileSystemException(
      'No se encontró un nombre libre en Descargas',
    );
  }

  /// Descarga [paths] como [name]; con [zip], varias rutas o carpetas en un .zip.
  /// Devuelve el elemento ya terminado (con savedPath o error).
  Future<FileDownload> start(
    List<String> paths,
    String name, {
    required bool zip,
    int? size,
  }) async {
    final d = FileDownload(name)..total = size;
    items.insert(0, d);
    notifyListeners();
    File? file;
    IOSink? sink;
    try {
      final res = await api.openFileDownload(paths, zip: zip);
      d.total =
          res.contentLength ??
          int.tryParse(res.headers['x-total-size'] ?? '') ??
          d.total;
      d.skipped = int.tryParse(res.headers['x-files-skipped'] ?? '') ?? 0;
      file = await _create(name);
      sink = file.openWrite();
      var last = DateTime.now();
      await for (final chunk in res.stream) {
        sink.add(chunk);
        d.received += chunk.length;
        final now = DateTime.now();
        if (now.difference(last) > const Duration(milliseconds: 150)) {
          last = now;
          notifyListeners();
        }
      }
      await sink.close();
      sink = null;
      final expected = res.contentLength;
      if (expected != null && d.received < expected) {
        throw const HttpException('La descarga se cortó antes de terminar');
      }
      d.savedPath = file.path;
    } on ApiException catch (e) {
      d.error = e.message;
    } on FileSystemException catch (e) {
      d.error =
          'No se pudo guardar en Descargas: ${e.osError?.message ?? e.message}';
    } catch (e) {
      // Conexión cortada a mitad (red, servidor reiniciado...).
      d.error = 'La descarga se cortó: $e';
    } finally {
      if (d.error != null) {
        // No se deja un archivo a medias en Descargas.
        try {
          await sink?.close();
          await file?.delete();
        } catch (_) {}
      }
      notifyListeners();
    }
    return d;
  }
}

/// Panel con las descargas en curso, terminadas y fallidas.
class FileDownloadsPanel extends StatelessWidget {
  const FileDownloadsPanel({super.key, required this.downloads});
  final FileDownloads downloads;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: downloads,
      builder: (context, _) {
        if (downloads.items.isEmpty) return const SizedBox.shrink();
        return Container(
          constraints: const BoxConstraints(maxHeight: 180),
          decoration: const BoxDecoration(
            color: kSurface,
            border: Border(top: BorderSide(color: kLine)),
          ),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.symmetric(vertical: 4),
            children: [for (final d in downloads.items) _row(context, d)],
          ),
        );
      },
    );
  }

  Widget _row(BuildContext context, FileDownload d) {
    final String status;
    final Color color;
    if (d.error != null) {
      status = d.error!;
      color = kBad;
    } else if (d.savedPath != null) {
      status =
          'Guardado en Descargas · ${formatSize(d.received)}'
          '${d.skipped > 0 ? ' · ${d.skipped} omitidos (ver _OMITIDOS.txt)' : ''}';
      color = d.skipped > 0 ? kWarn : kOk;
    } else {
      final t = d.total;
      status = t == null
          ? formatSize(d.received)
          : '${formatSize(d.received)} de ${formatSize(t)}';
      color = kMuted;
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
      child: Row(
        children: [
          Icon(
            d.error != null
                ? LucideIcons.circleAlert
                : d.savedPath != null
                ? LucideIcons.circleCheck
                : LucideIcons.download,
            size: 20,
            color: d.error != null
                ? kBad
                : (d.savedPath != null ? kOk : context.appAccentSoft),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(d.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                if (d.running)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: LinearProgressIndicator(value: d.fraction),
                  ),
                Text(status, style: TextStyle(fontSize: 12, color: color)),
              ],
            ),
          ),
          if (!d.running)
            IconButton(
              icon: const Icon(LucideIcons.x, size: 18),
              tooltip: 'Quitar',
              onPressed: () => downloads.dismiss(d),
            )
          else
            const SizedBox(width: 48),
        ],
      ),
    );
  }
}
