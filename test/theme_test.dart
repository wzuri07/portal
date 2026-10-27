import 'package:portal/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the selected photo accent changes the dark theme palette', () {
    final original = buildDarkTheme();
    final customized = buildDarkTheme(accentSeed: Colors.deepOrange);

    expect(original.brightness, Brightness.dark);
    expect(customized.colorScheme.primary, isNot(original.colorScheme.primary));
    expect(
      customized.colorScheme.secondary,
      isNot(original.colorScheme.secondary),
    );
  });
}
