import 'package:flutter/services.dart';

/// Funciones del teléfono que usa el lector: pantalla encendida, brillo,
/// teclas de volumen y lectura en voz alta con la voz del propio teléfono.
/// Canal nativo "biblioteca/reader" (MainActivity.kt).
class ReaderNative {
  static const _ch = MethodChannel('biblioteca/reader');
  static void Function(bool down)? _onVolume;
  static void Function(String id, String type, String? message)? _onTts;
  static bool _hooked = false;

  /// Lector que tiene ahora la pantalla. Si se abre otro antes de que el
  /// anterior termine de cerrarse, el que se cierra ya no apaga nada.
  static Object? _owner;

  static void claim(Object owner) => _owner = owner;
  static bool owns(Object owner) => identical(_owner, owner);

  static void _hook() {
    if (_hooked) return;
    _hooked = true;
    _ch.setMethodCallHandler((call) async {
      final args = call.arguments;
      if (call.method == 'volumeKey') {
        _onVolume?.call(args == 'down');
      } else if (call.method == 'ttsEvent' && args is Map) {
        _onTts?.call(
          '${args['id']}',
          '${args['type']}',
          args['message'] as String?,
        );
      }
      return null;
    });
  }

  /// Evita que la pantalla se apague sola mientras [on] sea true.
  static Future<void> keepScreenOn(Object owner, bool on) async {
    if (!owns(owner)) return;
    try {
      await _ch.invokeMethod<void>('keepScreenOn', {'on': on});
    } catch (_) {
      // Sin la parte nativa la pantalla se comporta como siempre.
    }
  }

  /// Brillo de la pantalla solo dentro del lector; null = el del sistema.
  static Future<void> brightness(Object owner, double? value) async {
    if (!owns(owner)) return;
    try {
      await _ch.invokeMethod<void>('brightness', {'value': value});
    } catch (_) {}
  }

  /// Con [onKey] las teclas de volumen llaman a esa función (true = bajar
  /// volumen) y dejan de cambiar el volumen; con null vuelven a lo normal.
  static Future<void> volumeKeys(
    Object owner,
    void Function(bool down)? onKey,
  ) async {
    if (!owns(owner)) return;
    _hook();
    _onVolume = onKey;
    try {
      await _ch.invokeMethod<void>('volumeKeys', {'enabled': onKey != null});
    } catch (_) {}
  }

  /// Avisos de la voz: [type] es "done" (terminó de leer [id]) o "error".
  static void onTts(
    Object owner,
    void Function(String id, String type, String? message)? handler,
  ) {
    if (!owns(owner)) return;
    _hook();
    _onTts = handler;
  }

  /// Lee [text] en voz alta. [lang] es el idioma (es, en, fr...) y [rate] la velocidad.
  static Future<void> speak(
    Object owner,
    String id,
    String text,
    String lang,
    double rate,
  ) async {
    if (!owns(owner)) return;
    _hook();
    await _ch.invokeMethod<void>('ttsSpeak', {
      'id': id,
      'text': text,
      'lang': lang,
      'rate': rate,
    });
  }

  static Future<void> stopSpeaking(Object owner) async {
    if (!owns(owner)) return;
    try {
      await _ch.invokeMethod<void>('ttsStop');
    } catch (_) {}
  }
}
