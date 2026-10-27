import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../api/api_client.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'book_screen.dart';

/// Buscar por tema: pasajes y novelas por significado y por palabras exactas.
class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key, this.initialQuery = ''});
  final String initialQuery;

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  late final _ctl = TextEditingController(text: widget.initialQuery);
  String _mode = 'auto';
  Map<String, dynamic>? _res;
  bool _loading = false;
  String? _error;

  static const _examples = [
    'un protagonista que viaja en el tiempo',
    'torneo o concurso',
    'traición de un amigo',
    'un sistema que da poderes',
  ];

  @override
  void initState() {
    super.initState();
    if (widget.initialQuery.trim().isNotEmpty) _search();
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final q = _ctl.text.trim();
    if (q.isEmpty) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await context.read<AppState>().api.searchAll(q, mode: _mode);
      if (!mounted) return;
      setState(() {
        _res = r;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.status == 404
            ? 'El servidor aún no tiene la búsqueda unificada: instala la actualización web-update.'
            : e.message;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return PhotoScaffold(
      appBar: AppBar(title: const Text('Buscar por tema')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: TextField(
              controller: _ctl,
              autofocus: widget.initialQuery.isEmpty,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _search(),
              decoration: InputDecoration(
                hintText: 'Ej.: el protagonista gana su primer combate',
                prefixIcon: const Icon(LucideIcons.search),
                suffixIcon: IconButton(
                  icon: const Icon(LucideIcons.arrowRight),
                  onPressed: _search,
                ),
              ),
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                for (final m in const [
                  ('auto', 'Automática'),
                  ('semantic', 'Por significado'),
                  ('text', 'Palabras exactas'),
                ])
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(m.$2),
                      selected: _mode == m.$1,
                      onSelected: (_) {
                        setState(() => _mode = m.$1);
                        if (_ctl.text.trim().isNotEmpty) _search();
                      },
                    ),
                  ),
              ],
            ),
          ),
          if (_loading) const LinearProgressIndicator(minHeight: 2),
          Expanded(child: _body()),
        ],
      ),
    );
  }

  Widget _body() {
    if (_error != null) return ErrorRetry(message: _error!, onRetry: _search);
    final r = _res;
    if (r == null) {
      if (_loading) return const SizedBox.shrink();
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Describe lo que buscas con tus palabras: escenas, temas o nombres.',
            style: TextStyle(color: kMuted),
          ),
          const SizedBox(height: 14),
          const Text(
            'Prueba con:',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final e in _examples)
                ActionChip(
                  label: Text(e),
                  onPressed: () {
                    _ctl.text = e;
                    _search();
                  },
                ),
            ],
          ),
        ],
      );
    }
    final novels = ((r['novels'] as List?) ?? []).cast<Map<String, dynamic>>();
    final passages = ((r['passages'] as List?) ?? [])
        .cast<Map<String, dynamic>>();
    final used = ((r['used'] as List?) ?? [])
        .map((u) => u == 'semantic' ? 'por significado' : 'palabras exactas')
        .join(' + ');
    final pending = ((r['index'] as Map?)?['pending'] as num?)?.toInt() ?? 0;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        if (r['notice'] != null)
          Card(
            margin: const EdgeInsets.only(bottom: 10),
            child: ListTile(
              leading: const Icon(LucideIcons.info, color: kWarn),
              title: Text(
                '${r['notice']}',
                style: const TextStyle(fontSize: 13),
              ),
            ),
          ),
        Text(
          '${passages.length} pasajes · búsqueda $used'
          '${pending > 0 ? ' · $pending fragmentos aún sin indexar' : ''}',
          style: const TextStyle(color: kMuted, fontSize: 13),
        ),
        if (novels.isNotEmpty) ...[
          const SizedBox(height: 16),
          const Text(
            'Novelas relacionadas',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 196,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: novels.length,
              separatorBuilder: (_, _) => const SizedBox(width: 12),
              itemBuilder: (context, i) {
                final n = novels[i];
                return SizedBox(
                  width: 104,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => BookScreen(book: n)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          height: 148,
                          child: BookCover(
                            novelId: n['id'] as int,
                            radius: 10,
                            iconSize: 28,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          n['title'] as String? ?? '',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
        const SizedBox(height: 16),
        const Text(
          'Pasajes',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 10),
        if (passages.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Text(
              'No encontré pasajes. Prueba con otras palabras o con “Palabras exactas”.',
              textAlign: TextAlign.center,
              style: TextStyle(color: kMuted),
            ),
          ),
        for (final p in passages) _PassageCard(p: p),
      ],
    );
  }
}

class _PassageCard extends StatelessWidget {
  const _PassageCard({required this.p});
  final Map<String, dynamic> p;

  /// Resalta las palabras que el servidor marca entre corchetes.
  List<TextSpan> _spans(BuildContext context, String text) {
    final out = <TextSpan>[];
    final re = RegExp(r'\[(.+?)\]');
    var last = 0;
    for (final m in re.allMatches(text)) {
      if (m.start > last) {
        out.add(TextSpan(text: text.substring(last, m.start)));
      }
      out.add(
        TextSpan(
          text: m.group(1),
          style: TextStyle(
            color: kFg,
            backgroundColor: context.appAccent.withValues(alpha: 0.3),
            fontWeight: FontWeight.w600,
          ),
        ),
      );
      last = m.end;
    }
    if (last < text.length) out.add(TextSpan(text: text.substring(last)));
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final semantic = p['match'] == 'semantic';
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => openReaderAt(
          context,
          novelId: p['novel_id'] as int,
          chapterId: p['chapter_id'] as int,
          position: (p['position'] as num?)?.toDouble() ?? 0,
        ),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${p['novel_title']} · Cap. ${p['chapter_number']}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: (semantic ? context.appAccentSoft : kOk)
                          .withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(99),
                    ),
                    child: Text(
                      semantic ? 'Significado' : 'Exacta',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: semantic ? context.appAccentSoft : kOk,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text.rich(
                TextSpan(
                  style: const TextStyle(
                    color: kMuted,
                    height: 1.5,
                    fontFamily: 'serif',
                  ),
                  children: _spans(context, p['snippet'] as String? ?? ''),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
