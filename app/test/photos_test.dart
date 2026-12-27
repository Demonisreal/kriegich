import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/features/shell/photos.dart';

void main() {
  test('Seitenköpfe: jeden Tag ein anderes Foto, am selben Tag nie zwei gleiche, alle kommen dran', () {
    // reicht über beide Zeitumstellungen
    for (var i = 0; i < 400; i++) {
      final (day, next) = (DateTime(2026, 12, 20 + i, 23, 30), DateTime(2026, 12, 21 + i, 0, 10));
      expect({for (final p in headPages) headPhoto(p, day)}, hasLength(headPages.length), reason: '$day');
      for (final p in headPages) {
        expect(headPhoto(p, day), isNot(headPhoto(p, next)), reason: '$day $p');
      }
    }
    final seen = {for (var i = 0; i < headPhotos; i++) headPhoto('wecker', DateTime(2027, 1, 1 + i))};
    expect(seen, hasLength(headPhotos));
    for (final file in seen) {
      expect(File(file).existsSync(), isTrue, reason: file);
    }
  });

  test('Tagesbild: vier Fotos je Wetterlage', () {
    for (final name in [
      for (final sky in ['sonne', 'wolken', 'regen', 'gewitter', 'schnee', 'nebel', 'nacht']) sky,
      for (final season in ['fruehling', 'sommer', 'herbst', 'winter']) season,
    ]) {
      for (final nth in ['', for (var n = 2; n <= coverPhotos; n++) '-$n']) {
        expect(File('assets/weather/$name$nth.webp').existsSync(), isTrue, reason: '$name$nth');
      }
    }
  });
}
