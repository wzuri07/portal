import 'package:flutter_test/flutter_test.dart';
import 'package:portal/edition.dart';
import 'package:portal/media/playlists.dart';

void main() {
  group('indexLetter', () {
    test('letras normales y con tilde', () {
      expect(indexLetter('arena'), 'A');
      expect(indexLetter('Ébano'), 'E');
      expect(indexLetter('ñandú'), 'N');
      expect(indexLetter('  Óleo'), 'O');
    });
    test('números, símbolos y otros alfabetos van a #', () {
      expect(indexLetter('99 luces'), '#');
      expect(indexLetter('¡Hola!'), '#');
      expect(indexLetter('夜'), '#');
      expect(indexLetter(''), '#');
    });
  });

  test('compareIndexed: A–Z primero, # al final, sin importar mayúsculas', () {
    final l = ['zeta', '#1', 'Árbol', 'beta', 'alfa', '夜'];
    l.sort(compareIndexed);
    expect(l.sublist(0, 4), ['alfa', 'Árbol', 'beta', 'zeta']);
    expect(l.sublist(4).toSet(), {'#1', '夜'});
  });

  test('la versión pública no añade pestañas ni ajustes', () {
    expect(Extensions.tabs, isEmpty);
    expect(Extensions.settings, isEmpty);
    expect(Edition.deviceName, 'Mi teléfono');
    expect(Edition.appId, 'io.github.wzuri07.portal');
  });
}
