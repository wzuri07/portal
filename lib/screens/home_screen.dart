import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../api/api_client.dart';
import '../edition.dart';
import '../media/music_screens.dart';
import '../media/videos_screens.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../update/updater.dart';
import '../widgets/common.dart';
import 'files_screen.dart';
import 'library_screen.dart';
import 'profile_screen.dart';
import 'settings_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _tab = 0;

  /// Pestañas: Biblioteca, [extras], Perfil, Archivos, Ajustes.
  static int get _filesTab => 2 + Extensions.tabs.length;
  bool get _showPhoto {
    final i = _tab - 1;
    return i < 0 || i >= Extensions.tabs.length || Extensions.tabs[i].showPhoto;
  }
  int _libraryVersion = 0;
  bool _locked = true;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkUpdate());
    // Al volver a la app, si estaba sin conexión se comprueba enseguida
    // (sin esperar al siguiente reintento automático).
    _lifecycle = AppLifecycleListener(
      onResume: () {
        final api = context.read<AppState>().api;
        if (!api.online.value) api.probe(force: true);
      },
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  /// Texto del aviso sin conexión según lo que de verdad se puede ver.
  static String _offlineText(ApiClient api) {
    final saved = api.store.count;
    if (saved > 0) {
      return 'Sin conexión · puedes leer '
          '${plural(saved, 'novela guardada', 'novelas guardadas')}'
          ' · toca para reintentar';
    }
    if (api.cache.library != null) {
      return 'Sin conexión · solo se puede ver la lista, ninguna novela '
          'está guardada en el teléfono';
    }
    return 'Sin conexión con el servidor · toca para reintentar';
  }

  /// Al abrir la app, pregunta al servidor si hay una versión nueva.
  Future<void> _checkUpdate() async {
    try {
      final info = await Updater.check(context.read<AppState>().api);
      if (info == null || !mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Nueva versión ${info['version_name']} disponible'),
          duration: const Duration(seconds: 12),
          action: SnackBarAction(
            label: 'Actualizar',
            onPressed: () => showUpdateSheet(context, info),
          ),
        ),
      );
    } catch (_) {
      // Sin conexión o servidor sin la ruta: se vuelve a intentar al próximo inicio.
    }
  }

  @override
  Widget build(BuildContext context) {
    final appState = context.watch<AppState>();
    final api = appState.api;
    return Scaffold(
      extendBody: true,
      body: AnimatedSwitcher(
        duration: const Duration(milliseconds: 350),
        child: _locked
            ? LockScreen(
                key: const ValueKey('lock-screen'),
                name: appState.profileName,
                imagePath: appState.backgroundPhotoPath,
                avatarPath: appState.profileAvatarPath,
                avatarNovelId: appState.profileAvatarNovelId,
                section: appState.homeSection,
                onSection: appState.setHomeSection,
                onUnlock: () => setState(() => _locked = false),
              )
            : appState.homeSection == 'videos'
            ? VideosHome(
                key: const ValueKey('videos-home'),
                onExit: () => setState(() => _locked = true),
              )
            : appState.homeSection == 'music'
            ? MusicHome(
                key: const ValueKey('music-home'),
                onExit: () => setState(() => _locked = true),
              )
            : PopScope(
                key: const ValueKey('app-home'),
                // Atrás: de cualquier pestaña a Biblioteca, y de Biblioteca al
                // selector Libros / Videos / Música (igual que Videos y Música).
                // Archivos maneja su propio Atrás (subir de carpeta).
                canPop: _tab == _filesTab,
                onPopInvokedWithResult: (didPop, _) {
                  if (didPop || _tab == _filesTab) return;
                  setState(() {
                    if (_tab != 0) {
                      _tab = 0;
                      _libraryVersion++;
                    } else {
                      _locked = true;
                    }
                  });
                },
                child: _Backdrop(
                  photo: _showPhoto,
                  imagePath: appState.backgroundPhotoPath,
                  child: SafeArea(
                    child: Column(
                      children: [
                        ListenableBuilder(
                          listenable: Listenable.merge([
                            api.online,
                            api.store.revision,
                          ]),
                          builder: (context, child) => AnimatedSwitcher(
                            duration: const Duration(milliseconds: 250),
                            child: api.online.value
                                ? const SizedBox.shrink()
                                : Material(
                                    key: const ValueKey('offline'),
                                    color: kCoral.withValues(alpha: 0.16),
                                    child: InkWell(
                                      onTap: () async {
                                        final messenger = ScaffoldMessenger.of(
                                          context,
                                        );
                                        if (!await api.probe(force: true)) {
                                          messenger.showSnackBar(
                                            const SnackBar(
                                              content: Text(
                                                'El servidor sigue sin responder. ¿Estás en la misma red o VPN que el servidor?',
                                              ),
                                            ),
                                          );
                                        }
                                      },
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 8,
                                          horizontal: 12,
                                        ),
                                        child: Row(
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          children: [
                                            const Icon(
                                              LucideIcons.cloudOff,
                                              size: 16,
                                              color: kCoral,
                                            ),
                                            const SizedBox(width: 8),
                                            Flexible(
                                              child: Text(
                                                _offlineText(api),
                                                style: const TextStyle(
                                                  fontSize: 12,
                                                  color: kFg,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                          ),
                        ),
                        Expanded(
                          child: IndexedStack(
                            index: _tab,
                            children: [
                              LibraryScreen(
                                version: _libraryVersion,
                                onExit: () => setState(() => _locked = true),
                              ),
                              for (final t in Extensions.tabs) Builder(builder: t.builder),
                              const ProfileScreen(),
                              FilesScreen(active: _tab == _filesTab),
                              const SettingsScreen(),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
      ),
      bottomNavigationBar: _locked || appState.homeSection != 'books'
          ? null
          : GlassNavigationBar(
              selectedIndex: _tab,
              onDestinationSelected: (i) => setState(() {
                _tab = i;
                if (i == 0) _libraryVersion++;
              }),
              destinations: [
                const NavigationDestination(
                  icon: Icon(LucideIcons.bookOpen),
                  selectedIcon: Icon(LucideIcons.bookOpen),
                  label: 'Biblioteca',
                ),
                for (final t in Extensions.tabs)
                  NavigationDestination(
                    icon: Icon(t.icon),
                    selectedIcon: Icon(t.icon),
                    label: t.label,
                  ),
                const NavigationDestination(
                  icon: Icon(LucideIcons.user),
                  selectedIcon: Icon(LucideIcons.user),
                  label: 'Perfil',
                ),
                const NavigationDestination(
                  icon: Icon(LucideIcons.folderOpen),
                  selectedIcon: Icon(LucideIcons.folderOpen),
                  label: 'Archivos',
                ),
                const NavigationDestination(
                  icon: Icon(LucideIcons.slidersHorizontal),
                  selectedIcon: Icon(LucideIcons.slidersHorizontal),
                  label: 'Ajustes',
                ),
              ],
            ),
    );
  }
}

class LockScreen extends StatelessWidget {
  const LockScreen({
    super.key,
    required this.name,
    required this.imagePath,
    this.avatarPath,
    this.avatarNovelId,
    this.section = 'books',
    this.onSection,
    required this.onUnlock,
  });

  final String name;
  final String? imagePath;
  final String? avatarPath;
  final int? avatarNovelId;

  /// Sección que se abre al deslizar: 'books', 'videos' o 'music'.
  final String section;
  final ValueChanged<String>? onSection;
  final VoidCallback onUnlock;

  @override
  Widget build(BuildContext context) {
    var upwardDrag = 0.0;
    var unlocked = false;
    void unlock() {
      if (unlocked) return;
      unlocked = true;
      onUnlock();
    }

    Widget avatarFallback(BuildContext context) => Text(
      name.trim().isEmpty ? '?' : name.trim().characters.first.toUpperCase(),
      style: TextStyle(
        color: context.appAccentSoft,
        fontSize: 25,
        fontWeight: FontWeight.w700,
      ),
    );

    return GestureDetector(
      onVerticalDragStart: (_) => upwardDrag = 0,
      onVerticalDragUpdate: (details) {
        upwardDrag += details.delta.dy;
        if (upwardDrag < -90) unlock();
      },
      onVerticalDragEnd: (details) {
        if ((details.primaryVelocity ?? 0) < -250) unlock();
      },
      child: PhotoBackground(
        imagePath: imagePath,
        child: SafeArea(
          child: Stack(
            children: [
              Align(
                alignment: const Alignment(0, -0.38),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(height: 14),
                    CircleAvatar(
                      radius: 32,
                      backgroundColor: context.appAccent.withValues(alpha: 0.4),
                      child: avatarPath != null
                          ? ClipOval(
                              child: SizedBox(
                                width: 64,
                                height: 64,
                                child: Image.file(
                                  File(avatarPath!),
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, _, _) =>
                                      avatarFallback(context),
                                ),
                              ),
                            )
                          : avatarNovelId != null
                          ? ClipOval(
                              child: SizedBox(
                                width: 64,
                                height: 64,
                                child: BookCover(
                                  novelId: avatarNovelId!,
                                  radius: 32,
                                  iconSize: 24,
                                ),
                              ),
                            )
                          : avatarFallback(context),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      name,
                      style: const TextStyle(
                        color: kFg,
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 5),
                    const Text(
                      'Tu biblioteca personal',
                      style: TextStyle(color: kFg),
                    ),
                  ],
                ),
              ),
              // Elegir qué abrir al deslizar (estilo "¿Quién está viendo?").
              Align(
                alignment: const Alignment(0, 0.30),
                child: SectionPicker(selected: section, onSelect: onSection),
              ),
              Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        LucideIcons.chevronUp,
                        color: context.appAccentSoft,
                        size: 34,
                      ),
                      Text(
                        'Desliza hacia arriba para desbloquear',
                        style: TextStyle(
                          color: kFg.withValues(alpha: 0.9),
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Tres tarjetas cuadradas (Libros, Videos, Música) en la pantalla de deslizar.
/// Tocar una la elige; al deslizar hacia arriba se abre la elegida.
class SectionPicker extends StatelessWidget {
  const SectionPicker({super.key, required this.selected, this.onSelect});
  final String selected;
  final ValueChanged<String>? onSelect;

  static const sections = [
    ('books', 'Libros', LucideIcons.bookOpen, kAccent, kAccent2),
    ('videos', 'Videos', LucideIcons.play, kCoral, Color(0xFFF48AAE)),
    ('music', 'Música', LucideIcons.music, Color(0xFFB7BB3E), kLime),
  ];

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (i, s) in sections.indexed) ...[
          if (i > 0) const SizedBox(width: 22),
          _tile(s.$1, s.$2, s.$3, s.$4, s.$5),
        ],
      ],
    );
  }

  Widget _tile(
    String id,
    String label,
    IconData icon,
    Color top,
    Color bottom,
  ) {
    final on = id == selected;
    return Semantics(
      button: true,
      selected: on,
      label: label,
      child: GestureDetector(
        onTap: () {
          HapticFeedback.selectionClick();
          onSelect?.call(id);
        },
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 150),
          opacity: on ? 1 : 0.75,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedScale(
                duration: const Duration(milliseconds: 150),
                scale: on ? 1.06 : 1,
                child: Container(
                  width: 84,
                  height: 84,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    boxShadow: on
                        ? [BoxShadow(color: top.withValues(alpha: 0.55), blurRadius: 24, offset: const Offset(0, 6))]
                        : null,
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [top, bottom],
                    ),
                    border: Border.all(
                      color: on ? Colors.white : Colors.white.withValues(alpha: 0.12),
                      width: on ? 2.5 : 1,
                    ),
                  ),
                  child: Icon(icon, color: Colors.white, size: 38),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  color: on ? kFg : kFg.withValues(alpha: 0.8),
                  fontWeight: on ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Fondo de la pantalla: la foto oscurecida en todas las pestañas.
class _Backdrop extends StatelessWidget {
  const _Backdrop({
    required this.photo,
    required this.child,
    this.imagePath,
  });
  final bool photo;
  final Widget child;
  final String? imagePath;

  @override
  Widget build(BuildContext context) => photo
      ? PhotoBackground(imagePath: imagePath, child: child)
      : ColoredBox(color: kBg, child: child);
}
