/// Glosario de reemplazos de una novela.
///
/// Reglas "texto -> reemplazo" para corregir nombres que la traducción
/// automática escribe distinto en cada capítulo. Se aplican al mostrar el
/// capítulo; el texto guardado no cambia. La web usa exactamente la misma lógica.
library;

class GlossaryRule {
  const GlossaryRule({
    required this.id,
    required this.source,
    required this.target,
    this.ignoreCase = false,
    this.wholeWord = true,
  });

  factory GlossaryRule.fromJson(Map<String, dynamic> j) => GlossaryRule(
    id: (j['id'] as num?)?.toInt() ?? 0,
    source: j['source'] as String? ?? '',
    target: j['target'] as String? ?? '',
    ignoreCase: j['ignore_case'] == true,
    wholeWord: j['whole_word'] != false,
  );

  final int id;
  final String source;
  final String target;
  final bool ignoreCase;
  final bool wholeWord;
}

class Glossary {
  Glossary(Iterable<GlossaryRule> rules) : rules = List.unmodifiable(rules) {
    _build();
  }

  /// A partir de la respuesta del servidor: {"rules": [...]}.
  factory Glossary.fromJson(dynamic data) {
    final list = data is Map ? data['rules'] : null;
    return Glossary([
      if (list is List)
        for (final r in list)
          if (r is Map) GlossaryRule.fromJson(r.cast<String, dynamic>()),
    ]);
  }

  static final Glossary empty = Glossary(const []);

  static final RegExp _word = RegExp(r'[\p{L}\p{N}_]', unicode: true);
  static final RegExp _space = RegExp(r'\s');
  static final RegExp _special = RegExp(r'[\\^$.*+?()\[\]{}|]');

  final List<GlossaryRule> rules;
  RegExp? _re;
  List<GlossaryRule> _order = const [];

  bool get isEmpty => _re == null;

  /// Huella de las reglas: dos glosarios con la misma huella hacen lo mismo.
  late final String signature = rules
      .map(
        (r) =>
            '${r.id}\u0001${r.source}\u0001${r.target}\u0001${r.ignoreCase}\u0001${r.wholeWord}',
      )
      .join('\u0002');

  static String _esc(String ch) =>
      ch.replaceAllMapped(_special, (m) => '\\${m[0]}');

  void _build() {
    // Las reglas más largas primero: "Xiao Yan" gana a "Xiao".
    final list = rules.where((r) => r.source.isNotEmpty).toList()
      ..sort((a, b) {
        final d = b.source.length.compareTo(a.source.length);
        return d != 0 ? d : a.id.compareTo(b.id);
      });
    if (list.isEmpty) return;
    final parts = <String>[];
    for (final r in list) {
      final chars = [for (final c in r.source.runes) String.fromCharCode(c)];
      final body = StringBuffer();
      for (final ch in chars) {
        if (_space.hasMatch(ch)) {
          body.write(
            r'\s+',
          ); // un espacio de la regla vale por varios o por un salto de línea
          continue;
        }
        if (r.ignoreCase) {
          final lo = ch.toLowerCase();
          final up = ch.toUpperCase();
          if (lo != up && lo.runes.length == 1 && up.runes.length == 1) {
            body.write('[$lo$up]');
            continue;
          }
        }
        body.write(_esc(ch));
      }
      // "Palabra completa" solo aplica si la regla empieza o termina en letra o número.
      final pre = r.wholeWord && _word.hasMatch(chars.first)
          ? r'(?<![\p{L}\p{N}_])'
          : '';
      final post = r.wholeWord && _word.hasMatch(chars.last)
          ? r'(?![\p{L}\p{N}_])'
          : '';
      parts.add('($pre$body$post)');
    }
    try {
      _re = RegExp(parts.join('|'), unicode: true);
      _order = list;
    } catch (_) {
      _re = null; // si alguna regla no se puede usar, el texto se muestra tal cual
    }
  }

  /// Devuelve [text] con los reemplazos hechos en una sola pasada (el resultado
  /// de una regla no vuelve a pasar por las demás).
  String apply(String text) {
    final re = _re;
    if (re == null || text.isEmpty) return text;
    return text.replaceAllMapped(re, (m) {
      for (var i = 0; i < _order.length; i++) {
        if (m.group(i + 1) != null) return _order[i].target;
      }
      return m.group(0) ?? '';
    });
  }
}
