import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:portal/screens/home_screen.dart';
import 'package:portal/screens/profile_screen.dart';
import 'package:portal/state/app_state.dart';
import 'package:portal/theme.dart';
import 'package:provider/provider.dart';

void main() {
  testWidgets('the lock screen unlocks with an upward swipe', (tester) async {
    var unlocked = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildDarkTheme(),
        home: LockScreen(
          name: 'Lector',
          imagePath: null,
          onUnlock: () => unlocked = true,
        ),
      ),
    );

    expect(find.text('Desliza hacia arriba para desbloquear'), findsOneWidget);
    await tester.drag(
      find.text('Desliza hacia arriba para desbloquear'),
      const Offset(0, -160),
    );
    expect(unlocked, isTrue);
  });

  testWidgets('the lock screen displays the saved profile photo', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildDarkTheme(),
        home: LockScreen(
          name: 'Lector',
          imagePath: null,
          avatarPath: r'C:\profile-avatar-test.jpg',
          onUnlock: () {},
        ),
      ),
    );

    expect(
      find.byWidgetPredicate(
        (widget) => widget is Image && widget.image is FileImage,
      ),
      findsOneWidget,
    );
  });

  testWidgets('the profile rejects an empty visible name', (tester) async {
    await tester.pumpWidget(
      ChangeNotifierProvider(
        create: (_) => AppState(),
        child: MaterialApp(
          theme: buildDarkTheme(),
          home: const Scaffold(body: ProfileScreen()),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Mi perfil'), findsOneWidget);
    await tester.tap(find.text('Editar perfil'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), '');
    await tester.tap(find.text('Guardar'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.textContaining('Escribe un nombre visible.'), findsOneWidget);
  });

  testWidgets('personal shelves separate downloaded and uploaded novels', (
    tester,
  ) async {
    await tester.pumpWidget(
      ChangeNotifierProvider(
        create: (_) => AppState(),
        child: MaterialApp(
          theme: buildDarkTheme(),
          home: const Scaffold(body: ProfileScreen()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('Estanterías personales'),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Descargadas · 0'), findsOneWidget);
    await tester.tap(find.text('Subidas · 0'));
    await tester.pumpAndSettle();

    expect(
      find.text('Las novelas que subas a la biblioteca aparecerán aquí.'),
      findsOneWidget,
    );
  });
}
