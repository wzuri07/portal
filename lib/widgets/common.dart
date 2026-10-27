import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../api/api_client.dart';
import '../screens/reader_screen.dart';
import '../state/app_state.dart';
import '../theme.dart';

/// Portada de una novela con respaldo cuando no hay imagen.
///
/// Mientras la imagen descarga se ve un recuadro con un color propio de la
/// novela (el mismo tono que usa la web) y, al llegar, la portada aparece con
/// un fundido. Las ya vistas en esta sesión salen de la caché de imágenes de
/// Flutter sin parpadeo.
class BookCover extends StatelessWidget {
  const BookCover({
    super.key,
    required this.novelId,
    this.radius = 12,
    this.iconSize = 36,
    this.title,
  });
  final int novelId;
  final double radius;
  final double iconSize;

  /// Si se da y cabe, sus primeras letras se ven en grande en el recuadro.
  final String? title;

  @override
  Widget build(BuildContext context) {
    final api = context.read<AppState>().api;
    final local = api.store.coverFile(novelId);
    Widget placeholder() =>
        CoverPlaceholder(novelId: novelId, iconSize: iconSize, title: title);
    // Portada guardada en el teléfono (novelas para leer sin conexión).
    Widget saved() => local == null
        ? placeholder()
        : Image.file(
            local,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => placeholder(),
          );
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox.expand(
        child: !api.online.value && local != null
            ? saved()
            : Image.network(
                // Una portada que falló sin conexión no se vuelve a pedir sola:
                // al cambiar la conexión cambia la clave y se pide de nuevo.
                key: ValueKey(api.online.value),
                api.coverUrl(novelId),
                headers: api.authHeaders,
                fit: BoxFit.cover,
                frameBuilder: (context, child, frame, sync) {
                  if (sync) return child;
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      placeholder(),
                      AnimatedOpacity(
                        opacity: frame == null ? 0 : 1,
                        duration: const Duration(milliseconds: 200),
                        curve: Curves.easeOut,
                        child: child,
                      ),
                    ],
                  );
                },
                errorBuilder: (_, _, _) => saved(),
              ),
      ),
    );
  }
}

/// Recuadro de una novela sin portada (o mientras carga): degradado con un
/// tono sacado del id, como en la web, el icono y las primeras letras del título.
class CoverPlaceholder extends StatelessWidget {
  const CoverPlaceholder({
    super.key,
    required this.novelId,
    this.iconSize = 36,
    this.title,
  });
  final int novelId;
  final double iconSize;
  final String? title;

  static List<Color> colorsFor(int novelId) {
    final hue = ((novelId * 67 + 200) % 360).toDouble();
    return [
      HSLColor.fromAHSL(1, hue, 0.45, 0.28).toColor(),
      HSLColor.fromAHSL(1, (hue + 40) % 360, 0.5, 0.12).toColor(),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final chars = (title ?? '').trim().characters.take(2);
    final letters = chars.isEmpty
        ? ''
        : chars.first.toUpperCase() + chars.skip(1).toString();
    final icon = Icon(
      LucideIcons.bookOpen,
      size: iconSize,
      color: kFg.withValues(alpha: 0.55),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: colorsFor(novelId),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, c) {
          // Las letras solo si el recuadro es de tarjeta, no de miniatura.
          final roomy = letters.isNotEmpty && c.maxHeight >= 110;
          return Center(
            child: roomy
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        letters,
                        style: TextStyle(
                          fontSize: c.maxWidth * 0.34,
                          fontWeight: FontWeight.w900,
                          letterSpacing: -1,
                          color: kFg.withValues(alpha: 0.85),
                        ),
                      ),
                      const SizedBox(height: 4),
                      icon,
                    ],
                  )
                : icon,
          );
        },
      ),
    );
  }
}

/// true si la novela viene de la lista guardada sin conexión pero su texto
/// no está en el teléfono: se ve atenuada y no se puede abrir.
bool unavailableOffline(BuildContext context, Map<String, dynamic> book) {
  if (book['cached'] != true) return false;
  final id = (book['id'] as num).toInt();
  return !context.read<AppState>().api.store.hasNovel(id);
}

void showNotSavedOffline(BuildContext context) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      const SnackBar(
        content: Text(
          'Esta novela no está guardada en el teléfono. Conéctate para leerla, '
          'o guárdala para leer sin conexión.',
        ),
      ),
    );
}

/// Icono pequeño de "no disponible sin conexión" para las tarjetas atenuadas.
class CloudOffBadge extends StatelessWidget {
  const CloudOffBadge({super.key});

  @override
  Widget build(BuildContext context) => CircleAvatar(
    radius: 12,
    backgroundColor: kBg.withValues(alpha: 0.8),
    child: const Icon(LucideIcons.cloudOff, size: 15, color: kMuted),
  );
}

/// Cuánto se leyó de una novela, según su progreso y su estantería.
class ReadingState {
  const ReadingState({this.chapter, this.read, this.finished = false});

  /// Capítulo por el que va (null si no se empezó).
  final int? chapter;

  /// Fracción leída, de 0 a 1 (null si no se empezó).
  final double? read;
  final bool finished;

  bool get started => read != null;

  /// leído = ((capítulo - 1) + posición) / total. Terminada si está en la
  /// estantería "finished" o ya se leyó casi todo.
  factory ReadingState.of(
    Map<String, dynamic> book,
    Map<String, dynamic>? progress, {
    String? shelf,
  }) {
    final total = (book['chapters_total'] as num?)?.toInt() ?? 0;
    final chapter = (progress?['chapter_number'] as num?)?.toInt();
    double? read;
    if (chapter != null && total > 0) {
      final position = ((progress?['position'] as num?)?.toDouble() ?? 0).clamp(
        0.0,
        1.0,
      );
      read = (((chapter - 1) + position) / total).clamp(0.0, 1.0);
    }
    return ReadingState(
      chapter: chapter,
      read: read,
      finished: shelf == 'finished' || (read ?? 0) >= 0.99,
    );
  }
}

/// Barra fina de lectura: acento a medias, verde llena si está terminada y
/// nada si no se empezó.
class ReadingBar extends StatelessWidget {
  const ReadingBar({super.key, required this.state});
  final ReadingState state;

  @override
  Widget build(BuildContext context) {
    if (!state.finished && !state.started) return const SizedBox(height: 3);
    return ClipRRect(
      borderRadius: BorderRadius.circular(99),
      child: LinearProgressIndicator(
        value: state.finished ? 1 : state.read,
        minHeight: 3,
        color: state.finished ? kOk : context.appAccent,
        backgroundColor: kFg.withValues(alpha: 0.1),
      ),
    );
  }
}

/// "hace 5 min", "hace 2 h", "hace 3 días".
String formatAgo(DateTime when, {DateTime? now}) {
  final d = (now ?? DateTime.now()).difference(when);
  if (d.inMinutes < 1) return 'hace un momento';
  if (d.inMinutes < 60) return 'hace ${d.inMinutes} min';
  if (d.inHours < 24) return 'hace ${d.inHours} h';
  return 'hace ${plural(d.inDays, 'día', 'días')}';
}

/// Tarjeta pequeña con icono, valor y etiqueta (racha, tiempo, etc.).
class StatTile extends StatelessWidget {
  const StatTile({
    super.key,
    required this.icon,
    required this.color,
    required this.value,
    required this.label,
  });
  final IconData icon;
  final Color color;
  final String value;
  final String label;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: kSurface.withValues(alpha: 0.86),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: kLine),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(icon, color: color, size: 20),
            ),
            const SizedBox(height: 10),
            Text(
              value,
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            Text(
              label,
              style: const TextStyle(fontSize: 12, color: kMuted),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }
}

/// Mensaje de error con botón para reintentar.
class ErrorRetry extends StatelessWidget {
  const ErrorRetry({super.key, required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            FilledButton(onPressed: onRetry, child: const Text('Reintentar')),
          ],
        ),
      ),
    );
  }
}

/// Aviso cuando el servidor todavía no tiene una ruta nueva.
class NeedsServerUpdate extends StatelessWidget {
  const NeedsServerUpdate({super.key, required this.what});
  final String what;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          '$what necesita la actualización del servidor (web-update). '
          'Instálala en el servidor y vuelve a intentarlo.',
          textAlign: TextAlign.center,
          style: const TextStyle(color: kMuted),
        ),
      ),
    );
  }
}

String plural(int n, String one, String many) => '$n ${n == 1 ? one : many}';

String formatMinutes(int min) =>
    min < 60 ? '$min min' : '${(min / 60).round()} h';

/// SQLite guarda las fechas en UTC sin zona; se convierten a la hora local.
DateTime? parseServerDate(String? s) {
  if (s == null || s.isEmpty) return null;
  final iso = s.contains('T') ? s : s.replaceFirst(' ', 'T');
  final hasZone = iso.endsWith('Z') || RegExp(r'[+-]\d\d:\d\d$').hasMatch(iso);
  return DateTime.tryParse(hasZone ? iso : '${iso}Z')?.toLocal();
}

String formatServerDate(String? s) {
  final d = parseServerDate(s);
  if (d == null) return '';
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(d.day)}/${two(d.month)}/${d.year} ${two(d.hour)}:${two(d.minute)}';
}

/// Carga los capítulos de una novela y abre el lector en [chapterId].
Future<void> openReaderAt(
  BuildContext context, {
  required int novelId,
  required int chapterId,
  double position = 0,
}) async {
  final api = context.read<AppState>().api;
  final messenger = ScaffoldMessenger.of(context);
  final navigator = Navigator.of(context);
  try {
    final chapters = await api.chapters(novelId);
    final index = chapters.indexWhere((c) => c['id'] == chapterId);
    if (index < 0) {
      messenger.showSnackBar(
        const SnackBar(content: Text('Ese capítulo ya no existe')),
      );
      return;
    }
    await navigator.push(
      MaterialPageRoute(
        builder: (_) => ReaderScreen(
          novelId: novelId,
          chapters: chapters,
          index: index,
          initialPosition: position,
        ),
      ),
    );
  } on ApiException catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(e.message)));
  }
}

/// Título grande de pestaña, con una línea pequeña en arena encima.
class ScreenTitle extends StatelessWidget {
  const ScreenTitle(this.title, {super.key, this.eyebrow});
  final String title;
  final String? eyebrow;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (eyebrow != null)
          Text(
            eyebrow!.toUpperCase(),
            style: const TextStyle(
              fontSize: 11,
              letterSpacing: 1.6,
              fontWeight: FontWeight.w800,
              color: kSand,
            ),
          ),
        Text(
          title,
          style: const TextStyle(
            fontSize: 28,
            fontWeight: FontWeight.w900,
            letterSpacing: -0.5,
          ),
        ),
      ],
    );
  }
}

/// Scaffold con la foto de fondo de la app (la misma de las pestañas), para
/// las pantallas que se abren encima. Fondo y barra superior transparentes.
class PhotoScaffold extends StatelessWidget {
  const PhotoScaffold({
    super.key,
    this.appBar,
    this.body,
    this.floatingActionButton,
  });
  final PreferredSizeWidget? appBar;
  final Widget? body;
  final Widget? floatingActionButton;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PhotoBackground(
      imagePath: context.select<AppState, String?>(
        (s) => s.backgroundPhotoPath,
      ),
      child: Theme(
        data: theme.copyWith(
          appBarTheme: theme.appBarTheme.copyWith(
            backgroundColor: Colors.transparent,
            scrolledUnderElevation: 0,
          ),
        ),
        child: Scaffold(
          backgroundColor: Colors.transparent,
          appBar: appBar,
          body: body,
          floatingActionButton: floatingActionButton,
        ),
      ),
    );
  }
}
