import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../api/api_client.dart';
import '../reader/glossary.dart';
import '../reader/reader_drawers.dart';
import '../reader/reader_native.dart';
import '../reader/reader_panel.dart';
import '../reader/reader_prefs.dart';
import '../reader/reader_translate_sheet.dart';
import '../state/app_state.dart';
import '../theme.dart';
import 'glossary_screen.dart';

class ReaderScreen extends StatefulWidget {
  const ReaderScreen({
    super.key,
    required this.novelId,
    required this.chapters,
    required this.index,
    this.initialPosition = 0,
    this.book,
  });
  final int novelId;
  final List<Map<String, dynamic>> chapters;
  final int index;
  final double initialPosition;

  /// Datos de la novela, si quien abre el lector ya los tiene.
  final Map<String, dynamic>? book;

  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends State<ReaderScreen>
    with WidgetsBindingObserver {
  static const _headerHeight = 40.0;
  static final _epoch = DateTime.fromMillisecondsSinceEpoch(0);

  final _scaffoldKey = GlobalKey<ScaffoldState>();
  late int _index = widget.index;
  late final AppState _state;
  late final ApiClient _api;
  final _scroll = ScrollController();
  Future<Map<String, dynamic>>? _future;
  Timer? _saveTimer;
  bool _restorePending = true;
  bool _ready = false;

  double _pendingPos = 0;
  Map<int, int>?
  _marks; // chapter_id -> bookmark id (null si el servidor no tiene marcadores)
  bool _marking = false;
  Map<String, dynamic>? _book;

  // Glosario de reemplazos de la novela.
  Glossary _glossary = Glossary.empty;
  bool _glossaryReady = false; // false si el servidor aún no lo tiene
  String _selected = ''; // texto seleccionado en el capítulo
  String? _fixSource;
  String _fixResult = '';

  // Párrafos del capítulo que se muestra (se calculan una vez por texto).
  String? _paraSource;
  List<String> _paras = const [];
  List<int> _paraEnds =
      const []; // letras acumuladas hasta el final de cada párrafo
  int _chars = 0;
  int _words = 0;

  // Panel y gestos.
  bool _panel = false;
  final ValueNotifier<double> _progress = ValueNotifier(0);
  Offset? _downAt;
  DateTime? _downTime;
  bool _downOnSelection = false;
  bool _downWhileScrolling = false;
  bool _tapBlocked = false; // el toque cayó en un botón dentro del texto
  double _overscroll = 0;
  bool _switching = false;

  // Pantalla encendida, brillo y teclas de volumen.
  bool _awake = false;
  Timer? _awakeTimer;
  DateTime _lastTouch = _epoch;
  bool _keysOn = false;
  int _suspended = 0; // paneles, pantallas o diálogos abiertos encima del texto
  // La barra de estado está escondida, así que la hora se muestra arriba.
  final ValueNotifier<String> _clock = ValueNotifier('');
  Timer? _clockTimer;
  bool _left = false; // ya se devolvió la pantalla al salir
  double _topInset =
      0; // mayor margen superior visto (barra de estado o cámara)

  // Traducción del capítulo (la hace el servidor con NVIDIA).
  Map<String, dynamic>? _tr; // última respuesta del servidor para este capítulo
  String? _trError;
  Timer? _trTimer;

  // Lectura en voz alta.
  DateTime _userScrolledAt = _epoch;
  bool _speaking = false;
  bool _paused = false;
  bool _ttsContinue =
      false; // seguir leyendo cuando cargue el capítulo siguiente
  int _ttsIndex = 0;
  int _ttsSeq = 0;

  ReaderPrefs get _prefs => _state.reader;
  int get _chapterId => widget.chapters[_index]['id'] as int;

  @override
  void initState() {
    super.initState();
    _state = context.read<AppState>();
    _api = _state.api;
    _book = widget.book;
    _pendingPos = widget.initialPosition;
    _future = _fetch();
    _scroll.addListener(_onScroll);
    WidgetsBinding.instance.addObserver(this);
    _api.glossaryRevision.addListener(_glossaryChanged);
    _state.addListener(_prefsChanged);
    _state.offline.addListener(_offlineChanged);
    ReaderNative.claim(this);
    ReaderNative.onTts(this, _onTtsEvent);
    // El lector ocupa toda la pantalla mientras está abierto; así el texto no
    // se mueve al abrir o cerrar el panel.
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    final known = _api.cachedGlossary(widget.novelId);
    if (known != null) {
      _glossary = known;
      _glossaryReady = true;
    }
    _loadMarks();
    _loadGlossary();
    _loadBook();
    _loadTranslation();
    _applyAwake();
    _applyKeys();
    ReaderNative.brightness(this, _prefs.brightness);
    _tick();
    _clockTimer = Timer.periodic(const Duration(seconds: 20), (_) => _tick());
  }

  void _tick() {
    final now = DateTime.now();
    _clock.value =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
  }

  @override
  void dispose() {
    _api.glossaryRevision.removeListener(_glossaryChanged);
    _state.removeListener(_prefsChanged);
    _state.offline.removeListener(_offlineChanged);
    WidgetsBinding.instance.removeObserver(this);
    _saveTimer?.cancel();
    _awakeTimer?.cancel();
    _trTimer?.cancel();
    _clockTimer?.cancel();
    _saveNow();
    _leave();
    _scroll.dispose();
    _progress.dispose();
    _clock.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) _saveNow();
    if (state == AppLifecycleState.resumed && !_left) {
      _lastTouch = _epoch;
      _touched();
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
  }

  // ------------------------------------------------- pantalla y teclas

  /// Al cerrar el lector: la pantalla, el brillo, la voz, las teclas de
  /// volumen y las barras del sistema vuelven a lo normal.
  void _leave() {
    if (_left) return;
    _left = true;
    _awakeTimer?.cancel();
    if (!ReaderNative.owns(this)) return; // ya hay otro lector abierto
    ReaderNative.stopSpeaking(this);
    ReaderNative.onTts(this, null);
    ReaderNative.keepScreenOn(this, false);
    ReaderNative.brightness(this, null);
    ReaderNative.volumeKeys(this, null);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }

  void _prefsChanged() {
    if (!mounted || _left) return;
    _applyAwake();
    _applyKeys();
    ReaderNative.brightness(this, _prefs.brightness);
  }

  void _offlineChanged() {
    if (mounted && _panel) setState(() {});
  }

  /// Mantiene la pantalla encendida mientras se lee; tras 10 minutos sin
  /// tocarla vuelve a apagarse sola.
  void _applyAwake() {
    final want = _prefs.keepAwake || _speaking;
    if (want != _awake) {
      _awake = want;
      ReaderNative.keepScreenOn(this, want);
    }
    _awakeTimer?.cancel();
    if (want) {
      _awakeTimer = Timer(const Duration(minutes: 10), () {
        _awake = false;
        ReaderNative.keepScreenOn(this, false);
      });
    }
  }

  /// El lector se está usando: se reinicia la cuenta de la pantalla encendida.
  void _touched() {
    if (_left) return;
    final now = DateTime.now();
    if (now.difference(_lastTouch) < const Duration(seconds: 30)) return;
    _lastTouch = now;
    _applyAwake();
  }

  void _applyKeys() {
    final want = _prefs.volumeKeys && _suspended == 0;
    if (want == _keysOn) return;
    _keysOn = want;
    ReaderNative.volumeKeys(this, want ? _onVolumeKey : null);
  }

  void _onVolumeKey(bool down) {
    if (!mounted) return;
    _touched();
    _page(down ? 1 : -1);
  }

  /// Mientras hay otra pantalla o diálogo encima, las teclas de volumen
  /// vuelven a cambiar el volumen.
  Future<T?> _over<T>(Future<T?> Function() open) async {
    _suspended++;
    _applyKeys();
    try {
      return await open();
    } finally {
      _suspended--;
      if (mounted) _applyKeys();
    }
  }

  void _setPanel(bool open) {
    if (_panel == open || _left) return;
    _suspended += open ? 1 : -1;
    if (_suspended < 0) _suspended = 0;
    setState(() => _panel = open);
    _applyKeys();
  }

  void _drawerChanged(bool open) {
    _suspended += open ? 1 : -1;
    if (_suspended < 0) _suspended = 0;
    _applyKeys();
  }

  // --------------------------------------------------------------- novela

  Future<void> _loadBook() async {
    if (_book != null) return;
    try {
      final found = await _api.book(widget.novelId);
      if (mounted && found != null) setState(() => _book = found);
    } catch (_) {
      // Sin los datos de la novela el panel "Sobre la novela" muestra lo mínimo.
    }
  }

  Future<void> _saveOffline() async {
    final messenger = ScaffoldMessenger.of(context);
    final job = _state.offline.job(widget.novelId);
    if (job != null && job.running) {
      _state.offline.cancel(widget.novelId);
      return;
    }
    await _loadBook();
    if (!mounted) return;
    final book = _book;
    if (book == null) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('No se pudieron leer los datos de la novela'),
        ),
      );
      return;
    }
    final all = [
      for (final c in widget.chapters)
        if (c['status'] == 'downloaded') c['id'] as int,
    ];
    final from = [
      for (final c in widget.chapters.skip(_index))
        if (c['status'] == 'downloaded') c['id'] as int,
    ];
    final saved = _api.store.savedChapters(widget.novelId).length;
    final ids = await _over(
      () => showModalBottomSheet<List<int>>(
        context: context,
        showDragHandle: true,
        builder: (ctx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                child: Text(
                  saved > 0
                      ? 'Hay $saved capítulos de esta novela en el teléfono. Los que ya están no se vuelven a bajar.'
                      : 'Los capítulos se guardan en este teléfono para leerlos sin conexión.',
                  style: const TextStyle(color: kMuted, fontSize: 13),
                ),
              ),
              ListTile(
                leading: Icon(LucideIcons.play),
                title: const Text('Desde este capítulo'),
                subtitle: Text('${from.length} capítulos'),
                onTap: () => Navigator.pop(ctx, from),
              ),
              ListTile(
                leading: const Icon(LucideIcons.library),
                title: const Text('Toda la novela'),
                subtitle: Text('${all.length} capítulos'),
                onTap: () => Navigator.pop(ctx, all),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
    if (ids == null || ids.isEmpty || !mounted) return;
    unawaited(
      _state.offline.save(book, widget.chapters, ids).then((done) {
        if (done == null || done.total == 0 || done.cancelledByUser) return;
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              done.error ??
                  '${done.done - done.skipped} capítulos guardados en el teléfono',
            ),
          ),
        );
      }),
    );
    setState(() {});
  }

  // ------------------------------------------------------------ glosario

  Future<void> _loadGlossary() async {
    try {
      // Primero el último conocido (para no mostrar el texto sin corregir), luego el del servidor.
      if (!_glossaryReady) {
        final local = await _api.knownGlossary(widget.novelId);
        if (mounted && local != null && !_glossaryReady) {
          setState(() {
            _glossary = local;
            _glossaryReady = true;
            _fixSource = null;
          });
        }
      }
      final g = await _api.glossary(widget.novelId);
      if (!mounted || g == null) return;
      // Sin cambios en las reglas no hace falta volver a preparar el texto.
      if (_glossaryReady && g.signature == _glossary.signature) return;
      setState(() {
        _glossary = g;
        _glossaryReady = true;
        _fixSource = null;
      });
    } catch (_) {
      // Sin glosario el capítulo se muestra tal cual.
    }
  }

  void _glossaryChanged() {
    final g = _api.cachedGlossary(widget.novelId);
    if (!mounted || g == null) return;
    setState(() {
      _glossary = g;
      _glossaryReady = true;
      _fixSource = null;
    });
  }

  /// Texto del capítulo con los reemplazos; se calcula una vez por capítulo.
  String _fix(String text) {
    if (_glossary.isEmpty) return text;
    if (!identical(text, _fixSource)) {
      _fixSource = text;
      _fixResult = _glossary.apply(text);
    }
    return _fixResult;
  }

  void _openGlossary() {
    _setPanel(false);
    _over(
      () => Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => GlossaryScreen(novelId: widget.novelId),
        ),
      ),
    );
  }

  /// Menú al seleccionar texto: lo de siempre más "Reemplazar…".
  Widget _selectionMenu(BuildContext context, SelectableRegionState region) {
    final picked = _selected.trim().replaceAll(RegExp(r'\s+'), ' ');
    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: region.contextMenuAnchors,
      buttonItems: [
        if (_glossaryReady && picked.isNotEmpty && picked.length <= 120)
          ContextMenuButtonItem(
            label: 'Reemplazar…',
            onPressed: () {
              ContextMenuController.removeAny();
              _over(
                () => showGlossaryRuleDialog(
                  this.context,
                  novelId: widget.novelId,
                  source: picked,
                ),
              );
            },
          ),
        ...region.contextMenuButtonItems,
      ],
    );
  }

  // ---------------------------------------------------------- marcadores

  Future<void> _loadMarks() async {
    try {
      final list = await _api.bookmarks();
      if (!mounted || list == null) return;
      setState(
        () => _marks = {
          for (final b in list)
            if (b['novel_id'] == widget.novelId)
              b['chapter_id'] as int: b['id'] as int,
        },
      );
    } catch (_) {
      // Sin marcadores: el botón queda apagado.
    }
  }

  Future<void> _toggleMark() async {
    final marks = _marks;
    if (marks == null || _marking) return;
    final chapterId = _chapterId;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _marking = true);
    try {
      final existing = marks[chapterId];
      if (existing != null) {
        await _api.deleteBookmark(existing);
        marks.remove(chapterId);
        messenger.showSnackBar(
          const SnackBar(content: Text('Marcador quitado')),
        );
      } else {
        final b = await _api.addBookmark(widget.novelId, chapterId);
        marks[chapterId] = b['id'] as int;
        messenger.showSnackBar(
          const SnackBar(content: Text('Capítulo guardado en Marcadores')),
        );
      }
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => _marking = false);
    }
  }

  // ---------------------------------------------------------- traducción

  String get _langName =>
      (_tr?['language'] as String?) ??
      kTranslateNames[_prefs.translateLang] ??
      _prefs.translateLang;

  /// Texto traducido de este capítulo, si se está mostrando la traducción y ya existe.
  String? get _translated {
    if (!_prefs.translateOn) return null;
    final tr = _tr;
    if (tr == null ||
        tr['status'] != 'done' ||
        tr['lang'] != _prefs.translateLang) {
      return null;
    }
    return tr['text'] as String?;
  }

  /// Consulta la traducción del capítulo. Con [request] la pide si no existe;
  /// sin él solo mira si ya está hecha (traducir es siempre a petición).
  Future<void> _loadTranslation({bool request = false}) async {
    _trTimer?.cancel();
    if (!_prefs.translateOn) return;
    final chapterId = _chapterId;
    final lang = _prefs.translateLang;
    try {
      var r = await _api.translation(chapterId, lang);
      if (request && (r['status'] == 'none' || r['status'] == 'error')) {
        r = await _api.requestTranslation(chapterId, lang);
      }
      if (!mounted || chapterId != _chapterId || lang != _prefs.translateLang) {
        return;
      }
      final arrived = r['status'] == 'done' && _translated == null;
      setState(() {
        _tr = r;
        _trError = null;
      });
      if (arrived && _speaking && !_paused) {
        // El texto cambió por la traducción: la voz sigue, ahora en ese idioma.
        _ttsSeq++;
        ReaderNative.stopSpeaking(this);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _speaking) _speak(0);
        });
      }
      if (r['status'] == 'running') {
        _trTimer?.cancel();
        _trTimer = Timer(const Duration(seconds: 4), _loadTranslation);
      }
    } on ApiException catch (e) {
      if (!mounted || chapterId != _chapterId) return;
      setState(() {
        _tr = null;
        _trError = e.message == 'Not Found' || e.status == 405
            ? 'El servidor aún no tiene la traducción: instala la actualización web-update.'
            : e.message;
      });
    }
  }

  Future<void> _openTranslate() async {
    _setPanel(false);
    final pick = await _over(
      () => showTranslateSheet(
        context,
        api: _api,
        selected: _prefs.translateLang,
        showingTranslation: _prefs.translateOn,
      ),
    );
    if (pick == null || !mounted) return;
    _stopSpeaking();
    _trTimer?.cancel();
    if (pick.isEmpty) {
      _state.updateReader((p) => p.translateOn = false);
      setState(() {
        _tr = null;
        _trError = null;
      });
      return;
    }
    _state.updateReader((p) {
      p.translateLang = pick;
      p.translateOn = true;
    });
    setState(() {
      _tr = null;
      _trError = null;
    });
    _loadTranslation(request: true);
  }

  /// Aviso bajo el título mientras la traducción está activa.
  Widget _translationBar(ReaderTheme t) {
    final small = TextStyle(fontSize: 13, color: t.muted);
    final status = _tr?['status'];
    final Widget child;
    if (_trError != null) {
      child = Row(
        children: [
          Expanded(child: Text(_trError!, style: small)),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: t.accent),
            onPressed: () => _loadTranslation(),
            child: const Text('Reintentar'),
          ),
        ],
      );
    } else if (status == 'done') {
      child = Row(
        children: [
          Icon(LucideIcons.languages, size: 16, color: t.muted),
          const SizedBox(width: 8),
          Expanded(child: Text('Traducido a $_langName', style: small)),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: t.accent),
            onPressed: () {
              _stopSpeaking();
              _state.updateReader((p) => p.translateOn = false);
            },
            child: const Text('Ver el original'),
          ),
        ],
      );
    } else if (status == 'running') {
      final done = (_tr?['done'] as num?)?.toInt() ?? 0;
      final total = (_tr?['total'] as num?)?.toInt() ?? 0;
      child = Row(
        children: [
          SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2, color: t.accent),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Traduciendo a $_langName…${total > 0 ? ' parte ${math.min(done + 1, total)} de $total' : ''}',
              style: small,
            ),
          ),
        ],
      );
    } else if (status == 'error') {
      child = Row(
        children: [
          Expanded(
            child: Text(
              'No se pudo traducir: ${_tr?['error'] ?? 'error desconocido'}',
              style: small,
            ),
          ),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: t.accent),
            onPressed: () => _loadTranslation(request: true),
            child: const Text('Reintentar'),
          ),
        ],
      );
    } else if (status == 'none') {
      child = Align(
        alignment: Alignment.centerLeft,
        child: OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            foregroundColor: t.fg,
            side: BorderSide(color: t.muted.withValues(alpha: 0.6)),
          ),
          onPressed: () => _loadTranslation(request: true),
          icon: const Icon(LucideIcons.languages, size: 18),
          label: Text('Traducir este capítulo a $_langName'),
        ),
      );
    } else {
      child = Text('Consultando la traducción…', style: small);
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: _button(child),
    );
  }

  // ----------------------------------------------------------- voz alta

  /// Idioma del texto que se está mostrando. Las novelas descargadas están en
  /// inglés; una subida a mano puede estar en español.
  String get _ttsLang {
    if (_translated != null) return _prefs.translateLang;
    final sample = ' ${_paras.take(6).join(' ').toLowerCase()} ';
    int count(List<String> words) =>
        words.fold(0, (n, w) => n + ' $w '.allMatches(sample).length);
    final es = count(const [
      'el',
      'la',
      'de',
      'que',
      'los',
      'una',
      'en',
      'con',
    ]);
    final en = count(const [
      'the',
      'and',
      'of',
      'to',
      'was',
      'he',
      'in',
      'with',
    ]);
    return es > en ? 'es' : 'en';
  }

  void _toggleSpeak() {
    _setPanel(false);
    if (_speaking) {
      _stopSpeaking();
    } else {
      _startSpeaking();
    }
  }

  void _startSpeaking() {
    if (!_ready || _paras.isEmpty) return;
    // Empieza por el párrafo que está en pantalla.
    var i = 0;
    final target = _currentPosition() * _chars;
    while (i < _paras.length - 1 && _paraEnds[i] < target) {
      i++;
    }
    setState(() {
      _speaking = true;
      _paused = false;
    });
    _speak(i);
  }

  void _speak(int i) {
    if (!_speaking || _left || i < 0 || i >= _paras.length) return;
    final seq = ++_ttsSeq;
    setState(() {
      _ttsIndex = i;
      _paused = false;
    });
    _lastTouch = _epoch;
    _touched();
    final p = _paras[i];
    ReaderNative.speak(
      this,
      '$seq',
      p.length > 3500 ? p.substring(0, 3500) : p,
      _ttsLang,
      _prefs.ttsRate,
    ).catchError((_) {
      if (seq == _ttsSeq) _ttsFailed('No se pudo usar la voz del teléfono');
    });
    _scrollToParagraph(i);
  }

  void _onTtsEvent(String id, String type, String? message) {
    if (!mounted || !_speaking || id != '$_ttsSeq') return;
    if (type == 'error') {
      _ttsFailed(message ?? 'La voz del teléfono dio un error');
      return;
    }
    if (_paused) return;
    if (_ttsIndex + 1 < _paras.length) {
      _speak(_ttsIndex + 1);
    } else if (_prefs.autoNext && _canGo(_index + 1)) {
      _go(_index + 1); // sigue leyendo en el capítulo siguiente
    } else {
      _stopSpeaking();
    }
  }

  void _ttsFailed(String message) {
    _stopSpeaking();
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  void _pauseSpeaking() {
    _ttsSeq++;
    ReaderNative.stopSpeaking(this);
    setState(() => _paused = true);
  }

  void _stopSpeaking() {
    if (!_speaking) return;
    _ttsSeq++;
    _ttsContinue = false;
    ReaderNative.stopSpeaking(this);
    if (mounted) {
      setState(() {
        _speaking = false;
        _paused = false;
      });
    } else {
      _speaking = false;
    }
    _applyAwake();
  }

  void _scrollToParagraph(int i) {
    if (!_scroll.hasClients || _chars == 0) return;
    // Si se está moviendo la página a mano, la voz no la devuelve a su sitio.
    if (DateTime.now().difference(_userScrolledAt) <
        const Duration(seconds: 12)) {
      return;
    }
    final p = _scroll.position;
    final start = i == 0 ? 0 : _paraEnds[i - 1];
    final target =
        (start / _chars * p.maxScrollExtent - p.viewportDimension * 0.2).clamp(
          0.0,
          p.maxScrollExtent,
        );
    _scroll.animateTo(
      target,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
    );
  }

  /// Controles de la voz, flotando sobre el texto mientras se lee.
  Widget _speechBar() {
    final rate = _prefs.ttsRate;
    return Material(
      color: kSurface,
      elevation: 8,
      shape: const StadiumBorder(side: BorderSide(color: kLine)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              icon: const Icon(LucideIcons.skipBack),
              tooltip: 'Párrafo anterior',
              onPressed: _ttsIndex > 0 ? () => _speak(_ttsIndex - 1) : null,
            ),
            IconButton(
              icon: Icon(_paused ? LucideIcons.play : LucideIcons.pause),
              tooltip: _paused ? 'Seguir leyendo' : 'Pausar',
              onPressed: _paused ? () => _speak(_ttsIndex) : _pauseSpeaking,
            ),
            IconButton(
              icon: const Icon(LucideIcons.skipForward),
              tooltip: 'Párrafo siguiente',
              onPressed: _ttsIndex + 1 < _paras.length
                  ? () => _speak(_ttsIndex + 1)
                  : null,
            ),
            TextButton(
              onPressed: () {
                const steps = [0.8, 1.0, 1.2, 1.5, 1.8];
                final next = steps.firstWhere(
                  (v) => v > rate + 0.01,
                  orElse: () => steps.first,
                );
                _state.updateReader((p) => p.ttsRate = next);
              },
              child: Text('${rate.toStringAsFixed(1)}×'),
            ),
            IconButton(
              icon: const Icon(LucideIcons.x),
              tooltip: 'Parar la voz',
              onPressed: _stopSpeaking,
            ),
          ],
        ),
      ),
    );
  }

  // ------------------------------------------------ capítulo y progreso

  Future<Map<String, dynamic>> _fetch() => _api.chapter(_chapterId);

  double _currentPosition() {
    if (!_scroll.hasClients) return 0;
    final max = _scroll.position.maxScrollExtent;
    if (max <= 0) return 0;
    return (_scroll.offset / max).clamp(0.0, 1.0);
  }

  void _onScroll() {
    if (!_ready) return;
    _progress.value = _currentPosition();
    _touched();
    _scheduleSave();
  }

  void _scheduleSave() {
    if (!_ready) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 2), _saveNow);
  }

  void _saveNow() {
    if (!_ready) return;
    final pos = _currentPosition();
    _api.saveProgress(widget.novelId, _chapterId, pos).catchError((_) {});
  }

  void _restore() {
    if (!mounted) return;
    if (_scroll.hasClients) {
      final max = _scroll.position.maxScrollExtent;
      _scroll.jumpTo((_pendingPos * max).clamp(0.0, max));
    }
    _pendingPos = 0;
    _ready = true;
    _switching = false;
    _overscroll = 0;
    _progress.value = _currentPosition();
    setState(() {}); // el panel ya puede mostrar los datos de este capítulo
    _scheduleSave();
    if (_ttsContinue) {
      _ttsContinue = false;
      if (_speaking) _speak(0);
    }
  }

  bool _canGo(int i) =>
      i >= 0 &&
      i < widget.chapters.length &&
      widget.chapters[i]['status'] == 'downloaded';

  /// Abre el capítulo [i]. Con [atEnd] lo abre por el final (al retroceder).
  void _go(int i, {bool atEnd = false}) {
    if (!_canGo(i)) return;
    _saveTimer?.cancel();
    _trTimer?.cancel();
    _saveNow();
    _selected = ''; // la selección se pierde con el capítulo anterior
    if (_speaking) {
      // La voz sigue en el capítulo nuevo, desde el principio.
      _ttsSeq++;
      _ttsContinue = !_paused; // en pausa se queda en pausa
      ReaderNative.stopSpeaking(this);
    }
    setState(() {
      _index = i;
      _ready = false;
      _restorePending = true;
      _pendingPos = atEnd && !_speaking ? 1.0 : 0.0;
      _tr = null;
      _trError = null;
      _ttsIndex = 0;
      _future = _fetch();
    });
    _progress.value = atEnd && !_speaking ? 1.0 : 0.0;
    _loadGlossary(); // por si se cambió una regla desde la web
    _loadTranslation();
  }

  /// Avanza ([dir] = 1) o retrocede (-1) casi una pantalla; en los extremos
  /// cambia de capítulo.
  void _page(int dir) {
    if (!_ready || !_scroll.hasClients) return;
    final p = _scroll.position;
    if (dir > 0 && p.pixels >= p.maxScrollExtent - 2) {
      _go(_index + 1);
      return;
    }
    if (dir < 0 && p.pixels <= 2) {
      _go(_index - 1, atEnd: true);
      return;
    }
    final target = (p.pixels + dir * p.viewportDimension * 0.86).clamp(
      0.0,
      p.maxScrollExtent,
    );
    _scroll.animateTo(
      target,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
    );
  }

  List<String> _parasFor(String text) {
    if (!identical(text, _paraSource)) {
      _paraSource = text;
      final parts = text
          .split(RegExp(r'\n\s*\n'))
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      if (parts.isNotEmpty && parts.first.startsWith('# ')) parts.removeAt(0);
      var sum = 0;
      _paraEnds = [for (final p in parts) sum += p.length];
      _chars = sum;
      _paras = parts;
      _words = RegExp(r'\S+').allMatches(text).length;
    }
    return _paras;
  }

  // -------------------------------------------------------------- gestos

  void _pointerDown(PointerDownEvent e) {
    _downAt = e.position;
    _downTime = DateTime.now();
    _downOnSelection = _selected.trim().isNotEmpty;
    _downWhileScrolling =
        _scroll.hasClients && _scroll.position.isScrollingNotifier.value;
    _touched();
  }

  void _pointerUp(PointerUpEvent e) {
    final at = _downAt;
    final since = _downTime;
    final blocked = _tapBlocked;
    _downAt = null;
    _tapBlocked = false;
    if (at == null || since == null || blocked) return;
    // Solo cuenta un toque corto y quieto, sin texto seleccionado ni página en movimiento.
    if (_downOnSelection || _downWhileScrolling) return;
    if ((e.position - at).distance > 12) return;
    if (DateTime.now().difference(since) > const Duration(milliseconds: 220)) {
      return;
    }
    _tap(e.position);
  }

  void _tap(Offset at) {
    final x = at.dx / MediaQuery.sizeOf(context).width;
    if (!_ready) {
      _setPanel(true); // cargando o con error: cualquier toque abre el panel
    } else if (_prefs.tapZones && x < 0.28) {
      _page(-1);
    } else if (_prefs.tapZones && x > 0.72) {
      _page(1);
    } else {
      _setPanel(true);
    }
  }

  bool _onScrollNotification(ScrollNotification n) {
    if (n is UserScrollNotification) {
      if (n.direction != ScrollDirection.idle) _userScrolledAt = DateTime.now();
    } else if (n is OverscrollNotification) {
      if (!_prefs.autoNext || n.dragDetails == null || _switching) return false;
      _overscroll += n.overscroll;
      if (_overscroll > 90 && _canGo(_index + 1)) {
        _switching = true;
        _go(_index + 1);
      } else if (_overscroll < -140 && _canGo(_index - 1)) {
        _switching = true;
        _go(_index - 1, atEnd: true);
      }
    } else if (n is ScrollEndNotification) {
      _overscroll = 0;
    }
    return false;
  }

  /// Un botón dentro del texto: su toque no cuenta como "pasar página".
  Widget _button(Widget child) => Listener(
    onPointerDown: (_) => _tapBlocked = true,
    child: SelectionContainer.disabled(child: child),
  );

  // ------------------------------------------------------------ pantalla

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final prefs = s.reader;
    final t = prefs.colors;
    final ch = widget.chapters[_index];
    // El margen superior no se encoge al esconderse la barra de estado.
    _topInset = math.max(_topInset, MediaQuery.viewPaddingOf(context).top);
    final job = s.offline.job(widget.novelId);
    final saved = _api.store.savedChapters(widget.novelId);

    return PopScope(
      canPop: !_panel,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _setPanel(false);
      },
      child: Scaffold(
        key: _scaffoldKey,
        backgroundColor: t.bg,
        drawerEnableOpenDragGesture: false,
        endDrawerEnableOpenDragGesture: false,
        onDrawerChanged: _drawerChanged,
        onEndDrawerChanged: _drawerChanged,
        drawer: ReaderContentsDrawer(
          chapters: widget.chapters,
          current: _index,
          marks: _marks?.keys.toSet() ?? const {},
          onOpen: (i) {
            if (i != _index) _go(i);
          },
        ),
        endDrawer: ReaderAboutDrawer(
          novelId: widget.novelId,
          book: _book,
          chapterCount: widget.chapters.length,
          savedOffline: saved.length,
        ),
        body: AnnotatedRegion<SystemUiOverlayStyle>(
          value: t.light
              ? SystemUiOverlayStyle.dark
              : SystemUiOverlayStyle.light,
          child: Stack(
            children: [
              Positioned.fill(
                child: Padding(
                  padding: EdgeInsets.only(top: _topInset),
                  child: Column(
                    children: [
                      _header(t, ch),
                      Expanded(child: _content(prefs, t)),
                    ],
                  ),
                ),
              ),
              if (_speaking)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 18 + MediaQuery.viewPaddingOf(context).bottom,
                  child: Center(child: _speechBar()),
                ),
              if (_panel)
                Positioned.fill(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _setPanel(false),
                    child: const ColoredBox(color: Color(0x66000000)),
                  ),
                ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: IgnorePointer(
                  ignoring: !_panel,
                  child: AnimatedSlide(
                    offset: _panel ? Offset.zero : const Offset(0, 1.05),
                    duration: const Duration(milliseconds: 200),
                    curve: Curves.easeOut,
                    child: ReaderPanel(
                      chapters: widget.chapters,
                      index: _index,
                      progress: _progress,
                      words: _words,
                      canGo: _canGo,
                      onGo: _go,
                      onContents: () {
                        _setPanel(false);
                        _scaffoldKey.currentState?.openDrawer();
                      },
                      onAbout: () {
                        _setPanel(false);
                        _scaffoldKey.currentState?.openEndDrawer();
                      },
                      onSpeak: _toggleSpeak,
                      onTranslate: _openTranslate,
                      onOffline: _saveOffline,
                      onGlossary: _glossaryReady ? _openGlossary : null,
                      onBookmark: _marks == null || _marking
                          ? null
                          : _toggleMark,
                      speaking: _speaking,
                      translating: prefs.translateOn,
                      offlineLabel: job != null && job.running
                          ? '${job.done} de ${job.total}'
                          : null,
                      offlineSaved: saved.isNotEmpty,
                      marked: _marks?.containsKey(ch['id']) ?? false,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Línea fina de arriba, siempre visible: volver, título y avance del capítulo.
  Widget _header(ReaderTheme t, Map<String, dynamic> ch) {
    final title = (ch['title'] as String?) ?? '';
    return SizedBox(
      height: _headerHeight,
      child: Row(
        children: [
          const SizedBox(width: 4),
          IconButton(
            icon: const Icon(LucideIcons.chevronLeft),
            iconSize: 22,
            visualDensity: VisualDensity.compact,
            color: t.muted,
            tooltip: 'Volver',
            onPressed: () => Navigator.maybePop(context),
          ),
          Expanded(
            child: Text(
              '${ch['number']}${title.isEmpty ? '' : ' · ${_glossary.apply(title)}'}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12.5, color: t.muted),
            ),
          ),
          ValueListenableBuilder<String>(
            valueListenable: _clock,
            builder: (_, time, _) => Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(time, style: TextStyle(fontSize: 12, color: t.muted)),
            ),
          ),
          ValueListenableBuilder<bool>(
            valueListenable: _api.online,
            builder: (_, online, _) => online
                ? const SizedBox.shrink()
                : const Padding(
                    padding: EdgeInsets.only(right: 6),
                    child: Tooltip(
                      message: 'Sin conexión: leyendo la copia del teléfono',
                      child: Icon(LucideIcons.cloudOff, size: 16, color: kWarn),
                    ),
                  ),
          ),
          InkWell(
            customBorder: const CircleBorder(),
            onTap: () => _setPanel(true),
            child: Padding(
              padding: const EdgeInsets.all(7),
              child: ValueListenableBuilder<double>(
                valueListenable: _progress,
                builder: (_, value, _) => Semantics(
                  label:
                      'Avance del capítulo: ${(value * 100).round()} por ciento. Abrir el panel',
                  button: true,
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                      value: value,
                      strokeWidth: 3,
                      color: t.accent,
                      backgroundColor: t.muted.withValues(alpha: 0.28),
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
        ],
      ),
    );
  }

  Widget _content(ReaderPrefs prefs, ReaderTheme t) {
    // Los toques se escuchan también mientras carga o si el capítulo falla,
    // para poder abrir el panel.
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _pointerDown,
      onPointerUp: _pointerUp,
      onPointerCancel: (_) {
        _downAt = null;
        _tapBlocked = false;
      },
      child: _chapter(prefs, t),
    );
  }

  Widget _chapter(ReaderPrefs prefs, ReaderTheme t) {
    return FutureBuilder<Map<String, dynamic>>(
      future: _future,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return Center(child: CircularProgressIndicator(color: t.accent));
        }
        if (snap.hasError) {
          if (_speaking) {
            // El capítulo no cargó: la voz no puede seguir.
            WidgetsBinding.instance.addPostFrameCallback(
              (_) => _stopSpeaking(),
            );
          }
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                snap.error.toString(),
                textAlign: TextAlign.center,
                style: TextStyle(color: t.fg),
              ),
            ),
          );
        }
        final data = snap.data!;
        // Solo el texto original descargado (sin versiones limpias ni corregidas).
        final original = data['text'] as String?;
        final translated = _translated;
        final shown = translated ?? original;
        if (shown == null) {
          return Center(
            child: Text(
              'Este capítulo aún no está descargado.',
              style: TextStyle(color: t.fg),
            ),
          );
        }
        final paras = _parasFor(_fix(shown));
        if (_restorePending) {
          _restorePending = false;
          WidgetsBinding.instance.addPostFrameCallback((_) => _restore());
        }
        final base = TextStyle(
          fontSize: prefs.fontSize,
          height: prefs.lineHeight,
          fontFamily: prefs.fontFamily,
          color: t.fg,
        );
        final align = prefs.justify ? TextAlign.justify : TextAlign.start;
        final next = _canGo(_index + 1) ? widget.chapters[_index + 1] : null;
        final bottomInset = MediaQuery.viewPaddingOf(context).bottom;
        final title = translated != null
            ? ((_tr?['title'] as String?) ?? (data['title'] as String? ?? ''))
            : (data['title'] as String? ?? '');

        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: NotificationListener<ScrollNotification>(
              onNotification: _onScrollNotification,
              child: SelectionArea(
                onSelectionChanged: (content) =>
                    _selected = content?.plainText ?? '',
                contextMenuBuilder: _selectionMenu,
                child: ListView(
                  controller: _scroll,
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: EdgeInsets.fromLTRB(
                    prefs.margin,
                    8,
                    prefs.margin,
                    bottomInset + (_speaking ? 110 : 48),
                  ),
                  children: [
                    Padding(
                      padding: EdgeInsets.only(bottom: prefs.fontSize),
                      child: Text(
                        _glossary.apply(title),
                        style: base.copyWith(
                          fontSize: prefs.fontSize + 6,
                          fontWeight: FontWeight.w700,
                          color: t.title,
                        ),
                      ),
                    ),
                    if (prefs.translateOn) _translationBar(t),

                    for (var i = 0; i < paras.length; i++)
                      Container(
                        margin: EdgeInsets.only(
                          bottom: prefs.fontSize * prefs.paragraphSpacing,
                        ),
                        decoration: _speaking && i == _ttsIndex
                            ? BoxDecoration(
                                color: t.accent.withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(6),
                              )
                            : null,
                        child: Text(paras[i], style: base, textAlign: align),
                      ),
                    _ending(prefs, t, next),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Final del capítulo: aviso y botón para seguir con el siguiente.
  Widget _ending(ReaderPrefs prefs, ReaderTheme t, Map<String, dynamic>? next) {
    final small = TextStyle(fontSize: 13, color: t.muted);
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        children: [
          Divider(color: t.muted.withValues(alpha: 0.35)),
          const SizedBox(height: 12),
          if (next == null)
            Text(
              'No hay más capítulos descargados.',
              style: small,
              textAlign: TextAlign.center,
            )
          else ...[
            if (prefs.autoNext)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Text(
                  'Sigue deslizando para continuar',
                  style: small,
                  textAlign: TextAlign.center,
                ),
              ),
            _button(
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: t.fg,
                  side: BorderSide(color: t.muted.withValues(alpha: 0.6)),
                ),
                onPressed: () => _go(_index + 1),
                icon: const Icon(LucideIcons.arrowDown, size: 18),
                label: Text('Capítulo ${next['number']}'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
