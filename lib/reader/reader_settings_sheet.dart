import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../state/app_state.dart';
import '../theme.dart';
import 'reader_prefs.dart';

/// Pestañas de ajustes del panel del lector: tema y brillo, letra, y el resto.

Widget _slider(
  AppState s,
  String label,
  double value,
  double min,
  double max,
  int divisions,
  void Function(ReaderPrefs r, double v) set,
) => Column(
  crossAxisAlignment: CrossAxisAlignment.start,
  children: [
    Text(label, style: const TextStyle(fontSize: 13)),
    Slider(
      value: value.clamp(min, max),
      min: min,
      max: max,
      divisions: divisions,
      onChanged: (v) => s.updateReader((p) => set(p, v), save: false),
      onChangeEnd: (_) => s.saveReader(),
    ),
  ],
);

Widget _toggle(
  AppState s,
  String title,
  String? subtitle,
  bool value,
  void Function(ReaderPrefs r, bool v) set,
) => SwitchListTile(
  contentPadding: EdgeInsets.zero,
  dense: true,
  title: Text(title),
  subtitle: subtitle == null ? null : Text(subtitle),
  value: value,
  onChanged: (v) => s.updateReader((p) => set(p, v)),
);

/// Colores del lector y brillo de la pantalla.
class ReaderThemeTab extends StatelessWidget {
  const ReaderThemeTab({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final r = s.reader;
    final system = r.brightness == null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
          decoration: BoxDecoration(
            color: kSurface2,
            borderRadius: BorderRadius.circular(18),
          ),
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            runSpacing: 14,
            spacing: 14,
            children: [
              for (final t in ReaderTheme.all)
                _ThemeDot(
                  theme: t,
                  selected: r.theme == t.id,
                  onTap: () => s.updateReader((p) => p.theme = t.id),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: kSurface2,
            borderRadius: BorderRadius.circular(18),
          ),
          child: Row(
            children: [
              const Icon(LucideIcons.sunDim, size: 20, color: kMuted),
              Expanded(
                child: Slider(
                  value: (r.brightness ?? 0.5).clamp(0.02, 1.0),
                  min: 0.02,
                  max: 1.0,
                  onChanged: system
                      ? null
                      : (v) => s.updateReader(
                          (p) => p.brightness = v,
                          save: false,
                        ),
                  onChangeEnd: (_) => s.saveReader(),
                ),
              ),
              const Icon(LucideIcons.sun, size: 22, color: kMuted),
            ],
          ),
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          controlAffinity: ListTileControlAffinity.leading,
          title: const Text('Usar el brillo del sistema'),
          value: system,
          onChanged: (v) =>
              s.updateReader((p) => p.brightness = v == true ? null : 0.5),
        ),
      ],
    );
  }
}

class _ThemeDot extends StatelessWidget {
  const _ThemeDot({
    required this.theme,
    required this.selected,
    required this.onTap,
  });
  final ReaderTheme theme;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: 'Tema ${theme.label}',
      child: Tooltip(
        message: theme.label,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Container(
            width: 50,
            height: 50,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: theme.bg,
              shape: BoxShape.circle,
              border: Border.all(
                color: selected ? context.appAccentSoft : kLine,
                width: selected ? 3 : 1,
              ),
            ),
            child: selected
                ? Icon(
                    LucideIcons.check,
                    size: 22,
                    color: theme.light
                        ? context.appAccent
                        : context.appAccentSoft,
                  )
                : Text(
                    'Aa',
                    style: TextStyle(
                      color: theme.fg,
                      fontSize: 15,
                      fontFamily: 'serif',
                      fontWeight: FontWeight.w600,
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

/// Tipo y tamaño de letra, espacios y márgenes.
class ReaderFontTab extends StatelessWidget {
  const ReaderFontTab({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final r = s.reader;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<String>(
            showSelectedIcon: false,
            segments: [
              for (final e in ReaderPrefs.fonts.entries)
                ButtonSegment<String>(value: e.key, label: Text(e.value)),
            ],
            selected: {r.font},
            onSelectionChanged: (v) => s.updateReader((p) => p.font = v.first),
          ),
        ),
        const SizedBox(height: 14),
        _slider(
          s,
          'Tamaño de letra: ${r.fontSize.round()}',
          r.fontSize,
          14,
          28,
          14,
          (p, v) => p.fontSize = v,
        ),
        _slider(
          s,
          'Interlineado: ${r.lineHeight.toStringAsFixed(1)}',
          r.lineHeight,
          1.3,
          2.0,
          7,
          (p, v) => p.lineHeight = v,
        ),
        _slider(
          s,
          'Espacio entre párrafos: ${r.paragraphSpacing.toStringAsFixed(1)}',
          r.paragraphSpacing,
          0.2,
          1.6,
          7,
          (p, v) => p.paragraphSpacing = v,
        ),
        _slider(
          s,
          'Márgenes: ${r.margin.round()}',
          r.margin,
          8,
          44,
          9,
          (p, v) => p.margin = v,
        ),
        _toggle(
          s,
          'Texto justificado',
          null,
          r.justify,
          (p, v) => p.justify = v,
        ),
      ],
    );
  }
}

/// Pantalla, gestos y voz.
class ReaderMoreTab extends StatelessWidget {
  const ReaderMoreTab({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final r = s.reader;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _toggle(
          s,
          'Pantalla siempre encendida',
          'Se apaga sola tras 10 minutos sin tocarla',
          r.keepAwake,
          (p, v) => p.keepAwake = v,
        ),
        _toggle(
          s,
          'Tocar los bordes para pasar página',
          'Izquierda sube, derecha baja, el centro abre este panel',
          r.tapZones,
          (p, v) => p.tapZones = v,
        ),
        _toggle(
          s,
          'Pasar página con las teclas de volumen',
          null,
          r.volumeKeys,
          (p, v) => p.volumeKeys = v,
        ),
        _toggle(
          s,
          'Seguir al capítulo siguiente al deslizar',
          'Al llegar al final, sigue deslizando',
          r.autoNext,
          (p, v) => p.autoNext = v,
        ),
        const SizedBox(height: 8),
        _slider(
          s,
          'Velocidad de la voz: ${r.ttsRate.toStringAsFixed(1)}×',
          r.ttsRate,
          0.5,
          2.0,
          15,
          (p, v) => p.ttsRate = v,
        ),
      ],
    );
  }
}
