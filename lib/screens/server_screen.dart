import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../api/api_client.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../widgets/common.dart';

/// Estado del servidor: temperatura, memoria, disco, carga y tiempo encendida.
class ServerStatusScreen extends StatefulWidget {
  const ServerStatusScreen({super.key});

  @override
  State<ServerStatusScreen> createState() => _ServerStatusScreenState();
}

class _ServerStatusScreenState extends State<ServerStatusScreen> {
  Map<String, dynamic>? _s;
  bool _loading = true;
  bool _missing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = _s == null;
      _error = null;
    });
    try {
      final s = await context.read<AppState>().api.systemStatus();
      if (!mounted) return;
      setState(() {
        _s = s;
        _missing = s == null;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return PhotoScaffold(
      appBar: AppBar(
        title: const Text('Estado del servidor'),
        actions: [
          IconButton(
            onPressed: _load,
            icon: const Icon(LucideIcons.refreshCw),
            tooltip: 'Actualizar',
          ),
        ],
      ),
      body: _body(),
    );
  }

  Widget _body() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) return ErrorRetry(message: _error!, onRetry: _load);
    if (_missing) {
      return const NeedsServerUpdate(what: 'El estado del servidor');
    }
    final s = _s!;
    final temp = (s['cpu_temp_c'] as num?)?.toDouble();
    final ramUsed = (s['ram_used_gb'] as num?)?.toDouble() ?? 0;
    final ramTotal = (s['ram_total_gb'] as num?)?.toDouble() ?? 0;
    final diskFree = (s['disk_free_gb'] as num?)?.toDouble() ?? 0;
    final diskTotal = (s['disk_total_gb'] as num?)?.toDouble() ?? 0;
    final load = (s['load_1m'] as num?)?.toDouble();
    final uptime = (s['uptime_h'] as num?)?.toDouble();

    Color tempColor(double t) => t >= 80
        ? kBad
        : t >= 65
        ? kWarn
        : kOk;
    String tempLabel(double t) => t >= 80
        ? 'Muy caliente'
        : t >= 65
        ? 'Templada'
        : 'Normal';

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            margin: EdgeInsets.zero,
            child: ListTile(
              leading: Icon(LucideIcons.server, color: context.appAccentSoft),
              title: const Text('Servidor'),
              subtitle: Text(context.read<AppState>().api.baseUrl ?? ''),
              trailing: const _Pill(text: 'Conectado', color: kOk),
            ),
          ),
          const SizedBox(height: 12),
          if (temp != null)
            _Metric(
              icon: LucideIcons.thermometer,
              title: 'Temperatura CPU',
              value: '${temp.toStringAsFixed(0)} °C',
              trailing: _Pill(text: tempLabel(temp), color: tempColor(temp)),
              progress: (temp / 100).clamp(0.0, 1.0),
              color: tempColor(temp),
            ),
          _Metric(
            icon: LucideIcons.cpu,
            title: 'Memoria RAM',
            value:
                '${ramUsed.toStringAsFixed(1)} de ${ramTotal.toStringAsFixed(1)} GB',
            progress: ramTotal > 0 ? ramUsed / ramTotal : 0,
            color: ramTotal > 0 && ramUsed / ramTotal > 0.85
                ? kWarn
                : context.appAccent,
          ),
          _Metric(
            icon: LucideIcons.database,
            title: 'Disco',
            value:
                '${diskFree.toStringAsFixed(0)} GB libres de ${diskTotal.toStringAsFixed(0)} GB',
            progress: diskTotal > 0 ? 1 - diskFree / diskTotal : 0,
            color: diskTotal > 0 && diskFree / diskTotal < 0.1
                ? kBad
                : context.appAccent,
          ),
          if (s['backup'] is Map)
            _BackupCard(
              info: (s['backup'] as Map).cast<String, dynamic>(),
              onDone: _load,
            ),
          Card(
            margin: const EdgeInsets.only(top: 12),
            child: Column(
              children: [
                if (load != null)
                  ListTile(
                    leading: const Icon(LucideIcons.gauge),
                    title: const Text('Carga (1 min)'),
                    trailing: Text(load.toStringAsFixed(2)),
                  ),
                if (uptime != null)
                  ListTile(
                    leading: const Icon(LucideIcons.power),
                    title: const Text('Encendida'),
                    trailing: Text(
                      uptime >= 48
                          ? '${(uptime / 24).toStringAsFixed(1)} días'
                          : '${uptime.toStringAsFixed(1)} h',
                    ),
                  ),
                if (s['model'] != null)
                  ListTile(
                    leading: const Icon(LucideIcons.bot),
                    title: const Text('Modelo del asistente'),
                    trailing: Text('${s['model']}'),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Metric extends StatelessWidget {
  const _Metric({
    required this.icon,
    required this.title,
    required this.value,
    required this.progress,
    required this.color,
    this.trailing,
  });
  final IconData icon;
  final String title;
  final String value;
  final double progress;
  final Color color;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, color: color),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
                ?trailing,
              ],
            ),
            const SizedBox(height: 8),
            Text(
              value,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: LinearProgressIndicator(
                value: progress.clamp(0.0, 1.0),
                minHeight: 6,
                color: color,
                backgroundColor: kLine,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.text, required this.color});
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.15),
      borderRadius: BorderRadius.circular(99),
    ),
    child: Text(
      text,
      style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w700),
    ),
  );
}

class _BackupCard extends StatefulWidget {
  const _BackupCard({required this.info, required this.onDone});
  final Map<String, dynamic> info;
  final VoidCallback onDone;

  @override
  State<_BackupCard> createState() => _BackupCardState();
}

class _BackupCardState extends State<_BackupCard> {
  bool _busy = false;

  Future<void> _create() async {
    final api = context.read<AppState>().api;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      await api.createBackup();
      messenger.showSnackBar(
        const SnackBar(content: Text('Copia en marcha: tarda unos segundos')),
      );
      await Future<void>.delayed(const Duration(seconds: 6));
      widget.onDone();
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final last = widget.info['last'] as Map?;
    final running = widget.info['running'] == true || _busy;
    final error = widget.info['error'] as String?;
    final String text;
    if (running) {
      text = 'Creando una copia ahora…';
    } else if (last == null) {
      text = 'Aún no hay copias';
    } else {
      text =
          'Última: ${formatServerDate(last['created_at'] as String?)} · ${last['size_mb']} MB\n'
          '${widget.info['count']} guardadas en el servidor';
    }
    return Card(
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(LucideIcons.archive, color: context.appAccentSoft),
                SizedBox(width: 10),
                Text(
                  'Copia de seguridad',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(text, style: const TextStyle(color: kMuted)),
            if (error != null) ...[
              const SizedBox(height: 6),
              Text('Error: $error', style: const TextStyle(color: kBad)),
            ],
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: running ? null : _create,
              icon: const Icon(LucideIcons.download),
              label: const Text('Crear copia ahora'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Dispositivos vinculados al servidor, con opción de revocarlos.
class DevicesScreen extends StatefulWidget {
  const DevicesScreen({super.key});

  @override
  State<DevicesScreen> createState() => _DevicesScreenState();
}

class _DevicesScreenState extends State<DevicesScreen> {
  List<Map<String, dynamic>>? _items;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final d = await context.read<AppState>().api.devices();
      if (!mounted) return;
      setState(() => _items = d.where((x) => x['revoked_at'] == null).toList());
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    }
  }

  Future<void> _revoke(Map<String, dynamic> d) async {
    final state = context.read<AppState>();
    final messenger = ScaffoldMessenger.of(context);
    final isMe = d['id'] == state.api.deviceId;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Revocar “${d['name']}”'),
        content: Text(
          isMe
              ? 'Es este teléfono: se cerrará la sesión y necesitarás un código nuevo para volver a entrar.'
              : 'Ese dispositivo dejará de tener acceso a la biblioteca.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kBad),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Revocar'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await state.api.revokeDevice(d['id'] as int);
      if (isMe) {
        await state.unpair(revokeOnServer: false);
        return;
      }
      messenger.showSnackBar(
        const SnackBar(content: Text('Dispositivo revocado')),
      );
      _load();
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final me = context.read<AppState>().api.deviceId;
    Widget body;
    if (_error != null) {
      body = ErrorRetry(message: _error!, onRetry: _load);
    } else if (_items == null) {
      body = const Center(child: CircularProgressIndicator());
    } else {
      body = RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.symmetric(vertical: 8),
          children: [
            for (final d in _items!)
              ListTile(
                leading: Icon(
                  (d['name'] as String? ?? '').toLowerCase().contains(
                            'navegador',
                          ) ||
                          (d['name'] as String? ?? '').toLowerCase().contains(
                            'pc',
                          )
                      ? LucideIcons.monitor
                      : LucideIcons.smartphone,
                ),
                title: Text(
                  d['id'] == me
                      ? '${d['name']} (este teléfono)'
                      : '${d['name']}',
                ),
                subtitle: Text(
                  'Última actividad: ${formatServerDate(d['last_seen'] as String?)}',
                ),
                trailing: TextButton(
                  onPressed: () => _revoke(d),
                  style: TextButton.styleFrom(foregroundColor: kBad),
                  child: const Text('Revocar'),
                ),
              ),
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'Para vincular otro dispositivo, genera un código en el servidor con\n'
                'python3 -m api.cli pair (desde la carpeta del servidor).',
                style: TextStyle(color: kMuted, fontSize: 13),
              ),
            ),
          ],
        ),
      );
    }
    return PhotoScaffold(
      appBar: AppBar(title: const Text('Dispositivos vinculados')),
      body: body,
    );
  }
}
