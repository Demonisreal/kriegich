import 'package:flutter/services.dart' show rootBundle;
import 'package:material_ui/material_ui.dart' show IconData, Icons;

import '../../data/db.dart';
import '../../data/money.dart' show calendarDay;
import '../../data/outing_tables.dart';
import '../../data/outings.dart';
import '../../data/trips.dart' show PackItem;
import '../../src/rust/api/outing.dart';
import '../../weather/weather.dart';
import '../money/amounts.dart' show euros;
import '../tasks/labels.dart' show clock, dayShort;
import '../today/today.dart' show daysBefore, weekdayOf;
import '../trips/trips.dart' show tripFact;

const outingHeading = 'Ausflug';
const outingOff =
    'Aus heißt: keine Vorschläge für Ausflüge und hier kein geplanter Tag. Der Weg in „Losgehen“ bleibt, '
    'alles andere auch.';
const noOuting = 'Nichts geplant';
const doorRound = 'Runde ab der Haustür';
const canceledText = 'Abgesagt. Das Ziel ist gemerkt.';

const energyNames = {1: 'wenig', 2: 'etwas', 3: 'viel'};
const costNames = {0: 'nichts', 1: 'wenig', 2: 'egal'};

const wishNames = {
  SpotWish.any: 'egal',
  SpotWish.view: 'Aussicht',
  SpotWish.castle: 'Burg oder Schloss',
  SpotWish.lake: 'See',
  SpotWish.animals: 'Tiere',
  SpotWish.museum: 'Museum',
  SpotWish.garden: 'Garten oder Park',
  SpotWish.cave: 'Höhle',
  SpotWish.loop: 'Rundweg',
};

const foodNames = {
  OutingFood.take: 'Etwas mitnehmen',
  OutingFood.there: 'Dort etwas holen',
  OutingFood.home: 'Danach zu Hause',
};

IconData kindIcon(SpotKind? kind) => switch (kind) {
  SpotKind.view || SpotKind.tower => Icons.landscape_rounded,
  SpotKind.waterfall => Icons.water_drop_rounded,
  SpotKind.castle || SpotKind.palace => Icons.castle_rounded,
  SpotKind.cave => Icons.flashlight_on_rounded,
  SpotKind.garden => Icons.local_florist_rounded,
  SpotKind.park => Icons.park_rounded,
  SpotKind.lake => Icons.water_rounded,
  SpotKind.museum => Icons.museum_rounded,
  SpotKind.zoo || SpotKind.animalHouse => Icons.pets_rounded,
  null => Icons.place_rounded,
};

Future<OutingSpots?>? _spots;

// einmal je App-Start; scheitert das Lesen, geht es beim nächsten Öffnen wieder los
Future<OutingSpots?> loadSpots() async {
  final reading = _spots ??= rootBundle
      .load('assets/outing/ziele.txt')
      .then((file) => OutingSpots.read(file: file.buffer.asUint8List(file.offsetInBytes, file.lengthInBytes)));
  try {
    final spots = await reading;
    if (spots == null) _spots = null;
    return spots;
  } catch (_) {
    _spots = null;
    rethrow;
  }
}

List<String> weekFrom(DateTime now) => [for (var i = 0; i < 7; i++) daysBefore(calendarDay(now), -i)];

// „Sa 26.12.“, geschützt
String shortDate(String day) {
  final d = DateTime.parse(day);
  String two(int n) => '$n'.padLeft(2, '0');
  return '${dayShort[d.weekday - 1]}\u00a0${two(d.day)}.${two(d.month)}.';
}

OutingSky? skyOf(DayAhead? d) => d == null ? null : OutingSky(max: d.max, rain: d.rain, code: d.code, gusts: d.gusts);

// ob es stürmt, weiß Rust; ohne Regen gefragt bleibt nur das übrig
bool _storm({int? code, double? gusts}) => outingTipped(
  indoors: false,
  sky: OutingSky(rain: false, code: code, gusts: gusts),
);

bool stormy(DayAhead d) => _storm(code: d.code, gusts: d.gusts);

String? skyWord(DayAhead d) {
  if (stormy(d)) {
    return switch (d.code) {
      // gefrierender Regen nach WMO
      56 || 57 || 66 || 67 => 'Glätte',
      final code => _storm(code: code) ? 'Gewitter' : 'Sturm',
    };
  }
  if (outingTipped(indoors: false, sky: skyOf(d))) {
    // Schnee und Schneeschauer nach WMO
    return switch (d.code) {
      71 || 73 || 75 || 77 || 85 || 86 => 'Schnee',
      _ => 'Regen',
    };
  }
  return d.rain == null && d.code == null ? null : 'trocken';
}

// „trocken, 11°“, null ohne Vorhersage
String? skyLine(DayAhead? d, {bool spoken = false}) {
  if (d == null) return null;
  final words = [?skyWord(d), if (d.max case final max?) '${max.round()}${spoken ? ' Grad' : '°'}'];
  return words.isEmpty ? null : words.join(', ');
}

// „50 Minuten“, „1 Stunde 20 Minuten“, die Zahl steht nie allein am Zeilenende
String spanText(int minutes) => [
  if (minutes >= 60) '${minutes ~/ 60}\u00a0${minutes ~/ 60 == 1 ? 'Stunde' : 'Stunden'}',
  if (minutes % 60 != 0) '${minutes % 60}\u00a0Minuten',
].join(' ');

String kmText(double km) => '${km < 1 ? 1 : km.round()}\u00a0km';

// zwei Runden, die gleich lang heißen, wären zwei gleiche Knöpfe
Map<String, double> loopLengths(List<SpotLoop> loops) {
  final kms = <String, double>{};
  for (final l in loops) {
    kms.putIfAbsent(kmText(l.km), () => l.km);
  }
  return kms;
}

String wholeEuros(int cents) => cents % 100 == 0 ? '${cents ~/ 100}\u00a0€' : euros(cents);

String entryLine(OutingSpot spot) => switch (spot.entry) {
  SpotEntry.free => 'Eintritt frei',
  SpotEntry.paid => 'Kostet Eintritt, der Preis steht nicht da',
  null => 'Eintritt: steht nicht da',
};

String _hour(int min) => min % 60 == 0 ? '${min ~/ 60}' : clock(min);

String hoursLine(OutingSpots spots, OutingSpot spot, String day) {
  final open = spots.openOn(id: spot.id, day: day);
  final on = '${weekdayOf(day).toLowerCase()}s';
  return switch (spot.hours) {
    SpotHours.week when open != null && open.isEmpty => 'Laut OpenStreetMap an dem Tag zu. An Feiertagen oft anders.',
    SpotHours.week when open != null =>
      'Laut OpenStreetMap $on von ${open.map((o) => '${_hour(o.from)} bis ${_hour(o.to)}').join(' und von ')} Uhr '
          'offen. An Feiertagen oft anders.',
    SpotHours.tricky when spot.web != null => 'Die Zeiten sind verzwickt. Schau auf der Webseite nach.',
    SpotHours.tricky => 'Die Zeiten sind verzwickt. Schau vorher nach.',
    _ => 'Öffnungszeiten stehen nicht da. Schau vorher kurz nach.',
  };
}

// Aussicht, Wasserfall, See und Park haben meist kein Tor
bool worthHours(OutingSpot spot) =>
    spot.hours != SpotHours.unknown ||
    spot.entry == SpotEntry.paid ||
    !const {SpotKind.view, SpotKind.waterfall, SpotKind.lake, SpotKind.park}.contains(spot.kind);

Uri? webOf(OutingSpot spot) => switch (Uri.tryParse(spot.web ?? '')) {
  final uri? when uri.isScheme('https') || uri.isScheme('http') => uri,
  _ => null,
};

String betterHome({required bool today}) => '${today ? 'Heute' : 'An dem Tag'} besser zu Hause.';

OutingMeal mealOf(OutingFood food) => OutingMeal.values.byName(food.name);

SpotKind? kindOf(OutingRow o) => SpotKind.values.asNameMap()[o.kind];

// was neu nötig ist, kommt dazu, was nur wegen vorher da war, geht; Eigenes, Gestrichenes und Haken bleiben
List<PackItem> repack(List<PackItem> had, List<String> before, List<String> after) {
  final byName = {for (final i in had) i.name: i};
  return [
    for (final name in after)
      if (byName[name] case final item?) item else if (!before.contains(name)) (name: name, done: false),
    for (final i in had)
      if (!before.contains(i.name) && !after.contains(i.name)) i,
  ];
}

// der kleinste Schritt bei „Dableiben“
const shortestStay = 15;

OutingPlan _planned(OutingRow o, Trip trip, String zone, int? setS, {required bool anyLight}) => outingPlan(
  ask: OutingPlanAsk(
    trip: tripFact(trip),
    stay: o.stayMin,
    meal: mealOf(o.food),
    loopKm: o.loopKm,
    indoors: anyLight,
    sunsetMs: setS == null ? null : setS * 1000,
  ),
  timeZone: zone,
);

// ob ein Ziel aus der Datei erst im Dunkeln erreicht wird; ein eigenes hängt nicht am Tageslicht
bool arrivesDark(OutingRow o, Trip trip, String zone, {int? setS}) =>
    !o.indoors &&
    o.spot != null &&
    _planned(o, trip, zone, setS, anyLight: false).backMs - trip.at.millisecondsSinceEpoch < shortestStay * 60000;

OutingPlan planOf(OutingRow o, Trip trip, String zone, {int? setS}) =>
    _planned(o, trip, zone, setS, anyLight: o.indoors || o.spot == null || arrivesDark(o, trip, zone, setS: setS));

// ohne Weg gibt es keine Uhrzeit, dann gilt der ganze Tag
bool stillAhead(OutingRow o, Trip? trip, String zone, DateTime now, {int? setS}) => trip == null
    ? o.day.compareTo(calendarDay(now)) >= 0
    : planOf(o, trip, zone, setS: setS).homeMs > now.millisecondsSinceEpoch;

String outingLine(OutingRow? next, String today) =>
    next == null ? noOuting : '${next.day == today ? 'Heute' : shortDate(next.day)}, ${next.title}';

// der Stand auf der Kachel, hervorgehoben nur am Tag selbst bis zur Rückkehr
Future<({String text, bool due})> outingStatus(AppDb db, DateTime now, {Weather? weather}) => db.transaction(() async {
  final prefs = await db.prefs();
  if (!prefs.outingsOn) return (text: 'Aus', due: false);
  final today = calendarDay(now);
  // wer erst nach Mitternacht heimkommt, ist noch unterwegs
  final from = daysBefore(today, 1);
  for (final o in await db.liveOutings()) {
    if (o.day.compareTo(from) < 0) continue;
    final trip = o.tripId == null ? null : await db.liveTrip(o.tripId!);
    if (!stillAhead(o, trip, prefs.timeZone, now, setS: weather?.dayAhead(o.day)?.setS)) continue;
    return (text: outingLine(o, today), due: o.day.compareTo(today) <= 0);
  }
  return (text: noOuting, due: false);
});
