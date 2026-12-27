import 'dart:convert';
import 'dart:math' as math;

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show listEquals;

import '../features/journey/journey.dart' show journeyName;
import '../features/journey/packing.dart' show withoutTick;
import '../features/shell/tick_list.dart';
import '../features/today/today.dart' show daysBefore, nextDay;
import '../features/trips/trips.dart' show prefill;
import '../src/rust/api/tasks.dart' show RepeatKind;
import 'db.dart';
import 'late.dart' show doneByMs;
import 'money.dart' show Undo;
import 'outings.dart';
import 'trips.dart';

// packing: was mit muss, leaving: was vor dem Losgehen zu tun ist
enum TickPart { packing, leaving }

// was eine geleerte Reise statt ihrer Tage trägt
const _noDay = '1970-01-01';

DateTime _leaveAt(DateTime day, int min) => DateTime(day.year, day.month, day.day, 0, min);

// unter null steht nur in einer kaputten Sicherung, die Brücke machte daraus eine riesige Zahl
Map<String, int> ownPieces(Journey j) => {
  for (final MapEntry(:key, :value) in (jsonDecode(j.medPieces) as Map<String, dynamic>).entries)
    if (value as int >= 0) key: value,
};

extension JourneyRows on AppDb {
  // die frühere zuerst, ohne Uhrzeit hinter der mit Uhrzeit
  Future<List<Journey>> liveJourneys() =>
      (select(journeys)
            ..where((j) => j.deletedAt.isNull())
            ..orderBy([for (final term in _soonest) (_) => term]))
          .get();

  // nur die IDs, beim Lesen einer kaputten Zeile fehlten sonst alle
  Future<List<String>> journeysFrom(String day) =>
      (selectOnly(journeys)
            ..addColumns([journeys.id])
            ..where(journeys.deletedAt.isNull() & journeys.startDay.isBiggerOrEqualValue(day))
            ..orderBy(_soonest))
          .map((row) => row.read(journeys.id)!)
          .get();

  List<OrderingTerm> get _soonest => [
    OrderingTerm.asc(journeys.startDay),
    OrderingTerm.asc(journeys.leaveMin, nulls: NullsOrder.last),
    OrderingTerm.asc(journeys.id),
  ];

  Future<Journey?> journey(String id) =>
      (select(journeys)..where((j) => j.id.equals(id) & j.deletedAt.isNull())).getSingleOrNull();

  // alles, was die Zahlen auf der Reiseseite ändert
  Stream<void> get journeyChanges => tableUpdates(
    TableUpdateQuery.onAllTables([
      journeys,
      settings,
      meds,
      medSlots,
      intakes,
      medCounts,
      doseChanges,
      areaSwitches,
      tasks,
      completions,
    ]),
  );

  Future<Undo> addJourney(JourneysCompanion journey) => transaction(() async {
    final id = newId();
    await into(journeys).insert(journey.copyWith(id: Value(id), updatedAt: Value(DateTime.now())));
    await _moveTrip(id, plan: true);
    return () => _setGone(id, true);
  });

  Future<Undo> dropJourney(String id) async {
    await _setGone(id, true);
    return () => _setGone(id, false);
  }

  Future<void> _setGone(String id, bool gone) => transaction(() async {
    await _writeJourney(id, JourneysCompanion(deletedAt: Value(gone ? DateTime.now() : null)));
    await _moveTrip(id);
  });

  // die Abfahrt einer Reise fällt nur aus „Losgehen“, gelöscht wird eine Reise in „Wegfahren“
  Future<Undo> cancelTrip(String tripId) async {
    final away =
        await (selectOnly(journeys)
              ..addColumns([journeys.id])
              ..where(journeys.tripId.equals(tripId) & journeys.deletedAt.isNull()))
            .map((row) => row.read(journeys.id)!)
            .getSingleOrNull();
    if (away != null) return changeJourney(away, const JourneysCompanion(leaveMin: Value(null)));
    if (await outingOf(tripId) case final outing?) return cancelOuting(outing.id);
    await dropTrip(tripId);
    return () => dropTrip(tripId, deleted: false);
  }

  // trips.at ist ein Zeitpunkt, die Reise meint aber die Uhrzeit, die dann auf dem Handy steht
  Future<void> resetLeaves() async {
    final due =
        await (selectOnly(journeys)
              ..addColumns([journeys.tripId, journeys.startDay, journeys.leaveMin])
              ..where(
                journeys.deletedAt.isNull() &
                    journeys.tripId.isNotNull() &
                    journeys.leaveMin.isNotNull() &
                    journeys.startDay.isBiggerOrEqualValue(await today()),
              ))
            .get();
    for (final row in due) {
      final day = DateTime.tryParse(row.read(journeys.startDay)!);
      if (day == null) continue;
      final at = _leaveAt(day, row.read(journeys.leaveMin)!);
      // ohne updatedAt, sonst zählte der Zonenwechsel beim Anmelden als letzter Eintrag
      await (update(trips)..where((t) => t.id.equals(row.read(journeys.tripId)!) & t.at.equals(at).not())).write(
        TripsCompanion(at: Value(at)),
      );
    }
  }

  // zieht die Abfahrt in „Losgehen“ nach; plan legt sie an, wenn es noch keine gibt
  Future<void> _moveTrip(String id, {bool plan = false}) async {
    final j = await _journeyRow(id);
    final leave = j.leaveMin;
    if (j.deletedAt != null || leave == null) {
      if (j.tripId case final trip?) await dropTrip(trip);
      return;
    }
    final at = _leaveAt(DateTime.parse(j.startDay), leave);
    if (j.tripId case final trip?) {
      await (update(trips)..where((t) => t.id.equals(trip))).write(
        TripsCompanion(
          title: Value(journeyName(j)),
          at: Value(at),
          deletedAt: const Value(null),
          updatedAt: Value(DateTime.now()),
        ),
      );
      return;
    }
    if (!plan) return;
    final trip = newId();
    final usual = prefill('', at, const [], await lastTrips(), (await prefs()).timeZone);
    await into(trips).insert(
      TripsCompanion.insert(
        id: trip,
        title: journeyName(j),
        at: at,
        // die Uhrzeit der Reise ist schon die zum Losgehen
        wayMin: 0,
        bufferMin: 0,
        readyMin: usual.ready,
        breakfastMin: usual.breakfast,
        updatedAt: DateTime.now(),
      ),
    );
    await _writeJourney(id, JourneysCompanion(tripId: Value(trip)));
  }

  // wer mehr mitnehmen muss, hat noch nicht alles eingepackt
  Future<Undo> changeJourney(String id, JourneysCompanion entry, {String Function(String packing)? packing}) =>
      transaction(() async {
        final old = await _journeyRow(id);
        final change = packing == null ? entry : entry.copyWith(packing: Value(packing(old.packing)));
        final wanted = old.copyWithCompanion(change);
        final same =
            wanted.startDay == old.startDay &&
            wanted.endDay == old.endDay &&
            wanted.leaveMin == old.leaveMin &&
            wanted.spareDays == old.spareDays &&
            wanted.medPieces == old.medPieces;
        await _writeJourney(id, same ? change : change.copyWith(medsPackedAt: const Value(null)));
        await _moveTrip(id, plan: entry.leaveMin.present);
        // was seitdem abgehakt wurde, bleibt
        final back = old
            .toCompanion(false)
            .copyWith(
              packing: change.packing.present ? null : const Value.absent(),
              leaving: const Value.absent(),
              // die Abfahrt bleibt bei ihrer Reise, auch gelöscht
              tripId: const Value.absent(),
            );
        return () => transaction(() async {
          await _writeJourney(id, back);
          await _moveTrip(id);
        });
      });

  Future<Undo> setOwnPieces(String id, String medId, int? count) => transaction(() async {
    final own = ownPieces(await _journeyRow(id));
    count == null ? own.remove(medId) : own[medId] = count;
    return changeJourney(id, JourneysCompanion(medPieces: Value(jsonEncode(own))));
  });

  // vom gespeicherten Stand aus, sonst setzen zwei schnelle Tipps beide dieselbe Zahl
  Future<void> moreSpare(String id, int by) => transaction(() async {
    final spare = (await _journeyRow(id)).spareDays;
    await changeJourney(id, JourneysCompanion(spareDays: Value((spare + by).clamp(0, 14))));
  });

  // null heißt, es läuft kein Mittel; was danach kam, war beim Einpacken noch nicht bekannt
  Future<DateTime?> medsTouched() async {
    final live = await liveMeds();
    final ids = [for (final m in live) m.id];
    final slots = await (select(medSlots)..where((s) => s.medId.isIn(ids))).get();
    final changes = await (select(doseChanges)..where((c) => c.medId.isIn(ids))).get();
    // vor der neuen Packung war vielleicht nur ein Teil eingepackt
    final counts = await (select(medCounts)..where((c) => c.medId.isIn(ids))).get();
    DateTime? last;
    for (final at in [
      for (final m in live) m.updatedAt,
      for (final s in slots) s.updatedAt,
      for (final c in changes) c.updatedAt,
      for (final c in counts) c.updatedAt,
    ]) {
      if (last == null || at.isAfter(last)) last = at;
    }
    return last;
  }

  Future<void> packMeds(String id, {required bool done}) =>
      _writeJourney(id, JourneysCompanion(medsPackedAt: Value(done ? DateTime.now() : null)));

  Future<Undo> acceptTicks(String id, TickPart part, List<TickItem> list) async {
    await _editTicks(id, part, (_, _) => list);
    return () => _editTicks(id, part, (_, _) => const []);
  }

  Future<void> tick(String id, TickPart part, String name, {required bool done}) => _editTicks(
    id,
    part,
    (list, _) => [
      for (final t in list)
        t.name == name ? (name: name, count: t.count, group: t.group, done: done, cloth: t.cloth) : t,
    ],
  );

  // null heißt, das steht schon da
  Future<Undo?> addTick(String id, TickPart part, TickItem added) => changeTicks(
    id,
    part,
    (list, _) => list.any((t) => sameTick(t.name, added.name) && onList(t))
        ? list
        : [...list.where((t) => !sameTick(t.name, added.name)), added],
  );

  Future<Undo> dropTick(String id, TickPart part, String name) async =>
      await changeTicks(id, part, (list, j) => withoutTick(list, name, j)) ?? () async {};

  // null heißt, es hat sich nichts geändert; „Rückgängig“ lässt stehen, was seitdem dazukam
  Future<Undo?> changeTicks(
    String id,
    TickPart part,
    List<TickItem> Function(List<TickItem> list, Journey j) change,
  ) async {
    var before = const <TickItem>[];
    var after = const <TickItem>[];
    await _editTicks(id, part, (list, j) => after = change(before = list, j));
    if (listEquals(before, after)) return null;
    return () => _editTicks(id, part, (list, _) => _back(list, before, after));
  }

  List<TickItem> _back(List<TickItem> list, List<TickItem> before, List<TickItem> after) {
    TickItem? named(List<TickItem> rows, String name) => rows.where((t) => t.name == name).firstOrNull;
    final back = <TickItem>[];
    for (final t in list) {
      final made = named(after, t.name);
      final had = named(before, t.name);
      if (made != null && had == null) continue;
      final ours = made != null && had != made && t.count == made.count && t.cloth == made.cloth;
      back.add(ours ? had! : t);
    }
    for (final (at, t) in before.indexed) {
      if (named(after, t.name) != null || back.any((own) => sameTick(own.name, t.name))) continue;
      back.insert(at.clamp(0, back.length), t);
    }
    return back;
  }

  // liest und schreibt in einem, sonst schluckt ein schneller zweiter Haken den ersten
  Future<void> _editTicks(String id, TickPart part, List<TickItem> Function(List<TickItem> list, Journey j) edit) =>
      transaction(() async {
        final row = await _journeyRow(id);
        final text = tickJson(edit(tickList(part == TickPart.packing ? row.packing : row.leaving), row));
        await _writeJourney(
          id,
          part == TickPart.packing ? JourneysCompanion(packing: Value(text)) : JourneysCompanion(leaving: Value(text)),
        );
      });

  Future<Journey> _journeyRow(String id) => (select(journeys)..where((j) => j.id.equals(id))).getSingle();

  Future<void> _writeJourney(String id, JourneysCompanion change) =>
      (update(journeys)..where((j) => j.id.equals(id))).write(change.copyWith(updatedAt: Value(DateTime.now())));

  // die Zählung ist sofort gespeichert, „Rückgängig“ nimmt genau diese wieder weg
  Future<Undo> countMed(String medId, double amount) => transaction(() async {
    await addCount(medId, amount);
    final row =
        await (select(medCounts)
              ..where((c) => c.medId.equals(medId))
              ..orderBy([(c) => OrderingTerm.desc(c.countedAt), (c) => OrderingTerm.desc(c.rowId)])
              ..limit(1))
            .getSingle();
    return () => (update(medCounts)..where((c) => c.id.equals(row.id))).write(
      MedCountsCompanion(deletedAt: Value(DateTime.now()), updatedAt: Value(DateTime.now())),
    );
  });

  // je Aufgabe mit diesem Titel, wann sie erledigt wurde
  Future<List<List<Completion>>> _orders(String title) async => [
    for (final t in await (select(tasks)..where((t) => t.title.equals(title) & t.deletedAt.isNull())).get())
      await (select(completions)..where((c) => c.taskId.equals(t.id) & c.deletedAt.isNull())).get(),
  ];

  // wie auf „Heute“: noch offen, oder seit der letzten Zählung und in den letzten 14 Tagen erledigt
  Future<bool> orderedSince(String title, int countedMs, String today) async {
    final since = daysBefore(today, 14);
    final start = (await prefs()).dayStartMin;
    return (await _orders(title)).any(
      (done) => done.isEmpty || done.any((c) => doneByMs(c, start) > countedMs && c.localDay.compareTo(since) >= 0),
    );
  }

  Future<bool> orderOpen(String title) async => (await _orders(title)).any((done) => done.isEmpty);

  // so lange gehen „Rückgängig“ und eine alte Sicherung, danach geht niemanden mehr an, wann Mika wo war
  Future<void> clearOldJourneys(DateTime now) => transaction(() async {
    final old =
        await (selectOnly(journeys)
              ..addColumns([journeys.id, journeys.tripId])
              ..where(
                journeys.deletedAt.isSmallerThanValue(now.subtract(const Duration(days: 30))) &
                    journeys.startDay.equals(_noDay).not(),
              ))
            .map((row) => (id: row.read(journeys.id)!, tripId: row.read(journeys.tripId)))
            .get();
    // ohne updatedAt, sonst zählte das Aufräumen beim Einspielen als letzter Eintrag
    await (update(journeys)..where((j) => j.id.isIn([for (final j in old) j.id]))).write(
      const JourneysCompanion(
        place: Value(''),
        startDay: Value(_noDay),
        endDay: Value(_noDay),
        leaveMin: Value(null),
        kind: Value(''),
        feel: Value(null),
        rain: Value(null),
        packing: Value('[]'),
        leaving: Value('[]'),
        medPieces: Value('{}'),
        medsPackedAt: Value(null),
      ),
    );
    await (update(trips)..where((t) => t.id.isIn([for (final j in old) ?j.tripId]))).write(
      TripsCompanion(title: const Value(''), at: Value(DateTime.parse(_noDay))),
    );
  });

  // null heißt, die Aufgabe steht schon da; ohne Erinnerung und Kalender, dort hat das Mittel nichts verloren
  Future<String?> orderMed(String medId, String title, {required String today, required bool later}) =>
      transaction(() async {
        final counts = await (select(medCounts)..where((c) => c.medId.equals(medId) & c.deletedAt.isNull())).get();
        final countedMs = counts.fold(0, (at, c) => math.max(at, c.countedAt.millisecondsSinceEpoch));
        if (await orderedSince(title, countedMs, today)) return null;
        return saveTask(
          TasksCompanion(
            title: Value(title),
            area: const Value(Area.koerper),
            repeatKind: const Value(RepeatKind.once),
            startDay: Value(later ? nextDay(today) : today),
          ),
          const [],
        );
      });
}
