import 'dart:io';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

// Paleta "Laguna", sacada de la foto de referencia (assets/fondo_biblioteca.jpg):
// agua turquesa, pelo arena al sol, encaje crema, vaso coral y hoja lima,
// sobre un fondo carbón oscuro (tema oscuro siempre).
const kBg = Color(0xFF121417);
const kSurface = Color(0xFF1B1E23);
const kSurface2 = Color(0xFF252930);
const kLine = Color(0xFF30353D);

/// Turquesa del agua: color principal (botones, selección, progreso).
const kAccent = Color(0xFF5EC4CC);

/// Turquesa claro: textos de acento y enlaces sobre fondo oscuro.
const kAccent2 = Color(0xFF94D9DE);

/// Texto e iconos encima de [kAccent] (el blanco no contrasta con el turquesa).
const kOnAccent = Color(0xFF0B2629);

/// Arena / piel al sol: acento cálido secundario.
const kSand = Color(0xFFD9AB8F);

/// Coral del vaso: avisos suaves y detalles.
const kCoral = Color(0xFFEC5A8C);

/// Lima de la hoja: rachas y resaltados pequeños.
const kLime = Color(0xFFD5D95E);

/// Crema del encaje: texto principal.
const kFg = Color(0xFFF2EBDD);
const kMuted = Color(0xFF9E978E);
const kOk = Color(0xFF7FD4A2);
const kWarn = Color(0xFFE9B45C);
const kBad = Color(0xFFEF6A64);

extension AppThemeColors on BuildContext {
  Color get appAccent => Theme.of(this).colorScheme.primary;
  Color get appAccentSoft => Theme.of(this).colorScheme.secondary;
}

/// Fondo con la foto, oscurecido para que el texto se lea.
class PhotoBackground extends StatelessWidget {
  const PhotoBackground({super.key, required this.child, this.imagePath});
  final Widget child;
  final String? imagePath;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        if (imagePath == null)
          Image.asset('assets/fondo_biblioteca.jpg', fit: BoxFit.cover)
        else
          Image.file(
            File(imagePath!),
            fit: BoxFit.cover,
            errorBuilder: (context, error, stackTrace) =>
                Image.asset('assets/fondo_biblioteca.jpg', fit: BoxFit.cover),
          ),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              stops: [0.0, 0.3, 0.62, 1.0],
              colors: [
                kBg.withValues(alpha: 0.4),
                kBg.withValues(alpha: 0.56),
                kBg.withValues(alpha: 0.66),
                kBg.withValues(alpha: 0.7),
              ],
            ),
          ),
        ),
        child,
      ],
    );
  }
}

/// Cristal (glassmorphism sutil): superficie semitransparente con desenfoque
/// de lo que hay detrás (la foto de fondo) y un borde blanco muy tenue.
/// Usar en barras, buscador y tarjetas principales; no en cada fila de una
/// lista larga (el desenfoque cuesta GPU).
class Glass extends StatelessWidget {
  const Glass({
    super.key,
    required this.child,
    this.radius = 12,
    this.opacity = 0.62,
    this.blur = 24,
    this.padding,
    this.color,
    this.border = true,
    this.glow,
  });
  final Widget child;
  final double radius;
  final double opacity;
  final double blur;
  final EdgeInsetsGeometry? padding;
  final Color? color;
  final bool border;

  /// Sombra suave del color dado (p. ej. el acento) alrededor del cristal.
  final Color? glow;

  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(radius);
    Widget body = ClipRRect(
      borderRadius: r,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: (color ?? kSurface).withValues(alpha: opacity),
            borderRadius: r,
            border: border
                ? Border.all(color: Colors.white.withValues(alpha: 0.08))
                : null,
          ),
          child: padding == null ? child : Padding(padding: padding!, child: child),
        ),
      ),
    );
    if (glow != null) {
      body = DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: r,
          boxShadow: [
            BoxShadow(
              color: glow!.withValues(alpha: 0.18),
              blurRadius: 24,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: body,
      );
    }
    return body;
  }
}

/// Barra inferior de cristal: la foto de fondo se ve desenfocada detrás.
/// El Scaffold que la usa debe tener `extendBody: true`.
class GlassNavBar extends StatelessWidget {
  const GlassNavBar({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => ClipRect(
    child: BackdropFilter(
      filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
          ),
        ),
        child: child,
      ),
    ),
  );
}

/// NavigationBar con fondo de cristal (ver [GlassNavBar]).
class GlassNavigationBar extends StatelessWidget {
  const GlassNavigationBar({
    super.key,
    required this.selectedIndex,
    required this.onDestinationSelected,
    required this.destinations,
  });
  final int selectedIndex;
  final ValueChanged<int> onDestinationSelected;
  final List<Widget> destinations;

  @override
  Widget build(BuildContext context) => GlassNavBar(
    child: NavigationBar(
      selectedIndex: selectedIndex,
      onDestinationSelected: onDestinationSelected,
      destinations: destinations,
    ),
  );
}

/// Sombra con brillo suave del acento (botones principales, play).
List<BoxShadow> accentGlow(Color c, {double alpha = 0.35}) => [
  BoxShadow(color: c.withValues(alpha: alpha), blurRadius: 20, offset: const Offset(0, 4)),
];

ThemeData buildDarkTheme({Color accentSeed = kAccent}) {
  final generatedScheme =
      ColorScheme.fromSeed(
        seedColor: accentSeed,
        brightness: Brightness.dark,
      ).copyWith(
        surface: kSurface,
        surfaceContainerHighest: kSurface2,
        surfaceContainerHigh: kSurface2,
        surfaceContainer: kSurface,
        surfaceContainerLow: kSurface,
        tertiary: kCoral,
        error: kBad,
        onSurface: kFg,
        onSurfaceVariant: kMuted,
        outline: kLine,
        outlineVariant: kLine,
      );
  final scheme = generatedScheme;
  const radius = 12.0; // tarjetas 12 · botones 8 · modales 24
  final glassBorder = BorderSide(color: Colors.white.withValues(alpha: 0.08));
  return ThemeData(
    useMaterial3: true,
    fontFamily: 'Inter',
    colorScheme: scheme,
    scaffoldBackgroundColor: kBg,
    canvasColor: kBg,
    dividerColor: kLine,
    splashFactory: InkSparkle.splashFactory,
    textTheme: Typography.whiteMountainView
        .apply(bodyColor: kFg, displayColor: kFg, fontFamily: 'Inter')
        .copyWith(
          titleLarge: const TextStyle(
            fontWeight: FontWeight.w800,
            letterSpacing: -0.2,
            color: kFg,
          ),
          titleMedium: const TextStyle(fontWeight: FontWeight.w700, color: kFg),
        ),
    actionIconTheme: ActionIconThemeData(
      backButtonIconBuilder: (context) => const Icon(LucideIcons.arrowLeft),
      closeButtonIconBuilder: (context) => const Icon(LucideIcons.x),
      drawerButtonIconBuilder: (context) => const Icon(LucideIcons.menu),
    ),
    iconTheme: const IconThemeData(color: kFg, size: 22),
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {TargetPlatform.android: FadeForwardsPageTransitionsBuilder()},
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: kBg,
      foregroundColor: kFg,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        fontSize: 20,
        fontWeight: FontWeight.w800,
        color: kFg,
      ),
    ),
    cardTheme: CardThemeData(
      color: kSurface.withValues(alpha: 0.66),
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radius),
        side: glassBorder,
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: kSurface.withValues(alpha: 0.72),
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      indicatorColor: scheme.primary.withValues(alpha: 0.16),
      height: 72,
      labelTextStyle: WidgetStateProperty.resolveWith(
        (s) => TextStyle(
          fontSize: 12,
          fontWeight: s.contains(WidgetState.selected)
              ? FontWeight.w700
              : FontWeight.w500,
          color: s.contains(WidgetState.selected) ? scheme.secondary : kMuted,
        ),
      ),
      iconTheme: WidgetStateProperty.resolveWith(
        (s) => IconThemeData(
          color: s.contains(WidgetState.selected) ? scheme.secondary : kMuted,
        ),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: scheme.primary,
        foregroundColor: scheme.onPrimary,
        textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
        minimumSize: const Size(64, 44),
        padding: const EdgeInsets.symmetric(horizontal: 20),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: kFg,
        backgroundColor: kSurface2.withValues(alpha: 0.55),
        side: BorderSide(color: Colors.white.withValues(alpha: 0.12)),
        textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
        minimumSize: const Size(64, 44),
        padding: const EdgeInsets.symmetric(horizontal: 20),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(foregroundColor: scheme.secondary),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: scheme.primary,
      foregroundColor: scheme.onPrimary,
    ),
    chipTheme: ChipThemeData(
      backgroundColor: kSurface2.withValues(alpha: 0.7),
      selectedColor: scheme.primary.withValues(alpha: 0.18),
      checkmarkColor: scheme.secondary,
      side: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
      labelStyle: const TextStyle(color: kFg, fontWeight: FontWeight.w500),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      iconTheme: IconThemeData(color: scheme.secondary, size: 18),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(99)),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: scheme.primary,
      linearTrackColor: Colors.white.withValues(alpha: 0.12),
      linearMinHeight: 3,
    ),
    sliderTheme: SliderThemeData(
      activeTrackColor: scheme.primary,
      inactiveTrackColor: Colors.white.withValues(alpha: 0.18),
      thumbColor: scheme.primary,
      trackHeight: 4,
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? scheme.onPrimary : kMuted,
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? scheme.primary : kSurface2,
      ),
    ),
    listTileTheme: ListTileThemeData(
      iconColor: scheme.secondary,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius)),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: kSurface.withValues(alpha: 0.97),
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: glassBorder,
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: kSurface.withValues(alpha: 0.97),
      surfaceTintColor: Colors.transparent,
      showDragHandle: true,
      dragHandleColor: kMuted.withValues(alpha: 0.6),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: kSurface2,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radius),
        side: glassBorder,
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: kSurface2,
      contentTextStyle: const TextStyle(color: kFg),
      actionTextColor: scheme.secondary,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: kSurface.withValues(alpha: 0.7),
      hintStyle: const TextStyle(color: kMuted),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(radius),
        borderSide: glassBorder,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(radius),
        borderSide: glassBorder,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(radius),
        borderSide: BorderSide(color: scheme.primary, width: 1.4),
      ),
    ),
  );
}
