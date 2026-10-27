import 'dart:io';
import 'dart:ui' as ui;
import 'dart:convert';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

import '../api/api_client.dart';
import '../offline/offline_downloader.dart';
import '../offline/offline_store.dart';
import '../reader/reader_prefs.dart';
import '../theme.dart';

class AppState extends ChangeNotifier {
  static const _storage = FlutterSecureStorage();
  static const _backgroundPhotoKey = 'background_photo_path';
  static const _backgroundPhotosKey = 'background_photos';
  static const _profileNameKey = 'profile_name';
  static const _profileJoinedKey = 'profile_joined_at';
  static const _profileAvatarKey = 'profile_avatar_path';
  static const _profileAvatarNovelKey = 'profile_avatar_novel';
  static const _profileBooksKey = 'profile_books';
  static const _profileGoalKey = 'profile_year_goal';
  static const _uploadedNovelsKey = 'uploaded_novels';
  static const _profileAvatarVersionKey = 'profile_avatar_version';
  static const _backgroundVersionsKey = 'background_versions';
  static const profileShelves = {
    'reading': 'Leyendo',
    'pending': 'Pendiente',
    'finished': 'Terminada',
    'abandoned': 'Abandonada',
  };
  static const maxBackgroundPhotos = 7;
  static const backgroundRotationInterval = Duration(minutes: 30);

  final ApiClient api = ApiClient();
  late final OfflineDownloader offline = OfflineDownloader(api);
  bool ready = false;
  final List<String> backgroundPhotoPaths = [];
  int backgroundPhotoIndex = 0;
  bool rotateBackgroundPhotos = false;
  Color backgroundAccentSeed = kAccent;
  String profileName = 'Mi perfil';
  DateTime? profileJoinedAt;
  String? profileAvatarPath;
  int? profileAvatarNovelId;
  final Map<int, Map<String, dynamic>> profileBooks = {};
  final Set<int> uploadedNovelIds = {};

  /// Id en el servidor de cada foto de fondo (mismo orden que [backgroundPhotoPaths]).
  final List<int> backgroundServerIds = [];
  bool _syncingProfile = false;
  int yearlyBookGoal = 12;
  Timer? _backgroundRotationTimer;

  String? get backgroundPhotoPath =>
      backgroundPhotoPaths.isEmpty ||
          backgroundPhotoIndex >= backgroundPhotoPaths.length
      ? null
      : backgroundPhotoPaths[backgroundPhotoIndex];

  /// Ajustes del lector (letra, tema, márgenes, gestos).
  final ReaderPrefs reader = ReaderPrefs();
  String webSource = '';

  /// Orden de la biblioteca: newest, oldest o alpha.
  String librarySort = 'newest';

  bool get paired => api.isPaired;

  Future<void> init() async {
    api.onUnauthorized = () => unpair(revokeOnServer: false);
    await api.load();
    await OfflineStore.instance.init();
    await api.cache.init();
    await reader.load();
    webSource = (await _storage.read(key: 'web_source')) ?? '';
    librarySort = (await _storage.read(key: 'library_sort')) ?? 'newest';
    homeSection = (await _storage.read(key: 'home_section')) ?? 'books';
    await _loadBackgroundPhoto();
    profileName = (await _storage.read(key: _profileNameKey)) ?? 'Mi perfil';
    profileJoinedAt = DateTime.tryParse(
      await _storage.read(key: _profileJoinedKey) ?? '',
    );
    if (profileJoinedAt == null) {
      profileJoinedAt = DateTime.now();
      await _storage.write(
        key: _profileJoinedKey,
        value: profileJoinedAt!.toIso8601String(),
      );
    }
    profileAvatarPath = await _storage.read(key: _profileAvatarKey);
    profileAvatarNovelId = int.tryParse(
      await _storage.read(key: _profileAvatarNovelKey) ?? '',
    );
    final savedUploadedNovels = await _storage.read(key: _uploadedNovelsKey);
    if (savedUploadedNovels != null) {
      try {
        final decoded = jsonDecode(savedUploadedNovels) as List<dynamic>;
        uploadedNovelIds.addAll(
          decoded.whereType<num>().map((id) => id.toInt()),
        );
      } on FormatException catch (error) {
        debugPrint('Se descartaron las novelas subidas guardadas: $error');
        await _storage.delete(key: _uploadedNovelsKey);
      } on TypeError catch (error) {
        debugPrint('Se descartaron las novelas subidas guardadas: $error');
        await _storage.delete(key: _uploadedNovelsKey);
      }
    }
    final savedProfileBooks = await _storage.read(key: _profileBooksKey);
    if (savedProfileBooks != null) {
      try {
        final decoded = jsonDecode(savedProfileBooks) as Map<String, dynamic>;
        profileBooks.addAll({
          for (final entry in decoded.entries)
            int.parse(entry.key): (entry.value as Map<String, dynamic>),
        });
      } on FormatException catch (error) {
        debugPrint('Se descartó la estantería guardada: $error');
        await _storage.delete(key: _profileBooksKey);
      } on TypeError catch (error) {
        debugPrint('Se descartó la estantería guardada: $error');
        await _storage.delete(key: _profileBooksKey);
      }
    }
    yearlyBookGoal =
        int.tryParse(await _storage.read(key: _profileGoalKey) ?? '') ?? 12;
    _scheduleBackgroundRotation();
    ready = true;
    notifyListeners();
    if (api.isPaired) unawaited(syncProfile());
  }

  // ---------------------------------------------------------------------
  // Perfil en el servidor (el mismo en la app y en la web)

  /// Llama al servidor. Si aún no tiene la ruta (servidor viejo) devuelve null y
  /// el cambio se guarda solo en el teléfono.
  Future<Map<String, dynamic>?> _server(
    Future<Map<String, dynamic>> Function() call,
  ) async {
    if (!api.isPaired) return null;
    try {
      return await call();
    } on ApiException catch (error) {
      if (error.status == 404 || error.status == 405) return null;
      rethrow;
    }
  }

  /// Trae el perfil del servidor; la primera vez sube lo que había en el teléfono.
  Future<void> syncProfile() async {
    if (_syncingProfile || !api.isPaired) return;
    _syncingProfile = true;
    try {
      var profile = await api.profile();
      if (profile == null) return;
      if (profile['imported'] != true) {
        profile = await _importLocalProfile(profile);
      }
      await _applyServerProfile(profile);
    } catch (error) {
      debugPrint('No se pudo sincronizar el perfil: $error');
    } finally {
      _syncingProfile = false;
    }
  }

  Future<Map<String, dynamic>> _importLocalProfile(
    Map<String, dynamic> current,
  ) async {
    var out = await api.importProfile({
      'name': profileName,
      if (profileJoinedAt != null)
        'joined_at': profileJoinedAt!.toIso8601String(),
      'year_goal': yearlyBookGoal,
      'books': {
        for (final entry in profileBooks.entries) '${entry.key}': entry.value,
      },
    });
    if (out['avatar'] == null) {
      final avatar = profileAvatarPath == null
          ? null
          : File(profileAvatarPath!);
      if (avatar != null && await avatar.exists()) {
        out = await api.uploadAvatar(await avatar.readAsBytes());
      } else if (profileAvatarNovelId != null) {
        out = await api.setAvatarNovel(profileAvatarNovelId!);
      }
    }
    final serverBackgrounds =
        ((out['backgrounds'] as Map?)?['items'] as List?) ?? const [];
    if (serverBackgrounds.isEmpty && backgroundPhotoPaths.isNotEmpty) {
      for (final path in backgroundPhotoPaths) {
        final photo = File(path);
        if (await photo.exists()) {
          out = await api.addBackground(await photo.readAsBytes());
        }
      }
      final uploaded =
          ((out['backgrounds'] as Map?)?['items'] as List?)?.length ?? 0;
      if (uploaded > 0) {
        out = await api.backgroundSettings(
          index: backgroundPhotoIndex.clamp(0, uploaded - 1),
          rotate: rotateBackgroundPhotos && uploaded > 1,
        );
      }
    }
    return out;
  }

  Future<void> _applyServerProfile(Map<String, dynamic> profile) async {
    final name = (profile['name'] as String?)?.trim();
    if (name != null && name.isNotEmpty) {
      profileName = name;
      await _storage.write(key: _profileNameKey, value: name);
    }
    var joinedText = (profile['joined_at'] as String?) ?? '';
    if (joinedText.contains(' ')) joinedText = '${joinedText.replaceFirst(' ', 'T')}Z';
    final joined = DateTime.tryParse(joinedText)?.toLocal();
    if (joined != null) {
      profileJoinedAt = joined;
      await _storage.write(
        key: _profileJoinedKey,
        value: joined.toIso8601String(),
      );
    }
    final goal = (profile['year_goal'] as num?)?.toInt();
    if (goal != null) {
      yearlyBookGoal = goal;
      await _storage.write(key: _profileGoalKey, value: '$goal');
    }
    final books = profile['books'];
    if (books is Map) {
      profileBooks
        ..clear()
        ..addAll({
          for (final entry in books.entries)
            int.parse('${entry.key}'): Map<String, dynamic>.from(
              entry.value as Map,
            ),
        });
      await _saveProfileBooksLocal();
    }
    await _applyServerAvatar(profile['avatar']);
    await _applyServerBackgrounds(profile['backgrounds']);
    notifyListeners();
  }

  Future<void> _saveProfileBooksLocal() => _storage.write(
    key: _profileBooksKey,
    value: jsonEncode({
      for (final entry in profileBooks.entries) '${entry.key}': entry.value,
    }),
  );

  /// Guarda en el teléfono una copia de una imagen del servidor.
  Future<String> _writeLocalImage(String prefix, Uint8List bytes) async {
    final directory = await getApplicationSupportDirectory();
    final extension = bytes.length > 3 && bytes[0] == 0x89
        ? 'png'
        : bytes.length > 11 && bytes[8] == 0x57
        ? 'webp'
        : 'jpg';
    final path =
        '${directory.path}${Platform.pathSeparator}$prefix-${DateTime.now().microsecondsSinceEpoch}.$extension';
    await File(path).writeAsBytes(bytes, flush: true);
    return path;
  }

  Future<void> _applyServerAvatar(dynamic avatar) async {
    final oldPath = profileAvatarPath;
    if (avatar is Map && avatar['kind'] == 'image') {
      final version = '${avatar['version']}';
      final saved = await _storage.read(key: _profileAvatarVersionKey);
      if (saved == version && oldPath != null && await File(oldPath).exists()) {
        return;
      }
      final bytes = await api.profileImage('/profile/avatar');
      if (bytes == null) return;
      final path = await _writeLocalImage('profile', bytes);
      profileAvatarPath = path;
      profileAvatarNovelId = null;
      await _storage.write(key: _profileAvatarKey, value: path);
      await _storage.delete(key: _profileAvatarNovelKey);
      await _storage.write(key: _profileAvatarVersionKey, value: version);
    } else if (avatar is Map && avatar['kind'] == 'novel') {
      final id = (avatar['novel_id'] as num).toInt();
      profileAvatarNovelId = id;
      profileAvatarPath = null;
      await _storage.write(key: _profileAvatarNovelKey, value: '$id');
      await _storage.delete(key: _profileAvatarKey);
      await _storage.delete(key: _profileAvatarVersionKey);
    } else {
      profileAvatarPath = null;
      profileAvatarNovelId = null;
      await _storage.delete(key: _profileAvatarKey);
      await _storage.delete(key: _profileAvatarNovelKey);
      await _storage.delete(key: _profileAvatarVersionKey);
    }
    if (oldPath != null && oldPath != profileAvatarPath) {
      await _deleteBackgroundFile(File(oldPath));
    }
  }

  Future<void> _applyServerBackgrounds(dynamic backgrounds) async {
    if (backgrounds is! Map) return;
    final items = ((backgrounds['items'] as List?) ?? const [])
        .whereType<Map>()
        .toList();
    final ids = [for (final item in items) (item['id'] as num).toInt()];
    final versions = jsonEncode([
      for (final item in items) '${item['id']}|${item['version']}',
    ]);
    var same =
        await _storage.read(key: _backgroundVersionsKey) == versions &&
        backgroundPhotoPaths.length == items.length;
    if (same) {
      for (final path in backgroundPhotoPaths) {
        if (!await File(path).exists()) same = false;
      }
    }
    if (!same) {
      final paths = <String>[];
      for (final id in ids) {
        final bytes = await api.profileImage('/profile/backgrounds/$id');
        if (bytes == null) {
          for (final path in paths) {
            await _deleteBackgroundFile(File(path));
          }
          return;
        }
        paths.add(await _writeLocalImage('background', bytes));
      }
      final old = List<String>.of(backgroundPhotoPaths);
      backgroundPhotoPaths
        ..clear()
        ..addAll(paths);
      await _storage.write(key: _backgroundVersionsKey, value: versions);
      for (final path in old) {
        await _deleteBackgroundFile(File(path));
      }
    }
    backgroundServerIds
      ..clear()
      ..addAll(ids);
    final index = (backgrounds['index'] as num?)?.toInt() ?? 0;
    backgroundPhotoIndex = backgroundPhotoPaths.isEmpty
        ? 0
        : index.clamp(0, backgroundPhotoPaths.length - 1);
    rotateBackgroundPhotos =
        backgrounds['rotate'] == true && backgroundPhotoPaths.length > 1;
    await _persistBackgroundPhotos();
    await _refreshBackgroundAccent();
    _scheduleBackgroundRotation();
  }

  /// Tras subir o borrar un fondo: recuerda ids y versiones del servidor.
  Future<void> _rememberServerBackgrounds(Map<String, dynamic>? profile) async {
    final backgrounds = profile?['backgrounds'];
    if (backgrounds is! Map) return;
    final items = ((backgrounds['items'] as List?) ?? const [])
        .whereType<Map>()
        .toList();
    backgroundServerIds
      ..clear()
      ..addAll([for (final item in items) (item['id'] as num).toInt()]);
    await _storage.write(
      key: _backgroundVersionsKey,
      value: jsonEncode([
        for (final item in items) '${item['id']}|${item['version']}',
      ]),
    );
  }

  Future<void> _loadBackgroundPhoto() async {
    final savedCollection = await _storage.read(key: _backgroundPhotosKey);
    if (savedCollection != null) {
      late final Map<String, dynamic> decoded;
      late final List<String> paths;
      late final int savedIndex;
      late final bool savedRotation;
      try {
        decoded = jsonDecode(savedCollection) as Map<String, dynamic>;
        paths = List<String>.from(decoded['paths'] as List);
        savedIndex = decoded['index'] is int ? decoded['index'] as int : 0;
        savedRotation = decoded['rotate'] is bool
            ? decoded['rotate'] as bool
            : false;
      } on FormatException catch (error) {
        debugPrint('Se descartó la lista de fondos guardada: $error');
        await _storage.delete(key: _backgroundPhotosKey);
        return;
      } on TypeError catch (error) {
        debugPrint('Se descartó la lista de fondos guardada: $error');
        await _storage.delete(key: _backgroundPhotosKey);
        return;
      }
      final selectedPath = paths.isEmpty
          ? null
          : paths[savedIndex.clamp(0, paths.length - 1)];
      for (final path in paths.take(maxBackgroundPhotos)) {
        final photo = File(path);
        if (!await photo.exists()) {
          debugPrint('Se descartó un fondo que ya no existe: $path');
          continue;
        }
        try {
          await _extractAccent(await photo.readAsBytes());
          backgroundPhotoPaths.add(path);
        } on Exception catch (error) {
          debugPrint('Se descartó un fondo no válido: $error');
          await _deleteBackgroundFile(photo);
        }
      }
      backgroundPhotoIndex = backgroundPhotoPaths.isEmpty
          ? 0
          : backgroundPhotoPaths.indexOf(selectedPath ?? '');
      if (backgroundPhotoIndex < 0) backgroundPhotoIndex = 0;
      rotateBackgroundPhotos = savedRotation && backgroundPhotoPaths.length > 1;
      if (backgroundPhotoPaths.length != paths.length ||
          (selectedPath != null &&
              backgroundPhotoPaths[backgroundPhotoIndex] != selectedPath) ||
          rotateBackgroundPhotos != savedRotation) {
        await _persistBackgroundPhotos();
      }
      if (backgroundPhotoPaths.isNotEmpty) {
        await _refreshBackgroundAccent();
      } else {
        rotateBackgroundPhotos = false;
        await _persistBackgroundPhotos();
      }
      return;
    }

    final savedPath = await _storage.read(key: _backgroundPhotoKey);
    if (savedPath == null) return;

    final photo = File(savedPath);
    if (!await photo.exists()) {
      await _storage.delete(key: _backgroundPhotoKey);
      return;
    }

    try {
      backgroundPhotoPaths.add(savedPath);
      await _refreshBackgroundAccent();
      await _persistBackgroundPhotos();
      await _storage.delete(key: _backgroundPhotoKey);
    } on FormatException catch (error) {
      await _discardSavedBackground(photo, error);
    } on FileSystemException catch (error) {
      await _discardSavedBackground(photo, error);
    }
  }

  Future<void> _refreshBackgroundAccent() async {
    final path = backgroundPhotoPath;
    backgroundAccentSeed = path == null
        ? kAccent
        : await _extractAccent(await File(path).readAsBytes());
  }

  Future<void> _persistBackgroundPhotos() async {
    await _storage.write(
      key: _backgroundPhotosKey,
      value: jsonEncode({
        'paths': backgroundPhotoPaths,
        'index': backgroundPhotoIndex,
        'rotate': rotateBackgroundPhotos,
      }),
    );
  }

  Future<void> _discardSavedBackground(File photo, Object error) async {
    debugPrint('Se descartó una foto de fondo no válida: $error');
    backgroundPhotoPaths.remove(photo.path);
    backgroundPhotoIndex = 0;
    backgroundAccentSeed = kAccent;
    await _storage.delete(key: _backgroundPhotoKey);
    await _deleteBackgroundFile(photo);
  }

  Future<void> addBackgroundPhoto(Uint8List bytes, String fileName) async {
    if (backgroundPhotoPaths.length >= maxBackgroundPhotos) {
      throw StateError('Puedes guardar hasta $maxBackgroundPhotos imágenes.');
    }
    final accent = await _extractAccent(bytes);
    final serverProfile = await _server(() => api.addBackground(bytes));
    final directory = await getApplicationSupportDirectory();
    final extension = fileName.contains('.')
        ? fileName
              .split('.')
              .last
              .toLowerCase()
              .replaceAll(RegExp(r'[^a-z0-9]'), '')
        : 'image';
    final path =
        '${directory.path}${Platform.pathSeparator}background-${DateTime.now().microsecondsSinceEpoch}.$extension';
    final photo = File(path);
    await photo.writeAsBytes(bytes, flush: true);

    final previousIndex = backgroundPhotoIndex;
    final previousAccent = backgroundAccentSeed;
    try {
      backgroundPhotoPaths.add(path);
      backgroundPhotoIndex = backgroundPhotoPaths.length - 1;
      backgroundAccentSeed = accent;
      await _persistBackgroundPhotos();
    } catch (_) {
      backgroundPhotoPaths.remove(path);
      backgroundPhotoIndex = previousIndex;
      backgroundAccentSeed = previousAccent;
      await _deleteBackgroundFile(photo);
      rethrow;
    }
    await _rememberServerBackgrounds(serverProfile);
    _scheduleBackgroundRotation();
    notifyListeners();
  }

  Future<void> selectBackgroundPhoto(int index) async {
    if (index < 0 || index >= backgroundPhotoPaths.length) {
      throw RangeError.index(index, backgroundPhotoPaths);
    }
    if (index == backgroundPhotoIndex) return;
    await _server(() => api.backgroundSettings(index: index));
    final previousIndex = backgroundPhotoIndex;
    final previousAccent = backgroundAccentSeed;
    backgroundPhotoIndex = index;
    try {
      await _refreshBackgroundAccent();
      await _persistBackgroundPhotos();
    } catch (_) {
      backgroundPhotoIndex = previousIndex;
      backgroundAccentSeed = previousAccent;
      rethrow;
    }
    _scheduleBackgroundRotation();
    notifyListeners();
  }

  Future<void> removeBackgroundPhoto(int index) async {
    if (index < 0 || index >= backgroundPhotoPaths.length) {
      throw RangeError.index(index, backgroundPhotoPaths);
    }
    if (api.isPaired &&
        backgroundServerIds.length != backgroundPhotoPaths.length) {
      await syncProfile();
      if (index >= backgroundPhotoPaths.length) return;
    }
    final serverId = index < backgroundServerIds.length
        ? backgroundServerIds[index]
        : null;
    final serverProfile = serverId == null
        ? null
        : await _server(() => api.deleteBackground(serverId));
    final removedPath = backgroundPhotoPaths[index];
    final previousIndex = backgroundPhotoIndex;
    final previousAccent = backgroundAccentSeed;
    final previousRotation = rotateBackgroundPhotos;
    backgroundPhotoPaths.removeAt(index);
    if (backgroundPhotoPaths.isEmpty) {
      backgroundPhotoIndex = 0;
      rotateBackgroundPhotos = false;
      backgroundAccentSeed = kAccent;
    } else if (index < backgroundPhotoIndex) {
      backgroundPhotoIndex--;
    } else if (index == backgroundPhotoIndex) {
      backgroundPhotoIndex = index.clamp(0, backgroundPhotoPaths.length - 1);
    }
    try {
      await _persistBackgroundPhotos();
      await _refreshBackgroundAccent();
    } catch (_) {
      backgroundPhotoPaths.insert(index, removedPath);
      backgroundPhotoIndex = previousIndex;
      backgroundAccentSeed = previousAccent;
      rotateBackgroundPhotos = previousRotation;
      rethrow;
    }
    _scheduleBackgroundRotation();
    await _rememberServerBackgrounds(serverProfile);
    notifyListeners();
    await _deleteBackgroundFile(File(removedPath));
  }

  Future<void> setBackgroundRotation(bool enabled) async {
    if (enabled && backgroundPhotoPaths.length < 2) {
      throw StateError(
        'Guarda al menos dos imágenes para activar la rotación.',
      );
    }
    await _server(() => api.backgroundSettings(rotate: enabled));
    final previous = rotateBackgroundPhotos;
    rotateBackgroundPhotos = enabled;
    try {
      await _persistBackgroundPhotos();
    } catch (_) {
      rotateBackgroundPhotos = previous;
      rethrow;
    }
    _scheduleBackgroundRotation();
    notifyListeners();
  }

  void _scheduleBackgroundRotation() {
    _backgroundRotationTimer?.cancel();
    _backgroundRotationTimer = null;
    if (!rotateBackgroundPhotos || backgroundPhotoPaths.length < 2) return;
    _backgroundRotationTimer = Timer.periodic(backgroundRotationInterval, (_) {
      unawaited(_rotateBackgroundPhoto());
    });
  }

  Future<void> _rotateBackgroundPhoto() async {
    final previousIndex = backgroundPhotoIndex;
    final previousAccent = backgroundAccentSeed;
    backgroundPhotoIndex =
        (backgroundPhotoIndex + 1) % backgroundPhotoPaths.length;
    try {
      await _refreshBackgroundAccent();
      await _persistBackgroundPhotos();
      notifyListeners();
    } catch (error) {
      backgroundPhotoIndex = previousIndex;
      backgroundAccentSeed = previousAccent;
      debugPrint('No se pudo cambiar la foto de fondo automáticamente: $error');
    }
  }

  Future<void> resetBackgroundPhoto() async {
    final serverProfile = await _server(() => api.clearBackgrounds());
    await _rememberServerBackgrounds(serverProfile);
    final previousPaths = List<String>.of(backgroundPhotoPaths);
    final previousIndex = backgroundPhotoIndex;
    final previousRotation = rotateBackgroundPhotos;
    final previousAccent = backgroundAccentSeed;
    backgroundPhotoPaths.clear();
    backgroundPhotoIndex = 0;
    rotateBackgroundPhotos = false;
    backgroundAccentSeed = kAccent;
    try {
      await _persistBackgroundPhotos();
    } catch (_) {
      backgroundPhotoPaths.addAll(previousPaths);
      backgroundPhotoIndex = previousIndex;
      rotateBackgroundPhotos = previousRotation;
      backgroundAccentSeed = previousAccent;
      rethrow;
    }
    _backgroundRotationTimer?.cancel();
    _backgroundRotationTimer = null;
    notifyListeners();
    for (final path in previousPaths) {
      await _deleteBackgroundFile(File(path));
    }
  }

  Future<void> setProfileName(String value) async {
    final name = value.trim();
    if (name.isEmpty) throw const FormatException('Escribe un nombre visible.');
    await _server(() => api.putProfile(name: name));
    await _storage.write(key: _profileNameKey, value: name);
    profileName = name;
    notifyListeners();
  }

  Future<void> rememberUploadedNovel(int novelId) async {
    if (novelId < 1) {
      throw ArgumentError.value(novelId, 'novelId', 'Debe ser positivo.');
    }
    if (!uploadedNovelIds.add(novelId)) return;
    try {
      await _storage.write(
        key: _uploadedNovelsKey,
        value: jsonEncode(uploadedNovelIds.toList()),
      );
    } catch (_) {
      uploadedNovelIds.remove(novelId);
      rethrow;
    }
    notifyListeners();
  }

  Future<void> setProfileAvatar(Uint8List bytes, String fileName) async {
    // El servidor reemplaza la foto y borra la anterior.
    final serverProfile = await _server(() => api.uploadAvatar(bytes));
    final serverVersion = (serverProfile?['avatar'] as Map?)?['version'];
    if (serverVersion != null) {
      await _storage.write(
        key: _profileAvatarVersionKey,
        value: '$serverVersion',
      );
    }
    final directory = await getApplicationSupportDirectory();
    final extension = fileName.contains('.')
        ? fileName
              .split('.')
              .last
              .toLowerCase()
              .replaceAll(RegExp(r'[^a-z0-9]'), '')
        : 'image';
    final path =
        '${directory.path}${Platform.pathSeparator}profile-${DateTime.now().microsecondsSinceEpoch}.$extension';
    final photo = File(path);
    await photo.writeAsBytes(bytes, flush: true);
    final previousPath = profileAvatarPath;
    try {
      await _storage.write(key: _profileAvatarKey, value: path);
      await _storage.delete(key: _profileAvatarNovelKey);
    } catch (_) {
      if (previousPath == null) {
        await _storage.delete(key: _profileAvatarKey);
      } else {
        await _storage.write(key: _profileAvatarKey, value: previousPath);
      }
      await _deleteBackgroundFile(photo);
      rethrow;
    }
    profileAvatarPath = path;
    profileAvatarNovelId = null;
    notifyListeners();
    if (previousPath != null) await _deleteBackgroundFile(File(previousPath));
  }

  Future<void> clearProfileAvatar() async {
    await _server(() => api.clearAvatar());
    await _storage.delete(key: _profileAvatarVersionKey);
    final previousPath = profileAvatarPath;
    await _storage.delete(key: _profileAvatarKey);
    await _storage.delete(key: _profileAvatarNovelKey);
    profileAvatarPath = null;
    profileAvatarNovelId = null;
    notifyListeners();
    if (previousPath != null) await _deleteBackgroundFile(File(previousPath));
  }

  Future<void> setProfileAvatarNovel(int novelId) async {
    await _server(() => api.setAvatarNovel(novelId));
    await _storage.delete(key: _profileAvatarVersionKey);
    await _storage.write(key: _profileAvatarNovelKey, value: '$novelId');
    final previousPath = profileAvatarPath;
    await _storage.delete(key: _profileAvatarKey);
    profileAvatarPath = null;
    profileAvatarNovelId = novelId;
    notifyListeners();
    if (previousPath != null) await _deleteBackgroundFile(File(previousPath));
  }

  Future<void> updateProfileBook(
    int novelId, {
    String? shelf,
    int? rating,
    String? note,
    bool? favorite,
  }) async {
    if (shelf != null && !profileShelves.containsKey(shelf)) {
      throw ArgumentError.value(shelf, 'shelf', 'Estado de lectura no válido');
    }
    if (rating != null && (rating < 0 || rating > 5)) {
      throw RangeError.range(rating, 0, 5, 'rating');
    }
    final previous = profileBooks[novelId];
    final next = Map<String, dynamic>.of(previous ?? const {});
    final nextShelf = shelf ?? (next['shelf'] as String? ?? 'pending');
    next['shelf'] = nextShelf;
    next['rating'] = rating ?? (next['rating'] as int? ?? 0);
    next['note'] = note ?? (next['note'] as String? ?? '');
    next['favorite'] = favorite ?? (next['favorite'] as bool? ?? false);
    if (nextShelf == 'finished' && previous?['shelf'] != 'finished') {
      next['finishedAt'] = DateTime.now().toIso8601String();
    }
    if (nextShelf != 'finished') next.remove('finishedAt');
    if (favorite == true &&
        previous?['favorite'] != true &&
        profileBooks.values.where((book) => book['favorite'] == true).length >=
            3) {
      throw StateError('Elige hasta 3 novelas favoritas.');
    }
    final serverBook = await _server(
      () => api.putProfileBook(novelId, {
        'shelf': next['shelf'],
        'rating': next['rating'],
        'note': next['note'],
        'favorite': next['favorite'],
      }),
    );
    if (serverBook != null) {
      if (serverBook['finishedAt'] != null) {
        next['finishedAt'] = serverBook['finishedAt'];
      } else {
        next.remove('finishedAt');
      }
    }
    profileBooks[novelId] = next;
    try {
      await _storage.write(
        key: _profileBooksKey,
        value: jsonEncode({
          for (final entry in profileBooks.entries) '${entry.key}': entry.value,
        }),
      );
    } catch (_) {
      if (previous == null) {
        profileBooks.remove(novelId);
      } else {
        profileBooks[novelId] = previous;
      }
      rethrow;
    }
    notifyListeners();
  }

  Future<void> setYearlyBookGoal(int value) async {
    if (value < 1 || value > 500) {
      throw RangeError.range(value, 1, 500, 'value');
    }
    await _server(() => api.putProfile(yearGoal: value));
    final previous = yearlyBookGoal;
    yearlyBookGoal = value;
    try {
      await _storage.write(key: _profileGoalKey, value: '$value');
    } catch (_) {
      yearlyBookGoal = previous;
      rethrow;
    }
    notifyListeners();
  }

  Future<Color> _extractAccent(Uint8List bytes) async {
    final codec = await ui.instantiateImageCodec(
      bytes,
      targetWidth: 40,
      targetHeight: 40,
    );
    try {
      final image = (await codec.getNextFrame()).image;
      try {
        final pixels = await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        if (pixels == null) {
          throw const FormatException(
            'No se pudieron leer los colores de la imagen.',
          );
        }

        Color? bestColor;
        var bestScore = 0.0;
        for (var offset = 0; offset < pixels.lengthInBytes; offset += 16) {
          final alpha = pixels.getUint8(offset + 3) / 255;
          if (alpha < 0.8) continue;
          final color = Color.fromARGB(
            255,
            pixels.getUint8(offset),
            pixels.getUint8(offset + 1),
            pixels.getUint8(offset + 2),
          );
          final hsl = HSLColor.fromColor(color);
          if (hsl.saturation < 0.22 ||
              hsl.lightness < 0.18 ||
              hsl.lightness > 0.82) {
            continue;
          }
          final score =
              hsl.saturation * (1 - (hsl.lightness - 0.52).abs() * 0.7);
          if (score > bestScore) {
            bestScore = score;
            bestColor = color;
          }
        }
        return bestColor ?? kAccent;
      } finally {
        image.dispose();
      }
    } finally {
      codec.dispose();
    }
  }

  Future<void> _deleteBackgroundFile(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } on FileSystemException catch (error) {
      debugPrint('No se pudo limpiar una foto de fondo anterior: $error');
    }
  }

  Future<void> pair(String host, String code, String name) async {
    await api.pair(host, code, name);
    // El perfil vive en el servidor: al vincular se trae (o se sube el del teléfono).
    await syncProfile();
    notifyListeners();
  }

  @override
  void dispose() {
    _backgroundRotationTimer?.cancel();
    super.dispose();
  }

  /// Borra el token de este teléfono. Si [revokeOnServer], antes lo revoca en
  /// el servidor para que deje de valer también allí.
  Future<void> unpair({bool revokeOnServer = true}) async {
    if (!api.isPaired) return;
    final id = api.deviceId;
    if (revokeOnServer && id != null) {
      try {
        await api.revokeDevice(id);
      } catch (_) {
        // Sin conexión: igual se borra el token local.
      }
    }
    await api.clear();
    notifyListeners();
    // Al desvincular no queda nada de la biblioteca en el teléfono.
    await offline.removeAll(wipe: true);
  }

  /// Cambia ajustes del lector y avisa a la pantalla. Con [save] los guarda
  /// (al arrastrar un control se guarda solo al soltarlo).
  void updateReader(void Function(ReaderPrefs r) change, {bool save = true}) {
    change(reader);
    notifyListeners();
    if (save) reader.save();
  }

  /// Sección elegida en la pantalla de deslizar: 'books', 'videos' o 'music'.
  String homeSection = 'books';

  Future<void> setHomeSection(String value) async {
    if (homeSection == value) return;
    homeSection = value;
    notifyListeners();
    await _storage.write(key: 'home_section', value: value);
  }

  Future<void> setLibrarySort(String value) async {
    librarySort = value;
    notifyListeners();
    await _storage.write(key: 'library_sort', value: value);
  }

  /// Sitio elegido en el navegador de la app.
  Future<void> setWebSource(String id) async {
    webSource = id;
    await _storage.write(key: 'web_source', value: id);
  }

  Future<void> saveReader() => reader.save();
}
