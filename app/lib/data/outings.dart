import 'package:drift/drift.dart';

import '../src/rust/api/outing.dart';
import '../weather/weather.dart' show Place;
import 'db.dart';
import 'money.dart' show Undo;
import 'outing_tables.dart';
import 'trips.dart';

typedef SeenSpot = ({String spot, String title});

String _plain(String title) => title.trim().toLowerCase();

extension OutingRows on AppDb {
  Stream<void> get outingChanges => tableUpdates(
    TableUpdateQuery.onAllTables([
      settings,
      outings,
      outingMarks,
      trips,
      ways,
      appointments,
      ideas,
      moods,
      smallViews,
      balances,
      expenses,
      moneyItems,
      hintsDismissed,
    ]),
  );

  Future<List<OutingRow>> liveOutings() =>
      (select(outings)
            ..where((o) => o.deletedAt.isNull() & o.canceledAt.isNull())
            ..orderBy([(o) => OrderingTerm.asc(o.day), (o) => OrderingTerm.asc(o.id)]))
          .get();

  Future<OutingRow?> outing(String id) =>
      (select(outings)..where((o) => o.id.equals(id) & o.deletedAt.isNull() & o.canceledAt.isNull())).getSingleOrNull();

  Future<OutingRow?> outingOf(String tripId) =>
      (select(outings)
            ..where((o) => o.tripId.equals(tripId) & o.deletedAt.isNull() & o.canceledAt.isNull())
            ..limit(1))
          .getSingleOrNull();

  Future<Trip?> liveTrip(String id) =>
      (select(trips)..where((t) => t.id.equals(id) & t.deletedAt.isNull())).getSingleOrNull();

  // Kennung des Ausflugs je Weg
  Future<Map<String, String>> outingTrips() async => {for (final o in await liveOutings()) ?o.tripId: o.id};

  // aufgehoben heißt: die Marke steht noch in der Zeile, aber mit deleted_at
  Future<List<OutingMarkRow>> spotMarks(SpotMark mark) =>
      (select(outingMarks)
            ..where((m) => m.mark.equalsValue(mark) & m.deletedAt.isNull())
            ..orderBy([(m) => OrderingTerm.asc(m.title)]))
          .get();

  // ohne Wege, deren Minuten nur ein Ausflug geschätzt hat; die Titel sind klein geschrieben
  Future<Map<String, int>> knownDrives() async {
    final planned = {for (final o in await select(outings).get()) ?o.tripId: o};
    final sure = <String>{}, guessed = <String>{}, names = <String>{};
    for (final t in await select(trips).get()) {
      final o = planned[t.id];
      final rough = o != null && !o.driveOwn && o.wentAt == null;
      if (t.wayId case final way?) (rough ? guessed : sure).add(way);
      // umbenannt sagt der Weg nichts mehr über das Ziel
      if (o != null && (rough || !sameWay(t.title, o.title))) names.add(_plain(o.title));
    }
    bool open(WayRow w) => guessed.contains(w.id) || names.contains(_plain(w.name));
    return {
      for (final w in await liveWays())
        if (sure.contains(w.id) || !open(w)) _plain(w.name): w.minutes,
    };
  }

  // today nach dem Kalender
  Future<List<SpotNote>> spotNotes(String today) async {
    final drives = await knownDrives();
    return [
      for (final m in await select(outingMarks).get())
        SpotNote(
          spot: m.spot,
          saved: m.deletedAt == null && m.mark == SpotMark.saved,
          hidden: m.deletedAt == null && m.mark == SpotMark.hidden,
          ownDrive: drives[_plain(m.title)],
          shown: m.shownOn,
        ),
      for (final o in await select(outings).get())
        if (o.spot case final spot?)
          SpotNote(
            spot: spot,
            saved: false,
            hidden: false,
            visited: o.deletedAt == null && o.canceledAt == null && o.day.compareTo(today) < 0 ? o.day : null,
            ownDrive: drives[_plain(o.title)],
          ),
    ];
  }

  Future<void> markShown(Iterable<SeenSpot> seen, String today) => transaction(() async {
    final since = {for (final m in await select(outingMarks).get()) m.spot: m.shownOn};
    for (final (:spot, :title) in seen) {
      final day = outingMarkShown(before: since[spot], today: today);
      if (day == since[spot]) continue;
      await into(outingMarks).insertOnConflictUpdate(
        OutingMarksCompanion.insert(spot: spot, title: title, shownOn: Value(day), updatedAt: DateTime.now()),
      );
    }
  });

  // null hebt die Marke auf
  Future<Undo> markSpot(SeenSpot at, SpotMark? mark) => transaction(() async {
    final before = await (select(outingMarks)..where((m) => m.spot.equals(at.spot))).getSingleOrNull();
    final had = before?.deletedAt == null ? before?.mark : null;
    if (mark == had) return () async {};
    await _writeMark(at, mark);
    return () => _writeMark(at, had);
  });

  Future<void> _writeMark(SeenSpot at, SpotMark? mark) {
    final now = DateTime.now();
    return into(outingMarks).insertOnConflictUpdate(
      OutingMarksCompanion.insert(
        spot: at.spot,
        title: at.title,
        mark: mark == null ? const Value.absent() : Value(mark),
        deletedAt: Value(mark == null ? now : null),
        updatedAt: now,
      ),
    );
  }

  // ohne trip gibt es keinen Weg; to nur bei einem eigenen Ziel
  Future<Undo> planOuting(OutingsCompanion plan, {TripsCompanion? trip, Place? to}) => transaction(() async {
    final id = plan.id.value;
    final before = await (select(outings)..where((o) => o.id.equals(id))).getSingleOrNull();
    final undos = <Undo>[];
    final old = before?.tripId == null ? null : await liveTrip(before!.tripId!);
    String? tripId;
    if (trip != null) {
      tripId = old?.id ?? newId();
      final way = (await liveWays()).where((w) => sameWay(w.name, plan.title.value)).firstOrNull;
      undos.add(
        await saveTrip(
          trip.copyWith(id: Value(tripId)),
          fresh: tripId,
          guessedDrive: !plan.driveOwn.value,
          // heißt der Weg inzwischen anders, bleibt der Ort des anderen Wegs, wie er ist
          drive: !sameWay(trip.title.value, plan.title.value)
              ? null
              : (
                  roads: way == null ? const [] : wayRoads(way),
                  to: plan.spot.value == null
                      ? to ?? (way == null ? null : wayPlace(way))
                      : (
                          name: plan.title.value,
                          region: '',
                          country: '',
                          lat: _near(plan.lat.value!),
                          lon: _near(plan.lon.value!),
                        ),
                ),
        ),
      );
    } else if (old != null) {
      await dropTrip(old.id);
      undos.add(() => dropTrip(old.id, deleted: false));
    }
    await into(outings).insertOnConflictUpdate(plan.copyWith(tripId: Value(tripId), updatedAt: Value(DateTime.now())));
    if (plan.spot.value case final spot?) {
      await (update(outingMarks)..where((m) => m.spot.equals(spot) & m.shownOn.isNotNull())).write(
        OutingMarksCompanion(shownOn: const Value(null), updatedAt: Value(DateTime.now())),
      );
    }
    return () => transaction(() async {
      for (final undo in undos.reversed) {
        await undo();
      }
      final now = DateTime.now();
      before == null
          ? await _writeOuting(id, OutingsCompanion(deletedAt: Value(now)))
          : await update(outings).replace(before.copyWith(updatedAt: now));
    });
  });

  // das Ziel bleibt gemerkt, der Weg in „Losgehen“ fällt mit aus
  Future<Undo> cancelOuting(String id) => transaction(() async {
    final row = await (select(outings)..where((o) => o.id.equals(id))).getSingle();
    await _writeOuting(id, OutingsCompanion(canceledAt: Value(DateTime.now())));
    if (row.tripId case final trip?) await dropTrip(trip);
    final unmark = row.spot == null ? null : await markSpot((spot: row.spot!, title: row.title), SpotMark.saved);
    return () => transaction(() async {
      await _writeOuting(id, const OutingsCompanion(canceledAt: Value(null)));
      if (row.tripId case final trip?) await dropTrip(trip, deleted: false);
      await unmark?.call();
    });
  });

  Future<void> _writeOuting(String id, OutingsCompanion change) =>
      (update(outings)..where((o) => o.id.equals(id))).write(change.copyWith(updatedAt: Value(DateTime.now())));
}

// „Losgehen“ merkt sich Orte nur auf rund 10 km genau
double _near(double degrees) => (degrees * 10).round() / 10;
