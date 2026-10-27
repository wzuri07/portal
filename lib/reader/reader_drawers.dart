import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../theme.dart';
import '../widgets/common.dart';

/// Panel izquierdo del lector: lista de capítulos y marcadores de la novela.
class ReaderContentsDrawer extends StatefulWidget {
  const ReaderContentsDrawer({
    super.key,
    required this.chapters,
    required this.current,
    required this.marks,
    required this.onOpen,
  });
  final List<Map<String, dynamic>> chapters;
  final int current;
  final Set<int> marks; // ids de los capítulos con marcador
  final void Function(int index) onOpen;

  @override
  State<ReaderContentsDrawer> createState() => _ReaderContentsDrawerState();
}

class _ReaderContentsDrawerState extends State<ReaderContentsDrawer> {
  static const _rowHeight = 52.0;
  late final ScrollController _controller = ScrollController(
    initialScrollOffset: _offsetFor(widget.current),
  );

  static double _offsetFor(int current) =>
      math.max(0.0, (current - 3) * _rowHeight);

  @override
  void didUpdateWidget(covariant ReaderContentsDrawer oldWidget) {
    super.didUpdateWidget(oldWidget);
    // El panel se queda montado entre aperturas: si avanzó de capítulo desde
    // la última vez, se salta a la posición del capítulo actual.
    if (oldWidget.current == widget.current) return;
    final target = _offsetFor(widget.current);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_controller.hasClients) return;
      _controller.jumpTo(
        target.clamp(0.0, _controller.position.maxScrollExtent),
      );
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Widget _row(int i) {
    final c = widget.chapters[i];
    final ready = c['status'] == 'downloaded';
    final current = i == widget.current;
    return ListTile(
      dense: true,
      enabled: ready,
      selected: current,
      selectedTileColor: context.appAccent.withValues(alpha: 0.18),
      selectedColor: kFg,
      title: Text(
        '${c['number']}. ${c['title'] ?? ''}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: current
          ? Icon(LucideIcons.play, size: 18, color: context.appAccentSoft)
          : widget.marks.contains(c['id'])
          ? Icon(LucideIcons.bookmark, size: 16, color: context.appAccentSoft)
          : ready
          ? null
          : const Icon(LucideIcons.cloudOff, size: 16),
      onTap: ready
          ? () {
              Navigator.pop(context);
              widget.onOpen(i);
            }
          : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final width = math.min(340.0, MediaQuery.sizeOf(context).width * 0.86);
    final marked = [
      for (var i = 0; i < widget.chapters.length; i++)
        if (widget.marks.contains(widget.chapters[i]['id'])) i,
    ];
    return Drawer(
      width: width,
      child: SafeArea(
        child: DefaultTabController(
          length: 2,
          child: Column(
            children: [
              TabBar(
                tabs: [
                  Tab(text: 'Contenido · ${widget.chapters.length}'),
                  Tab(text: 'Marcadores · ${marked.length}'),
                ],
              ),
              Expanded(
                child: TabBarView(
                  children: [
                    ListView.builder(
                      controller: _controller,
                      itemExtent: _rowHeight,
                      itemCount: widget.chapters.length,
                      itemBuilder: (context, i) => _row(i),
                    ),
                    marked.isEmpty
                        ? const Center(
                            child: Padding(
                              padding: EdgeInsets.all(24),
                              child: Text(
                                'Aún no hay marcadores en esta novela.',
                                textAlign: TextAlign.center,
                                style: TextStyle(color: kMuted),
                              ),
                            ),
                          )
                        : ListView.builder(
                            itemExtent: _rowHeight,
                            itemCount: marked.length,
                            itemBuilder: (context, i) => _row(marked[i]),
                          ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Panel derecho del lector: datos de la novela.
class ReaderAboutDrawer extends StatelessWidget {
  const ReaderAboutDrawer({
    super.key,
    required this.novelId,
    required this.book,
    required this.chapterCount,
    required this.savedOffline,
  });
  final int novelId;
  final Map<String, dynamic>?
  book; // null mientras se carga o si no se pudo leer
  final int chapterCount;
  final int savedOffline; // capítulos guardados en el teléfono

  @override
  Widget build(BuildContext context) {
    final width = math.min(360.0, MediaQuery.sizeOf(context).width * 0.88);
    final b = book;
    final description = (b?['description'] as String?) ?? '';
    return Drawer(
      width: width,
      child: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 96,
                  height: 140,
                  child: BookCover(novelId: novelId, radius: 10),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        (b?['title'] as String?) ?? 'Novela',
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        (b?['author'] as String?) ?? 'Autor desconocido',
                        style: const TextStyle(color: kMuted),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Card(
              margin: EdgeInsets.zero,
              child: Column(
                children: [
                  ListTile(
                    dense: true,
                    leading: const Icon(LucideIcons.bookOpen),
                    title: Text(plural(chapterCount, 'capítulo', 'capítulos')),
                  ),
                  if (savedOffline > 0)
                    ListTile(
                      dense: true,
                      leading: const Icon(LucideIcons.circleCheck, color: kOk),
                      title: Text(
                        '$savedOffline en el teléfono, para leer sin conexión',
                      ),
                    ),
                ],
              ),
            ),
            if (description.isNotEmpty) ...[
              const SizedBox(height: 16),
              const Text(
                'Sinopsis',
                style: TextStyle(fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 6),
              Text(description, style: const TextStyle(height: 1.5)),
            ],
          ],
        ),
      ),
    );
  }
}
