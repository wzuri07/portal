import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../offline/offline_store.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'book_screen.dart';

/// Novelas guardadas en el teléfono y el espacio que ocupan.
class OfflineScreen extends StatefulWidget {
  const OfflineScreen({super.key});

  @override
  State<OfflineScreen> createState() => _OfflineScreenState();
}

class _OfflineScreenState extends State<OfflineScreen> {
  late final AppState _state;

  OfflineStore get _store => _state.api.store;

  @override
  void initState() {
    super.initState();
    _state = context.read<AppState>();
    _state.offline.addListener(_changed);
    _store.revision.addListener(_changed);
  }

  @override
  void dispose() {
    _state.offline.removeListener(_changed);
    _store.revision.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<bool> _confirm(String title, String text) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(text),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kBad),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Quitar'),
          ),
        ],
      ),
    );
    return ok == true;
  }

  @override
  Widget build(BuildContext context) {
    final novels = _store.novels();
    return PhotoScaffold(
      appBar: AppBar(
        title: const Text('Lectura sin conexión'),
        actions: [
          if (novels.isNotEmpty)
            IconButton(
              icon: const Icon(LucideIcons.trash),
              tooltip: 'Quitar todo',
              onPressed: () async {
                if (await _confirm(
                  'Quitar todo',
                  'Se borran todos los capítulos guardados en este teléfono. Las novelas siguen en el servidor.',
                )) {
                  await _state.offline.removeAll();
                }
              },
            ),
        ],
      ),
      body: novels.isEmpty
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'No hay novelas guardadas en el teléfono.\n\n'
                  'Abre una novela y toca “Guardar para leer sin conexión”.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: kMuted),
                ),
              ),
            )
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Card(
                  margin: EdgeInsets.zero,
                  child: ListTile(
                    leading: Icon(
                      LucideIcons.hardDrive,
                      color: context.appAccentSoft,
                    ),
                    title: Text(
                      '${formatBytes(_store.totalBytes)} en el teléfono',
                    ),
                    subtitle: Text(
                      '${plural(novels.length, 'novela', 'novelas')} · '
                      'el progreso leído sin conexión se envía al servidor al volver a conectar',
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                for (final n in novels) _tile(n),
              ],
            ),
    );
  }

  Widget _tile(Map<String, dynamic> n) {
    final id = n['id'] as int;
    final job = _state.offline.job(id);
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        contentPadding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
        leading: SizedBox(
          width: 40,
          height: 58,
          child: BookCover(novelId: id, radius: 6, iconSize: 18),
        ),
        title: Text(
          n['title'] as String? ?? '',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Text(
          job != null && job.running
              ? 'Guardando · ${job.done} de ${job.total}'
              : '${n['chapters_downloaded']} de ${n['chapters_total']} capítulos · '
                    '${formatBytes(_store.bytesOf(id))}',
        ),
        trailing: IconButton(
          icon: const Icon(LucideIcons.trash2),
          tooltip: 'Quitar del teléfono',
          onPressed: () async {
            if (await _confirm(
              'Quitar del teléfono',
              'Se borran los capítulos de “${n['title']}” guardados en este teléfono. La novela sigue en el servidor.',
            )) {
              await _state.offline.remove(id);
            }
          },
        ),
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => BookScreen(book: n)),
        ),
      ),
    );
  }
}
