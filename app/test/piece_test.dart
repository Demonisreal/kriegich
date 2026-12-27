import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/food/piece.dart';
import 'package:schritt/src/rust/frb_generated.dart';

void main() {
  setUpAll(() => RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so')));

  Meal meal(String name) => Meal(id: name, day: '2026-12-24', name: name, stashTook: 0, updatedAt: DateTime(2026));

  String? last(String food, List<String> names) => lastPiece([for (final n in names) meal(n)], food);

  test('Ein- und Mehrzahl', () {
    for (final (one, more) in [
      ('Stück', 'Stück'),
      ('Riegel', 'Riegel'),
      ('Müsliriegel', 'Müsliriegel'),
      ('Scheibe', 'Scheiben'),
      ('Keks', 'Kekse'),
      ('Butterkeks', 'Butterkekse'),
      ('Waffel', 'Waffeln'),
      ('Bonbon', 'Bonbons'),
      ('Portion', 'Portionen'),
      ('Brötchen', 'Brötchen'),
      ('Ei', 'Eier'),
    ]) {
      expect(pieces(1, one), '1 $one');
      expect(pieces(2, one), '2 $more');
      expect(pieces(.5, one), '0,5 $more');
      expect(last('Hafer, süß', ['Hafer, süß, 1 $one']), one);
      expect(last('Hafer, süß', ['Hafer, süß, 2 $more']), one);
      expect(last('Hafer, süß', ['Hafer, süß, 0,5 $more']), one);
    }
    expect([severalOf('Packung'), severalOf('Wurst'), severalOf('g')], [null, null, null]);
  });

  test('das Wort kommt von der letzten Mahlzeit damit, Gramm und Packungen zählen nicht', () {
    expect(last('Gouda', ['Gouda, 1 Stück', 'Gouda, 2 Scheiben', 'Gouda, 100 g', 'Gouda, 1 Packung']), 'Scheibe');
    expect(last('Gouda', ['Gouda jung, 1 Riegel', 'Gouda', 'Suppe', 'Gouda, 2 Packungen', 'Gouda, 200 ml']), isNull);
    expect(last('Gouda', const []), isNull);
  });

  test('ein langer Name wird gekürzt, die Menge nicht, und das Wort findet sich trotzdem', () {
    final long = 'Haferriegel ' * 7;
    final name = packMeal(long, '2 Scheiben');
    expect(name.length, 80);
    expect(name, endsWith(', 2 Scheiben'));
    expect(last(long, [name]), 'Scheibe');
  });
}
