import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpStatus, IOException;
import 'dart:typed_data' show BytesBuilder;

import 'package:http/http.dart' as http;

import '../src/rust/api/food.dart';

// offline heißt auch: der Dienst antwortet nicht in der Zeit; busy auch: dort ist gerade etwas kaputt
enum OffHitch { offline, busy, garbled }

class OffError implements Exception {
  const OffError(this.hitch);

  final OffHitch hitch;
}

// name und brand können leer sein, amount und unit gibt es nur zusammen; portion ist oft ein Stück, aber nicht immer
typedef Packed = ({
  String name,
  String brand,
  double? amount,
  FoodUnit? unit,
  double? kcal100,
  Macros macros100,
  double? portion,
});

abstract class OpenFood {
  // null heißt: die Nummer kennt dort keiner; wirft OffError
  Future<Packed?> look(String ean);
}

const _maxReply = 256 << 10;
const _maxName = 80;
const _maxBrand = 40;
const _maxKcal = 900;
const _maxMacro = 100;
const _kjPerKcal = 4.184;
// 100 kg, mehr trägt keiner nach Hause
const _maxAmount = 100000;

class OpenFoodFacts implements OpenFood {
  const OpenFoodFacts({this.client = http.Client.new, this.within = const Duration(seconds: 10)});

  final http.Client Function() client;
  // für die ganze Anfrage, nicht je Schritt
  final Duration within;

  @override
  Future<Packed?> look(String ean) async {
    final web = client();
    try {
      return _read(await _load(web, ean).timeout(within));
    } on FormatException {
      throw const OffError(OffHitch.garbled);
    } on TimeoutException {
      throw const OffError(OffHitch.offline);
    } on IOException {
      throw const OffError(OffHitch.offline);
    } on http.ClientException {
      throw const OffError(OffHitch.offline);
    } finally {
      web.close();
    }
  }

  Future<List<int>> _load(http.Client web, String ean) async {
    final page = Uri.https('world.openfoodfacts.org', '/api/v3/product/$ean.json', {
      'fields':
          'product_name_de,product_name,brands,quantity,product_quantity,product_quantity_unit,nutriments,'
          'serving_quantity,serving_quantity_unit',
    });
    final request = http.Request('GET', page)
      ..followRedirects = false
      // der Dienst möchte eine Kennung mit Mailadresse, die bekommt er nicht
      ..headers['User-Agent'] = 'Kriegich/1.0';
    final reply = await web.send(request);
    if (reply.statusCode == HttpStatus.tooManyRequests || reply.statusCode >= HttpStatus.internalServerError) {
      throw const OffError(OffHitch.busy);
    }
    // eine unbekannte Nummer kommt als 404 mit Inhalt
    if (reply.statusCode != HttpStatus.ok && reply.statusCode != HttpStatus.notFound) {
      throw const OffError(OffHitch.garbled);
    }
    final bytes = BytesBuilder(copy: false);
    await for (final piece in reply.stream) {
      bytes.add(piece);
      if (bytes.length > _maxReply) throw const OffError(OffHitch.garbled);
    }
    return bytes.takeBytes();
  }
}

Packed? _read(List<int> bytes) => switch (jsonDecode(utf8.decode(bytes))) {
  {'status': 'failure'} => null,
  {'product': final Map<String, Object?> product} => _packed(product),
  _ => throw const FormatException('Produkt passt nicht'),
};

Packed _packed(Map<String, Object?> product) {
  final german = _line(product['product_name_de'], _maxName);
  final amount = _number(product['product_quantity']);
  final unit = _unit(product['product_quantity_unit'], product['quantity']);
  final fits = unit != null && amount != null && amount > 0 && amount <= _maxAmount;
  return (
    name: german.isEmpty ? _line(product['product_name'], _maxName) : german,
    brand: _line(switch (product['brands']) {
      final String brands => brands.split(',').first,
      _ => null,
    }, _maxBrand),
    amount: fits ? amount : null,
    unit: fits ? unit : null,
    kcal100: switch (product['nutriments']) {
      final Map<String, Object?> per100 => _kcal(
        _number(per100['energy-kcal_100g']),
        _number(per100['energy-kj_100g']),
      ),
      _ => null,
    },
    macros100: switch (product['nutriments']) {
      final Map<String, Object?> per100 => Macros(
        protein: _macro(per100['proteins_100g']),
        fat: _macro(per100['fat_100g']),
        carbs: _macro(per100['carbohydrates_100g']),
      ),
      _ => const Macros(),
    },
    portion: _portion(product, fits ? amount : null),
  );
}

// ist die ganze Packung eine Portion, sagt das nichts über ein Stück
double? _portion(Map<String, Object?> product, double? amount) =>
    switch ((_number(product['serving_quantity']), product['serving_quantity_unit'])) {
      (final n?, null || '' || 'g' || 'ml') when n > 0 && n < (amount ?? _maxAmount) => n,
      _ => null,
    };

double? _macro(Object? grams) => switch (_number(grams)) {
  final n? when n >= 0 && n <= _maxMacro => n,
  _ => null,
};

double? _kcal(double? kcal, double? kj) {
  if (kcal == null || !(kcal >= 0 && kcal <= _maxKcal)) return null;
  if (kj == null) return kcal;
  final fromKj = kj / _kjPerKcal;
  // bei ganz kleinen Werten macht schon das Runden mehr als 20 % aus
  if (kcal < 20 && fromKj < 20) return kcal;
  return (kcal - fromKj).abs() > fromKj * 0.2 ? null : kcal;
}

String _line(Object? text, int most) {
  if (text is! String) return '';
  final line = visibleText(text: text).replaceAll(RegExp(r'\s+'), ' ').trim();
  return String.fromCharCodes(line.runes.take(most)).trimRight();
}

double? _number(Object? n) => switch (n) {
  num() => n.toDouble(),
  String() => double.tryParse(n),
  _ => null,
};

// die Menge ist schon in g oder ml umgerechnet, bei alten Einträgen fehlt nur das Wort dazu
FoodUnit? _unit(Object? unit, Object? printed) => switch (unit) {
  'g' => FoodUnit.g,
  'ml' => FoodUnit.ml,
  null || '' when printed is String => switch (_printedUnit.firstMatch(printed)?[1]?.toLowerCase()) {
    null => null,
    final word => word.endsWith('g') ? FoodUnit.g : FoodUnit.ml,
  },
  _ => null,
};

final _printedUnit = RegExp(r'\d\s*(k?g|[cdm]?l)\b', caseSensitive: false);
