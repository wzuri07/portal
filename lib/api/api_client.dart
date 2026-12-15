import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import '../offline/library_cache.dart';
import '../offline/offline_store.dart';
import '../reader/glossary.dart';

class ApiException implements Exception {
  ApiException(this.message, {this.status, this.connection = false});
  final String message;
  final int? status;

  /// true si no se pudo llegar al servidor (sin red, VPN apagada, tiempo agotado).
  final bool connection;
  @override
  String toString() => message;
}

class ApiClient {
  static const _storage = FlutterSecureStorage();

  String? baseUrl;
  String? token;
  int? deviceId;
  void Function()? onUnauthorized;

  bool get isPaired => baseUrl != null && token != null;

  // ---------------------------------------------------------------------
  // Lectura sin conexión

  final OfflineStore store = OfflineStore.instance;

  /// Última biblioteca, estadísticas, series y progreso vistos con conexión.
  final LibraryCache cache = LibraryCache();

  /// Hora en que se guardó la caché (para "datos de hace X").
  DateTime? get cacheSavedAt => cache.savedAt;

  /// true si sin conexión hay algo que enseñar (la lista en caché o novelas guardadas).
  bool get hasOfflineData => cache.library != null || store.hasAny;

  /// false cuando el último intento de hablar con el servidor falló.
  final ValueNotifier<bool> online = ValueNotifier(true);

  static const _short = Duration(seconds: 8);
  DateTime? _lastProbe;
  DateTime? _lastOk;
  Timer? _retry;
  int _retryStep = 0;
  bool _syncing = false;
  bool _startSync = false;

  void _setOnline(bool value) {
    if (value) {
      _retry?.cancel();
      _retry = null;
      _retryStep = 0;
      if (!_startSync || !online.value) {
        _startSync = true;
        online.value = true;
        unawaited(syncPending());
      }
      return;
    }
    if (!online.value) return;
    online.value = false;
    _retryStep = 0;
    _scheduleRetry();
  }

  /// Esperas entre reintentos automáticos; después, uno cada minuto.
  static const _retryDelays = [8, 15, 30];

  /// Reintenta solo, con espera creciente, hasta que vuelva la conexión.
  /// Nunca hay más de un temporizador vivo.
  void _scheduleRetry() {
    _retry?.cancel();
    _retry = null;
    if (!isPaired) return;
    final seconds = _retryStep < _retryDelays.length
        ? _retryDelays[_retryStep]
        : 60;
    _retryStep++;
    late final Timer timer;
    timer = Timer(Duration(seconds: seconds), () async {
      await probe(force: true);
      // Si entretanto volvió la conexión o se programó otro, no se toca.
      if (identical(_retry, timer) && !online.value) _scheduleRetry();
    });
    _retry = timer;
  }

  /// Para los reintentos automáticos (las pruebas lo llaman al terminar).
  void dispose() {
    _retry?.cancel();
    _retry = null;
  }

  /// Comprueba si el servidor vuelve a estar al alcance (como mucho cada 5 s).
  Future<bool> probe({bool force = false}) async {
    final now = DateTime.now();
    final last = _lastProbe;
    if (!force &&
        last != null &&
        now.difference(last) < const Duration(seconds: 5)) {
      return online.value;
    }
    _lastProbe = now;
    try {
      await _request(
        'GET',
        '/health',
        auth: false,
        timeout: const Duration(seconds: 4),
      );
    } on ApiException catch (_) {
      // Sigue sin conexión.
    }
    return online.value;
  }

  /// Envía al servidor el progreso que se leyó sin conexión.
  Future<void> syncPending() async {
    if (_syncing || !isPaired) return;
    final pending = store.pendingProgress();
    if (pending.isEmpty) return;
    _syncing = true;
    try {
      for (final e in pending.entries) {
        final local = e.value;
        try {
          final remote = await _request('GET', '/books/${e.key}/progress');
          final remoteAt = remote is Map
              ? remote['updated_at'] as String?
              : null;
          final localAt = local['updated_at'] as String?;
          // Si mientras tanto se guardó otro progreso, se envía en la próxima vuelta.
          if (store.progress(e.key)?['updated_at'] != localAt) continue;
          if (remote is Map &&
              remoteAt != null &&
              localAt != null &&
              remoteAt.compareTo(localAt) > 0) {
            // En otro dispositivo se leyó después: vale lo del servidor.
            await store.setProgress(
              e.key,
              (remote['chapter_id'] as num).toInt(),
              (remote['position'] as num?)?.toDouble() ?? 0,
              pending: false,
              chapterNumber: (remote['chapter_number'] as num?)?.toInt(),
              updatedAt: remoteAt,
            );
            continue;
          }
          await _request(
            'PUT',
            '/books/${e.key}/progress',
            body: {
              'chapter_id': local['chapter_id'],
              'position': local['position'],
            },
          );
          await store.markSynced(e.key, sent: local);
        } on ApiException catch (err) {
          if (err.connection || err.status == 401) break;
          // La novela o el capítulo ya no existen en el servidor: no se reintenta.
          if ((err.status ?? 500) < 500) {
            await store.markSynced(e.key, sent: local);
          }
        }
      }
    } finally {
      _syncing = false;
    }
  }

  Map<String, String> get authHeaders => {'Authorization': 'Bearer $token'};

  Future<void> load() async {
    baseUrl = await _storage.read(key: 'base_url');
    token = await _storage.read(key: 'token');
    deviceId = int.tryParse(await _storage.read(key: 'device_id') ?? '');
  }

  Future<void> clear() async {
    _retry?.cancel();
    _retry = null;
    _glossaries.clear();
    await cache.clear();
    token = null;
    deviceId = null;
    await _storage.delete(key: 'token');
    await _storage.delete(key: 'device_id');
  }

  /// "192.168.1.20" → "http://192.168.1.20:8000" (puerto 8000 por defecto).
  /// Con "https://" se respeta (proxy con TLS o `tailscale serve`) y, sin
  /// puerto, se usa el 443 estándar.
  static String normalizeBase(String host) {
    final raw = host.trim();
    final https = raw.toLowerCase().startsWith('https://');
    var h = raw.replaceFirst(RegExp(r'^https?://', caseSensitive: false), '');
    h = h.replaceAll(RegExp(r'/+$'), '');
    if (!RegExp(r'^[A-Za-z0-9.\-]+(:\d{1,5})?$').hasMatch(h)) {
      throw ApiException('La dirección del servidor no es válida');
    }
    if (https) return 'https://$h';
    if (!h.contains(':')) h = '$h:8000';
    return 'http://$h';
  }

  Future<dynamic> _request(
    String method,
    String path, {
    Map<String, String>? query,
    Object? body,
    bool auth = true,
    String? base,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final root = base ?? baseUrl;
    if (root == null) throw ApiException('No hay servidor configurado');
    final uri = Uri.parse('$root$path').replace(queryParameters: query);
    final req = http.Request(method, uri);
    if (auth) req.headers.addAll(authHeaders);
    if (body != null) {
      req.headers['Content-Type'] = 'application/json';
      req.body = jsonEncode(body);
    }

    final started = DateTime.now();
    // Un fallo solo cuenta como "sin conexión" si desde que empezó esta
    // petición no respondió ninguna otra (las viejas tardan en agotarse).
    void failed() {
      final ok = _lastOk;
      if (base == null && (ok == null || !ok.isAfter(started))) {
        _setOnline(false);
      }
    }

    http.Response res;
    try {
      final streamed = await req.send().timeout(timeout);
      res = await http.Response.fromStream(streamed).timeout(timeout);
    } on TimeoutException {
      failed();
      throw ApiException(
        'El servidor no responde. ¿Estás en la misma red o VPN que el servidor?',
        connection: true,
      );
    } on SocketException {
      failed();
      throw ApiException(
        'No se pudo conectar. Comprueba la conexión con el servidor.',
        connection: true,
      );
    } on http.ClientException {
      failed();
      throw ApiException(
        'No se pudo conectar. Comprueba la conexión con el servidor.',
        connection: true,
      );
    }
    if (base == null) {
      _lastOk = DateTime.now();
      _setOnline(true);
    }

    if (res.statusCode == 401 && auth) {
      onUnauthorized?.call();
      throw ApiException(
        'Sesión no válida. Vuelve a emparejar el dispositivo.',
        status: 401,
      );
    }

    final text = utf8.decode(res.bodyBytes);
    dynamic data;
    if (text.isNotEmpty) {
      try {
        data = jsonDecode(text);
      } catch (_) {}
    }
    if (res.statusCode >= 400) {
      final detail = data is Map ? data['detail'] : null;
      throw ApiException(
        detail is String ? detail : 'Error ${res.statusCode}',
        status: res.statusCode,
      );
    }
    return data;
  }

  /// Petición genérica para las secciones Música y Videos (lib/media/).
  Future<dynamic> send(
    String method,
    String path, {
    Map<String, String>? query,
    Object? body,
  }) => _request(method, path, query: query, body: body);

  List<Map<String, dynamic>> _list(dynamic d) =>
      (d as List).cast<Map<String, dynamic>>();

  Future<void> pair(String host, String code, String deviceName) async {
    final base = normalizeBase(host);
    final res = await _request(
      'POST',
      '/auth/pair',
      body: {'code': code.trim(), 'device_name': deviceName.trim()},
      auth: false,
      base: base,
    );
    baseUrl = base;
    token = res['token'] as String;
    deviceId = res['device_id'] as int?;
    await _storage.write(key: 'base_url', value: baseUrl);
    await _storage.write(key: 'token', value: token);
    if (deviceId != null) {
      await _storage.write(key: 'device_id', value: '$deviceId');
    }
  }

  /// Sin conexión devuelve la última lista vista (o, si no hay, las novelas
  /// guardadas en el teléfono). Las que vienen de la caché llevan
  /// `cached: true` y `offline_available` (si se pueden leer sin conexión).
  Future<List<Map<String, dynamic>>> library({String q = ''}) async {
    if (!online.value && hasOfflineData) {
      unawaited(probe());
      return offlineLibrary(q: q)!;
    }
    try {
      final list = _list(
        await _request(
          'GET',
          '/library',
          query: q.isEmpty ? null : {'q': q},
          timeout: hasOfflineData ? _short : const Duration(seconds: 20),
        ),
      );
      if (q.isEmpty) cache.setLibrary(list);
      return list;
    } on ApiException catch (e) {
      // Solo si de verdad no hay conexión (no por una respuesta lenta suelta).
      if (e.connection && !online.value) {
        final local = offlineLibrary(q: q);
        if (local != null) return local;
      }
      rethrow;
    }
  }

  /// Lista sin conexión: la caché filtrada en el teléfono, más las novelas
  /// guardadas que no estuvieran en ella. null si no hay nada.
  List<Map<String, dynamic>>? offlineLibrary({String q = ''}) {
    final cached = cache.library;
    if (cached == null) return store.hasAny ? store.novels(q: q) : null;
    final query = q.trim().toLowerCase();
    final out = <Map<String, dynamic>>[];
    final ids = <int>{};
    for (final b in cached) {
      final id = (b['id'] as num?)?.toInt();
      if (id == null) continue;
      ids.add(id);
      final title = (b['title'] as String? ?? '').toLowerCase();
      final author = (b['author'] as String? ?? '').toLowerCase();
      if (query.isNotEmpty &&
          !title.contains(query) &&
          !author.contains(query)) {
        continue;
      }
      out.add({...b, 'cached': true, 'offline_available': store.hasNovel(id)});
    }
    for (final b in store.novels(q: q)) {
      if (!ids.contains(b['id'])) out.add(b);
    }
    return out;
  }

  /// Datos de una novela; sin conexión, los guardados en el teléfono.
  Future<Map<String, dynamic>?> book(int novelId) async {
    Map<String, dynamic>? local() {
      for (final b in store.novels()) {
        if (b['id'] == novelId) return b;
      }
      return null;
    }

    if (!online.value && store.hasNovel(novelId)) return local();
    try {
      return (await _request('GET', '/books/$novelId', timeout: _short))
          as Map<String, dynamic>?;
    } on ApiException catch (e) {
      if (e.connection) return local();
      rethrow;
    }
  }

  Future<List<Map<String, dynamic>>> chapters(int novelId) async {
    final saved = store.hasNovel(novelId);
    if (saved && !online.value) {
      unawaited(probe());
      return store.chapters(novelId)!;
    }
    try {
      final list = _list(
        await _request(
          'GET',
          '/books/$novelId/chapters',
          timeout: saved ? _short : const Duration(seconds: 20),
        ),
      );
      if (saved) {
        unawaited(store.updateChapterList(novelId, list).catchError((_) {}));
      }
      return list;
    } on ApiException catch (e) {
      final local = e.connection && !online.value
          ? store.chapters(novelId)
          : null;
      if (local != null) return local;
      rethrow;
    }
  }

  /// Texto del capítulo: del servidor si hay conexión; si no, la copia del teléfono.
  Future<Map<String, dynamic>> chapter(int chapterId) async {
    final novelId = store.novelOf(chapterId);
    if (novelId != null && !online.value) {
      unawaited(probe());
      final local = await store.readChapter(chapterId);
      if (local != null) return local;
    }
    try {
      final data = await fetchChapter(
        chapterId,
        timeout: novelId != null || !online.value
            ? _short
            : const Duration(seconds: 20),
      );
      // La copia del teléfono se pone al día si el texto cambió.
      if (novelId != null) {
        unawaited(store.refreshChapter(data).catchError((_) {}));
      }
      return data;
    } on ApiException catch (e) {
      if (e.connection && novelId != null) {
        final local = await store.readChapter(chapterId);
        if (local != null) return local;
      }
      rethrow;
    }
  }

  // ---------------------------------------------------------------------
  // Glosario de reemplazos por novela

  final Map<int, Glossary> _glossaries = {};

  /// Cambia cuando se añade, edita o borra una regla; el lector lo escucha.
  final ValueNotifier<int> glossaryRevision = ValueNotifier(0);

  /// Último glosario conocido de la novela, sin tocar la red.
  Glossary? cachedGlossary(int novelId) => _glossaries[novelId];

  Glossary _setGlossary(int novelId, dynamic data, {bool notify = false}) {
    final g = Glossary.fromJson(data);
    _glossaries[novelId] = g;
    if (data is Map && store.hasNovel(novelId)) {
      unawaited(store.saveGlossary(novelId, data).catchError((_) {}));
    }
    if (notify) glossaryRevision.value++;
    return g;
  }

  /// Último glosario conocido (en memoria o en el teléfono), sin tocar la red.
  Future<Glossary?> knownGlossary(int novelId) async {
    final cached = _glossaries[novelId];
    if (cached != null) return cached;
    final local = await store.readGlossary(novelId);
    if (local == null) return null;
    return _glossaries[novelId] = Glossary.fromJson(local);
  }

  /// Glosario de la novela. Devuelve null si el servidor aún no lo tiene
  /// (falta la actualización). Sin conexión usa el último conocido; con
  /// [strict] lanza el error en vez de devolver uno vacío.
  Future<Glossary?> glossary(int novelId, {bool strict = false}) async {
    if (!online.value && store.hasNovel(novelId)) {
      final known = await knownGlossary(novelId);
      if (known != null) return known;
    }
    try {
      return _setGlossary(
        novelId,
        await _request('GET', '/books/$novelId/glossary', timeout: _short),
      );
    } on ApiException catch (e) {
      if (e.status == 404 || e.status == 405) return null;
      if (e.connection) {
        final known = await knownGlossary(novelId);
        if (known != null) return known;
        if (!strict) return Glossary.empty;
      }
      rethrow;
    }
  }

  /// Crea una regla, o cambia la que tiene [id].
  Future<Glossary> saveGlossaryRule(
    int novelId, {
    int? id,
    required String source,
    required String target,
    required bool ignoreCase,
    required bool wholeWord,
  }) async {
    final body = {
      'source': source,
      'target': target,
      'ignore_case': ignoreCase,
      'whole_word': wholeWord,
    };
    final data = id == null
        ? await _request('POST', '/books/$novelId/glossary', body: body)
        : await _request('PUT', '/books/$novelId/glossary/$id', body: body);
    return _setGlossary(novelId, data, notify: true);
  }

  Future<Glossary> deleteGlossaryRule(int novelId, int id) async =>
      _setGlossary(
        novelId,
        await _request('DELETE', '/books/$novelId/glossary/$id'),
        notify: true,
      );

  // ---------------------------------------------------------------------
  // Traducción de capítulos (NVIDIA)

  /// Idiomas disponibles: {configured, languages: [{code, name}]}.
  /// null si el servidor aún no tiene la traducción.
  Future<Map<String, dynamic>?> translateLanguages() async =>
      (await _optional('/translate/languages')) as Map<String, dynamic>?;

  /// Estado de la traducción de un capítulo: status none|running|done|error,
  /// y con done también text y title.
  Future<Map<String, dynamic>> translation(int chapterId, String lang) async =>
      (await _request(
        'GET',
        '/chapters/$chapterId/translation',
        query: {'lang': lang},
      )) as Map<String, dynamic>;

  /// Pide al servidor que traduzca el capítulo (tarda uno o dos minutos).
  Future<Map<String, dynamic>> requestTranslation(
    int chapterId,
    String lang, {
    bool force = false,
  }) async => (await _request(
    'POST',
    '/chapters/$chapterId/translation',
    body: {'lang': lang, 'force': force},
  )) as Map<String, dynamic>;

  /// Siempre del servidor (lo usa la descarga para leer sin conexión).
  Future<Map<String, dynamic>> fetchChapter(
    int chapterId, {
    Duration timeout = const Duration(seconds: 30),
  }) async =>
      (await _request('GET', '/chapters/$chapterId', timeout: timeout))
          as Map<String, dynamic>;

  /// Bytes de la portada, o null si la novela no tiene.
  Future<Uint8List?> fetchCover(int novelId) async {
    try {
      final res = await http
          .get(Uri.parse(coverUrl(novelId)), headers: authHeaders)
          .timeout(const Duration(seconds: 20));
      if (res.statusCode == 200 && res.bodyBytes.isNotEmpty) {
        return res.bodyBytes;
      }
    } catch (_) {}
    return null;
  }

  Future<List<Map<String, dynamic>>> downloads() async =>
      _list(await _request('GET', '/downloads'));

  Future<void> createDownload(String startUrl, int count) async {
    await _request(
      'POST',
      '/downloads',
      body: {'start_url': startUrl.trim(), 'count': count},
    );
  }

  // ---------------------------------------------------------------------
  // Series (novelas de la misma saga)

  /// [{name, books: [{novel_id, position}]}]; null si el servidor aún no tiene series.
  /// Sin conexión, las últimas series vistas.
  Future<List<Map<String, dynamic>>?> series() async {
    final cached = cache.series;
    if (!online.value && cached != null) {
      unawaited(probe());
      return cached;
    }
    try {
      final d = await _optional('/series', timeout: _short);
      if (d == null) return null;
      final list = _list(d);
      cache.setSeries(list);
      return list;
    } on ApiException catch (e) {
      if (e.connection && cached != null) return cached;
      rethrow;
    }
  }

  /// Crea la serie [name] con [novelIds] en ese orden (si ya existía, la reemplaza).
  Future<void> saveSeries(String name, List<int> novelIds) async {
    await _request(
      'PUT',
      '/series',
      body: {'name': name.trim(), 'novel_ids': novelIds},
    );
  }

  Future<void> renameSeries(String oldName, String newName) async {
    await _request(
      'POST',
      '/series/rename',
      body: {'old': oldName, 'new': newName.trim()},
    );
  }

  /// Deshace la serie; las novelas siguen en la biblioteca.
  Future<void> deleteSeries(String name) async {
    await _request('DELETE', '/series', query: {'name': name});
  }

  /// Añade la novela al final de la serie [name] (la saca de la que tuviera).
  Future<void> setBookSeries(int novelId, String name) async {
    await _request(
      'PUT',
      '/books/$novelId/series',
      body: {'name': name.trim()},
    );
  }

  Future<void> removeBookSeries(int novelId) async {
    await _request('DELETE', '/books/$novelId/series');
  }

  // ---------------------------------------------------------------------
  // Perfil (compartido con la web, guardado en el servidor)

  /// Perfil completo; null si el servidor aún no tiene la ruta.
  Future<Map<String, dynamic>?> profile() async =>
      (await _optional('/profile', timeout: _short)) as Map<String, dynamic>?;

  Future<Map<String, dynamic>> putProfile({
    String? name,
    int? yearGoal,
  }) async => (await _request(
    'PUT',
    '/profile',
    body: {'name': ?name, 'year_goal': ?yearGoal},
  )) as Map<String, dynamic>;

  /// Sube el perfil que había solo en el teléfono (no pisa lo del servidor).
  Future<Map<String, dynamic>> importProfile(Map<String, dynamic> data) async =>
      (await _request('POST', '/profile/import', body: data))
          as Map<String, dynamic>;

  Future<Map<String, dynamic>> putProfileBook(
    int novelId,
    Map<String, dynamic> data,
  ) async =>
      (await _request('PUT', '/profile/books/$novelId', body: data))
          as Map<String, dynamic>;

  Future<void> deleteProfileBook(int novelId) async {
    await _request('DELETE', '/profile/books/$novelId');
  }

  /// Reemplaza la foto de perfil; el servidor borra la anterior.
  Future<Map<String, dynamic>> uploadAvatar(Uint8List bytes) async =>
      (await _sendBytes(
        'PUT',
        '/profile/avatar',
        bytes,
        timeout: const Duration(minutes: 2),
      )) as Map<String, dynamic>;

  Future<Map<String, dynamic>> setAvatarNovel(int novelId) async =>
      (await _request('PUT', '/profile/avatar/novel/$novelId'))
          as Map<String, dynamic>;

  Future<Map<String, dynamic>> clearAvatar() async =>
      (await _request('DELETE', '/profile/avatar')) as Map<String, dynamic>;

  Future<Map<String, dynamic>> addBackground(Uint8List bytes) async =>
      (await _sendBytes(
        'POST',
        '/profile/backgrounds',
        bytes,
        timeout: const Duration(minutes: 2),
      )) as Map<String, dynamic>;

  Future<Map<String, dynamic>> deleteBackground(int id) async =>
      (await _request('DELETE', '/profile/backgrounds/$id'))
          as Map<String, dynamic>;

  Future<Map<String, dynamic>> clearBackgrounds() async =>
      (await _request('DELETE', '/profile/backgrounds'))
          as Map<String, dynamic>;

  Future<Map<String, dynamic>> backgroundSettings({
    bool? rotate,
    int? index,
  }) async => (await _request(
    'PUT',
    '/profile/backgrounds/settings',
    body: {'rotate': ?rotate, 'index': ?index},
  )) as Map<String, dynamic>;

  /// Bytes de una imagen del perfil ('/profile/avatar' o '/profile/backgrounds/ID').
  Future<Uint8List?> profileImage(String path) async {
    final root = baseUrl;
    if (root == null) return null;
    try {
      final res = await http
          .get(Uri.parse('$root$path'), headers: authHeaders)
          .timeout(const Duration(seconds: 30));
      if (res.statusCode == 200 && res.bodyBytes.isNotEmpty) {
        return res.bodyBytes;
      }
    } catch (_) {}
    return null;
  }

  /// Borra del historial las descargas terminadas (las pendientes o en curso se quedan).
  /// Devuelve cuántas se borraron.
  Future<int> clearDownloadHistory() async {
    final r = await _request('DELETE', '/downloads');
    return r is Map ? ((r['deleted'] as num?)?.toInt() ?? 0) : 0;
  }

  Future<void> cancelDownload(int id) async {
    await _request('POST', '/downloads/$id/cancel');
  }

  /// Sin conexión: el del teléfono si la novela está guardada; si no, el
  /// último visto (caché).
  Future<Map<String, dynamic>?> progress(int novelId) async {
    final saved = store.hasNovel(novelId);
    final local = store.progress(novelId);
    if (saved && !online.value) return local;
    final cached = cache.progress[novelId];
    if (!online.value && cached != null) return cached;
    try {
      final d = await _request(
        'GET',
        '/books/$novelId/progress',
        timeout: saved ? _short : const Duration(seconds: 20),
      );
      // Lo leído sin conexión que aún no se envió es más nuevo que lo del servidor.
      if (local != null && local['pending'] == true) {
        unawaited(syncPending());
        return local;
      }
      final remote = d is Map<String, dynamic> ? d : null;
      cache.setProgress(novelId, remote);
      if (saved && remote != null && remote['chapter_id'] != null) {
        unawaited(
          store.setProgress(
            novelId,
            (remote['chapter_id'] as num).toInt(),
            (remote['position'] as num?)?.toDouble() ?? 0,
            pending: false,
            chapterNumber: (remote['chapter_number'] as num?)?.toInt(),
            updatedAt: remote['updated_at'] as String?,
          ),
        );
      }
      return remote;
    } on ApiException catch (e) {
      if (e.connection && saved) return local;
      if (e.connection && cached != null) return cached;
      rethrow;
    }
  }

  /// Si no hay conexión y la novela está en el teléfono, el progreso se guarda
  /// allí y se envía al servidor cuando vuelve la conexión.
  Future<void> saveProgress(int novelId, int chapterId, double position) async {
    final saved = store.hasNovel(novelId);
    if (saved && !online.value) {
      await store.setProgress(novelId, chapterId, position, pending: true);
      unawaited(probe());
      return;
    }
    try {
      await _request(
        'PUT',
        '/books/$novelId/progress',
        body: {'chapter_id': chapterId, 'position': position},
        timeout: saved ? _short : const Duration(seconds: 20),
      );
      if (saved) {
        await store.setProgress(novelId, chapterId, position, pending: false);
      }
    } on ApiException catch (e) {
      if (e.connection && saved) {
        await store.setProgress(novelId, chapterId, position, pending: true);
        return;
      }
      rethrow;
    }
  }

  /// Versión de portada por novela: al cambiarla, la URL cambia y Flutter no usa la imagen vieja.
  final Map<int, int> coverVersions = {};

  String coverUrl(int novelId) {
    final v = coverVersions[novelId];
    return '$baseUrl/books/$novelId/cover${v == null ? '' : '?v=$v'}';
  }

  // ---------------------------------------------------------------------
  // Rutas añadidas con la web: marcadores, estadísticas, estado, subidas.

  /// Devuelve null si el servidor aún no tiene la ruta (404).
  Future<dynamic> _optional(
    String path, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    try {
      return await _request('GET', path, timeout: timeout);
    } on ApiException catch (e) {
      if (e.status == 404 || e.status == 405) return null;
      rethrow;
    }
  }

  /// Sin conexión, las últimas vistas (Biblioteca y Perfil leen las mismas).
  Future<Map<String, dynamic>?> stats() async {
    final cached = cache.stats;
    if (!online.value && cached != null) {
      unawaited(probe());
      return cached;
    }
    try {
      final d = await _optional(
        '/stats',
        timeout: cached != null ? _short : const Duration(seconds: 20),
      );
      if (d is! Map<String, dynamic>) return null;
      cache.setStats(d);
      return d;
    } on ApiException catch (e) {
      if (e.connection && cached != null) return cached;
      rethrow;
    }
  }

  Future<Map<String, dynamic>?> systemStatus() async =>
      (await _optional('/system/status')) as Map<String, dynamic>?;

  /// Pide al servidor que cree una copia de seguridad ahora.
  Future<void> createBackup() async {
    await _request('POST', '/system/backups');
  }

  Future<List<Map<String, dynamic>>?> bookmarks() async {
    final d = await _optional('/bookmarks');
    return d == null ? null : _list(d);
  }

  Future<Map<String, dynamic>> addBookmark(
    int novelId,
    int chapterId, {
    String note = '',
  }) async => (await _request(
    'POST',
    '/bookmarks',
    body: {'novel_id': novelId, 'chapter_id': chapterId, 'note': note},
  )) as Map<String, dynamic>;

  Future<void> deleteBookmark(int id) async {
    await _request('DELETE', '/bookmarks/$id');
  }

  /// Búsqueda por significado + palabras exactas. [mode]: auto, semantic o text.
  Future<Map<String, dynamic>> searchAll(
    String q, {
    String mode = 'auto',
  }) async => (await _request(
    'GET',
    '/search/all',
    query: {'q': q, 'mode': mode, 'limit': '10'},
    timeout: const Duration(seconds: 45),
  )) as Map<String, dynamic>;

  /// Última versión publicada de la app en el servidor (null si no hay ninguna).
  Future<Map<String, dynamic>?> appLatest() async =>
      (await _optional('/app/latest')) as Map<String, dynamic>?;

  Future<List<Map<String, dynamic>>> devices() async =>
      _list(await _request('GET', '/devices'));

  Future<void> revokeDevice(int id) async {
    await _request('POST', '/devices/$id/revoke');
  }

  /// Envía bytes crudos (archivos, imágenes) con el token.
  Future<dynamic> _sendBytes(
    String method,
    String path,
    Uint8List bytes, {
    Map<String, String>? query,
    Map<String, String>? headers,
    Duration timeout = const Duration(minutes: 5),
  }) async {
    final root = baseUrl;
    if (root == null) throw ApiException('No hay servidor configurado');
    final uri = Uri.parse('$root$path').replace(queryParameters: query);
    final req = http.Request(method, uri)
      ..headers.addAll(authHeaders)
      ..headers['Content-Type'] = 'application/octet-stream'
      ..bodyBytes = bytes;
    if (headers != null) req.headers.addAll(headers);
    http.Response res;
    try {
      res = await http.Response.fromStream(await req.send().timeout(timeout));
    } on TimeoutException {
      throw ApiException(
        'El envío tardó demasiado. ¿Estás en la misma red o VPN que el servidor?',
        connection: true,
      );
    } on SocketException {
      throw ApiException(
        'No se pudo conectar. Comprueba la conexión con el servidor.',
        connection: true,
      );
    } on http.ClientException {
      throw ApiException(
        'No se pudo conectar. Comprueba la conexión con el servidor.',
        connection: true,
      );
    }
    if (res.statusCode == 401) {
      onUnauthorized?.call();
      throw ApiException(
        'Sesión no válida. Vuelve a emparejar el dispositivo.',
        status: 401,
      );
    }
    dynamic data;
    try {
      data = jsonDecode(utf8.decode(res.bodyBytes));
    } catch (_) {}
    if (res.statusCode >= 400) {
      final detail = data is Map ? data['detail'] : null;
      throw ApiException(
        detail is String ? detail : 'Error ${res.statusCode}',
        status: res.statusCode,
      );
    }
    return data;
  }

  /// Sube un EPUB, DOCX o TXT. El servidor lo convierte en novela con capítulos.
  Future<Map<String, dynamic>> upload(
    String filename,
    Uint8List bytes, {
    String title = '',
  }) async => (await _sendBytes(
    'POST',
    '/uploads',
    bytes,
    query: title.trim().isEmpty ? null : {'title': title.trim()},
    headers: {'X-Filename': Uri.encodeComponent(filename)},
  )) as Map<String, dynamic>;

  /// Borra la novela con sus capítulos, progreso, marcadores y archivos.
  Future<void> deleteNovel(int novelId) async {
    await _request('DELETE', '/books/$novelId');
    coverVersions.remove(novelId);
    _glossaries.remove(novelId);
    await store.deleteNovel(novelId);
  }

  void _bumpCover(int novelId, dynamic res) {
    final v = res is Map ? (res['cover_version'] as num?)?.toInt() : null;
    coverVersions[novelId] = v ?? DateTime.now().millisecondsSinceEpoch;
    if (store.hasNovel(novelId)) {
      unawaited(
        fetchCover(novelId)
            .then((b) async {
              if (b != null) await store.saveCover(novelId, b);
            })
            .catchError((_) {}),
      );
    }
  }

  /// Cambia la portada con una imagen del teléfono (JPG, PNG o WEBP).
  Future<void> uploadCover(int novelId, Uint8List bytes) async {
    _bumpCover(
      novelId,
      await _sendBytes(
        'PUT',
        '/books/$novelId/cover',
        bytes,
        timeout: const Duration(minutes: 2),
      ),
    );
  }

  /// El servidor descarga la imagen del enlace y la guarda como portada.
  Future<void> coverFromUrl(int novelId, String url) async {
    _bumpCover(
      novelId,
      await _request(
        'POST',
        '/books/$novelId/cover/from-url',
        body: {'url': url.trim()},
        timeout: const Duration(seconds: 40),
      ),
    );
  }

  /// Portadas candidatas (Google Books y Open Library) y enlace a Google Imágenes.
  Future<Map<String, dynamic>> coverSearch(int novelId, String q) async =>
      (await _request(
        'GET',
        '/books/$novelId/cover/search',
        query: {'q': q},
        timeout: const Duration(seconds: 30),
      )) as Map<String, dynamic>;

  // ---------------------------------------------------------------------
  // Explorador de archivos del servidor (solo lectura)

  /// Atajos [{name, path}]; null si el servidor aún no tiene el explorador.
  Future<List<Map<String, dynamic>>?> fileShortcuts() async {
    final d = await _optional('/files/shortcuts');
    return d == null ? null : _list(d);
  }

  /// {path, parent, entries: [{name, path, type, size, modified, link, readable}], truncated}.
  Future<Map<String, dynamic>> listFiles(String path) async =>
      (await _request('GET', '/files/list', query: {'path': path}))
          as Map<String, dynamic>;

  /// {path, size, modified, truncated, text}. Error 415 si no es texto.
  Future<Map<String, dynamic>> readFile(String path) async => (await _request(
    'GET',
    '/files/read',
    query: {'path': path},
    timeout: const Duration(seconds: 40),
  )) as Map<String, dynamic>;

  /// Dirección del archivo tal cual (se pide con [authHeaders]).
  String fileDownloadUrl(String path) =>
      Uri.parse('$baseUrl/files/download')
          .replace(queryParameters: {'path': path})
          .toString();

  /// {path, name, type, size, modified, mode, octal, owner, group, readable, link_from?};
  /// las carpetas traen además total_size, total_files y complete.
  Future<Map<String, dynamic>> fileStat(String path) async => (await _request(
    'GET',
    '/files/stat',
    query: {'path': path},
    timeout: const Duration(seconds: 40),
  )) as Map<String, dynamic>;

  /// Abre la descarga de un archivo o, con [zip], de varias rutas o carpetas en un .zip.
  /// Devuelve la respuesta sin leer: el cuerpo llega por partes en `stream`.
  Future<http.StreamedResponse> openFileDownload(
    List<String> paths, {
    required bool zip,
  }) async {
    final root = baseUrl;
    if (root == null) throw ApiException('No hay servidor configurado');
    final uri = Uri.parse('$root/files/${zip ? 'zip' : 'download'}')
        .replace(queryParameters: {'path': zip ? paths : paths.single});
    final req = http.Request('GET', uri)..headers.addAll(authHeaders);
    http.StreamedResponse res;
    try {
      // El servidor recorre las carpetas antes de empezar a enviar el .zip.
      res = await req.send().timeout(const Duration(seconds: 90));
    } on TimeoutException {
      throw ApiException(
        'El servidor no responde. ¿Estás en la misma red o VPN que el servidor?',
        connection: true,
      );
    } on SocketException {
      throw ApiException(
        'No se pudo conectar. Comprueba la conexión con el servidor.',
        connection: true,
      );
    } on http.ClientException {
      throw ApiException(
        'No se pudo conectar. Comprueba la conexión con el servidor.',
        connection: true,
      );
    }
    if (res.statusCode == 401) {
      onUnauthorized?.call();
      throw ApiException(
        'Sesión no válida. Vuelve a emparejar el dispositivo.',
        status: 401,
      );
    }
    if (res.statusCode >= 400) {
      dynamic data;
      try {
        data = jsonDecode(await res.stream.bytesToString());
      } catch (_) {}
      final detail = data is Map ? data['detail'] : null;
      throw ApiException(
        detail is String ? detail : 'Error ${res.statusCode}',
        status: res.statusCode,
      );
    }
    return res;
  }
}
