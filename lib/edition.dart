import 'package:flutter/widgets.dart';

/// Valores de compilación (`--dart-define`). Una compilación normal no
/// necesita ninguno; sirven para versiones propias (ver README, «Tu propia versión»).
class Edition {
  /// Dirección del servidor ya escrita en la pantalla de vincular.
  static const defaultHost = String.fromEnvironment('DEFAULT_HOST');

  /// Nombre del dispositivo propuesto al vincular.
  static const deviceName =
      String.fromEnvironment('DEVICE_NAME', defaultValue: 'Mi teléfono');

  /// Id de la app (debe coincidir con el applicationId de Android).
  static const appId =
      String.fromEnvironment('APP_ID', defaultValue: 'io.github.wzuri07.portal');
}

/// Pestaña extra de la barra inferior, justo después de Biblioteca.
class ExtraTab {
  const ExtraTab({
    required this.label,
    required this.icon,
    required this.builder,
    this.showPhoto = true,
  });
  final String label;
  final IconData icon;
  final WidgetBuilder builder;

  /// false: sin la foto de fondo (por ejemplo, un WebView a pantalla completa).
  final bool showPhoto;
}

/// Entrada extra en Ajustes → App.
class ExtraSetting {
  const ExtraSetting({
    required this.title,
    required this.icon,
    required this.onTap,
    this.subtitle,
  });
  final String title;
  final String? subtitle;
  final IconData icon;
  final void Function(BuildContext context) onTap;
}

/// Lo que una compilación propia añade desde `lib/extensions/register.dart`.
class Extensions {
  static final tabs = <ExtraTab>[];
  static final settings = <ExtraSetting>[];
}
