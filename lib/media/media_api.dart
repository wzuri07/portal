import '../api/api_client.dart';

/// Rutas /media del servidor (Música y Videos).
///
/// El servidor entrega los archivos tal cual y responde a Range con 206:
/// los reproductores piden trozos, así se puede adelantar sin bajar todo.
class MediaApi {
  MediaApi(this.api);
  final ApiClient api;

  String? _ticket;
  DateTime? _ticketExpires;

  String url(String path) => '${api.baseUrl}$path';
  Map<String, String> get headers => api.authHeaders;

  String streamUrl(int id) => url('/media/item/$id/stream');
  String downloadUrl(int id) => url('/media/item/$id/download');
  String thumbUrl(int id) => url('/media/item/$id/thumb');
  String coverUrl(int id) => url('/media/item/$id/cover');
  String posterUrl(String seriesId) => url('/media/series/$seriesId/poster');
  String subUrl(int id, int n, String ext) => url('/media/item/$id/subs/$n.$ext');

  /// Ticket para las URL que no pueden llevar la cabecera Bearer
  /// (portada en la notificación, subtítulos externos). Válido 6 h.
  Future<String> ticket() async {
    final exp = _ticketExpires;
    if (_ticket != null &&
        exp != null &&
        exp.difference(DateTime.now()) > const Duration(minutes: 30)) {
      return _ticket!;
    }
    final d = await api.send('POST', '/media/ticket') as Map<String, dynamic>;
    _ticket = d['t'] as String;
    _ticketExpires = DateTime.fromMillisecondsSinceEpoch(
      (d['expires'] as num).toInt() * 1000,
    );
    return _ticket!;
  }

  String withTicket(String u, String t) => '$u?t=${Uri.encodeQueryComponent(t)}';

  Future<Map<String, dynamic>> videos() async =>
      (await api.send('GET', '/media/videos')) as Map<String, dynamic>;

  Future<Map<String, dynamic>> music() async =>
      (await api.send('GET', '/media/music')) as Map<String, dynamic>;

  Future<Map<String, dynamic>> item(int id) async =>
      (await api.send('GET', '/media/item/$id')) as Map<String, dynamic>;

  Future<void> saveProgress(int id, double position, double duration) async {
    await api.send(
      'PUT',
      '/media/item/$id/progress',
      body: {'position': position, 'duration': duration},
    );
  }

  /// Devuelve los bytes liberados en el servidor.
  Future<int> deleteItem(int id) async => _freed(
    await api.send('DELETE', '/media/item/$id'),
  );

  Future<int> deleteSeries(String seriesId, {int? season}) async => _freed(
    await api.send(
      'DELETE',
      '/media/series/$seriesId',
      query: season == null ? null : {'season': '$season'},
    ),
  );

  Future<int> deleteAlbum(String albumId) async =>
      _freed(await api.send('DELETE', '/media/album/$albumId'));

  /// Mueve un ítem: cambia su kind (movie/episode), serie y/o temporada.
  Future<Map<String, dynamic>> moveItem(
    int id, {
    String? kind,
    String? series,
    int? season,
    String? title,
  }) async => (await api.send(
    'PATCH',
    '/media/item/$id/move',
    body: {'kind': ?kind, 'series': ?series, 'season': ?season, 'title': ?title},
  )) as Map<String, dynamic>;

  static int _freed(dynamic d) =>
      d is Map ? ((d['freed_bytes'] as num?)?.toInt() ?? 0) : 0;
}
