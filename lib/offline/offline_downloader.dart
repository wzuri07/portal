import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../api/api_client.dart';
import 'offline_store.dart';

/// Estado de una novela que se está guardando en el teléfono.
class OfflineJob {
  OfflineJob(this.novelId, this.total);
  final int novelId;
  final int total;
  int done = 0;
  int skipped = 0;
  bool running = true;
  bool stop = false;
  bool cancelledByUser = false;
  String? error;

  /// Se completa cuando la descarga ya no escribe nada más.
  final Completer<void> finished = Completer<void>();
}

/// Baja los capítulos de una novela al teléfono para leerlos sin conexión.
///
/// Tres peticiones a la vez como mucho, para no cargar el servidor. Los capítulos ya
/// guardados se saltan, así que una descarga interrumpida se puede continuar.
class OfflineDownloader extends ChangeNotifier {
  OfflineDownloader(this.api);
  final ApiClient api;
  final Map<int, OfflineJob> _jobs = {};

  OfflineStore get _store => api.store;

  OfflineJob? job(int novelId) => _jobs[novelId];
  bool isRunning(int novelId) => _jobs[novelId]?.running ?? false;

  /// Guarda los capítulos [ids] de la novela. [chapters] es su lista completa.
  /// Devuelve el resultado, o null si esa novela ya se estaba guardando.
  Future<OfflineJob?> save(
    Map<String, dynamic> book,
    List<Map<String, dynamic>> chapters,
    List<int> ids,
  ) async {
    final novelId = book['id'] as int;
    if (isRunning(novelId)) return null;

    final already = _store.savedChapters(novelId);
    final todo = Queue<int>.of(ids.where((id) => !already.contains(id)));
    final job = OfflineJob(novelId, todo.length);
    _jobs[novelId] = job;
    notifyListeners();

    try {
      if (!_store.ready) {
        throw ApiException(
          'No se pudo preparar la carpeta del teléfono. Reinicia la app.',
        );
      }
      await _store.saveNovel(book, chapters);
      final cover = await api.fetchCover(novelId);
      if (cover != null) await _store.saveCover(novelId, cover);
      try {
        await api.glossary(
          novelId,
        ); // deja en el teléfono la copia del glosario
      } catch (_) {
        // Sin glosario la lectura funciona igual.
      }

      Future<void> worker() async {
        while (!job.stop && todo.isNotEmpty) {
          final id = todo.removeFirst();
          try {
            final ch = await api.fetchChapter(id);
            if (job.stop) break;
            if (ch['text'] == null) {
              job.skipped++; // el servidor aún no lo tiene descargado
            } else {
              await _store.saveChapter(novelId, ch, persist: false);
            }
          } on ApiException catch (e) {
            if (e.connection || e.status == 401) {
              job.error ??= e.message;
              job.stop = true;
              break;
            }
            job.skipped++; // un capítulo con problemas no detiene el resto
          } catch (e) {
            job.error ??= 'No se pudo guardar: $e';
            job.stop = true;
            break;
          }
          job.done++;
          if (job.done % 25 == 0) await _store.flush(novelId);
          notifyListeners();
        }
      }

      await Future.wait([worker(), worker(), worker()]);
      await _store.flush(novelId);
    } on ApiException catch (e) {
      job.error ??= e.message;
    } catch (e) {
      job.error ??= 'No se pudo guardar: $e';
    } finally {
      job.running = false;
      // Si no llegó a guardarse ningún capítulo, la novela no queda en la lista.
      if (_store.hasNovel(novelId) && _store.savedChapters(novelId).isEmpty) {
        await _store.deleteNovel(novelId);
      }
      // Si terminó bien o la paró el usuario no queda nada que mostrar.
      if ((job.cancelledByUser || job.error == null) &&
          identical(_jobs[novelId], job)) {
        _jobs.remove(novelId);
      }
      if (!job.finished.isCompleted) job.finished.complete();
      notifyListeners();
    }
    return job;
  }

  /// Espera (poco) a que una descarga parada deje de escribir.
  Future<void> _settle(Iterable<OfflineJob> jobs) async {
    final waits = [
      for (final j in jobs)
        if (!j.finished.isCompleted) j.finished.future,
    ];
    if (waits.isEmpty) return;
    try {
      await Future.wait(waits).timeout(const Duration(seconds: 6));
    } catch (_) {
      // Una petición colgada no impide borrar; lo que llegue tarde se descarta.
    }
  }

  void cancel(int novelId) {
    final job = _jobs[novelId];
    if (job == null) return;
    job.stop = true;
    job.cancelledByUser = true;
    if (!job.running) _jobs.remove(novelId);
    notifyListeners();
  }

  /// Quita la novela del teléfono (parando antes su descarga si la hay).
  Future<void> remove(int novelId) async {
    final job = _jobs[novelId];
    cancel(novelId);
    if (job != null) await _settle([job]);
    await _store.deleteNovel(novelId);
    notifyListeners();
  }

  /// Quita todas las novelas guardadas. [wipe]: borra también el progreso que
  /// faltaba enviar al servidor (solo al desvincular el teléfono).
  Future<void> removeAll({bool wipe = false}) async {
    final jobs = _jobs.values.toList();
    for (final j in jobs) {
      cancel(j.novelId);
    }
    await _settle(jobs);
    await _store.clear(keepPending: !wipe);
    notifyListeners();
  }
}
