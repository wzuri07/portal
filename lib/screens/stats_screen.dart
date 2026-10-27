import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../api/api_client.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../widgets/common.dart';

class StatsScreen extends StatefulWidget {
  const StatsScreen({super.key});

  @override
  State<StatsScreen> createState() => _StatsScreenState();
}

class _StatsScreenState extends State<StatsScreen> {
  Map<String, dynamic>? _stats;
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
      _loading = true;
      _error = null;
    });
    try {
      final s = await context.read<AppState>().api.stats();
      if (!mounted) return;
      setState(() {
        _stats = s;
        _missing = s == null;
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

  @override
  Widget build(BuildContext context) {
    return PhotoScaffold(
      appBar: AppBar(title: const Text('Estadísticas')),
      body: _body(),
    );
  }

  Widget _body() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) return ErrorRetry(message: _error!, onRetry: _load);
    if (_missing) {
      return const NeedsServerUpdate(what: 'El historial de lectura');
    }
    final s = _stats!;
    final perDay = ((s['per_day'] as List?) ?? []).cast<List>();
    final heat = ((s['heat'] as List?) ?? [])
        .map((e) => (e as num).toInt())
        .toList();
    final top = ((s['top'] as List?) ?? []).cast<Map<String, dynamic>>();
    final streak = (s['streak_days'] as num?)?.toInt() ?? 0;
    final week = (s['chapters_week'] as num?)?.toInt() ?? 0;
    final minutes = (s['minutes_total'] as num?)?.toInt() ?? 0;

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Row(
            children: [
              Expanded(
                child: StatTile(
                  icon: LucideIcons.flame,
                  color: const Color(0xFFF08A3A),
                  value: plural(streak, 'día', 'días'),
                  label: 'Racha',
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: StatTile(
                  icon: LucideIcons.bookOpen,
                  color: kOk,
                  value: '$week',
                  label: 'Esta semana',
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: StatTile(
                  icon: LucideIcons.clock,
                  color: const Color(0xFFA78BFA),
                  value: formatMinutes(minutes),
                  label: 'Tiempo leyendo',
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          const _Title('Capítulos por día'),
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 20, 16, 12),
              child: WeekBars(perDay: perDay),
            ),
          ),
          const SizedBox(height: 20),
          const _Title('Últimas 13 semanas'),
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: _Heatmap(values: heat),
            ),
          ),
          if (top.isNotEmpty) ...[
            const SizedBox(height: 20),
            const _Title('Más leídas'),
            Card(
              margin: EdgeInsets.zero,
              child: Column(
                children: [
                  for (final t in top)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  t['title'] as String? ?? '',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              Text(
                                '${t['chapters']} caps',
                                style: const TextStyle(
                                  color: kMuted,
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(99),
                            child: LinearProgressIndicator(
                              minHeight: 5,
                              backgroundColor: kLine,
                              value:
                                  (t['chapters'] as num) /
                                  (top.first['chapters'] as num),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 16),
          const Text(
            'Un capítulo cuenta como leído cuando se guarda tu progreso en él (app o web). '
            'El tiempo es aproximado: se suman los intervalos entre guardados sin pausas largas.',
            style: TextStyle(color: kMuted, fontSize: 12),
          ),
        ],
      ),
    );
  }
}

class _Title extends StatelessWidget {
  const _Title(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Text(
      text,
      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
    ),
  );
}

const _dayLetters = ['L', 'M', 'X', 'J', 'V', 'S', 'D'];

/// Barras de los últimos 7 días. [perDay] = [["2026-10-01", 5], ...]
class WeekBars extends StatelessWidget {
  const WeekBars({super.key, required this.perDay, this.height = 120});
  final List<List> perDay;
  final double height;

  @override
  Widget build(BuildContext context) {
    final days = perDay.length > 7 ? perDay.sublist(perDay.length - 7) : perDay;
    if (days.isEmpty) {
      return const Text(
        'Sin lecturas registradas esta semana.',
        style: TextStyle(color: kMuted),
      );
    }
    final values = days.map((d) => (d[1] as num).toInt()).toList();
    final max = values.fold<int>(1, (a, b) => b > a ? b : a);
    final peak = values.indexOf(max);
    return SizedBox(
      height: height + 60,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var i = 0; i < days.length; i++)
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (i == peak && values[i] > 0)
                    Text(
                      '${values[i]}',
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  const SizedBox(height: 4),
                  Container(
                    width: 22,
                    height: values[i] == 0 ? 3 : (values[i] / max) * height,
                    decoration: BoxDecoration(
                      color: i == peak
                          ? context.appAccentSoft
                          : context.appAccent.withValues(alpha: 0.45),
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _letter(days[i][0] as String),
                    style: const TextStyle(fontSize: 11, color: kMuted),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  static String _letter(String iso) {
    final d = DateTime.tryParse(iso);
    return d == null ? '' : _dayLetters[d.weekday - 1];
  }
}

class _Heatmap extends StatelessWidget {
  const _Heatmap({required this.values});
  final List<int> values;

  @override
  Widget build(BuildContext context) {
    if (values.isEmpty) {
      return const Text('Sin datos todavía.', style: TextStyle(color: kMuted));
    }
    final max = values.fold<int>(1, (a, b) => b > a ? b : a);
    // 13 columnas (semanas) × 7 filas (días)
    return LayoutBuilder(
      builder: (context, c) {
        const cols = 13, gap = 4.0;
        final size = (c.maxWidth - gap * (cols - 1)) / cols;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                for (final v in values)
                  Container(
                    width: size,
                    height: size,
                    decoration: BoxDecoration(
                      color: context.appAccent.withValues(
                        alpha: v == 0 ? 0.08 : 0.2 + 0.8 * v / max,
                      ),
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                const Text(
                  'Menos ',
                  style: TextStyle(fontSize: 11, color: kMuted),
                ),
                for (final a in [0.08, 0.3, 0.55, 0.8, 1.0])
                  Container(
                    width: 11,
                    height: 11,
                    margin: const EdgeInsets.only(right: 3),
                    decoration: BoxDecoration(
                      color: context.appAccent.withValues(alpha: a),
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                const Text(
                  ' Más',
                  style: TextStyle(fontSize: 11, color: kMuted),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}
