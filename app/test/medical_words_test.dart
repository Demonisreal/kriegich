import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/medical_words.dart';
import 'package:schritt/features/meds/med_list.dart';

void main() {
  final known = parseKnownMeds(File('assets/meds/de.json').readAsStringSync());
  final words = DrugWords(known, const ['Mustan 20 mg']);

  const drugs = [
    ...[
      'Ibu600',
      'ASS100',
      'PCM500',
      'Euthyrox30',
      'Aspirins',
      'Insulins',
      'Voltarens',
      'Insulinpen',
      'Insulinspritze',
    ],
    ...['Ozempicspritze', 'Novalgintropfen', 'Tilidintropfen', 'Aspirintablette', 'Voltarentablette', 'Thyroxin'],
    ...['Beloc', 'Colecalciferol', 'Ibuhexal', 'Kinderibuprofen', 'Candesartanpackung', 'Mustan20', 'Mustantropfen'],
  ];

  test('Mittel fallen auf, auch mit Zahl, Endung oder Form am Wort', () {
    final check = medicalCheck(known, const ['Mustan 20 mg']);
    for (final drug in drugs) {
      expect(words.inName(drug), isTrue, reason: drug);
      expect(words.inText('Denk an $drug, dann die Zwiebeln.'), drug, reason: drug);
      expect(check(drug), isTrue, reason: drug);
    }
    expect(words.inText('Dazu Magnesium Verla.'), isNotNull);
  });

  test('durchgewinkt ist nur genau dieses Wort', () {
    expect(words.inText('Baldriantee kochen', harmless: {'Baldriantee'}), isNull);
    expect(words.inText('Baldriantee, Baldrian Dispert', harmless: {'Baldriantee'}), isNotNull);
    expect(words.inText('Candesartanpackung, Candesartan', harmless: {'Candesartanpackung'}), 'Candesartan');
  });

  test('ein langes Rezept ist sofort durchsucht', () {
    final long = 'Zwiebeln und Knoblauch in der Pfanne anschwitzen, dann ablöschen. ' * 200;
    final clock = Stopwatch()..start();
    expect(words.inText(long), isNull);
    expect(clock.elapsedMilliseconds, lessThan(1500));
  });

  test('Lebensmittel bleiben frei', () {
    final shelf = jsonDecode(File('assets/food/de.json').readAsStringSync()) as Map;
    final foods = [
      for (final aisle in (shelf['aisles'] as Map).values) ...(aisle as List).cast<String>(),
      for (final dish in (shelf['dishes'] as List).cast<Map>()) ...[
        dish['name'] as String,
        ...(dish['ingredients'] as List).cast<String>(),
      ],
    ];
    expect(foods, isNotEmpty);
    expect([
      for (final f in foods)
        if (words.inName(f) || words.inText(f) != null) f,
    ], isEmpty);
    for (final f in ['Süßstofftabletten', 'Labtablette', 'Pastasoße', 'Penne', 'Eisbergsalat', 'Pantoffelbrot']) {
      expect(words.inName(f), isFalse, reason: f);
    }
    for (final line in ['Eisen 3 mg, Magnesium 40 mg', 'Vitamin C 12 mg', 'Vitamin B12', 'Passierte Tomaten']) {
      expect(words.inText(line), isNull, reason: line);
    }
  });
}
