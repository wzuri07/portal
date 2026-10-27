import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:portal/screens/home_screen.dart';

void main() {
  testWidgets('El selector elige la sección y deslizar abre la elegida', (tester) async {
    var section = 'books';
    var unlocked = '';
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) => MaterialApp(
          home: Scaffold(
            body: LockScreen(
              name: 'Ana',
              imagePath: null,
              section: section,
              onSection: (s) => setState(() => section = s),
              onUnlock: () => unlocked = section,
            ),
          ),
        ),
      ),
    );
    expect(find.text('Libros'), findsOneWidget);
    expect(find.text('Videos'), findsOneWidget);
    expect(find.text('Música'), findsOneWidget);
    // El resto de la pantalla no cambia.
    expect(find.text('Tu biblioteca personal'), findsOneWidget);
    expect(find.text('Desliza hacia arriba para desbloquear'), findsOneWidget);

    await tester.tap(find.text('Videos'));
    await tester.pumpAndSettle();
    expect(section, 'videos');

    await tester.drag(find.text('Tu biblioteca personal'), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(unlocked, 'videos');
  });
}
