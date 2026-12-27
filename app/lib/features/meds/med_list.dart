import 'dart:convert';

import 'package:flutter/services.dart';

typedef MedForm = ({String name, List<String> strengths});

// ein Wirkstoff mit dem, was es davon in der Apotheke gibt
class KnownMed {
  const KnownMed(this.name, this.brands, this.forms, this.effects);

  final String name;
  final List<String> brands;
  final List<MedForm> forms;
  // aus der Packungsbeilage, die häufigsten zuerst
  final List<String> effects;
}

// stehen in der Suche oben, solange nichts getippt ist
const oftenPicked = [
  'Ibuprofen',
  'Paracetamol',
  'Cetirizin',
  'Levothyroxin',
  'Ramipril',
  'Pantoprazol',
  'Magnesium',
  'Eisen',
];

List<KnownMed>? _known;

Future<List<KnownMed>> loadKnownMeds() async =>
    _known ??= parseKnownMeds(await rootBundle.loadString('assets/meds/de.json'));

List<KnownMed> parseKnownMeds(String json) => [
  for (final m in (jsonDecode(json) as List).cast<Map<String, dynamic>>())
    KnownMed(m['name'] as String, (m['auch'] as List).cast<String>(), [
      for (final f in (m['formen'] as List).cast<Map<String, dynamic>>())
        (name: f['form'] as String, strengths: (f['staerken'] as List).cast<String>()),
    ], (m['nebenwirkungen'] as List).cast<String>()),
];

String _plain(String s) =>
    s.trim().toLowerCase().replaceAll('ä', 'a').replaceAll('ö', 'o').replaceAll('ü', 'u').replaceAll('ß', 'ss');

// was so anfängt, zuerst; Handelsnamen zählen mit
List<KnownMed> searchMeds(List<KnownMed> meds, String typed) {
  final want = _plain(typed);
  if (want.isEmpty) return meds;
  bool any(KnownMed m, bool Function(String) test) => [m.name, ...m.brands].map(_plain).any(test);
  final first = [
    for (final m in meds)
      if (any(m, (s) => s.startsWith(want))) m,
  ];
  return [
    ...first,
    for (final m in meds)
      if (!first.contains(m) && any(m, (s) => s.contains(want))) m,
  ];
}

final _mix = RegExp(r'[/+&]|\b(plus|comp|hct|pro|gs|duo|mit|fur frauen)\b');

// der Name ist frei getippt: „Ibuprofen 400 mg“ und „Ibuprofen AL“ meinen denselben Wirkstoff
List<String> effectsOf(List<KnownMed> meds, String name) {
  final typed = _plain(name);
  for (final m in meds) {
    for (final known in [m.name, ...m.brands].map(_plain)) {
      if (!typed.startsWith(known)) continue;
      final rest = typed.substring(known.length);
      if (rest.startsWith(RegExp('[a-z0-9]'))) continue;
      // „Concor plus“ und „Dolormin GS“ enthalten etwas anderes als der bloße Name
      final other = rest.contains(_mix) || meds.any((o) => o != m && rest.contains(_plain(o.name)));
      return other ? const [] : m.effects;
    }
  }
  return const [];
}

// steht so auch auf der Packung; ohne „retard“ wären zwei Mittel im PDF nicht zu unterscheiden
String doseOf(MedForm form, String strength) => form.name.startsWith('Retard') ? '$strength retard' : strength;
