import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../api/api_client.dart';
import '../state/app_state.dart';
import '../widgets/common.dart';
import '../theme.dart';

class DownloadsScreen extends StatefulWidget {
  const DownloadsScreen({super.key});

  /// Descargas como página propia: sin Scaffold, el campo de texto no tiene
  /// Material encima y Flutter muestra la pantalla de error.
  static Route<void> route() => MaterialPageRoute(
    builder: (_) =>
        PhotoScaffold(appBar: AppBar(), body: const DownloadsScreen()),
  );

  @override
  State<DownloadsScreen> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends State<DownloadsScreen> {
  final _url = TextEditingController();
  final _count = TextEditingController(text: '10');
  List<Map<String, dynamic>> _jobs = [];
  String? _error;
  Timer? _timer;
  bool _sending = false;

  static const _labels = {
    'queued': 'En cola',
    'running': 'Descargando',
    'done': 'Completada',
    'error': 'Error',
    'blocked': 'Bloqueada por el sitio',
    'cancelled': 'Cancelada',
  };

  @override
  void initState() {
    super.initState();
    _refresh();
    _timer = Timer.periodic(const Duration(seconds: 3), (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _url.dispose();
    _count.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    final api = context.read<AppState>().api;
    try {
      final data = await api.downloads();
      if (!mounted) return;
      setState(() => _jobs = data);
    } on ApiException {
      // El error visible se muestra al crear; el sondeo falla en silencio.
    }
  }

  Future<void> _create() async {
    final count = int.tryParse(_count.text.trim());
    if (_url.text.trim().isEmpty || count == null || count < 1 || count > 200) {
      setState(
        () => _error = 'Indica una URL y un número de capítulos entre 1 y 200',
      );
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await context.read<AppState>().api.createDownload(_url.text, count);
      if (!mounted) return;
      setState(() => _sending = false);
      _refresh();
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _sending = false;
      });
    }
  }

  bool _isActive(Map<String, dynamic> j) =>
      j['status'] == 'queued' || j['status'] == 'running';

  Future<void> _clearHistory() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Borrar historial'),
        content: const Text(
          'Se quitarán de la lista las descargas terminadas, canceladas o con error. '
          'Las novelas y capítulos descargados no se borran, y las descargas en curso siguen.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kBad),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Borrar'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final n = await context.read<AppState>().api.clearDownloadHistory();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            n == 1
                ? 'Se borró 1 descarga del historial'
                : 'Se borraron $n descargas del historial',
          ),
        ),
      );
      await _refresh();
    } on ApiException catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            e.status == 405 || e.status == 404
                ? 'El servidor aún no permite borrar el historial'
                : e.message,
          ),
        ),
      );
    }
  }

  Future<void> _cancel(int id) async {
    try {
      await context.read<AppState>().api.cancelDownload(id);
      _refresh();
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const ScreenTitle('Descargas', eyebrow: 'El servidor las baja por ti'),
        const SizedBox(height: 16),
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Nueva descarga',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 4),
                const Text(
                  'Pega la dirección del primer capítulo y elige cuántos bajar.',
                  style: TextStyle(color: kMuted, fontSize: 13),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _url,
                  keyboardType: TextInputType.url,
                  decoration: const InputDecoration(
                    labelText: 'URL del capítulo inicial',
                    hintText: 'https://…',
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    SizedBox(
                      width: 120,
                      child: TextField(
                        controller: _count,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'Capítulos',
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: _sending ? null : _create,
                        icon: const Icon(LucideIcons.download),
                        label: const Text('Descargar'),
                      ),
                    ),
                  ],
                ),
                if (_error != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 24),
        Row(
          children: [
            Expanded(
              child: Text(
                'Historial',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            if (_jobs.any((j) => !_isActive(j)))
              TextButton.icon(
                onPressed: _clearHistory,
                icon: const Icon(LucideIcons.trash, size: 20),
                label: const Text('Borrar historial'),
              ),
          ],
        ),
        const SizedBox(height: 8),
        if (_jobs.isEmpty) const Text('Aún no hay descargas.'),
        for (final j in _jobs) _jobTile(j),
      ],
    );
  }

  Widget _jobTile(Map<String, dynamic> j) {
    final status = j['status'] as String;
    final done = j['done'] as int;
    final total = j['total'] as int;
    final active = status == 'queued' || status == 'running';
    final err = j['error'] as String?;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      color: kSurface,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Descarga #${j['id']} · ${_labels[status] ?? status}',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                if (active)
                  TextButton(
                    onPressed: () => _cancel(j['id'] as int),
                    child: const Text('Cancelar'),
                  ),
              ],
            ),
            Text('$done de $total capítulos'),
            if (active) ...[
              const SizedBox(height: 8),
              LinearProgressIndicator(value: total > 0 ? done / total : null),
            ],
            if (status == 'blocked')
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text(
                  'El sitio pidió verificación y la app no intenta saltarla. '
                  'Puedes leer el capítulo directamente en su web.',
                ),
              )
            else if (err != null && err.isNotEmpty)
              Padding(padding: const EdgeInsets.only(top: 8), child: Text(err)),
          ],
        ),
      ),
    );
  }
}
