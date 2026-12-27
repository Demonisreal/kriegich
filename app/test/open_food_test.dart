import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:schritt/food/open_food.dart';
import 'package:schritt/src/rust/api/food.dart';
import 'package:schritt/src/rust/frb_generated.dart';

const salt = '4006381333931';

// antwortet nie
class Hung extends http.BaseClient {
  var closed = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => Completer<http.StreamedResponse>().future;

  @override
  void close() => closed++;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so')));

  final asked = <http.BaseRequest>[];
  setUp(asked.clear);

  OpenFoodFacts facts(
    FutureOr<http.StreamedResponse> Function() answer, {
    Duration within = const Duration(seconds: 5),
  }) => OpenFoodFacts(
    client: () => MockClient.streaming((request, _) async {
      asked.add(request);
      return answer();
    }),
    within: within,
  );

  http.StreamedResponse reply(Object? json, {int status = 200}) =>
      http.StreamedResponse(Stream.value(utf8.encode(json is String ? json : jsonEncode(json))), status);

  Map<String, Object?> found(Map<String, Object?> product) => {
    'code': salt,
    'errors': <Object?>[],
    'product': product,
    'result': {'id': 'product_found'},
    'status': 'success',
  };

  Future<Packed> packed(Map<String, Object?> product) async => (await facts(() => reply(found(product))).look(salt))!;

  Future<OffHitch?> hitch(OpenFood food) async {
    try {
      await food.look(salt);
      return null;
    } on OffError catch (e) {
      return e.hitch;
    }
  }

  test('fragt nur nach der Nummer, mit einem Namen, der niemanden nennt', () async {
    await facts(() => reply(found({'product_name': 'Salz'}))).look(salt);
    final request = asked.single;
    expect(request.method, 'GET');
    expect(request.url.scheme, 'https');
    expect(request.url.host, 'world.openfoodfacts.org');
    expect(request.url.path, '/api/v3/product/$salt.json');
    expect(request.url.queryParameters.keys, ['fields']);
    expect(request.url.queryParameters['fields']!.split(','), [
      'product_name_de', 'product_name', 'brands', 'quantity', 'product_quantity', 'product_quantity_unit', //
      'nutriments', 'serving_quantity', 'serving_quantity_unit',
    ]);
    expect(request.headers.keys.map((h) => h.toLowerCase()), ['user-agent']);
    expect(request.headers.values.single, 'Kriegich/1.0');
    expect(request.followRedirects, isFalse);
  });

  test('ein ganzes Produkt', () async {
    expect(
      await packed({
        'product_name_de': 'Pommes Würzsalz',
        'product_name': 'Fries Salt',
        'brands': 'Kania',
        'quantity': '90 g',
        'product_quantity': 90,
        'product_quantity_unit': 'g',
        'nutriments': {'energy-kcal_100g': 65, 'energy-kj_100g': 274, 'proteins_100g': 1.4, 'fat_100g': '0.5'},
      }),
      (
        name: 'Pommes Würzsalz',
        brand: 'Kania',
        amount: 90.0,
        unit: FoodUnit.g,
        kcal100: 65.0,
        macros100: const Macros(protein: 1.4, fat: .5),
        portion: null,
      ),
    );
  });

  test('Name: deutsch zuerst, leer zählt nicht; von mehreren Marken die erste', () async {
    expect((await packed({'product_name_de': ' ', 'product_name': 'Fries Salt'})).name, 'Fries Salt');
    expect((await packed({'product_name': 7})).name, '');
    expect((await packed({'brands': 'Ferrero, Nutella'})).brand, 'Ferrero');
    expect((await packed({'brands': ' , '})).brand, '');
  });

  test('Packung: g und ml, auch als Text, sonst nichts', () async {
    for (final (amount, unit, text, want) in <(Object?, Object?, Object?, (double?, FoodUnit?))>[
      (500, 'g', '500 g', (500, FoodUnit.g)),
      ('1500', 'ml', '1,5 l', (1500, FoodUnit.ml)),
      (0.5, 'g', null, (0.5, FoodUnit.g)),
      (1500, null, '1,5 L', (1500, FoodUnit.ml)),
      (1000, null, '1 kg', (1000, FoodUnit.g)),
      (330, null, '33cl', (330, FoodUnit.ml)),
      (6, null, '6 Stück', (null, null)),
      (6, 'oz', '6 oz', (null, null)),
      (null, 'g', '', (null, null)),
      ('', 'g', '', (null, null)),
      (0, 'g', '0 g', (null, null)),
      (-5, 'g', null, (null, null)),
      (1e9, 'g', null, (null, null)),
      ('NaN', 'g', null, (null, null)),
      (['500'], 'g', null, (null, null)),
    ]) {
      final p = await packed({'product_quantity': amount, 'product_quantity_unit': unit, 'quantity': text});
      expect((p.amount, p.unit), want, reason: '$amount $unit $text');
    }
  });

  test('Portion: in g oder ml und kleiner als die Packung, sonst nichts', () async {
    for (final (serving, unit, want) in <(Object?, Object?, double?)>[
      (20, 'g', 20),
      ('6.52', 'g', 6.52),
      (25, null, 25),
      (25, 'ml', 25),
      (1, 'oz', null),
      (300, 'g', null),
      (400, 'g', null),
      (0, 'g', null),
      (-5, 'g', null),
      ('NaN', 'g', null),
      (null, 'g', null),
    ]) {
      final p = await packed({
        'product_quantity': 300,
        'product_quantity_unit': 'g',
        'serving_quantity': serving,
        'serving_quantity_unit': unit,
      });
      expect(p.portion, want, reason: '$serving $unit');
    }
    expect((await packed({'serving_quantity': 25, 'serving_quantity_unit': 'g'})).portion, 25);
  });

  test('Kalorien: 0 bis 900, alles andere fehlt', () async {
    for (final (kcal, want) in <(Object?, double?)>[
      (0, 0),
      (230.5, 230.5),
      ('230', 230),
      (900, 900),
      (900.1, null),
      (-1, null),
      (2252, null),
      ('viel', null),
      ('Infinity', null),
      ('NaN', null),
      (null, null),
      (true, null),
    ]) {
      expect(
        (await packed({
          'nutriments': {'energy-kcal_100g': kcal},
        })).kcal100,
        want,
        reason: '$kcal',
      );
    }
    expect((await packed({'product_name': 'Teelichter'})).kcal100, isNull);
    // ohne Einträge schickt der Dienst hier manchmal eine leere Liste
    expect((await packed({'nutriments': <Object?>[]})).kcal100, isNull);
  });

  test('Eiweiß, Fett, Kohlenhydrate: 0 bis 100, alles andere fehlt', () async {
    for (final (grams, want) in <(Object?, double?)>[
      (0, 0),
      ('12.5', 12.5),
      (100, 100),
      (100.1, null),
      (-1, null),
      ('viel', null),
      ('NaN', null),
      (null, null),
    ]) {
      final Macros(:protein, :fat, :carbs) = (await packed({
        'nutriments': {'proteins_100g': grams, 'fat_100g': grams, 'carbohydrates_100g': grams},
      })).macros100;
      expect((protein, fat, carbs), (want, want, want), reason: '$grams');
    }
    expect((await packed({'nutriments': <Object?>[]})).macros100, const Macros());
  });

  test('passen kcal und kJ nicht zusammen, fehlen die Kalorien', () async {
    for (final (kcal, kj, want) in <(Object?, Object?, double?)>[
      (230, 962, 230),
      ('230', '962', 230),
      // 1000 kJ sind 239 kcal
      (285, 1000, 285),
      (290, 1000, null),
      (193, 1000, 193),
      (189, 1000, null),
      // kJ im Feld für kcal
      (850, 850, null),
      (0, 1500, null),
      (230, 0, null),
      (5, 12, 5),
      (0, 30, 0),
      (19, 4, 19),
      (19, 200, null),
      (230, null, 230),
      (230, 'viel', 230),
      (230, 'NaN', 230),
      (null, 962, null),
    ]) {
      expect(
        (await packed({
          'nutriments': {'energy-kcal_100g': kcal, 'energy-kj_100g': kj},
        })).kcal100,
        want,
        reason: '$kcal kcal, $kj kJ',
      );
    }
  });

  test('fremder Text: kurz, eine Zeile, ohne Unsichtbares', () async {
    final p = await packed({
      'product_name': '  Hack\u202Efleisch\u200B \n\t gemischt\u0000 ',
      'brands': '\u2066Gut\u2069',
    });
    expect((p.name, p.brand), ('Hackfleisch gemischt', 'Gut'));
    final long = await packed({'product_name': '${'a' * 79}🥩${'b' * 5000}', 'brands': 'c' * 500});
    expect(long.name, '${'a' * 79}🥩');
    expect(long.brand, 'c' * 40);
  });

  test('unbekannt ist kein Fehler', () async {
    final unknown = {
      'code': salt,
      'result': {'id': 'product_not_found'},
      'status': 'failure',
    };
    expect(await facts(() => reply(unknown, status: 404)).look(salt), isNull);
    expect(await facts(() => reply(unknown)).look(salt), isNull);
  });

  test('zu viele Anfragen oder dort gestört', () async {
    for (final status in [429, 500, 502, 503, 504]) {
      expect(await hitch(facts(() => reply('<html>', status: status))), OffHitch.busy, reason: '$status');
    }
    expect(await hitch(facts(() => reply(found({'product_name': 'Salz'}), status: 500))), OffHitch.busy);
  });

  test('kaputte Antworten', () async {
    for (final (body, status) in <(Object?, int)>[
      ('<html>', 200),
      ('<html>', 404),
      ('', 200),
      ('null', 200),
      ([1, 2], 200),
      ({'status': 'success'}, 200),
      ({'status': 'success', 'product': 'Salz'}, 200),
      (found({'product_name': 'Salz'}), 403),
      (found({'product_name': 'Salz'}), 302),
    ]) {
      expect(await hitch(facts(() => reply(body, status: status))), OffHitch.garbled, reason: '$status $body');
    }
    final latin = http.StreamedResponse(Stream.value([0x22, 0xe4, 0x22]), 200);
    expect(await hitch(facts(() => latin)), OffHitch.garbled);
  });

  test('ab 256 KB hört das Laden auf', () async {
    var sent = 0;
    Stream<List<int>> endless() async* {
      while (true) {
        sent++;
        yield List.filled(1 << 10, 0x20);
      }
    }

    expect(await hitch(facts(() => http.StreamedResponse(endless(), 200))), OffHitch.garbled);
    expect(sent, lessThan(260));
    final just = jsonEncode(found({'product_name': 'Salz'})).padRight(256 << 10);
    expect((await facts(() => reply(just)).look(salt))!.name, 'Salz');
  });

  test('kein Netz, abgebrochen oder zu langsam', () async {
    for (final trouble in <Object>[
      const SocketException("Failed host lookup: 'world.openfoodfacts.org'"),
      http.ClientException('Connection closed'),
      const HandshakeException('Zertifikat'),
    ]) {
      expect(await hitch(facts(() => throw trouble)), OffHitch.offline, reason: '$trouble');
    }
    final torn = http.StreamedResponse(Stream.error(http.ClientException('Connection closed')), 200);
    expect(await hitch(facts(() => torn)), OffHitch.offline);

    const soon = Duration(milliseconds: 50);
    expect(await hitch(facts(() => Completer<http.StreamedResponse>().future, within: soon)), OffHitch.offline);
    final stuck = http.StreamedResponse(StreamController<List<int>>().stream, 200);
    expect(await hitch(facts(() => stuck, within: soon)), OffHitch.offline);
    final hung = Hung();
    expect(await hitch(OpenFoodFacts(client: () => hung, within: soon)), OffHitch.offline);
    expect(hung.closed, 1);
    expect(const OpenFoodFacts().within, const Duration(seconds: 10));
  });
}
