import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../api/api_client.dart';
import '../screens/glossary_screen.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../update/updater.dart';
import 'common.dart';
import 'series_ui.dart';

/// Resultado de las acciones sobre una novela.
enum NovelChange { none, cover, deleted, series }

/// Menú con "Glosario de reemplazos", "Cambiar portada" y "Eliminar novela".
Future<NovelChange> showNovelActions(
  BuildContext context,
  Map<String, dynamic> book,
) async {
  final action = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    backgroundColor: kSurface,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(
              book['title'] as String? ?? '',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
            ),
          ),
          ListTile(
            leading: const Icon(LucideIcons.replace),
            title: const Text('Glosario de reemplazos'),
            subtitle: const Text('Corregir nombres mal traducidos'),
            onTap: () => Navigator.pop(ctx, 'glossary'),
          ),
          ListTile(
            leading: const Icon(LucideIcons.image),
            title: const Text('Cambiar portada'),
            onTap: () => Navigator.pop(ctx, 'cover'),
          ),
          ListTile(
            leading: const Icon(LucideIcons.layers),
            title: const Text('Añadir a una serie'),
            subtitle: const Text('Agrupar con otros libros de la misma saga'),
            onTap: () => Navigator.pop(ctx, 'series'),
          ),
          ListTile(
            leading: const Icon(LucideIcons.trash2, color: kBad),
            title: const Text('Eliminar novela', style: TextStyle(color: kBad)),
            onTap: () => Navigator.pop(ctx, 'delete'),
          ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
  if (!context.mounted) return NovelChange.none;
  if (action == 'glossary') {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => GlossaryScreen(
          novelId: book['id'] as int,
          title: book['title'] as String? ?? '',
        ),
      ),
    );
    return NovelChange.none;
  }
  if (action == 'series') {
    return await addBookToSeriesFlow(context, book)
        ? NovelChange.series
        : NovelChange.none;
  }
  if (action == 'cover') {
    return await showCoverSheet(context, book)
        ? NovelChange.cover
        : NovelChange.none;
  }
  if (action == 'delete') {
    return await confirmDeleteNovel(context, book)
        ? NovelChange.deleted
        : NovelChange.none;
  }
  return NovelChange.none;
}

/// Pide confirmación y elimina la novela en el servidor. Devuelve true si se eliminó.
Future<bool> confirmDeleteNovel(
  BuildContext context,
  Map<String, dynamic> book,
) async {
  final api = context.read<AppState>().api;
  final offline = context.read<AppState>().offline;
  final messenger = ScaffoldMessenger.of(context);
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Eliminar novela'),
      content: Text(
        '“${book['title']}” se borrará del servidor con todos sus capítulos, '
        'tu progreso, marcadores y estadísticas de lectura. No se puede deshacer.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: kBad),
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('Eliminar'),
        ),
      ],
    ),
  );
  if (ok != true) return false;
  try {
    await api.deleteNovel(book['id'] as int);
    offline.cancel(book['id'] as int); // si se estaba guardando en el teléfono
    messenger.showSnackBar(
      SnackBar(content: Text('“${book['title']}” eliminada')),
    );
    return true;
  } on ApiException catch (e) {
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          e.status == 404 || e.status == 405
              ? 'El servidor aún no permite eliminar: instala la actualización web-update.'
              : e.message,
        ),
      ),
    );
    return false;
  }
}

/// Hoja para cambiar la portada: imagen del teléfono, catálogos públicos o enlace.
/// Devuelve true si la portada cambió.
Future<bool> showCoverSheet(
  BuildContext context,
  Map<String, dynamic> book,
) async {
  final changed = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    backgroundColor: kSurface,
    builder: (_) => _CoverSheet(book: book),
  );
  return changed == true;
}

class _CoverSheet extends StatefulWidget {
  const _CoverSheet({required this.book});
  final Map<String, dynamic> book;

  @override
  State<_CoverSheet> createState() => _CoverSheetState();
}

class _CoverSheetState extends State<_CoverSheet> {
  late final _q = TextEditingController(
    text: widget.book['title'] as String? ?? '',
  );
  List<Map<String, dynamic>> _results = [];
  String? _webSearch;
  bool _searching = false;
  bool _saving = false;
  bool _searched = false;
  String? _error;

  int get _id => widget.book['id'] as int;
  ApiClient get _api => context.read<AppState>().api;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _search());
  }

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final q = _q.text.trim();
    if (q.isEmpty) return;
    setState(() {
      _searching = true;
      _error = null;
    });
    try {
      final r = await _api.coverSearch(_id, q);
      if (!mounted) return;
      setState(() {
        _results = ((r['results'] as List?) ?? []).cast<Map<String, dynamic>>();
        _webSearch = r['web_search'] as String?;
        _searching = false;
        _searched = true;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.status == 404
            ? 'El servidor aún no tiene esta función: instala la actualización web-update.'
            : e.message;
        _searching = false;
        _searched = true;
      });
    }
  }

  Future<void> _apply(Future<void> Function() action) async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await action();
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Portada actualizada')));
      Navigator.pop(context, true);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = 'No se pudo leer la imagen: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _fromPhone() async {
    final List<PlatformFile> files;
    try {
      files = await FilePicker.pickFiles(type: FileType.image);
    } catch (e) {
      setState(() => _error = 'No se pudo abrir el selector: $e');
      return;
    }
    if (files.isEmpty) return;
    final file = files.first;
    await _apply(() async => _api.uploadCover(_id, await file.readAsBytes()));
  }

  Future<void> _fromLink() async {
    final ctl = TextEditingController();
    final clip = await Clipboard.getData(Clipboard.kTextPlain);
    final text = clip?.text?.trim() ?? '';
    if (text.startsWith('http')) ctl.text = text;
    if (!mounted) return;
    final url = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Enlace de la imagen'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'En el navegador, mantén pulsada la imagen y elige “Copiar dirección de la imagen”. '
              'Luego pégala aquí.',
              style: TextStyle(color: kMuted, fontSize: 13),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: ctl,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                hintText: 'https://…/portada.jpg',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctl.text),
            child: const Text('Usar imagen'),
          ),
        ],
      ),
    );
    ctl.dispose();
    if (url == null || url.trim().isEmpty) return;
    await _apply(() => _api.coverFromUrl(_id, url));
  }

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.of(context).size.height * 0.85;
    return SizedBox(
      height: height,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          16,
          0,
          16,
          MediaQuery.of(context).viewInsets.bottom,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Cambiar portada',
              style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _saving ? null : _fromPhone,
                    icon: const Icon(LucideIcons.images),
                    label: const Text('Del teléfono'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _saving ? null : _fromLink,
                    icon: const Icon(LucideIcons.link),
                    label: const Text('Pegar enlace'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _q,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _search(),
              decoration: InputDecoration(
                hintText: 'Buscar portada por título',
                prefixIcon: const Icon(LucideIcons.search),
                suffixIcon: IconButton(
                  icon: const Icon(LucideIcons.arrowRight),
                  onPressed: _search,
                ),
                isDense: true,
              ),
            ),
            if (_searching || _saving)
              const LinearProgressIndicator(minHeight: 2),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(_error!, style: const TextStyle(color: kBad)),
              ),
            const SizedBox(height: 10),
            Expanded(child: _grid()),
            if (_webSearch != null)
              Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 12),
                child: TextButton.icon(
                  onPressed: () => Updater.openUrl(_webSearch!),
                  icon: const Icon(LucideIcons.externalLink),
                  label: const Text('Buscar en Google Imágenes'),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _grid() {
    if (!_searched) return const SizedBox.shrink();
    if (_results.isEmpty) {
      return const Padding(
        padding: EdgeInsets.only(top: 16),
        child: Text(
          'Los catálogos de libros no tienen esta portada (es normal en novelas web). '
          'Usa “Buscar en Google Imágenes”, copia la dirección de la imagen y tócale a “Pegar enlace”.',
          textAlign: TextAlign.center,
          style: TextStyle(color: kMuted),
        ),
      );
    }
    return GridView.builder(
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        childAspectRatio: 0.58,
        crossAxisSpacing: 10,
        mainAxisSpacing: 10,
      ),
      itemCount: _results.length,
      itemBuilder: (context, i) {
        final r = _results[i];
        return InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: _saving
              ? null
              : () => _apply(() => _api.coverFromUrl(_id, r['url'] as String)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: SizedBox.expand(
                    child: Image.network(
                      r['thumb'] as String,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => Container(
                        color: kSurface2,
                        child: const Icon(
                          LucideIcons.imageOff,
                          color: kMuted,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                r['title'] as String? ?? '',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11),
              ),
              Text(
                r['source'] as String? ?? '',
                maxLines: 1,
                style: const TextStyle(fontSize: 10, color: kMuted),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Envuelve [BookCover] para abrir la hoja de portada al tocarla.
class EditableCover extends StatelessWidget {
  const EditableCover({super.key, required this.book, required this.onChanged});
  final Map<String, dynamic> book;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        BookCover(novelId: book['id'] as int, radius: 10, iconSize: 28),
        Positioned(
          right: 4,
          bottom: 4,
          child: Material(
            color: Colors.black54,
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: () async {
                if (await showCoverSheet(context, book)) onChanged();
              },
              child: const Padding(
                padding: EdgeInsets.all(6),
                child: Icon(LucideIcons.pencil, size: 16, color: Colors.white),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
