import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../edition.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../update/updater.dart';
import '../widgets/common.dart';
import 'bookmarks_screen.dart';
import 'offline_screen.dart';
import 'server_screen.dart';
import 'stats_screen.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  Future<void> _confirmUnpair(BuildContext context) async {
    final state = context.read<AppState>();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Desvincular dispositivo'),
        content: const Text(
          'Se revocará el acceso de este teléfono en el servidor y se borrará su token, '
          'junto con las novelas guardadas para leer sin conexión. '
          'Para volver a entrar necesitarás un código nuevo.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kBad),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Desvincular'),
          ),
        ],
      ),
    );
    if (ok == true) await state.unpair();
  }

  void _push(BuildContext context, Widget screen) =>
      Navigator.push(context, MaterialPageRoute(builder: (_) => screen));

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const ScreenTitle('Ajustes', eyebrow: 'Servidor, lectura y app'),
        const SizedBox(height: 16),
        const _Section('Servidor'),
        Card(
          margin: EdgeInsets.zero,
          child: Column(
            children: [
              ListTile(
                leading: Icon(LucideIcons.server, color: context.appAccentSoft),
                title: const Text('Servidor'),
                subtitle: Text(state.api.baseUrl ?? '-'),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(LucideIcons.heartPulse),
                title: const Text('Estado del servidor'),
                subtitle: const Text('Temperatura, memoria, disco'),
                trailing: const Icon(LucideIcons.chevronRight),
                onTap: () => _push(context, const ServerStatusScreen()),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(LucideIcons.monitorSmartphone),
                title: const Text('Dispositivos vinculados'),
                subtitle: const Text('Ver y revocar accesos'),
                trailing: const Icon(LucideIcons.chevronRight),
                onTap: () => _push(context, const DevicesScreen()),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        const _Section('Lectura'),
        Card(
          margin: EdgeInsets.zero,
          child: Column(
            children: [
              ListTile(
                leading: const Icon(LucideIcons.circleArrowDown),
                title: const Text('Lectura sin conexión'),
                subtitle: const Text('Novelas guardadas en el teléfono'),
                trailing: const Icon(LucideIcons.chevronRight),
                onTap: () => _push(context, const OfflineScreen()),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(LucideIcons.bookmark),
                title: const Text('Marcadores'),
                trailing: const Icon(LucideIcons.chevronRight),
                onTap: () => _push(context, const BookmarksScreen()),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(LucideIcons.chartColumn),
                title: const Text('Estadísticas'),
                trailing: const Icon(LucideIcons.chevronRight),
                onTap: () => _push(context, const StatsScreen()),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        const _Section('App'),
        Card(
          margin: EdgeInsets.zero,
          child: Column(
            children: [
              for (final s in Extensions.settings) ...[
                ListTile(
                  leading: Icon(s.icon),
                  title: Text(s.title),
                  subtitle: s.subtitle == null ? null : Text(s.subtitle!),
                  trailing: const Icon(LucideIcons.chevronRight),
                  onTap: () => s.onTap(context),
                ),
                const Divider(height: 1),
              ],
              if (Updater.enabled) ...[
                const _UpdateTile(),
                const Divider(height: 1),
              ],
              AboutListTile(
                icon: const Icon(LucideIcons.info),
                applicationName: 'Portal',
                applicationLegalese: '© 2026 · Licencia MIT\nCódigo abierto. Tu contenido vive solo en tu servidor.',
                aboutBoxChildren: const [
                  SizedBox(height: 12),
                  Text('Tipografía Inter (SIL OFL 1.1) · Iconos Lucide (ISC).'),
                ],
                child: const Text('Acerca de Portal'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            foregroundColor: kBad,
            side: BorderSide(color: kBad.withValues(alpha: 0.5)),
            padding: const EdgeInsets.symmetric(vertical: 14),
          ),
          onPressed: () => _confirmUnpair(context),
          icon: const Icon(LucideIcons.unlink),
          label: const Text('Desvincular este dispositivo'),
        ),
      ],
    );
  }
}

class _Section extends StatelessWidget {
  const _Section(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(left: 4, bottom: 8),
    child: Text(
      text.toUpperCase(),
      style: const TextStyle(
        fontSize: 12,
        letterSpacing: 1.2,
        fontWeight: FontWeight.w700,
        color: kMuted,
      ),
    ),
  );
}

class _UpdateTile extends StatefulWidget {
  const _UpdateTile();

  @override
  State<_UpdateTile> createState() => _UpdateTileState();
}

class _UpdateTileState extends State<_UpdateTile> {
  String _version = '';
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    Updater.installed()
        .then((v) {
          if (mounted) setState(() => _version = '${v.name} (${v.code})');
        })
        .catchError((_) {});
  }

  Future<void> _check() async {
    final api = context.read<AppState>().api;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _checking = true);
    try {
      final info = await Updater.check(api);
      if (!mounted) return;
      if (info == null) {
        messenger.showSnackBar(
          const SnackBar(content: Text('Ya tienes la última versión')),
        );
      } else {
        await showUpdateSheet(context, info);
      }
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text('No se pudo comprobar: $e')),
      );
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: const Icon(LucideIcons.download),
      title: const Text('Buscar actualización'),
      subtitle: Text(
        _version.isEmpty ? 'Versión instalada' : 'Versión instalada: $_version',
      ),
      trailing: _checking
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(LucideIcons.chevronRight),
      onTap: _checking ? null : _check,
    );
  }
}
