import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../theme.dart';
import 'reader_settings_sheet.dart';

/// Panel del lector: se abre al tocar el centro de la página. Cuatro pestañas:
/// capítulo y acciones, tema y brillo, letra, y más ajustes.
class ReaderPanel extends StatefulWidget {
  const ReaderPanel({
    super.key,
    required this.chapters,
    required this.index,
    required this.progress,
    required this.words,
    required this.canGo,
    required this.onGo,
    required this.onContents,
    required this.onAbout,
    required this.onSpeak,
    required this.onTranslate,
    required this.onOffline,
    required this.onGlossary,
    required this.onBookmark,
    required this.speaking,
    required this.translating,
    required this.offlineLabel,
    required this.offlineSaved,
    required this.marked,
  });

  final List<Map<String, dynamic>> chapters;
  final int index;
  final ValueListenable<double>
  progress; // avance dentro del capítulo, de 0 a 1
  final int words; // palabras del capítulo, para "quedan N min"
  final bool Function(int index) canGo;
  final void Function(int index) onGo;
  final VoidCallback onContents;
  final VoidCallback onAbout;
  final VoidCallback onSpeak;
  final VoidCallback onTranslate;
  final VoidCallback onOffline;
  final VoidCallback? onGlossary; // null si el servidor aún no tiene glosario
  final VoidCallback? onBookmark; // null si el servidor aún no tiene marcadores
  final bool speaking;
  final bool translating; // se está mostrando una traducción
  final String? offlineLabel; // "Guardando 12 de 80" mientras se guarda
  final bool offlineSaved;
  final bool marked;

  @override
  State<ReaderPanel> createState() => _ReaderPanelState();
}

class _ReaderPanelState extends State<ReaderPanel> {
  static const _wordsPerMinute = 220;
  int _tab = 0;
  int? _drag; // capítulo señalado mientras se arrastra el control

  /// Capítulo descargado más cercano a [i].
  int _nearest(int i) {
    for (var d = 0; d < widget.chapters.length; d++) {
      if (widget.canGo(i + d)) return i + d;
      if (widget.canGo(i - d)) return i - d;
    }
    return widget.index;
  }

  String _chapterLabel(int i) {
    final c = widget.chapters[i];
    final title = (c['title'] as String?) ?? '';
    return 'Cap. ${c['number']}${title.isEmpty ? '' : ' · $title'}';
  }

  @override
  Widget build(BuildContext context) {
    final maxHeight = MediaQuery.sizeOf(context).height * 0.62;
    return Material(
      color: kSurface,
      elevation: 12,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
      clipBehavior: Clip.antiAlias,
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              margin: const EdgeInsets.only(top: 10, bottom: 6),
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: kLine,
                borderRadius: BorderRadius.circular(99),
              ),
            ),
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxHeight),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
                child: switch (_tab) {
                  1 => const ReaderThemeTab(),
                  2 => const ReaderFontTab(),
                  3 => const ReaderMoreTab(),
                  _ => _main(),
                },
              ),
            ),
            const Divider(height: 1),
            Row(
              children: [
                _tabButton(0, LucideIcons.bookOpen, 'Capítulo'),
                _tabButton(1, LucideIcons.sun, 'Tema y brillo'),
                _tabButton(2, LucideIcons.type, 'Letra'),
                _tabButton(3, LucideIcons.ellipsis, 'Más ajustes'),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _tabButton(int tab, IconData icon, String tooltip) => Expanded(
    child: IconButton(
      icon: Icon(icon, color: _tab == tab ? context.appAccentSoft : kMuted),
      tooltip: tooltip,
      isSelected: _tab == tab,
      onPressed: () => setState(() => _tab = tab),
    ),
  );

  Widget _main() {
    final total = widget.chapters.length;
    final shown = _drag ?? widget.index;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
          decoration: BoxDecoration(
            color: kSurface2,
            borderRadius: BorderRadius.circular(18),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ValueListenableBuilder<double>(
                valueListenable: widget.progress,
                builder: (context, value, _) {
                  final book = total > 0
                      ? (widget.index + value) / total * 100
                      : 0.0;
                  final left = ((1 - value) * widget.words / _wordsPerMinute)
                      .ceil();
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _drag != null
                            ? _chapterLabel(shown)
                            : '${book.toStringAsFixed(1)} % · ${_chapterLabel(shown)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      if (_drag == null && widget.words > 0)
                        Text(
                          '${(value * 100).round()} % del capítulo'
                          '${left > 0 ? ' · quedan $left min' : ''}',
                          style: const TextStyle(fontSize: 12, color: kMuted),
                        ),
                    ],
                  );
                },
              ),
              Row(
                children: [
                  IconButton(
                    icon: const Icon(LucideIcons.chevronLeft),
                    tooltip: 'Capítulo anterior',
                    onPressed: widget.canGo(widget.index - 1)
                        ? () => widget.onGo(widget.index - 1)
                        : null,
                  ),
                  Expanded(
                    child: Slider(
                      value: shown.toDouble().clamp(
                        0.0,
                        (total - 1).toDouble(),
                      ),
                      min: 0,
                      max: total > 1 ? (total - 1).toDouble() : 1,
                      onChanged: total > 1
                          ? (v) => setState(() => _drag = v.round())
                          : null,
                      onChangeEnd: (v) {
                        final target = _nearest(v.round());
                        setState(() => _drag = null);
                        if (target != widget.index) widget.onGo(target);
                      },
                    ),
                  ),
                  IconButton(
                    icon: const Icon(LucideIcons.chevronRight),
                    tooltip: 'Capítulo siguiente',
                    onPressed: widget.canGo(widget.index + 1)
                        ? () => widget.onGo(widget.index + 1)
                        : null,
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: _Card(
                icon: LucideIcons.list,
                title: 'Contenido',
                subtitle: plural(total),
                onTap: widget.onContents,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _Card(
                icon: LucideIcons.info,
                title: 'Sobre la novela',
                trailing: LucideIcons.chevronRight,
                onTap: widget.onAbout,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: _Square(
                icon: widget.speaking
                    ? LucideIcons.circleStop
                    : LucideIcons.headphones,
                label: widget.speaking ? 'Parar voz' : 'Voz',
                active: widget.speaking,
                onTap: widget.onSpeak,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _Square(
                icon: LucideIcons.languages,
                label: 'Traducir',
                active: widget.translating,
                onTap: widget.onTranslate,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _Square(
                icon: widget.offlineSaved
                    ? LucideIcons.circleCheck
                    : LucideIcons.circleArrowDown,
                label:
                    widget.offlineLabel ??
                    (widget.offlineSaved ? 'Guardada' : 'Guardar'),
                active: widget.offlineSaved,
                onTap: widget.onOffline,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: _Card(
                icon: LucideIcons.replace,
                title: 'Glosario',
                onTap: widget.onGlossary,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _Card(
                icon: widget.marked ? LucideIcons.bookmark : LucideIcons.bookmark,
                title: widget.marked ? 'Quitar marcador' : 'Añadir marcador',
                onTap: widget.onBookmark,
              ),
            ),
          ],
        ),
      ],
    );
  }

  static String plural(int n) => '$n ${n == 1 ? 'capítulo' : 'capítulos'}';
}

class _Card extends StatelessWidget {
  const _Card({
    required this.icon,
    required this.title,
    this.subtitle,
    this.trailing,
    required this.onTap,
  });
  final IconData icon;
  final String title;
  final String? subtitle;
  final IconData? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return Material(
      color: kSurface2,
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Opacity(
          opacity: enabled ? 1 : 0.4,
          child: Container(
            constraints: const BoxConstraints(minHeight: 60),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                Icon(icon, size: 22, color: kFg),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                        ),
                      ),
                      if (subtitle != null)
                        Text(
                          subtitle!,
                          style: const TextStyle(fontSize: 12, color: kMuted),
                        ),
                    ],
                  ),
                ),
                if (trailing != null) Icon(trailing, size: 20, color: kMuted),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Square extends StatelessWidget {
  const _Square({
    required this.icon,
    required this.label,
    this.active = false,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: active ? context.appAccent.withValues(alpha: 0.22) : kSurface2,
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 24, color: active ? context.appAccentSoft : kFg),
              const SizedBox(height: 6),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11.5, color: kMuted),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
