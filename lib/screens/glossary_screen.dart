import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../api/api_client.dart';
import '../reader/glossary.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../widgets/common.dart';

/// Reglas de reemplazo de una novela: ver, añadir, cambiar y borrar.
class GlossaryScreen extends StatefulWidget {
  const GlossaryScreen({super.key, required this.novelId, this.title = ''});
  final int novelId;

  /// Título de la novela (opcional), se muestra bajo "Glosario".
  final String title;

  @override
  State<GlossaryScreen> createState() => _GlossaryScreenState();
}

class _GlossaryScreenState extends State<GlossaryScreen> {
  late final ApiClient _api;
  Glossary? _glossary;
  bool _loading = true;
  bool _missing = false; // el servidor aún no tiene el glosario
  String? _error;

  @override
  void initState() {
    super.initState();
    _api = context.read<AppState>().api;
    _api.glossaryRevision.addListener(_changed);
    _load();
  }

  @override
  void dispose() {
    _api.glossaryRevision.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    final g = _api.cachedGlossary(widget.novelId);
    if (mounted && g != null) setState(() => _glossary = g);
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final g = await _api.glossary(widget.novelId, strict: true);
      if (!mounted) return;
      setState(() {
        _glossary = g;
        _missing = g == null;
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

  Future<void> _delete(GlossaryRule r) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await _api.deleteGlossaryRule(widget.novelId, r.id);
      messenger.showSnackBar(
        SnackBar(
          content: Text('Regla “${r.source}” borrada'),
          action: SnackBarAction(
            label: 'Deshacer',
            onPressed: () => _api
                .saveGlossaryRule(
                  widget.novelId,
                  source: r.source,
                  target: r.target,
                  ignoreCase: r.ignoreCase,
                  wholeWord: r.wholeWord,
                )
                .catchError((_) => Glossary.empty),
          ),
        ),
      );
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final rules = _glossary?.rules ?? const <GlossaryRule>[];
    final canEdit = !_loading && !_missing && _error == null;
    return PhotoScaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Glosario', style: TextStyle(fontSize: 17)),
            if (widget.title.isNotEmpty)
              Text(
                widget.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: kMuted),
              ),
          ],
        ),
      ),
      floatingActionButton: canEdit
          ? FloatingActionButton.extended(
              onPressed: () =>
                  showGlossaryRuleDialog(context, novelId: widget.novelId),
              icon: const Icon(LucideIcons.plus),
              label: const Text('Añadir regla'),
            )
          : null,
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? ErrorRetry(message: _error!, onRetry: _load)
          : _missing
          ? const NeedsServerUpdate(what: 'El glosario')
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
              children: [
                const Padding(
                  padding: EdgeInsets.only(bottom: 12),
                  child: Text(
                    'Corrige nombres que la traducción escribe distinto en cada capítulo. '
                    'El cambio se ve en todos los capítulos de esta novela, en la app y en la web; '
                    'el texto guardado no se modifica.',
                    style: TextStyle(color: kMuted, fontSize: 13),
                  ),
                ),
                if (rules.isEmpty)
                  const Padding(
                    padding: EdgeInsets.only(top: 32),
                    child: Text(
                      'Aún no hay reglas.\n\nEn el lector, mantén pulsado un nombre mal traducido '
                      'y elige “Reemplazar…”.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: kMuted),
                    ),
                  ),
                for (final r in rules)
                  Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    clipBehavior: Clip.antiAlias,
                    child: ListTile(
                      contentPadding: const EdgeInsets.fromLTRB(16, 2, 4, 2),
                      title: Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: r.source,
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const TextSpan(
                              text: '  →  ',
                              style: TextStyle(color: kMuted),
                            ),
                            r.target.isEmpty
                                ? const TextSpan(
                                    text: '(se quita)',
                                    style: TextStyle(color: kMuted),
                                  )
                                : TextSpan(text: r.target),
                          ],
                        ),
                      ),
                      subtitle: Text(
                        '${r.wholeWord ? 'Palabra completa' : 'Cualquier coincidencia'}'
                        '${r.ignoreCase ? ' · sin distinguir mayúsculas' : ''}',
                        style: const TextStyle(fontSize: 12),
                      ),
                      trailing: IconButton(
                        icon: const Icon(LucideIcons.trash2),
                        tooltip: 'Borrar regla',
                        onPressed: () => _delete(r),
                      ),
                      onTap: () => showGlossaryRuleDialog(
                        context,
                        novelId: widget.novelId,
                        rule: r,
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}

/// Diálogo para crear una regla (con [source] ya escrito si viene del lector)
/// o cambiar [rule]. Devuelve true si se guardó.
Future<bool> showGlossaryRuleDialog(
  BuildContext context, {
  required int novelId,
  GlossaryRule? rule,
  String source = '',
}) async {
  final saved = await showDialog<bool>(
    context: context,
    builder: (_) => _RuleDialog(novelId: novelId, rule: rule, source: source),
  );
  return saved == true;
}

class _RuleDialog extends StatefulWidget {
  const _RuleDialog({required this.novelId, this.rule, required this.source});
  final int novelId;
  final GlossaryRule? rule;
  final String source;

  @override
  State<_RuleDialog> createState() => _RuleDialogState();
}

class _RuleDialogState extends State<_RuleDialog> {
  late final TextEditingController _source;
  late final TextEditingController _target;
  late bool _wholeWord;
  late bool _ignoreCase;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final r = widget.rule;
    _source = TextEditingController(text: r?.source ?? widget.source);
    _target = TextEditingController(text: r?.target ?? '');
    _wholeWord = r?.wholeWord ?? true;
    _ignoreCase = r?.ignoreCase ?? false;
  }

  @override
  void dispose() {
    _source.dispose();
    _target.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final api = context.read<AppState>().api;
    final navigator = Navigator.of(context);
    if (_source.text.trim().isEmpty) {
      setState(() => _error = 'Escribe el texto que quieres reemplazar');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await api.saveGlossaryRule(
        widget.novelId,
        id: widget.rule?.id,
        source: _source.text,
        target: _target.text,
        ignoreCase: _ignoreCase,
        wholeWord: _wholeWord,
      );
      if (!mounted) return; // el diálogo ya se cerró: no hay nada que cerrar
      navigator.pop(true);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = e.status == 404 || e.status == 405
            ? 'El servidor aún no tiene el glosario: instala la actualización web-update.'
            : e.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final fromReader = widget.rule == null && widget.source.isNotEmpty;
    return AlertDialog(
      title: Text(
        widget.rule == null ? 'Reemplazar en toda la novela' : 'Cambiar regla',
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _source,
              maxLength: 120,
              autofocus: !fromReader,
              decoration: const InputDecoration(
                labelText: 'Texto que aparece',
                counterText: '',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _target,
              maxLength: 160,
              autofocus: fromReader,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(
                labelText: 'Reemplazar por',
                helperText: 'Déjalo vacío para quitar ese texto',
                counterText: '',
              ),
              onSubmitted: (_) => _saving ? null : _save(),
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: const Text('Solo palabra completa'),
              subtitle: const Text('“Li” no cambia dentro de “Light”'),
              value: _wholeWord,
              onChanged: (v) => setState(() => _wholeWord = v),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: const Text('Ignorar mayúsculas'),
              value: _ignoreCase,
              onChanged: (v) => setState(() => _ignoreCase = v),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  _error!,
                  style: const TextStyle(color: kBad, fontSize: 13),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: _saving
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Guardar'),
        ),
      ],
    );
  }
}
