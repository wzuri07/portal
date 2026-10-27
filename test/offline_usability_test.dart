// Arreglos de usabilidad (docs/ARREGLOS_USABILIDAD.md): biblioteca y perfil
// sin conexión con la caché, y el recuadro de portada mientras carga.
// Ejecutar: flutter test test/offline_usability_test.dart
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:portal/offline/offline_store.dart';
import 'package:portal/screens/library_screen.dart';
import 'package:portal/screens/profile_screen.dart';
import 'package:portal/state/app_state.dart';
import 'package:portal/theme.dart';
import 'package:portal/widgets/common.dart';
import 'package:provider/provider.dart';

Map<String, dynamic> novel(int id, String title) => {
  'id': id,
  'title': title,
  'author': 'Autor',
  'chapters_total': 10,
  'chapters_downloaded': 10,
  'added_at': '2026-10-0$id 10:00:00',
};

/// Servidor inalcanzable: toda petición falla como si no hubiera red.
Future<T> withoutNetwork<T>(Future<T> Function() body) => http.runWithClient(
  body,
  () => MockClient((_) async => throw http.ClientException('sin red')),
);

void main() {
  late Directory tmp;

  setUpAll(() async {
    // La carpeta de novelas guardadas apunta a un directorio temporal.
    tmp = Directory.systemTemp.createTempSync('offline_store');
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('biblioteca/update'), (
          call,
        ) async {
          if (call.method == 'offlineDir') return tmp.path;
          return null;
        });
    await OfflineStore.instance.init();
    // Solo "Novela B" está guardada en el teléfono.
    await OfflineStore.instance.saveNovel(novel(2, 'Novela B'), [
      {'id': 21, 'number': 1, 'title': 'Uno'},
    ]);
  });

  tearDownAll(() async {
    await OfflineStore.instance.clear();
    tmp.deleteSync(recursive: true);
  });

  AppState pairedState() {
    final state = AppState();
    state.api
      ..baseUrl = 'http://192.168.1.20:8000'
      ..token = 'token-de-prueba';
    return state;
  }

  Future<void> phoneSize(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
  }

  testWidgets(
    'sin conexión la biblioteca muestra la caché: la guardada normal y las demás atenuadas',
    (tester) async {
      await phoneSize(tester);
      final state = pairedState();
      state.api.cache.seed(
        library: [
          novel(1, 'Novela A'),
          novel(2, 'Novela B'),
          novel(3, 'Novela C'),
        ],
      );
      await withoutNetwork(() async {
        await tester.pumpWidget(
          ChangeNotifierProvider.value(
            value: state,
            child: MaterialApp(
              theme: buildDarkTheme(),
              home: const Scaffold(body: LibraryScreen(version: 0)),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(state.api.online.value, isFalse);
        double opacityOf(String title) => tester
            .widget<Opacity>(
              find
                  .ancestor(
                    of: find.text(title),
                    matching: find.byType(Opacity),
                  )
                  .first,
            )
            .opacity;
        expect(find.text('Novela A'), findsOneWidget);
        expect(find.text('Novela B'), findsOneWidget);
        expect(find.text('Novela C'), findsOneWidget);
        expect(opacityOf('Novela B'), 1);
        expect(opacityOf('Novela A'), 0.45);
        expect(opacityOf('Novela C'), 0.45);
        expect(find.byIcon(LucideIcons.cloudOff), findsNWidgets(2));
        expect(find.byIcon(LucideIcons.circleCheck), findsOneWidget);

        // Tocar una atenuada no abre la ficha: avisa.
        await tester.tap(find.text('Novela A'));
        await tester.pump();
        expect(
          find.textContaining('Esta novela no está guardada en el teléfono'),
          findsOneWidget,
        );
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
      });
      state.api.dispose();
    },
  );

  testWidgets(
    'sin conexión el perfil muestra las estadísticas guardadas, no ceros ni guiones',
    (tester) async {
      await phoneSize(tester);
      final state = pairedState();
      state.api.cache.seed(
        library: [novel(1, 'Novela A'), novel(2, 'Novela B')],
        stats: {
          'streak_days': 4,
          'best_streak_days': 6,
          'minutes_total': 480,
          'chapters_week': 22,
          'chapters_total': 22,
          'words_total': 50000,
          'peak_hour': 22,
          'heat': [1, 0, 3, 5],
          'top': [
            {'title': 'Novela A', 'chapters': 12},
          ],
          'per_month': [
            ['2026-10', 22],
          ],
        },
        savedAt: DateTime.now().subtract(const Duration(hours: 2)),
      );
      await withoutNetwork(() async {
        await tester.pumpWidget(
          ChangeNotifierProvider.value(
            value: state,
            child: MaterialApp(
              theme: buildDarkTheme(),
              home: const Scaffold(body: ProfileScreen()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('4 días'), findsOneWidget);
        expect(find.text('8 h'), findsOneWidget);
        expect(find.text('Sin conexión · datos de hace 2 h'), findsOneWidget);
        expect(find.textContaining('2 novelas'), findsOneWidget);
        expect(find.textContaining('0 novelas'), findsNothing);
        expect(find.text('—'), findsNothing);
      });
      state.api.dispose();
    },
  );

  testWidgets('el perfil sin conexión ni caché avisa en vez de mostrar ceros', (
    tester,
  ) async {
    await phoneSize(tester);
    final state = pairedState();
    await withoutNetwork(() async {
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: state,
          child: MaterialApp(
            theme: buildDarkTheme(),
            home: const Scaffold(body: ProfileScreen()),
          ),
        ),
      );
      // Antes de que respondan: esqueletos, sin "0 novelas".
      expect(find.textContaining('0 novelas'), findsNothing);
      await tester.pumpAndSettle();

      expect(find.textContaining('Sin datos sin conexión'), findsWidgets);
      expect(find.textContaining('0 novelas'), findsNothing);
      expect(find.text('Aún no hay actividad registrada.'), findsNothing);
    });
    state.api.dispose();
  });

  testWidgets('sin conexión reintenta solo a los 8, 15, 30 y 60 s', (
    tester,
  ) async {
    final state = pairedState();
    final api = state.api;
    var up = false;
    var health = 0;
    await http.runWithClient(
      () async {
        await expectLater(api.stats(), throwsA(anything));
        expect(api.online.value, isFalse);
        for (final (seconds, expected) in [(8, 1), (15, 2), (30, 3), (60, 4)]) {
          await tester.pump(Duration(seconds: seconds - 1));
          expect(health, expected - 1);
          await tester.pump(const Duration(seconds: 1));
          expect(health, expected);
        }
        // Vuelve el servidor: en el siguiente reintento el aviso se quita.
        up = true;
        await tester.pump(const Duration(seconds: 60));
        expect(api.online.value, isTrue);
        await tester.pump(const Duration(minutes: 5));
        expect(health, 5, reason: 'con conexión ya no se reintenta');
      },
      () => MockClient((req) async {
        if (req.url.path == '/health') health++;
        if (!up) throw http.ClientException('sin red');
        return http.Response('{}', 200);
      }),
    );
    api.dispose();
  });

  testWidgets('la portada pinta su recuadro de color mientras no llega', (
    tester,
  ) async {
    final state = AppState();
    state.api
      ..baseUrl = 'http://10.255.255.1:9'
      ..token = 'token-de-prueba';
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: state,
        child: MaterialApp(
          theme: buildDarkTheme(),
          home: const Center(
            child: SizedBox(
              width: 118,
              height: 170,
              child: BookCover(novelId: 7, title: 'Lord of Mysteries'),
            ),
          ),
        ),
      ),
    );
    expect(find.byIcon(LucideIcons.bookOpen), findsOneWidget);
    expect(find.text('Lo'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byIcon(LucideIcons.bookOpen), findsOneWidget);
    // Cada novela tiene su propio tono.
    expect(
      CoverPlaceholder.colorsFor(7).first,
      isNot(CoverPlaceholder.colorsFor(8).first),
    );
  });
}
