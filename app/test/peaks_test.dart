import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/peaks.dart';

void main() {
  test('Tal und Gipfel sind die aus den Bergdaten', () {
    final peaks = jsonDecode(File('../crates/domain/fixtures/climb/berge.json').readAsStringSync()) as List;
    expect(peakEnds, {for (final [id as String, heights as List] in peaks) id: (heights.first, heights.last)});
    expect(peakEnds, hasLength(44));
  });
}
