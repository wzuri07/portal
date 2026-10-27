import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../api/api_client.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../widgets/common.dart';

class BookmarksScreen extends StatefulWidget {
  const BookmarksScreen({super.key});

  @override
  State<BookmarksScreen> createState() => _BookmarksScreenState();
}

class _BookmarksScreenState extends State<BookmarksScreen> {
  List<Map<String, dynamic>>? _items;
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
      _loading = _items == null;
      _error = null;
    });
    try {
      final b = await context.read<AppState>().api.bookmarks();
      if (!mounted) return;
      setState(() {
        _items = b ?? [];
        _missing = b == null;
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

  Future<void> _delete(Map<String, dynamic> b) async {
    final api = context.read<AppState>().api;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _items!.remove(b));
    try {
      await api.deleteBookmark(b['id'] as int);
      messenger.showSnackBar(const SnackBar(content: Text('Marcador quitado')));
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
      _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    return PhotoScaffold(
      appBar: AppBar(title: const Text('Marcadores')),
      body: _body(),
    );
  }

  Widget _body() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) return ErrorRetry(message: _error!, onRetry: _load);
    if (_missing) return const NeedsServerUpdate(what: 'Guardar marcadores');
    if (_items!.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'Aún no tienes marcadores.\nEn el lector, toca el icono de marcador para guardar un capítulo.',
            textAlign: TextAlign.center,
            style: TextStyle(color: kMuted),
          ),
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        padding: const EdgeInsets.symmetric(vertical: 8),
        itemCount: _items!.length,
        separatorBuilder: (_, _) => const Divider(height: 1, indent: 84),
        itemBuilder: (context, i) {
          final b = _items![i];
          final note = (b['note'] as String?) ?? '';
          return Dismissible(
            key: ValueKey(b['id']),
            direction: DismissDirection.endToStart,
            background: Container(
              alignment: Alignment.centerRight,
              padding: const EdgeInsets.only(right: 24),
              color: kBad.withValues(alpha: 0.2),
              child: const Icon(LucideIcons.trash2, color: kBad),
            ),
            onDismissed: (_) => _delete(b),
            child: ListTile(
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 6,
              ),
              leading: SizedBox(
                width: 52,
                height: 72,
                child: BookCover(
                  novelId: b['novel_id'] as int,
                  radius: 8,
                  iconSize: 22,
                ),
              ),
              title: Text(
                b['novel_title'] as String? ?? '',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                [
                  'Capítulo ${b['chapter_number']}',
                  if (note.isNotEmpty) note,
                  formatServerDate(b['created_at'] as String?),
                ].join(' · '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: const Icon(LucideIcons.chevronRight),
              onTap: () => openReaderAt(
                context,
                novelId: b['novel_id'] as int,
                chapterId: b['chapter_id'] as int,
              ),
            ),
          );
        },
      ),
    );
  }
}
