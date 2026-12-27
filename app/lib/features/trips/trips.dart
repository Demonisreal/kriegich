import '../../data/db.dart';
import '../../data/trips.dart';
import '../../jam/jam.dart' show JamStand;
import '../../src/rust/api/trip.dart';
import '../../src/rust/api/wake.dart' show WakeSlot;
import '../../src/rust/api/weather.dart' show DayWeather;
import '../../weather/weather.dart' show Place;
import '../tasks/labels.dart' show clock;
import '../today/today.dart' show dateLabel, nextDay;

const tripsHeading = 'Losgehen';
const tripsOff = 'Aus heißt: keine Wege in Heute und keine Meldung vor dem Losgehen. Geplantes bleibt gespeichert.';
const noTrips = 'Nichts geplant';

const tripTitles = [
  'Arztpraxis',
  'Therapie',
  'Arbeit',
  'Amt',
  'Bahnhof',
  'Sport',
  'Freunde besuchen',
  'Familie besuchen',
  'Einkaufen',
  'Friseur',
];
const umbrella = 'Regenschirm';
const tripItems = [
  'Schlüssel',
  'Handy',
  'Geldbeutel',
  'Krankenkassenkarte',
  'Ausweis',
  'Fahrkarte',
  'Kopfhörer',
  'Ladekabel',
  'Wasserflasche',
  'Snack',
  'Medikamente',
  'Taschentücher',
  umbrella,
  'Brille',
  'Unterlagen',
  'Überweisung',
  'Meine Fragen',
  'Geschenk',
];

typedef DayWeatherOf = DayWeather? Function(String day);

typedef TripTimes = ({DateTime start, DateTime? breakfast, DateTime leave, DateTime pack, bool fromBed});

DateTime _local(int ms) => DateTime.fromMillisecondsSinceEpoch(ms);

TripFact tripFact(Trip t) => TripFact(
  id: t.id,
  atMs: t.at.millisecondsSinceEpoch,
  way: t.wayMin,
  ready: t.readyMin,
  breakfast: t.breakfastMin,
  buffer: t.bufferMin,
);

// Minuten früher wegen Stau; Wecker und Weg selbst rechnen ohne sie
int jamMin(Trip t, Map<String, JamStand> jams, DateTime now) => switch (jams[t.id]) {
  final jam? when now.isBefore(jam.until) => jam.shift,
  _ => 0,
};

// die Aufstehzeit bleibt, solange das Losgehen nicht davor liegt
TripTimes earlier(TripTimes t, int min) {
  final by = Duration(minutes: min);
  final leave = t.leave.subtract(by);
  final start = leave.isBefore(t.start) ? leave : t.start;
  final eat = t.breakfast?.subtract(by);
  return (
    start: start,
    breakfast: eat != null && eat.isBefore(start) ? null : eat,
    leave: leave,
    pack: t.pack,
    fromBed: t.fromBed,
  );
}

TripTimes tripTimes(TripFact trip, String timeZone) {
  final s = tripSteps(trip: trip, timeZone: timeZone);
  return (
    start: _local(s.startMs),
    breakfast: s.breakfastMs == null ? null : _local(s.breakfastMs!),
    leave: _local(s.leaveMs),
    pack: _local(s.packMs),
    fromBed: s.fromBed,
  );
}

String clockOf(DateTime at) => clock(at.hour * 60 + at.minute);

String dateOf(DateTime at) => DateTime.utc(at.year, at.month, at.day).toIso8601String().substring(0, 10);

// nach dem Kalender, nicht nach dem App-Tag: 02:40 heute Nacht ist morgen
String dayWord(DateTime at, DateTime now) {
  final day = dateOf(at), today = dateOf(now);
  return day == today
      ? 'Heute'
      : day == nextDay(today)
      ? 'Morgen'
      : dateLabel(day);
}

String onDay(DateTime at, DateTime now) {
  final day = dayWord(at, now);
  return const {'Heute', 'Morgen'}.contains(day) ? day.toLowerCase() : 'am $day';
}

// nur was noch kommt; was vorbei ist, steht nirgends
List<({DateTime at, String what})> stepsAhead(TripTimes t, DateTime now) => [
  for (final (at, what) in [
    (t.start, t.fromBed ? 'Aufstehen' : 'Fertigmachen'),
    if (t.breakfast case final eat?) (eat, 'Frühstück'),
    (t.leave, 'Los'),
  ])
    if (at.isAfter(now)) (at: at, what: what),
];

// was jetzt noch geht, null solange nichts begonnen hat
String? tripNow(TripFact trip, TripTimes t, DateTime now, {int jam = 0}) {
  if (now.isBefore(t.start)) return null;
  if (t.breakfast case final eat? when !now.isBefore(eat) && now.isBefore(t.leave)) {
    return 'Jetzt ist Zeit fürs Frühstück. Etwas auf die Hand geht auch.';
  }
  if (now.isBefore(t.leave)) return 'Jetzt ist Zeit zum Fertigmachen. Das Nötigste reicht.';
  final latest = t.leave.add(Duration(minutes: trip.buffer));
  // in der letzten Minute selbst ist es noch pünktlich
  if (now.difference(latest).inMinutes <= 0) {
    return trip.buffer == 0
        ? 'Jetzt ist Zeit zum Losgehen.'
        : 'Losgehen bis ${clockOf(latest)} reicht noch. Dafür ist der Puffer da.';
  }
  final there = now.add(Duration(minutes: trip.way + jam));
  // auf fünf Minuten, sonst zählte die Zahl jede Minute hoch
  final about = there.add(Duration(minutes: (5 - there.minute % 5) % 5));
  return 'Noch zu Hause? Gehst du jetzt los, bist du gegen ${clockOf(about)} da. '
      'Wenn du magst, sag kurz Bescheid.';
}

String? ringText(TripFact trip, TripTimes t, List<WakeSlot> slots, String timeZone, DateTime now) {
  // slots reichen acht Tage weit
  if (!t.fromBed || !t.start.isAfter(now) || t.start.difference(now) > const Duration(days: 7)) return null;
  return switch (tripRing(trip: trip, slots: slots, timeZone: timeZone)) {
    null => 'Bis dahin klingelt kein Wecker.',
    TripRing(:final atMs, late_: false) => 'Dein Wecker klingelt um ${clockOf(_local(atMs))}. Passt.',
    TripRing(:final atMs) => 'Dein Wecker klingelt erst um ${clockOf(_local(atMs))}.',
  };
}

String tripRowKey(String id) => 'trip-row:$id';

NextTrip? tripDue(List<Trip> trips, Setting prefs, DateTime now) => nextTrip(
  trips: [for (final t in trips) tripFact(t)],
  nowMs: now.millisecondsSinceEpoch,
  timeZone: prefs.timeZone,
  dayStartMin: prefs.dayStartMin,
);

// ohne die, deren Zeile Mika für heute geschlossen hat
List<Trip> shownTrips(List<Trip> trips, Set<String> closed) => [
  for (final t in trips)
    if (!closed.contains(tripRowKey(t.id))) t,
];

String tripRowText(Trip trip, NextTrip due, DateTime now, {int jam = 0}) {
  final at = _local(due.leaveMs).subtract(Duration(minutes: jam));
  if (jam > 0 && !at.isAfter(now)) return 'Am besten jetzt los: ${trip.title}';
  final leave = clockOf(at);
  if (!due.tomorrow) return 'Los um $leave: ${trip.title}';
  final there = clockOf(trip.at);
  return there == leave ? 'Morgen los um $leave: ${trip.title}' : 'Morgen, $there ${trip.title}: Los um $leave.';
}

// der Stand im Seitenkopf und auf der Kachel, trips nach Zeit sortiert und noch nicht vorbei
String tripLine(List<Trip> trips, Setting prefs, DateTime now, {Map<String, JamStand> jams = const {}}) {
  if (trips.isEmpty) return noTrips;
  final leaves = [
    for (final t in trips)
      if (tripTimes(tripFact(t), prefs.timeZone).leave case final own when own.isAfter(now))
        own.subtract(Duration(minutes: jamMin(t, jams, now))),
  ];
  if (leaves.isEmpty) return '${dayWord(trips.first.at, now)} um ${clockOf(trips.first.at)}';
  final next = leaves.reduce((a, b) => b.isBefore(a) ? b : a);
  return next.isAfter(now) ? '${dayWord(next, now)} los um ${clockOf(next)}' : 'Am besten jetzt los';
}

Future<({String text, bool due})> tripStatus(
  AppDb db,
  String day, {
  required DateTime now,
  Map<String, JamStand> jams = const {},
}) async {
  final prefs = await db.prefs();
  if (!prefs.tripsOn) return (text: 'Aus', due: false);
  final trips = await db.tripsAfter(now);
  final closed = await db.dismissedHints(day);
  return (text: tripLine(trips, prefs, now, jams: jams), due: tripDue(shownTrips(trips, closed), prefs, now) != null);
}

typedef TripPrefill = ({
  int way,
  int ready,
  int breakfast,
  int buffer,
  bool known,
  List<String> items,
  List<String> roads,
  Place? to,
});

// was für dieses Ziel vorgeschlagen wird, solange niemand daran gedreht hat
TripPrefill prefill(String title, DateTime at, List<WayRow> ways, List<Trip> last, String timeZone) {
  final way = ways.where((w) => sameWay(w.name, title)).firstOrNull;
  final minutes = way?.minutes ?? last.firstOrNull?.wayMin ?? 30;
  final ready = last.firstOrNull?.readyMin ?? 45;
  final buffer = last.firstOrNull?.bufferMin ?? 10;
  bool early(TripFact t) => tripTimes(t, timeZone).fromBed;
  // nachmittags steht dort 0, das soll am nächsten Morgen nicht gelten
  final breakfast = last.where((t) => early(tripFact(t))).firstOrNull?.breakfastMin ?? 20;
  final plain = TripFact(
    id: '',
    atMs: at.millisecondsSinceEpoch,
    way: minutes,
    ready: ready,
    breakfast: 0,
    buffer: buffer,
  );
  return (
    way: minutes,
    ready: ready,
    breakfast: early(plain) ? breakfast : 0,
    buffer: buffer,
    known: way != null,
    items: way == null ? const [] : wayItems(way),
    roads: way == null ? const [] : wayRoads(way),
    to: way == null ? null : wayPlace(way),
  );
}
