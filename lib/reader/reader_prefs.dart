import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Colores del lector. Solo cambian la pantalla de lectura, no el resto de la app.
class ReaderTheme {
  const ReaderTheme({
    required this.id,
    required this.label,
    required this.bg,
    required this.fg,
    required this.title,
    required this.muted,
    required this.bar,
    required this.accent,
    this.light = false,
  });

  final String id;
  final String label;
  final Color bg; // fondo de la página
  final Color fg; // texto
  final Color title; // título del capítulo
  final Color muted; // textos pequeños y línea de progreso
  final Color bar; // barras de arriba y abajo
  final Color accent; // enlaces y botones dentro del texto
  final bool light; // fondo claro: los iconos del sistema van en oscuro

  static const blue = ReaderTheme(
    id: 'blue',
    label: 'Laguna',
    bg: Color(0xFF121417),
    fg: Color(0xFFE6DFD2),
    title: Color(0xFFF7F1E6),
    muted: Color(0xFF9E978E),
    bar: Color(0xFF1B1E23),
    accent: Color(0xFF5EC4CC),
  );
  static const black = ReaderTheme(
    id: 'black',
    label: 'Negro',
    bg: Color(0xFF000000),
    fg: Color(0xFFBFC4CC),
    title: Color(0xFFE6E8EB),
    muted: Color(0xFF767B84),
    bar: Color(0xFF0D0D0F),
    accent: Color(0xFF6E9BFF),
  );
  static const sepia = ReaderTheme(
    id: 'sepia',
    label: 'Sepia',
    bg: Color(0xFFF4ECD8),
    fg: Color(0xFF4A3B2A),
    title: Color(0xFF2E2418),
    muted: Color(0xFF8A7862),
    bar: Color(0xFFE9DFC6),
    accent: Color(0xFF8A5A2B),
    light: true,
  );
  static const gray = ReaderTheme(
    id: 'gray',
    label: 'Gris',
    bg: Color(0xFF2A2C30),
    fg: Color(0xFFD3D6DB),
    title: Color(0xFFF1F2F4),
    muted: Color(0xFF9A9FA8),
    bar: Color(0xFF35383D),
    accent: Color(0xFF7FA8FF),
  );

  static const white = ReaderTheme(
    id: 'white',
    label: 'Blanco',
    bg: Color(0xFFFFFFFF),
    fg: Color(0xFF22252B),
    title: Color(0xFF0E1014),
    muted: Color(0xFF7A808A),
    bar: Color(0xFFF1F2F4),
    accent: Color(0xFF2457D6),
    light: true,
  );
  static const cream = ReaderTheme(
    id: 'cream',
    label: 'Crema',
    bg: Color(0xFFFAF6EC),
    fg: Color(0xFF3A342B),
    title: Color(0xFF211D17),
    muted: Color(0xFF8B8375),
    bar: Color(0xFFEFE9DA),
    accent: Color(0xFF7A5A2B),
    light: true,
  );
  static const green = ReaderTheme(
    id: 'green',
    label: 'Verde',
    bg: Color(0xFFDDE8D5),
    fg: Color(0xFF2C3A2B),
    title: Color(0xFF18241A),
    muted: Color(0xFF6E7F6B),
    bar: Color(0xFFCFDCC6),
    accent: Color(0xFF2F6B3A),
    light: true,
  );
  static const night = ReaderTheme(
    id: 'night',
    label: 'Noche',
    bg: Color(0xFF17130E),
    fg: Color(0xFFC9B79C),
    title: Color(0xFFE6D6BC),
    muted: Color(0xFF8A7A63),
    bar: Color(0xFF221C14),
    accent: Color(0xFFD9A45B),
  );

  static const all = [white, cream, sepia, green, gray, blue, night, black];

  static ReaderTheme byId(String id) {
    for (final t in all) {
      if (t.id == id) return t;
    }
    return blue;
  }
}

/// Ajustes de lectura; se guardan en el teléfono.
class ReaderPrefs {
  static const _storage = FlutterSecureStorage();
  static const fonts = {
    'serif': 'Serifa',
    'sans': 'Sin serifa',
    'mono': 'Mono',
  };

  double fontSize = 18;
  double lineHeight = 1.6;
  double paragraphSpacing = 0.8; // en veces el tamaño de letra
  double margin = 20; // margen a los lados
  String font = 'serif';
  String theme = 'blue';
  bool justify = false;
  bool keepAwake = true;
  bool volumeKeys = true;
  bool tapZones = true;
  bool autoNext = true;

  /// Brillo propio del lector, de 0.02 a 1; null = el del sistema.
  double? brightness;
  double ttsRate = 1.0; // velocidad de la lectura en voz alta
  String translateLang = 'es'; // último idioma elegido para traducir
  bool translateOn = false; // mostrar la traducción cuando exista

  ReaderTheme get colors => ReaderTheme.byId(theme);

  /// Familia del sistema para el tipo de letra elegido.
  String? get fontFamily => switch (font) {
    'serif' => 'serif',
    'mono' => 'monospace',
    _ => null,
  };

  static double _num(dynamic v, double fallback, double min, double max) =>
      v is num ? v.toDouble().clamp(min, max) : fallback;

  Future<void> load() async {
    try {
      final raw = await _storage.read(key: 'reader_prefs');
      if (raw != null) {
        final j = jsonDecode(raw);
        if (j is Map) {
          fontSize = _num(j['fontSize'], 18, 14, 28);
          lineHeight = _num(j['lineHeight'], 1.6, 1.3, 2.0);
          paragraphSpacing = _num(j['paragraphSpacing'], 0.8, 0.2, 1.6);
          margin = _num(j['margin'], 20, 8, 44);
          if (fonts.containsKey(j['font'])) font = j['font'] as String;
          theme = ReaderTheme.byId('${j['theme']}').id;
          justify = j['justify'] == true;
          keepAwake = j['keepAwake'] != false;
          volumeKeys = j['volumeKeys'] != false;
          tapZones = j['tapZones'] != false;
          autoNext = j['autoNext'] != false;
          brightness = j['brightness'] is num
              ? _num(j['brightness'], 0.5, 0.02, 1)
              : null;
          ttsRate = _num(j['ttsRate'], 1.0, 0.5, 2.0);
          if (j['translateLang'] is String) {
            translateLang = j['translateLang'] as String;
          }
          translateOn = j['translateOn'] == true;
        }
        return;
      }
      // Ajustes de versiones anteriores de la app.
      fontSize = _num(
        double.tryParse(await _storage.read(key: 'reader_font') ?? ''),
        18,
        14,
        28,
      );
      lineHeight = _num(
        double.tryParse(await _storage.read(key: 'reader_line') ?? ''),
        1.6,
        1.3,
        2.0,
      );
      if ((await _storage.read(key: 'reader_serif')) == 'false') font = 'sans';
    } catch (_) {
      // Si no se pueden leer, valen los de fábrica.
    }
  }

  Future<void> save() async {
    try {
      await _storage.write(
        key: 'reader_prefs',
        value: jsonEncode({
          'fontSize': fontSize,
          'lineHeight': lineHeight,
          'paragraphSpacing': paragraphSpacing,
          'margin': margin,
          'font': font,
          'theme': theme,
          'justify': justify,
          'keepAwake': keepAwake,
          'volumeKeys': volumeKeys,
          'tapZones': tapZones,
          'autoNext': autoNext,
          'brightness': brightness,
          'ttsRate': ttsRate,
          'translateLang': translateLang,
          'translateOn': translateOn,
        }),
      );
    } catch (_) {}
  }
}
