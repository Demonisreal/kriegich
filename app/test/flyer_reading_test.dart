import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/features/prices/flyer_reading.dart';
import 'package:schritt/src/rust/api/flyer.dart' show FlyerDays;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/sync/api.dart' show DayMonth, FlyerPage;

void main() {
  setUpAll(() => RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so')));

  test('höchstens drei Stücke je Anfrage, die Stücke eines Bilds bleiben zusammen', () {
    expect(batched({}), isEmpty);
    expect(batched({1: 1, 2: 1, 3: 1, 4: 1, 5: 1}), [
      [1, 2, 3],
      [4, 5],
    ]);
    // der Reihe nach wären es fünf
    expect(batched({1: 1, 2: 3, 3: 1, 4: 3, 5: 1, 6: 3}), [
      [1, 3, 5],
      [2],
      [4],
      [6],
    ]);
    expect(batched({1: 2, 2: 2, 3: 1, 4: 1}), [
      [1, 3],
      [2, 4],
    ]);
    // ausgelassene Nummern bleiben ausgelassen
    expect(batched({2: 1, 9: 1}), [
      [2, 9],
    ]);
    expect(batched({for (var i = 1; i <= 12; i++) i: 1}), hasLength(flyerAsksMost));
  });

  test('zwei Läden oder zwei Zeiträume sind zwei Prospekte', () {
    FlyerPage page(int image, {String? shop, (int, int)? from, (int, int)? until, bool readable = true}) => FlyerPage(
      image: image,
      readable: readable,
      shop: shop,
      from: from == null ? null : DayMonth(day: from.$1, month: from.$2),
      until: until == null ? null : DayMonth(day: until.$1, month: until.$2),
    );
    bool two(List<FlyerPage> pages) => twoFlyers(pages);
    expect(two([page(1, shop: 'Edeka', from: (28, 12), until: (2, 1)), page(2), page(3, shop: 'EDEKA')]), isFalse);
    expect(two([page(1, from: (28, 12), until: (2, 1)), page(2, until: (2, 1))]), isFalse);
    expect(two([page(1, shop: 'Edeka'), page(2, shop: 'Rewe')]), isTrue);
    expect(two([page(1, shop: 'Edeka'), page(2, shop: 'Edeka Center')]), isFalse);
    expect(two([page(1, shop: 'Netto'), page(2, shop: 'Nettomarkt'), page(3, shop: 'Netto')]), isTrue);
    expect(two([page(1, until: (2, 1)), page(2, until: (9, 1))]), isTrue);
    expect(two([page(1, from: (28, 12)), page(2, from: (4, 1))]), isTrue);
    // auch auf demselben Bild
    expect(two([page(1, shop: 'Edeka'), page(1, shop: 'Rewe')]), isTrue);
    expect(unreadable([page(3, readable: false), page(1), page(3), page(2, readable: false)]), [2, 3]);
  });

  test('Teile in Worten', () {
    expect(readingText(1, 1), 'Ich lese die Angebote.');
    expect(readingText(1, 2), 'Ich lese die Angebote. Teil 1 von 2.');
    expect(failedText(2), 'Teil 2 hat nicht geklappt.');
    expect(missingText([2]), 'Teil 2 fehlt noch.');
    expect(missingText([2, 3, 4]), 'Teil 2, 3 und 4 fehlen noch.');
  });

  test('Zeitraum in Worten und seine Grenzen', () {
    const week = FlyerDays(from: '2026-12-28', until: '2027-01-02');
    expect(validText(week), 'Gilt von Montag, 28.\u00a0Dezember, bis Samstag, 2.\u00a0Januar.');
    expect(
      validText(const FlyerDays(from: '2026-12-31', until: '2026-12-31')),
      'Gilt nur am Donnerstag, 31.\u00a0Dezember.',
    );
    expect(overText(week, '2027-01-03'), 'Dieser Prospekt galt bis 2.\u00a0Januar.');
    expect(wrongDays(week), isNull);
    expect(wrongDays(const FlyerDays(from: '2026-12-01', until: '2027-01-12')), isNull);
    expect(wrongDays(const FlyerDays(from: '2026-12-01', until: '2027-01-13')), 'Das sind mehr als sechs Wochen.');
    expect(wrongDays(const FlyerDays(from: '2027-01-02', until: '2027-01-01')), 'Der letzte Tag liegt vor dem ersten.');
  });

  test('Samstage ab dem ersten Tag', () {
    expect(saturdays('2026-12-26'), ('2026-12-26', '2027-01-02'));
    expect(saturdays('2026-12-27'), ('2027-01-02', '2027-01-09'));
    expect(saturdays('2026-12-28'), ('2027-01-02', '2027-01-09'));
    expect(saturdays('2027-01-01'), ('2027-01-02', '2027-01-09'));
  });
}
