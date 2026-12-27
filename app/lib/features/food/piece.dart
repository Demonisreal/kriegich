import 'package:flutter/widgets.dart' show StringCharacters;

import '../../data/db.dart';
import 'food.dart';

const plainPiece = 'Stück';
const pieceWords = [plainPiece, 'Riegel', 'Scheibe', 'Keks'];

// auch „Müsliriegel“ und „Butterkeks“; alles auf -e bekommt ein n
const _more = {
  'stück': '',
  'riegel': '',
  'becher': '',
  'beutel': '',
  'cracker': '',
  'knödel': '',
  'chen': '',
  'kugel': 'n',
  'tafel': 'n',
  'waffel': 'n',
  'kapsel': 'n',
  'keks': 'e',
  'brot': 'e',
  'bonbon': 's',
  'nugget': 's',
  'portion': 'en',
  'ei': 'er',
};

// null, wenn die Mehrzahl nicht sicher ist
String? severalOf(String piece) {
  final low = piece.toLowerCase();
  if (low.endsWith('e')) return '${piece}n';
  final end = _more.keys.where(low.endsWith).firstOrNull;
  return end == null ? null : '$piece${_more[end]}';
}

String pieces(double n, String piece) => '${plainNumber(n)} ${n == 1 ? piece : severalOf(piece) ?? piece}';

// der Name einer Mahlzeit hat höchstens 80 Zeichen, die Menge soll ganz bleiben
String packMeal(String food, String amount) => '${food.characters.take(78 - amount.length)}, $amount';

final _counted = RegExp(r'^([\d,]+) (.+)$');

// am Lebensmittel ist kein Platz für das Wort, es steht nur im Namen der letzten Mahlzeit
String? lastPiece(List<Meal> meals, String food) {
  for (final meal in meals.reversed) {
    final amount = meal.name.split(', ').last;
    if (packMeal(food, amount) != meal.name) continue;
    if (_counted.firstMatch(amount) case final counted?) {
      if (_single(counted[1]!, counted[2]!) case final piece?) return piece;
    }
  }
  return null;
}

String? _single(String count, String word) {
  if (count == '1') return severalOf(word) == null ? null : word;
  if (word.startsWith('Packung')) return null;
  // erst mit der Liste oben: aus „Portionen“ soll nicht „Portione“ werden
  return [
    for (final cut in const [0, 2, 1])
      if (word.length > cut) word.substring(0, word.length - cut),
  ].where((piece) => severalOf(piece) == word).firstOrNull;
}
