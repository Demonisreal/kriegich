import 'dart:convert';

Map<String, dynamic> goods(String raw, int cents, {String? guess, bool household = false, int? qty, int? each}) => {
  'raw': raw,
  'kind': 'goods',
  'qty': ?qty,
  'unit_cents': ?each,
  'cents': cents,
  'guess': guess,
  'household': household,
};

Map<String, dynamic> medicine(String raw, int cents) => {'raw': raw, 'kind': 'medicine', 'cents': cents};

// was der Server aus einem Bon liest
String scan(
  List<Map<String, dynamic>> lines, {
  String shop = 'REWE',
  String? date,
  String? time = '18:24',
  String? number = '4711',
  int? total,
}) => jsonEncode({
  'readable': true,
  'shop': shop,
  'date': date,
  'time': time,
  'number': number,
  'total_cents': total ?? lines.fold<int>(0, (sum, l) => sum + (l['cents'] as int)),
  'dropped': 0,
  'lines': lines,
});

List<Map<String, dynamic>> weekly() => [
  goods('BIO MILCH 1,5%', 258, guess: 'Milch', qty: 2, each: 129),
  goods('KLOPAPIER 3LG 8ST', 379, guess: 'Klopapier', household: true),
  goods('NUDELN 500G', 99, guess: 'Nudeln'),
  {'raw': 'RABATT', 'kind': 'discount', 'cents': -30, 'for_line': 0},
  {'raw': 'LEERGUT', 'kind': 'deposit_return', 'cents': -325},
];
