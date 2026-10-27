import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../theme.dart';

/// "23 min", "1 h 05 min"; con [clock] devuelve "3:25" / "1:02:10".
String fmtDuration(num? seconds, {bool clock = false}) {
  final s = (seconds ?? 0).round();
  final h = s ~/ 3600, m = (s % 3600) ~/ 60, sec = s % 60;
  if (clock) {
    final mm = h > 0 ? m.toString().padLeft(2, '0') : '$m';
    return '${h > 0 ? '$h:' : ''}$mm:${sec.toString().padLeft(2, '0')}';
  }
  if (h > 0) return '$h h ${m.toString().padLeft(2, '0')} min';
  return '${m < 1 ? 1 : m} min';
}

String fmtBytes(num? bytes) {
  final b = (bytes ?? 0).toDouble();
  if (b >= 1e9) return '${(b / 1e9).toStringAsFixed(1).replaceAll('.', ',')} GB';
  if (b >= 1e6) return '${(b / 1e6).round()} MB';
  return '${(b / 1e3).round()} KB';
}

/// Imagen del servidor (con token) o la copia guardada en el teléfono.
class MediaImage extends StatelessWidget {
  const MediaImage({
    super.key,
    this.url,
    this.headers,
    this.localPath,
    this.icon = LucideIcons.film,
    this.radius = 8,
    this.fit = BoxFit.cover,
  });
  final String? url;
  final Map<String, String>? headers;
  final String? localPath;
  final IconData icon;
  final double radius;
  final BoxFit fit;

  @override
  Widget build(BuildContext context) {
    final placeholder = ColoredBox(
      color: kSurface2,
      child: Center(child: Icon(icon, color: kMuted, size: 30)),
    );
    Widget child;
    if (localPath != null) {
      child = Image.file(
        File(localPath!),
        fit: fit,
        errorBuilder: (_, _, _) => placeholder,
      );
    } else if (url != null) {
      child = Image.network(
        url!,
        headers: headers,
        fit: fit,
        errorBuilder: (_, _, _) => placeholder,
        loadingBuilder: (c, w, p) => p == null ? w : placeholder,
      );
    } else {
      child = placeholder;
    }
    return ClipRRect(borderRadius: BorderRadius.circular(radius), child: child);
  }
}

/// Barra fina de progreso de visionado sobre una miniatura.
class WatchBar extends StatelessWidget {
  const WatchBar({super.key, required this.value});
  final double value;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(2),
    child: LinearProgressIndicator(
      value: value.clamp(0.0, 1.0),
      minHeight: 3,
      backgroundColor: Colors.black45,
      color: kCoral,
    ),
  );
}

/// Confirmación para borrar del servidor. Con varios elementos, el botón
/// se activa a los 2 segundos para evitar borrar una serie entera sin querer.
Future<bool> confirmServerDelete(
  BuildContext context, {
  required String what,
  required int bytes,
  int count = 1,
}) async {
  final res = await showDialog<bool>(
    context: context,
    builder: (_) => _DeleteDialog(what: what, bytes: bytes, count: count),
  );
  return res == true;
}

class _DeleteDialog extends StatefulWidget {
  const _DeleteDialog({required this.what, required this.bytes, required this.count});
  final String what;
  final int bytes;
  final int count;

  @override
  State<_DeleteDialog> createState() => _DeleteDialogState();
}

class _DeleteDialogState extends State<_DeleteDialog> {
  late bool _ready = widget.count <= 1;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    if (!_ready) {
      _timer = Timer(const Duration(seconds: 2), () {
        if (mounted) setState(() => _ready = true);
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final many = widget.count > 1 ? ' (${widget.count} archivos)' : '';
    return AlertDialog(
      icon: const Icon(LucideIcons.trash2, color: kBad),
      title: const Text('Eliminar del servidor'),
      content: Text(
        'Se borrará «${widget.what}»$many de tu servidor '
        '(${fmtBytes(widget.bytes)}).\n\n'
        'La copia en este teléfono, si existe, se queda. Si tienes una copia '
        'de respaldo, el original sigue ahí.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: kBad, foregroundColor: Colors.white),
          onPressed: _ready ? () => Navigator.pop(context, true) : null,
          child: const Text('Eliminar'),
        ),
      ],
    );
  }
}

/// Menú ⋮ común: descargar, quitar del teléfono, eliminar del servidor.
Future<void> showMediaMenu(
  BuildContext context, {
  required String title,
  bool downloaded = false,
  bool downloading = false,
  bool allDownloaded = false,
  VoidCallback? onDownload,
  VoidCallback? onCancel,
  VoidCallback? onRemoveLocal,
  VoidCallback? onDeleteServer,
  String downloadLabel = 'Descargar al teléfono',
  List<MediaMenuAction> extra = const [],
}) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (ctx) {
      void run(VoidCallback? f) {
        Navigator.pop(ctx);
        f?.call();
      }

      return SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
              ),
            ),
            for (final a in extra)
              ListTile(
                leading: Icon(a.icon),
                title: Text(a.label),
                onTap: () => run(a.onTap),
              ),
            if (downloading)
              ListTile(
                leading: const Icon(LucideIcons.x),
                title: const Text('Cancelar descarga'),
                onTap: () => run(onCancel),
              )
            else if (!downloaded && !allDownloaded && onDownload != null)
              ListTile(
                leading: const Icon(LucideIcons.download),
                title: Text(downloadLabel),
                onTap: () => run(onDownload),
              ),
            if ((downloaded || allDownloaded) && onRemoveLocal != null)
              ListTile(
                leading: const Icon(LucideIcons.smartphone),
                title: const Text('Quitar del teléfono'),
                subtitle: const Text('Solo borra la copia descargada'),
                onTap: () => run(onRemoveLocal),
              ),
            if (onDeleteServer != null)
              ListTile(
                leading: const Icon(LucideIcons.trash2, color: kBad),
                title: const Text('Eliminar del servidor', style: TextStyle(color: kBad)),
                onTap: () => run(onDeleteServer),
              ),
            const SizedBox(height: 8),
          ],
        ),
      );
    },
  );
}

/// Icono de estado de descarga para las listas.
class DownloadBadge extends StatelessWidget {
  const DownloadBadge({super.key, required this.downloaded, this.progress});
  final bool downloaded;
  final double? progress;

  @override
  Widget build(BuildContext context) {
    if (progress != null) {
      return SizedBox(
        width: 18,
        height: 18,
        child: CircularProgressIndicator(strokeWidth: 2, value: progress! > 0 ? progress : null),
      );
    }
    if (downloaded) {
      return const Icon(LucideIcons.circleCheck, size: 18, color: kOk);
    }
    return const SizedBox.shrink();
  }
}

/// Aviso fino de "sin conexión" para Videos y Música.
class MediaOfflineNote extends StatelessWidget {
  const MediaOfflineNote({super.key, required this.text, this.onRetry});
  final String text;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) => Material(
    color: kCoral.withValues(alpha: 0.16),
    child: InkWell(
      onTap: onRetry,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(LucideIcons.cloudOff, size: 16, color: kCoral),
            const SizedBox(width: 8),
            Flexible(child: Text(text, style: const TextStyle(fontSize: 12, color: kFg))),
          ],
        ),
      ),
    ),
  );
}

/// Acción extra del menú ⋮ (p. ej. «Reproducir a continuación»).
class MediaMenuAction {
  const MediaMenuAction(this.icon, this.label, this.onTap);
  final IconData icon;
  final String label;
  final VoidCallback onTap;
}
