// Explorador de archivos (paso 2): selección, orden, ocultos, detalles y descargas,
// contra un servidor falso (MockClient). Ejecutar: flutter test test/files_screen_test.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:portal/screens/file_downloads.dart';
import 'package:portal/screens/files_screen.dart';
import 'package:portal/state/app_state.dart';
import 'package:portal/theme.dart';

Map<String, dynamic> entry(String name, String type, {int? size, String modified = '2026-10-01T10:00:00+00:00'}) => {
      'name': name,
      'path': '/srv/$name',
      'type': type,
      'size': size,
      'modified': modified,
      'link': false,
      'readable': true,
    };

final listing = {
  'path': '/srv',
  'parent': '/',
  'truncated': false,
  'entries': [
    entry('novelas', 'dir'),
    entry('b-pequeño.txt', 'file', size: 10, modified: '2026-10-05T10:00:00+00:00'),
    entry('a-grande.log', 'file', size: 5000, modified: '2026-09-01T10:00:00+00:00'),
    entry('.oculto', 'file', size: 1),
  ],
};

/// Servidor falso: guarda las peticiones y responde según la ruta.
class FakeServer {
  final requests = <http.BaseRequest>[];
  final zipChunks = StreamController<List<int>>();

  /// false: el servidor aún no tiene api/files.py y todas las rutas /files dan 404.
  bool installed = true;

  Future<http.StreamedResponse> handle(http.BaseRequest req, http.ByteStream body) async {
    requests.add(req);
    http.StreamedResponse json(Object data, [int status = 200]) => http.StreamedResponse(
        Stream.value(utf8.encode(jsonEncode(data))), status,
        headers: {'content-type': 'application/json'});
    if (!installed) return json({'detail': 'Not Found'}, 404);
    switch (req.url.path) {
      case '/files/shortcuts':
        return json([
          {'name': 'Biblioteca', 'path': '/srv/novelas'},
        ]);
      case '/files/list':
        return json(listing);
      case '/files/stat':
        return json({
          'path': '/srv/novelas', 'name': 'novelas', 'type': 'dir', 'size': null,
          'modified': '2026-10-01T10:00:00+00:00', 'mode': 'drwxr-x---', 'octal': '0750',
          'owner': 'user', 'group': 'user', 'readable': true,
          'total_size': 3 * 1024 * 1024, 'total_files': 12, 'complete': true, 'unreadable_dirs': 0,
        });
      case '/files/zip':
        if (req.url.queryParametersAll['path']!.contains('/srv/a-grande.log')) {
          return json({'detail': 'La selección ocupa más de 2048 MB, el máximo para un .zip'}, 413);
        }
        return http.StreamedResponse(zipChunks.stream, 200,
            headers: {'x-total-size': '200', 'x-files-skipped': '1'});
    }
    return json({'detail': 'No existe'}, 404);
  }
}

void main() {
  late Directory tmp;
  late FakeServer server;
  late AppState state;
  final clipboard = <String>[];

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('descargas');
    FileDownloads.directory = tmp.path;
    server = FakeServer();
    state = AppState();
    state.api
      ..baseUrl = 'http://192.168.1.20:8000'
      ..token = 'token-de-prueba';
    clipboard.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') clipboard.add((call.arguments as Map)['text'] as String);
      return null;
    });
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(ChangeNotifierProvider.value(
      value: state,
      child: MaterialApp(
        theme: buildDarkTheme(),
        home: const Scaffold(body: FilesScreen(active: true)),
      ),
    ));
    await tester.pumpAndSettle();
  }

  List<String> names(WidgetTester tester) => tester
      .widgetList<ListTile>(find.byType(ListTile))
      .map((t) => (t.title as Text).data!)
      .toList();

  Finder menuItem(String text) =>
      find.ancestor(of: find.text(text), matching: find.byType(CheckedPopupMenuItem<Object>));

  /// La descarga escribe en disco de verdad: se alterna tiempo real y fotogramas.
  Future<void> settleIo(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump();
    }
  }

  Future<T> withServer<T>(Future<T> Function() body) =>
      http.runWithClient(body, () => MockClient.streaming(server.handle));

  testWidgets('el aviso de servidor sin explorador desaparece al instalarlo y actualizar', (tester) async {
    await withServer(() async {
      server.installed = false;
      await open(tester);
      expect(find.textContaining('todavía no tiene el explorador'), findsOneWidget);

      server.installed = true;
      await tester.tap(find.byTooltip('Actualizar'));
      await tester.pumpAndSettle();
      expect(find.textContaining('todavía no tiene el explorador'), findsNothing);
      expect(names(tester), ['novelas', 'a-grande.log', 'b-pequeño.txt']);
      expect(find.text('Biblioteca'), findsOneWidget, reason: 'atajos cargados');
    });
  });

  testWidgets('orden, ocultos y modo selección', (tester) async {
    await withServer(() async {
      await open(tester);
      expect(names(tester), ['novelas', 'a-grande.log', 'b-pequeño.txt'], reason: 'nombre, sin ocultos');

      await tester.tap(find.byTooltip('Ordenar y filtrar'));
      await tester.pumpAndSettle();
      await tester.tap(menuItem('Por fecha (recientes primero)'));
      await tester.pumpAndSettle();
      expect(names(tester), ['novelas', 'b-pequeño.txt', 'a-grande.log']);

      await tester.tap(find.byTooltip('Ordenar y filtrar'));
      await tester.pumpAndSettle();
      await tester.tap(menuItem('Por tamaño (grandes primero)'));
      await tester.pumpAndSettle();
      expect(names(tester), ['novelas', 'a-grande.log', 'b-pequeño.txt']);

      await tester.tap(find.byTooltip('Ordenar y filtrar'));
      await tester.pumpAndSettle();
      await tester.tap(menuItem('Mostrar ocultos'));
      await tester.pumpAndSettle();
      expect(names(tester), contains('.oculto'));

      // Mantener pulsado entra en selección; tocar marca y desmarca.
      await tester.longPress(find.text('a-grande.log'));
      await tester.pumpAndSettle();
      expect(find.text('1 seleccionado'), findsOneWidget);
      await tester.tap(find.text('novelas'));
      await tester.pumpAndSettle();
      expect(find.text('2 seleccionados'), findsOneWidget, reason: 'tocar una carpeta marca, no entra');
      await tester.tap(find.text('novelas'));
      await tester.pumpAndSettle();
      expect(find.text('1 seleccionado'), findsOneWidget);

      await tester.tap(find.text('Seleccionar todo'));
      await tester.pumpAndSettle();
      expect(find.text('4 seleccionados'), findsOneWidget);

      await tester.tap(find.text('Copiar ruta'));
      await tester.pumpAndSettle();
      expect(clipboard.single.split('\n'), hasLength(4));
      expect(find.text('4 rutas copiadas'), findsOneWidget);

      await tester.tap(find.byTooltip('Cerrar selección'));
      await tester.pumpAndSettle();
      expect(find.text('Archivos'), findsOneWidget);
      expect(find.textContaining('seleccionado'), findsNothing);
    });
  });

  testWidgets('detalles de una carpeta', (tester) async {
    await withServer(() async {
      await open(tester);
      await tester.longPress(find.text('novelas'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Detalles'));
      await tester.pumpAndSettle();
      expect(find.text('drwxr-x--- (0750)'), findsOneWidget);
      expect(find.text('user:user'), findsOneWidget);
      expect(find.text('3.0 MB en 12 archivos'), findsOneWidget);
      expect(server.requests.last.url.queryParameters['path'], '/srv/novelas');
    });
  });

  testWidgets('descarga de varios en .zip con progreso, y aviso si falla', (tester) async {
    await withServer(() async {
      await open(tester);
      await tester.longPress(find.text('novelas'));
      await tester.tap(find.text('b-pequeño.txt'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Descargar'));
      await tester.pump();

      final zipReq = server.requests.last;
      expect(zipReq.url.path, '/files/zip');
      expect(zipReq.url.queryParametersAll['path'], ['/srv/novelas', '/srv/b-pequeño.txt']);
      expect(zipReq.headers['Authorization'], 'Bearer token-de-prueba');

      server.zipChunks.add(List.filled(100, 1));
      await settleIo(tester);
      server.zipChunks.add(List.filled(100, 2));
      await settleIo(tester);
      await tester.pump();
      expect(find.byType(LinearProgressIndicator), findsWidgets, reason: 'progreso visible');

      await server.zipChunks.close();
      await settleIo(tester);
      await tester.pumpAndSettle();
      final saved = tmp.listSync().whereType<File>().single;
      expect(saved.path, matches(RegExp(r'archivos-\d{8}-\d{4}\.zip$')));
      expect(saved.lengthSync(), 200);
      expect(find.textContaining('Guardado en Descargas'), findsOneWidget);
      expect(find.textContaining('1 omitidos'), findsOneWidget);

      // Un fallo del servidor se avisa y no deja archivo a medias.
      await tester.longPress(find.text('a-grande.log'));
      await tester.tap(find.text('b-pequeño.txt'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Descargar'));
      await settleIo(tester);
      await tester.pumpAndSettle();
      expect(find.textContaining('No se pudo descargar'), findsOneWidget);
      expect(find.textContaining('el máximo para un .zip'), findsWidgets);
      expect(tmp.listSync(), hasLength(1));
    });
  });
}
