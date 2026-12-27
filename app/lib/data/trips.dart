import 'dart:convert';

import 'package:drift/drift.dart';

import '../weather/weather.dart' show Place;
import 'db.dart';
import 'money.dart' show calendarDay;

typedef PackItem = ({String name, bool done});

List<PackItem> packList(String json) => [
  for (final e in (jsonDecode(json) as List).cast<Map<String, dynamic>>())
    (name: e['name'] as String, done: e['done'] as bool),
];

String packJson(Iterable<PackItem> items) => jsonEncode([
  for (final (:name, :done) in items) {'name': name, 'done': done},
]);

List<String> wayItems(WayRow way) => (jsonDecode(way.items) as List).cast<String>();

// Autobahnen am Weg und ungefähr wohin, für die Stauwarnung
typedef Drive = ({List<String> roads, Place? to});

List<String> wayRoads(WayRow way) => (jsonDecode(way.roads) as List).cast<String>();

Place? wayPlace(WayRow way) => switch (way.place) {
  null => null,
  final json => switch (jsonDecode(json) as Map<String, dynamic>) {
    final p => (
      name: p['name'] as String,
      region: p['region'] as String,
      country: p['country'] as String,
      lat: (p['lat'] as num).toDouble(),
      lon: (p['lon'] as num).toDouble(),
    ),
  },
};

String _placeJson(Place p) =>
    jsonEncode({'name': p.name, 'region': p.region, 'country': p.country, 'lat': p.lat, 'lon': p.lon});

bool sameWay(String a, String b) => a.trim().toLowerCase() == b.trim().toLowerCase();

extension TripRows on AppDb {
  // Titel und Zeit kommen vom Termin; ist er gelöscht, fehlt auch der Weg
  Future<List<Trip>> tripsAfter(DateTime now) async {
    final rows = await (select(trips).join([
      leftOuterJoin(appointments, appointments.id.equalsExp(trips.appointmentId)),
    ])..where(trips.deletedAt.isNull() & appointments.deletedAt.isNull())).get();
    return [
      for (final r in rows)
        if ((r.readTable(trips), r.readTableOrNull(appointments)) case (final t, final a))
          a == null ? t : t.copyWith(title: a.title, at: a.at),
    ].where((t) => t.at.isAfter(now)).toList()..sort((a, b) {
      final byTime = a.at.compareTo(b.at);
      return byTime != 0 ? byTime : a.id.compareTo(b.id);
    });
  }

  // Wege, die zu einer Reise gehören; nur die eine Spalte, sonst nimmt eine kaputte Reise alle Wege mit
  Future<Set<String>> journeyTrips() async => {
    ...await (selectOnly(journeys)
          ..addColumns([journeys.tripId])
          ..where(journeys.tripId.isNotNull()))
        .map((row) => row.read(journeys.tripId)!)
        .get(),
  };

  Future<Set<String>> _outingWays() async => {
    ...await (selectOnly(outings)
          ..addColumns([outings.tripId])
          ..where(outings.tripId.isNotNull()))
        .map((row) => row.read(outings.tripId)!)
        .get(),
  };

  // die zuletzt angelegten zuerst, für die Vorbelegung; Reisen und Ausflüge sind keine gewöhnlichen Wege
  Future<List<Trip>> lastTrips() async {
    final away = {...await journeyTrips(), ...await _outingWays()};
    return (select(trips)
          ..where((t) => t.deletedAt.isNull() & t.id.isNotIn(away))
          ..orderBy([(t) => OrderingTerm.desc(t.id)])
          ..limit(20))
        .get();
  }

  Future<List<WayRow>> liveWays() =>
      (select(ways)
            ..where((w) => w.deletedAt.isNull())
            ..orderBy([(w) => OrderingTerm.asc(w.id)]))
          .get();

  // merkt sich Minuten, Liste und Autobahnen für das Ziel; fresh ist die Kennung eines neuen Wegs vom Ausflug
  Future<Future<void> Function()> saveTrip(
    TripsCompanion trip, {
    Drive? drive,
    String? fresh,
    bool guessedDrive = false,
  }) => transaction(() async {
    final appointment = trip.appointmentId.value;
    final before =
        await (select(trips)
              ..where(
                (t) =>
                    t.deletedAt.isNull() &
                    (trip.id.present
                        ? t.id.equals(trip.id.value)
                        : appointment == null
                        ? const Constant(false)
                        : t.appointmentId.equals(appointment)),
              )
              ..limit(1))
            .getSingleOrNull();
    final now = DateTime.now();
    if (before != null && (await journeyTrips()).contains(before.id)) {
      Future<void> set(int ready, int breakfast) => (update(trips)..where((t) => t.id.equals(before.id))).write(
        TripsCompanion(readyMin: Value(ready), breakfastMin: Value(breakfast), updatedAt: Value(DateTime.now())),
      );
      await set(trip.readyMin.value, trip.breakfastMin.value);
      return () => set(before.readyMin, before.breakfastMin);
    }
    final outing = before == null
        ? null
        : await (select(outings)
                ..where((o) => o.tripId.equals(before.id) & o.deletedAt.isNull())
                ..limit(1))
              .getSingleOrNull();
    final timed = before != null && trip.wayMin.value != before.wayMin;
    // ein Ausflug mit geschätzter Fahrt bleibt geschätzt, bis jemand die Minuten ändert
    final rough = guessedDrive || outing != null && !outing.driveOwn && !timed;
    final wayBefore = (await liveWays()).where((w) => sameWay(w.name, trip.title.value)).firstOrNull;
    final wayId = wayBefore?.id ?? newId();
    await into(ways).insertOnConflictUpdate(
      WaysCompanion.insert(
        id: wayId,
        name: wayBefore?.name ?? trip.title.value,
        minutes: rough ? wayBefore?.minutes ?? trip.wayMin.value : trip.wayMin.value,
        // die Packliste eines Ausflugs ersetzt keine gemerkte
        items: wayBefore != null && (outing != null || fresh != null)
            ? Value(wayBefore.items)
            : Value(jsonEncode([for (final i in packList(trip.items.value)) i.name])),
        roads: drive == null ? const Value.absent() : Value(jsonEncode(drive.roads)),
        place: drive == null ? const Value.absent() : Value(drive.to == null ? null : _placeJson(drive.to!)),
        updatedAt: now,
      ),
    );
    final id = before?.id ?? fresh ?? newId();
    await into(trips).insertOnConflictUpdate(trip.copyWith(id: Value(id), wayId: Value(wayId), updatedAt: Value(now)));
    if (outing != null) {
      // der Titel bleibt, sonst hieße die Burg wie der umbenannte Weg
      final moved = outing.copyWith(
        day: calendarDay(trip.at.value),
        driveOwn: outing.driveOwn || timed && !guessedDrive,
      );
      if (moved != outing) await update(outings).replace(moved.copyWith(updatedAt: now));
    }
    return () => transaction(() async {
      await (before == null ? dropTrip(id) : update(trips).replace(before));
      await (wayBefore == null
          ? (update(ways)..where((w) => w.id.equals(wayId))).write(
              WaysCompanion(deletedAt: Value(DateTime.now()), updatedAt: Value(DateTime.now())),
            )
          : update(ways).replace(wayBefore));
      if (outing != null) await update(outings).replace(outing.copyWith(updatedAt: DateTime.now()));
    });
  });

  Future<void> dropTrip(String id, {bool deleted = true}) {
    final now = DateTime.now();
    return (update(trips)..where((t) => t.id.equals(id))).write(
      TripsCompanion(deletedAt: Value(deleted ? now : null), updatedAt: Value(now)),
    );
  }

  Future<void> packItem(String id, String name, {required bool done}) => transaction(() async {
    final row = await (select(trips)..where((t) => t.id.equals(id))).getSingle();
    await (update(trips)..where((t) => t.id.equals(id))).write(
      TripsCompanion(
        items: Value(packJson([for (final i in packList(row.items)) i.name == name ? (name: name, done: done) : i])),
        updatedAt: Value(DateTime.now()),
      ),
    );
  });
}
