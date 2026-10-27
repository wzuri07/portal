import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../api/api_client.dart';
import '../theme.dart';

/// Nombres de los idiomas, por si el servidor aún no ha respondido.
const kTranslateNames = {
  'es': 'Español',
  'pt': 'Português',
  'fr': 'Français',
  'it': 'Italiano',
  'de': 'Deutsch',
  'nl': 'Nederlands',
  'ru': 'Русский',
  'id': 'Bahasa Indonesia',
  'tl': 'Filipino',
  'vi': 'Tiếng Việt',
  'ja': '日本語',
  'ko': '한국어',
  'zh': '中文',
};

/// Hoja para elegir a qué idioma traducir el capítulo.
/// Devuelve el código del idioma, '' para volver al texto original, o null si se cierra.
Future<String?> showTranslateSheet(
  BuildContext context, {
  required ApiClient api,
  required String selected,
  required bool showingTranslation,
}) {
  return showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) => ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(ctx).height * 0.8,
      ),
      child: SafeArea(
        child: _TranslateSheet(
          api: api,
          selected: selected,
          showingTranslation: showingTranslation,
        ),
      ),
    ),
  );
}

class _TranslateSheet extends StatefulWidget {
  const _TranslateSheet({
    required this.api,
    required this.selected,
    required this.showingTranslation,
  });
  final ApiClient api;
  final String selected;
  final bool showingTranslation;

  @override
  State<_TranslateSheet> createState() => _TranslateSheetState();
}

class _TranslateSheetState extends State<_TranslateSheet> {
  late String _lang = widget.selected;
  List<Map<String, dynamic>>? _languages;
  bool _configured = true;
  bool _missing = false; // el servidor aún no tiene la traducción
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await widget.api.translateLanguages();
      if (!mounted) return;
      setState(() {
        if (d == null) {
          _missing = true;
        } else {
          _configured = d['configured'] != false;
          _languages = ((d['languages'] as List?) ?? const [])
              .whereType<Map>()
              .map((e) => e.cast<String, dynamic>())
              .toList();
        }
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final languages = _languages;
    final Widget body;
    if (_missing) {
      body = const Padding(
        padding: EdgeInsets.all(24),
        child: Text(
          'La traducción necesita la actualización del servidor (web-update). '
          'Instálala en el servidor y vuelve a intentarlo.',
          style: TextStyle(color: kMuted),
        ),
      );
    } else if (_error != null) {
      body = Padding(
        padding: const EdgeInsets.all(24),
        child: Text(_error!, style: const TextStyle(color: kMuted)),
      );
    } else if (languages == null) {
      body = const Padding(
        padding: EdgeInsets.all(32),
        child: Center(child: CircularProgressIndicator()),
      );
    } else {
      body = Flexible(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final l in languages)
              ListTile(
                dense: true,
                title: Text('${l['name']}'),
                trailing: Icon(
                  _lang == l['code']
                      ? LucideIcons.circleDot
                      : LucideIcons.circle,
                  color: _lang == l['code'] ? context.appAccentSoft : kMuted,
                ),
                selected: _lang == l['code'],
                selectedColor: kFg,
                onTap: () => setState(() => _lang = '${l['code']}'),
              ),
          ],
        ),
      );
    }

    final canTranslate =
        languages != null &&
        _configured &&
        languages.any((l) => l['code'] == _lang);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(24, 0, 24, 4),
          child: Text(
            'Traducir el capítulo',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
          child: Text(
            _configured
                ? 'La traducción la hace NVIDIA: el texto del capítulo se envía a su servicio. '
                      'Tarda uno o dos minutos y queda guardada en el servidor.'
                : 'La traducción usa NVIDIA y el servidor todavía no tiene su clave. '
                      'Guárdala en la configuración del servidor.',
            style: const TextStyle(color: kMuted, fontSize: 13),
          ),
        ),
        body,
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Row(
            children: [
              if (widget.showingTranslation)
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.pop(context, ''),
                    child: const Text('Ver el original'),
                  ),
                ),
              if (widget.showingTranslation) const SizedBox(width: 10),
              Expanded(
                child: FilledButton(
                  onPressed: canTranslate
                      ? () => Navigator.pop(context, _lang)
                      : null,
                  child: const Text('Traducir'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
