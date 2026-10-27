import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../api/api_client.dart';
import '../state/app_state.dart';
import '../theme.dart';

/// Actualizaciones de la app servidas por el servidor (/app/latest y /app/apk).
class Updater {
  static const _ch = MethodChannel('biblioteca/update');
  static void Function(String message)? onInstallFailed;
  static bool _handlerSet = false;

  static void _ensureHandler() {
    if (_handlerSet) return;
    _handlerSet = true;
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'installFailed') {
        onInstallFailed?.call('${call.arguments}');
      }
    });
  }

  /// Versión instalada: {versionName, versionCode}
  static Future<({String name, int code})> installed() async {
    final m = await _ch.invokeMapMethod<String, dynamic>('appInfo');
    return (
      name: (m?['versionName'] as String?) ?? '?',
      code: (m?['versionCode'] as num?)?.toInt() ?? 0,
    );
  }

  /// Devuelve la versión publicada si es más nueva que la instalada; si no, null.
  /// Actualizar desde el propio servidor (APK). Desactivado por defecto: las
  /// tiendas de apps no lo permiten. Para builds propios: --dart-define=SELF_UPDATE=true
  static const enabled = bool.fromEnvironment('SELF_UPDATE');

  static Future<Map<String, dynamic>?> check(ApiClient api) async {
    if (!enabled) return null;
    final latest = await api.appLatest();
    if (latest == null) return null;
    final mine = await installed();
    final code = (latest['version_code'] as num?)?.toInt() ?? 0;
    return code > mine.code ? latest : null;
  }

  /// Descarga el APK al caché de la app, informando el progreso (0..1).
  static Future<File> download(
    ApiClient api,
    Map<String, dynamic> info,
    void Function(double) onProgress,
  ) async {
    final dir = await _ch.invokeMethod<String>('updateDir');
    final file = File('$dir/biblioteca-${info['version_code']}.apk');
    final expected = (info['size'] as num?)?.toInt() ?? 0;
    if (await file.exists() && await file.length() == expected) {
      onProgress(1);
      return file;
    }
    final client = http.Client();
    try {
      final req = http.Request('GET', Uri.parse('${api.baseUrl}/app/apk'))
        ..headers.addAll(api.authHeaders);
      final res = await client.send(req).timeout(const Duration(seconds: 30));
      if (res.statusCode != 200) {
        throw ApiException(
          'El servidor respondió ${res.statusCode} al descargar la actualización',
        );
      }
      final total = res.contentLength ?? expected;
      final sink = file.openWrite();
      var got = 0;
      try {
        await for (final chunk in res.stream.timeout(
          const Duration(seconds: 60),
        )) {
          sink.add(chunk);
          got += chunk.length;
          if (total > 0) onProgress(got / total);
        }
      } finally {
        await sink.close();
      }
      if (expected > 0 && got != expected) {
        await file.delete();
        throw ApiException('La descarga quedó incompleta. Inténtalo de nuevo.');
      }
      return file;
    } on TimeoutException {
      throw ApiException('La descarga se detuvo. ¿Estás en la misma red o VPN que el servidor?');
    } on SocketException {
      throw ApiException(
        'No se pudo conectar. Comprueba la conexión con el servidor.',
      );
    } on http.ClientException {
      throw ApiException(
        'No se pudo conectar. Comprueba la conexión con el servidor.',
      );
    } finally {
      client.close();
    }
  }

  /// Abre un enlace en el navegador del teléfono.
  static Future<void> openUrl(String url) =>
      _ch.invokeMethod('openUrl', {'url': url});

  static Future<bool> canInstall() async =>
      (await _ch.invokeMethod<bool>('canInstall')) ?? false;

  static Future<void> openInstallSettings() =>
      _ch.invokeMethod('openInstallSettings');

  static Future<void> install(File apk) async {
    _ensureHandler();
    await _ch.invokeMethod('install', {'path': apk.path});
  }
}

/// Hoja inferior con la versión nueva, sus notas y el botón para instalar.
Future<void> showUpdateSheet(BuildContext context, Map<String, dynamic> info) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    backgroundColor: kSurface,
    builder: (_) => _UpdateSheet(info: info),
  );
}

class _UpdateSheet extends StatefulWidget {
  const _UpdateSheet({required this.info});
  final Map<String, dynamic> info;

  @override
  State<_UpdateSheet> createState() => _UpdateSheetState();
}

class _UpdateSheetState extends State<_UpdateSheet> {
  double? _progress;
  String? _error;
  bool _needsPermission = false;
  String _current = '';

  @override
  void initState() {
    super.initState();
    Updater.onInstallFailed = (m) {
      if (mounted) {
        setState(() => _error = 'Android no instaló la actualización: $m');
      }
    };
    Updater.installed().then((v) {
      if (mounted) setState(() => _current = '${v.name} (${v.code})');
    });
  }

  @override
  void dispose() {
    Updater.onInstallFailed = null;
    super.dispose();
  }

  Future<void> _run() async {
    final api = context.read<AppState>().api;
    setState(() {
      _error = null;
      _progress = 0;
    });
    try {
      if (!await Updater.canInstall()) {
        setState(() {
          _needsPermission = true;
          _progress = null;
        });
        return;
      }
      final apk = await Updater.download(api, widget.info, (p) {
        if (mounted) setState(() => _progress = p);
      });
      await Updater.install(apk);
      // Android muestra su diálogo de confirmación; al aceptar, la app se reinicia.
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on PlatformException catch (e) {
      if (mounted) setState(() => _error = e.message ?? 'No se pudo instalar');
    } finally {
      if (mounted && _error != null) setState(() => _progress = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final i = widget.info;
    final sizeMb = ((i['size'] as num?) ?? 0) / (1024 * 1024);
    final notes = (i['notes'] as String?) ?? '';
    final busy = _progress != null && _error == null;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  LucideIcons.download,
                  color: context.appAccentSoft,
                  size: 28,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Versión ${i['version_name']} disponible',
                    style: const TextStyle(
                      fontSize: 19,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Instalada: $_current · Tamaño: ${sizeMb.toStringAsFixed(1)} MB',
              style: const TextStyle(color: kMuted, fontSize: 13),
            ),
            if (notes.isNotEmpty) ...[const SizedBox(height: 14), Text(notes)],
            const SizedBox(height: 18),
            if (_needsPermission) ...[
              const Text(
                'Android necesita que permitas a “Biblioteca” instalar aplicaciones. '
                'Actívalo en la pantalla que se abre, vuelve aquí y toca “Actualizar”.',
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: () async {
                  await Updater.openInstallSettings();
                  if (mounted) setState(() => _needsPermission = false);
                },
                icon: const Icon(LucideIcons.settings),
                label: const Text('Abrir permiso'),
              ),
              const SizedBox(height: 10),
            ],
            if (busy) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(99),
                child: LinearProgressIndicator(
                  value: _progress == 0 ? null : _progress,
                  minHeight: 6,
                  backgroundColor: kLine,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                (_progress ?? 0) >= 1
                    ? 'Descargada. Confirma la instalación en el diálogo de Android.'
                    : 'Descargando… ${((_progress ?? 0) * 100).round()} %',
                style: const TextStyle(color: kMuted, fontSize: 13),
              ),
              const SizedBox(height: 12),
            ],
            if (_error != null) ...[
              Text(_error!, style: const TextStyle(color: kBad)),
              const SizedBox(height: 12),
            ],
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: busy && (_progress ?? 0) < 1 ? null : _run,
                icon: const Icon(LucideIcons.download),
                label: Text(
                  (_progress ?? 0) >= 1 ? 'Instalar de nuevo' : 'Actualizar',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
