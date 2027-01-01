import '../../data/db.dart';
import '../../data/energy.dart';
import '../../src/rust/api/energy.dart';
import '../money/amounts.dart';

const energyHeading = 'Strom und Heizung';
const energyOff = 'Aus heißt: keine Seite „Strom und Heizung“. Deine Zähler und Stände bleiben gespeichert.';

const kindNames = {MeterKind.power: 'Strom', MeterKind.gas: 'Gas', MeterKind.water: 'Wasser', MeterKind.heat: 'Wärme'};
const meterNames = ['Strom', 'Gas', 'Wasser', 'Warmwasser', 'Fernwärme', 'Keller'];
const unitNames = {MeterUnit.kwh: 'kWh', MeterUnit.mwh: 'MWh', MeterUnit.m3: 'm³'};

const notWorked = 'Das ließ sich gerade nicht ausrechnen.';
const standMissing = 'Tipp noch den Stand ein.';
const meantMissing = 'Tipp noch an, welche Zahl du meinst.';
const priceUnclear = 'Den Preis verstehe ich nicht ganz. Tipp ihn so: 34,50.';

String purposeName(MeterPurpose purpose, MeterKind kind) => switch (purpose) {
  MeterPurpose.daily => switch (kind) {
    MeterKind.gas => 'Nur Kochen',
    MeterKind.heat => 'Nur Warmwasser',
    _ => 'Haushalt',
  },
  MeterPurpose.heating => 'Heizen',
  MeterPurpose.both => 'Heizen und Warmwasser',
  MeterPurpose.unknown => 'Weiß ich nicht',
};

bool heats(MeterRow meter) => meter.purpose == MeterPurpose.heating || meter.purpose == MeterPurpose.both;

String standUnclear(MeterUnit? unit) =>
    'Den Stand verstehe ich nicht ganz. Tipp ihn so: ${unit == MeterUnit.mwh ? '12,345' : '44.620 oder 44.620,5'}.';

final _stand = RegExp(r'^(\d{1,8}|[1-9]\d{0,2}(?:\.\d{3}){1,2})(?:,(\d{1,3}))?$');
final _dotted = RegExp(r'^[1-9]\d{0,2}\.\d{3}$');

// Wärmezähler zeigen drei Stellen hinter dem Komma, 12.345 kann dort beides heißen
bool dotUnclear(String typed, MeterUnit? unit) => unit == MeterUnit.mwh && _dotted.hasMatch(typed.trim());

// Tausendstel; ein Punkt trennt nur Tausender, 8.123 sind über achttausend, 0.123 kann nur ein Komma sein
int? parseStand(String typed) {
  final found = _stand.firstMatch(typed.trim().replaceFirst(RegExp(r'^0\.'), '0,'));
  if (found == null) return null;
  return int.parse(found[1]!.replaceAll('.', '')) * 1000 + int.parse((found[2] ?? '').padRight(3, '0'));
}

// 34,50 mit places 3 ist 34500; bei Preisen ist ein Punkt ein Komma
int? parsePart(String typed, int places) {
  final found = RegExp(r'^\d{1,4}(?:[.,]\d{1,6})?$').firstMatch(typed.trim());
  if (found == null) return null;
  var tens = 1;
  for (var i = 0; i < places; i++) {
    tens *= 10;
  }
  return (double.parse(found[0]!.replaceAll(',', '.')) * tens).round();
}

// at least so viele Stellen hinter dem Komma, weitere nur, wenn dort etwas steht
String partText(int n, int places, {int least = 0}) {
  final digits = '$n'.padLeft(places + 1, '0');
  final cut = digits.length - places;
  var rest = digits.substring(cut);
  while (rest.length > least && rest.endsWith('0')) {
    rest = rest.substring(0, rest.length - 1);
  }
  final whole = thousands(int.parse(digits.substring(0, cut)));
  return rest.isEmpty ? whole : '$whole,$rest';
}

String standText(int n) => partText(n, 3);

String standsText(MeterReading stand, MeterUnit unit) => switch (stand.low) {
  null => '${standText(stand.high)}\u00a0${unitNames[unit]}',
  final low => 'HT ${standText(stand.high)} und NT ${standText(low)}\u00a0${unitNames[unit]}',
};

// ein Verbrauch mit „etwa“ davor, unter 10 mit einer Stelle hinter dem Komma
String aboutText(int n) => switch (n) {
  >= 100000 => thousands((n + 5000) ~/ 10000 * 10),
  >= 9950 => '${(n + 500) ~/ 1000}',
  >= 50 => partText((n + 50) ~/ 100, 1),
  _ => standText(n),
};

String perDayText(int n) => n >= 100000 ? thousands((n + 500) ~/ 1000) : aboutText(n);

String wholeEuros(int cents) => '${thousands((cents + 50) ~/ 100)}\u00a0€';

String rateText(MeterRate rate, MeterKind kind) {
  String one(int n) =>
      kind == MeterKind.water ? '${partText(n, 5, least: 2)}\u00a0€' : '${partText(n, 3, least: 2)}\u00a0ct';
  return switch (rate.low) {
    null => '${one(rate.high)} je\u00a0${kind == MeterKind.water ? 'm³' : 'kWh'}',
    final low => 'HT ${one(rate.high)}, NT ${one(low)} je\u00a0kWh',
  };
}

const _aloud = {
  'kWh': 'Kilowattstunden',
  'MWh': 'Megawattstunden',
  'm³': 'Kubikmeter',
  ' ct': ' Cent',
  '€': 'Euro',
  'HT ': 'Hochtarif ',
  'NT ': 'Niedertarif ',
};

// TalkBack liest „kWh“ sonst als Buchstaben
String aloud(String text) =>
    _aloud.entries.fold(text.replaceAll('\u00a0', ' '), (said, unit) => said.replaceAll(unit.key, unit.value));

String usedText(MeterView v) {
  final year = v.year!;
  return 'Etwa ${aboutText((year.high! + (year.low ?? 0)) ~/ 12)}\u00a0${unitNames[v.meter.unit]} im Monat.';
}

String monthText(MeterView v, String today) {
  final month = v.month;
  if (month == null) return notWorked;
  if (month.cents case final cents?) return 'Etwa ${wholeEuros(cents)} im Monat, übers Jahr gerechnet.';
  final quiet = month.quiet!;
  String day() => nearDay(quiet.day!, today);
  return switch (quiet.why) {
    EnergyWhy.noReading => 'Trag den ersten Stand ein.',
    EnergyWhy.odd => 'Der Stand vom ${day()} passt nicht zu den anderen. Schau kurz drauf.',
    EnergyWhy.early => [
      heats(v.meter) ? 'Heizen schwankt stark übers Jahr.' : 'Noch zu früh für eine Zahl.',
      quiet.day == null ? 'Mit einem neuen Stand geht es los.' : 'Mit einem Stand ab dem ${day()} geht es.',
    ].join(' '),
    EnergyWhy.old => 'Der letzte Stand ist vom ${day()}. Mit einem neuen kann ich wieder rechnen.',
    EnergyWhy.noHeatValue => '${usedText(v)} Für Euro fehlt mir der Brennwert von der Rechnung.',
    _ => '${usedText(v)} Für Euro fehlt mir der Preis.',
  };
}

String changeText(MeterView v, EnergyChange change, String today) {
  final since = 'Seit dem Stand vom ${nearDay(change.since, today)}';
  final word = change.less ? 'weniger' : 'mehr';
  if (heats(v.meter)) {
    return '$since ist es $word als sonst, die Jahreszeit ist schon abgezogen. Das Wetter kann trotzdem mitspielen.';
  }
  return '$since läuft $word durch als sonst: etwa ${perDayText(change.now)}\u00a0${unitNames[v.meter.unit]} am Tag, '
      'üblich wären etwa ${perDayText(change.expected)}.';
}

String sheetNames(Iterable<MeterView> views) => views.map((v) => v.meter.title).join(', ');

String countText(EnergySettled year, int cents) => switch (year.count) {
  0 => 'Gerechnet ohne Abschlag.',
  1 => 'Gerechnet mit einem Abschlag, ${sumText(year.paid)}.',
  final n when year.paid == n * cents => 'Gerechnet mit $n Abschlägen zu ${sumText(cents)}.',
  final n => 'Gerechnet mit $n Abschlägen, zusammen ${sumText(year.paid)}.',
};

String sumText(int cents) => cents % 100 == 0 ? wholeEuros(cents) : euros(cents);

String settledText(EnergySettled year) => switch (year.verdict) {
  EnergyVerdict.fits => 'Der Abschlag passt ungefähr.',
  EnergyVerdict.short => 'Am Ende fehlen etwa ${wholeEuros(year.apart)}.',
  EnergyVerdict.left => 'Am Ende bleiben etwa ${wholeEuros(year.apart)} übrig.',
};

// warum es zum Abschlag noch nichts zu sagen gibt; nach einem neuen Betrag fragt die Karte selbst
String waitText(DealView deal, EnergyQuiet quiet, String today) {
  String day() => nearDay(quiet.day!, today);
  final meter = quiet.meter == null ? null : deal.meters[quiet.meter!];
  if (meter != null && meter.month?.cents == null) {
    return 'Bei „${meter.meter.title}“ fehlt noch etwas. Darum sage ich zum Abschlag noch nichts.';
  }
  final whose = deal.meters.length > 1 && meter != null ? ' von „${meter.meter.title}“' : '';
  return switch (quiet.why) {
    EnergyWhy.early when quiet.day != null => 'Ob der Abschlag reicht, weiß ich mit einem Stand$whose ab dem ${day()}.',
    EnergyWhy.early => 'Ob der Abschlag reicht, weiß ich mit einem neuen Stand$whose.',
    EnergyWhy.guessedStart =>
      'Der Stand auf der letzten Rechnung war geschätzt. '
          'Mit einem neuen Stand$whose kann ich sagen, ob der Abschlag reicht.',
    EnergyWhy.gap =>
      'Vom ${day()} bis ${nearDay(quiet.until!, today)} fehlt mir der Verbrauch$whose. '
          'Darum kann ich nicht sagen, ob der Abschlag reicht.',
    EnergyWhy.latePrice => 'Für den Anfang der Abrechnung fehlt mir der Preis$whose.',
    EnergyWhy.periodOver => 'Die Abrechnung bis ${day()} ist um. Ist die Rechnung da?',
    EnergyWhy.endFirst =>
      'Bei der Abrechnung liegt der letzte Tag nicht nach dem ersten. Schau kurz auf die beiden Tage.',
    EnergyWhy.cancelled => 'Der Abschlag ist zum ${fullDay(quiet.day!)} gekündigt. Welcher gehört jetzt dazu?',
    _ => notWorked,
  };
}

// der letzte abgelesene Stand über alle Zähler
String standLine(EnergyPage page) {
  if (page.meters.isEmpty) return 'Noch kein Zähler';
  final days = [
    for (final v in page.meters)
      for (final s in v.stands)
        if (s.mark != ReadingMark.guessed) s.day,
  ]..sort();
  return days.isEmpty ? 'Noch kein Stand' : 'Stand vom ${nearDay(days.last, page.day)}';
}

// Stand der Kachel, nie ein Betrag
Future<String> energyStatus(AppDb db, {required DateTime now}) async =>
    (await db.prefs()).energyOn ? standLine(await db.energyPage(now)) : 'Aus';
