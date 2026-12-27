import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/health.dart';
import '../../data/health_tables.dart' show dentist;
import '../../src/rust/api/food.dart' show nameKey;
import '../../src/rust/api/health.dart';
import '../history/labels.dart' show doseChangeStep;
import '../today/today.dart' show dayAndMonth;

const noSpan = 'Ohne Abstand, meldet sich nicht';

const healthHeading = 'Gesundheitsakte';
const healthOff = 'Aus heißt: keine Vorsorge in Heute. Deine Einträge bleiben gespeichert.';
const healthSaved =
    'Die Akte steht in deiner Sicherungsdatei, sobald du eine speicherst. Auf deinen Server kommt sie nie.';

const laterDays = 30;

// ask null heißt: auf „Heute“ steht nur der allgemeine Satz
typedef CheckupKind = ({String key, String name, int? months, String? ask});

const _vaccines = 'Zeit, den Impfpass prüfen zu lassen.';
const _something = 'In der Gesundheitsakte steht etwas an.';

const checkupKinds = <CheckupKind>[
  (key: dentist, name: 'Zahnarzt', months: 6, ask: 'Zeit für einen Zahnarzttermin.'),
  (key: 'checkup', name: 'Check-up beim Hausarzt', months: null, ask: 'Zeit für den Check-up beim Hausarzt.'),
  (key: 'tetanus', name: 'Tetanus und Diphtherie', months: 120, ask: _vaccines),
  (key: 'vaccines', name: 'Impfpass prüfen lassen', months: 120, ask: _vaccines),
  (key: 'flu', name: 'Grippe-Impfung', months: null, ask: null),
  (key: 'tbe', name: 'FSME-Impfung', months: null, ask: null),
  (key: 'skin', name: 'Hautkrebs-Vorsorge', months: null, ask: null),
  (key: 'eyes', name: 'Augenarzt', months: null, ask: null),
  (key: 'blood', name: 'Blutabnahme', months: null, ask: null),
];

CheckupKind? kindNamed(String name) {
  final plain = name.trim().toLowerCase();
  return checkupKinds.where((k) => k.name.toLowerCase() == plain).firstOrNull;
}

String fullDate(String day) => '${dayAndMonth(day)} ${day.substring(0, 4)}';

String everyText(int months) => switch (months) {
  1 => 'jeden Monat',
  12 => 'jedes Jahr',
  _ when months % 12 == 0 => 'alle ${months ~/ 12} Jahre',
  _ => 'alle $months Monate',
};

String datesText(Checkup c, String? due) {
  final dates = [
    if (c.lastDay case final last?) 'zuletzt ${fullDate(last)}',
    if (due != null) 'wieder ab ${fullDate(due)}',
  ];
  if (dates.isEmpty) return 'Noch kein Datum';
  final line = dates.join(', ');
  return line[0].toUpperCase() + line.substring(1);
}

const labFoot = 'Das sind deine Einträge. Was sie bedeuten, klärst du mit deiner Praxis.';
const medsBeside =
    'Änderungen an Medikamenten stehen nur daneben. '
    'Ob das eine mit dem anderen zu tun hat, weiß die App nicht.';
const photoGone = 'Das Foto ist nicht mehr da.';
const mostPhotos = 5;

const labNames = [
  'Vitamin D', 'Vitamin B12', 'Folsäure', 'Ferritin', 'Eisen', 'Hämoglobin', 'Leukozyten', 'Thrombozyten', 'TSH', //
  'fT3', 'fT4', 'Blutzucker', 'HbA1c', 'Cholesterin', 'LDL', 'HDL', 'Triglyzeride', 'Kreatinin', 'GPT', 'GOT',
  'Gamma-GT', 'CRP', 'Natrium', 'Kalium', 'Medikamentenspiegel',
];
const labUnits = ['g/dl', 'mg/dl', 'mmol/l', 'µmol/l', 'ng/ml', 'pg/ml', 'µg/l', 'U/l', 'mU/l', '%', '/nl'];

const findingTitles = [
  'Arztbrief', 'Blutbild', 'EKG', 'Röntgen', 'MRT', 'Ultraschall', 'Augenarzt', 'Hautarzt', 'Krankenhaus', //
];

// dahinter der Schlüssel aus checkupKinds, wenn es dafür eine Vorlage gibt
const shotNames = <String, String?>{
  'Tetanus und Diphtherie': 'tetanus',
  'Keuchhusten': null,
  'Polio': null,
  'Masern': null,
  'Hepatitis A': null,
  'Hepatitis B': null,
  'FSME': 'tbe',
  'Grippe': 'flu',
  'Corona': null,
};

// so heißt die Auffrischung in der Vorsorge
({String title, String? preset}) boosterFor(String shot) {
  final key = nameKey(name: shot);
  final preset = shotNames.entries.where((e) => nameKey(name: e.key) == key).firstOrNull?.value;
  final kind = checkupKinds.where((k) => k.key == preset).firstOrNull;
  return (title: kind?.name ?? 'Impfung: $shot', preset: preset);
}

String amountText(LabValue v) => v.unit.isEmpty ? v.raw : '${v.raw}\u00a0${v.unit}';

String? rangeText(LabValue v) => switch ((v.refLow, v.refHigh)) {
  ('', '') => null,
  ('', final high) => 'Auf dem Befund: bis $high',
  (final low, '') => 'Auf dem Befund: ab $low',
  (final low, final high) => 'Auf dem Befund: $low bis $high',
};

// 1200 oder 1,2
String numberText(double n) => (n == n.roundToDouble() ? '${n.toInt()}' : '$n').replaceAll('.', ',');

// je Name eine Liste, nach dem Alphabet; oben steht jeweils der neueste Eintrag
List<List<LabRow>> byName(List<LabRow> rows) {
  final lists = <String, List<LabRow>>{};
  for (final r in rows) {
    lists.putIfAbsent(nameKey(name: r.value.name), () => []).add(r);
  }
  return [for (final key in lists.keys.toList()..sort()) lists[key]!];
}

// die Einheit des neuesten Werts zuerst
List<List<LabRow>> byUnit(List<LabRow> rows) {
  final lists = <String, List<LabRow>>{};
  for (final r in rows) {
    lists.putIfAbsent(nameKey(name: r.value.unit), () => []).add(r);
  }
  return [...lists.values];
}

String findingLine(Finding f) => [
  fullDate(f.day),
  if (f.place.isNotEmpty) f.place,
  switch (findingPhotos(f).length) {
    0 => null,
    1 => '1\u00a0Foto',
    final n => '$n\u00a0Fotos',
  },
].nonNulls.join(' · ');

// „eingetragen“, weil startDay der Tag des Eintragens ist, nicht der ersten Einnahme
String medMarkText(MedMark m) {
  final name = m.med.name;
  if (m.change case final change?) return '$name von ${doseChangeStep(change)}';
  if (m.stopped) return '$name abgesetzt';
  return m.med.restartOf == null ? '$name eingetragen' : '$name wieder eingetragen';
}

bool isQuiet(Checkup c, String day) => c.quietUntil != null && c.quietUntil!.compareTo(day) > 0;

// der Zahnarzt ab Werk ohne Datum ist noch kein Eintrag
bool healthEmpty(List<Checkup> all) => all.every((c) => c.preset == dentist && c.lastDay == null && c.nextDay == null);

// noted: außer der Vorsorge steht etwas in der Akte
String healthLine(List<Checkup> all, String day, {required bool noted}) => switch (healthEmpty(all) && !noted) {
  true => 'Noch leer',
  _ when nextCheckup(all: [for (final c in all) checkupFact(c)], today: day) != null => 'Etwas steht an',
  _ => 'Nichts dran',
};

// an einer unlesbaren Akte darf auf den anderen Seiten nichts hängen
Future<T?> _orNull<T>(Future<T?> Function() read) async {
  try {
    return await read();
  } catch (e) {
    logCause('Gesundheitsakte nicht gelesen', e);
    return null;
  }
}

// Kachel unter „Mehr“, null: kein Stand
Future<({String text, bool due})?> healthStatus(AppDb db, String day) => _orNull(() async {
  if (!(await db.prefs()).healthOn) return (text: 'Aus', due: false);
  final text = healthLine(await db.liveCheckups(), day, noted: await db.healthNoted());
  return (text: text, due: text == 'Etwas steht an');
});

typedef CheckupAsk = ({String id, String text});

// Kandidat für „Heute“, null heißt keine Zeile; eigene Titel stehen dort nie
Future<CheckupAsk?> checkupAsk(AppDb db, String day) => _orNull(() async {
  if (!(await db.prefs()).healthOn) return null;
  final all = await db.liveCheckups();
  final id = nextCheckup(all: [for (final c in all) checkupFact(c)], today: day);
  if (id == null) return null;
  final preset = all.firstWhere((c) => c.id == id).preset;
  return (id: id, text: checkupKinds.where((k) => k.key == preset).firstOrNull?.ask ?? _something);
});

// für den Hinweis auf „Heute“ nach dem Einspielen
Future<String> restoredText(AppDb db) async {
  const back = 'Deine Einträge sind wieder da.';
  if (!(await db.prefs()).healthOn) return back;
  return switch (await _orNull(() async => healthEmpty(await db.liveCheckups()) && !await db.healthNoted())) {
    null => back,
    true => '$back In der Gesundheitsakte steht noch nichts.',
    false => 'Deine Einträge sind wieder da, auch die Gesundheitsakte.',
  };
}
