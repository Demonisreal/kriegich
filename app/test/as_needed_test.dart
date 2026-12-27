import 'package:drift/drift.dart' show BooleanExpressionOperators, OrderingTerm, Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/src/rust/api/motivation.dart';
import 'package:schritt/src/rust/frb_generated.dart';

import 'fakes.dart';

void main() {
  late AppDb db;
  late String today;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await bareDb();
    today = await db.today();
  });
  tearDown(() => db.close());

  Future<String> med({bool asNeeded = true, double? max, List<int> slots = const []}) => db.saveMed(
    MedsCompanion(
      name: const Value('Beispielname'),
      dose: const Value('10 mg'),
      perIntake: const Value(1),
      startDay: Value(today),
      asNeeded: Value(asNeeded),
      maxIn24h: Value(max),
    ),
    slots,
  );

  // in der Reihenfolge des Eintragens
  Future<List<(String, int, DateTime)>> taken(String id) async => [
    for (final t
        in await (db.select(db.intakes)
              ..where((t) => t.medId.equals(id) & t.deletedAt.isNull())
              ..orderBy([(t) => OrderingTerm.asc(t.id)]))
            .get())
      (t.localDay, t.slotMin, t.takenAt),
  ];

  group('Eintragen', () {
    test('zwei Einnahmen in einer Minute bleiben zwei, Rückgängig nimmt genau eine', () async {
      final id = await med();
      final at = DateTime(2026, 12, 21, 14, 20, 5);
      final first = await db.takeAsNeeded(id, at, 1);
      final second = await db.takeAsNeeded(id, at.add(const Duration(seconds: 30)), 0.5);
      expect(first, isNot(second));
      expect(await taken(id), [
        ('2026-12-21', 14 * 60 + 20, at),
        ('2026-12-21', 14 * 60 + 21, at.add(const Duration(seconds: 30))),
      ]);
      await db.undoIntake(first);
      expect([for (final (_, slot, _) in await taken(id)) slot], [14 * 60 + 21]);
      await db.takeAsNeeded(id, at, 1);
      expect([for (final (_, slot, _) in await taken(id)) slot], [14 * 60 + 21, 14 * 60 + 20]);
    });

    test('Rückgängig sagt, ob es die Einnahme noch gab', () async {
      final id = await med();
      final intake = await db.takeAsNeeded(id, DateTime.now(), 1);
      expect(await db.undoIntake(intake), isTrue);
      expect(await db.undoIntake(intake), isFalse);
      // beim Umstellen zieht sie unter neuer ID um
      final moved = await db.takeAsNeeded(id, DateTime.parse('$today 12:00'), 1);
      final fixed = await db.switchMed(id, asNeeded: false, slots: [8 * 60], at: DateTime.parse('$today 23:00'));
      expect(await db.undoIntake(moved), isFalse);
      expect(await taken(fixed), hasLength(1));
    });

    test('zurückholen: nur was weg ist, und keine feste Zeit doppelt', () async {
      final needed = await med();
      final intake = await db.takeAsNeeded(needed, DateTime(2026, 12, 21, 14, 20), 1);
      expect(await db.restoreIntake(intake), isFalse);
      expect(await db.restoreIntake('gibt es nicht'), isFalse);
      await db.undoIntake(intake);
      expect(await db.restoreIntake(intake), isTrue);
      expect(await taken(needed), hasLength(1));

      final fixed = await med(asNeeded: false, slots: [8 * 60]);
      await db.take(fixed, today, 8 * 60, 1);
      final first = (await (db.select(db.intakes)..where((t) => t.medId.equals(fixed))).getSingle()).id;
      await db.undoIntake(first);
      // inzwischen neu abgehakt
      await db.take(fixed, today, 8 * 60, 1);
      expect(await db.restoreIntake(first), isFalse);
      expect([for (final (_, slot, _) in await taken(fixed)) slot], [8 * 60]);
    });

    test('vor der Tagesgrenze zählt der Vortag, dort rückt es auf die Minute davor', () async {
      final id = await med();
      final at = DateTime(2026, 12, 22, 3, 59);
      for (var i = 0; i < 3; i++) {
        await db.takeAsNeeded(id, at, 1);
      }
      expect(await taken(id), [
        for (final slot in [239, 238, 237]) ('2026-12-21', slot, at),
      ]);
      // über Mitternacht geht der App-Tag weiter
      final late = DateTime(2026, 12, 21, 23, 59);
      await db.takeAsNeeded(id, late, 1);
      await db.takeAsNeeded(id, late, 1);
      expect(
        [
          for (final (_, slot, at) in await taken(id))
            if (at == late) slot,
        ],
        [23 * 60 + 59, 0],
      );
    });

    test('die doppelte Stunde im Oktober: beide 02:30 zählen', () async {
      final id = await med();
      final twice = [DateTime.utc(2026, 10, 25, 0, 30), DateTime.utc(2026, 10, 25, 1, 30)];
      for (final at in twice) {
        await db.takeAsNeeded(id, at, 1);
      }
      expect([for (final (_, _, at) in await taken(id)) at.toUtc()], twice);
      final card = await asNeeded(
        meds: await db.medFacts(),
        medId: id,
        nowMs: DateTime.utc(2026, 10, 25, 3).millisecondsSinceEpoch,
      );
      expect((card!.pieces, card.lastMs), (2, twice.last.millisecondsSinceEpoch));
    });
  });

  test('die eigene Grenze kommt in Rust an, ohne Grenze gibt es keine Antwort', () async {
    final now = DateTime.now();
    for (final (max, over) in [(3.0, true), (4.0, false), (null, null)]) {
      final id = await med(max: max);
      await db.takeAsNeeded(id, now.subtract(const Duration(hours: 2)), 2);
      await db.takeAsNeeded(id, now.subtract(const Duration(hours: 1)), 1);
      expect(
        await asNeededOver(meds: await db.medFacts(), medId: id, atMs: now.millisecondsSinceEpoch, amount: 1),
        over,
        reason: '$max',
      );
    }
  });

  test('zählt nie für Ziel und Liste', () async {
    await db.setGoal(1, today);
    await db.setMedsOn(true, today);
    final id = await med(max: 2);
    await db.takeAsNeeded(id, DateTime.now(), 1);
    final seen = await loadToday(db, today);
    expect(seen.meds, isEmpty);
    expect((seen.standing!.today, seen.standing!.doneToday), (DayStatus.free, 0));
  });

  test('eine neue Dosis leert die Grenze, ein neuer Name nicht', () async {
    final id = await med(max: 3);
    Future<double?> limit() async => (await db.med(id)).maxIn24h;
    await db.saveMed(MedsCompanion(id: Value(id), name: const Value('Anderer Name')), const []);
    expect(await limit(), 3);
    await db.saveMed(
      MedsCompanion(id: Value(id), dose: const Value('20 mg')),
      const [],
      doseFrom: today,
    );
    expect(await limit(), isNull);
    await db.saveMed(MedsCompanion(id: Value(id), perIntake: const Value(2), maxIn24h: const Value(4)), const []);
    expect(await limit(), 4);
    await db.saveMed(MedsCompanion(id: Value(id), perIntake: const Value(1)), const []);
    expect(await limit(), isNull);
  });

  test('wieder aufnehmen behält „bei Bedarf“ und die Grenze', () async {
    final old = await med(max: 1.5);
    await db.stopMed(old);
    final again = await db.med(await db.restartMed(old));
    expect((again.asNeeded, again.maxIn24h, again.restartOf), (true, 1.5, old));
    expect((await db.medSlotsOn(today))[again.id], isEmpty);
  });

  group('Umstellen', () {
    setUp(() async {
      await db.setGoal(1, today);
      await db.setMedsOn(true, today);
    });

    test('auf Bedarf: der Tag bleibt geschafft, die Einnahme davor zählt in der Summe', () async {
      final old = await med(asNeeded: false, slots: [8 * 60]);
      await db.take(old, today, 8 * 60, 1);
      expect((await loadToday(db, today)).standing!.today, DayStatus.reached);

      final id = await db.switchMed(old, asNeeded: true, at: DateTime.now());
      final now = await db.med(id);
      expect(
        (now.asNeeded, now.restartOf, now.startDay, now.name, now.dose),
        (true, old, today, 'Beispielname', '10 mg'),
      );
      final before = await db.med(old);
      expect((before.deletedDay, before.asNeeded), (today, false));
      final seen = await loadToday(db, today);
      expect(seen.meds, isEmpty);
      expect((seen.standing!.today, seen.standing!.total), (DayStatus.reached, 1));

      await db.takeAsNeeded(id, DateTime.now(), 1);
      final card = await asNeeded(
        meds: await db.medFacts(),
        medId: id,
        nowMs: DateTime.now().millisecondsSinceEpoch + 1000,
      );
      expect(card!.pieces, 2);
    });

    test('auf feste Zeiten: heute Genommenes wird nicht noch einmal angeboten, auch nach zweimal Umstellen', () async {
      final first = await med(asNeeded: false, slots: [8 * 60, 20 * 60]);
      await db.take(first, today, 8 * 60, 1);
      final needed = await db.switchMed(first, asNeeded: true, at: DateTime.now());
      // dieselbe Einnahmezeit wie beim Eintrag davor
      await db.takeAsNeeded(needed, DateTime(2026, 1, 1, 8), 1);
      await db.customStatement("UPDATE intakes SET local_day = '$today' WHERE med_id = '$needed'");

      final id = await db.switchMed(
        needed,
        asNeeded: false,
        slots: [8 * 60, 14 * 60, 20 * 60],
        at: DateTime.parse('$today 15:00'),
      );
      final seen = await loadToday(db, today);
      expect(seen.meds.single.med.id, id);
      expect(seen.meds.single.open, [20 * 60]);
      expect(await taken(first), isEmpty);
      expect(await taken(needed), isEmpty);
      expect(await taken(id), hasLength(2));
    });

    // um 10:00 bei Bedarf genommen, um 10:05 umgestellt
    Future<(String, String)> morning() async {
      final old = await med(max: 3);
      final id = await db.takeAsNeeded(old, DateTime.parse('$today 10:00'), 1);
      return (old, id);
    }

    test('eine Einnahme um 10:00 verdeckt die neue Zeit um 20:00 nicht und bleibt, wo sie war', () async {
      final (old, intake) = await morning();
      final at = DateTime.parse('$today 10:05');
      final fixed = await db.switchMed(old, asNeeded: false, slots: [20 * 60], at: at);
      final seen = (await loadToday(db, today)).meds.single;
      expect((seen.med.id, seen.lastTaken), (fixed, null));
      expect(seen.open, [20 * 60]);
      expect(await taken(old), hasLength(1));
      expect(await taken(fixed), isEmpty);
      // die Summe läuft über beide Einträge
      Future<double?> sum() async =>
          (await asNeeded(meds: await db.medFacts(), medId: fixed, nowMs: at.millisecondsSinceEpoch))!.pieces;
      expect(await sum(), 1);
      expect(await db.undoIntake(intake), isTrue);
      expect(await sum(), 0);
      expect((await loadToday(db, today)).meds.single.open, [20 * 60]);
    });

    test('frühere Zeiten gelten als genommen, spätere bleiben offen', () async {
      final (old, intake) = await morning();
      final fixed = await db.switchMed(
        old,
        asNeeded: false,
        slots: [8 * 60, 20 * 60],
        at: DateTime.parse('$today 10:05'),
      );
      expect((await loadToday(db, today)).meds.single.open, [20 * 60]);
      // die echte Uhrzeit bleibt
      expect(await taken(fixed), [(today, 8 * 60, DateTime.parse('$today 10:00'))]);
      expect(await db.undoIntake(intake), isFalse);
      await db.take(fixed, today, 20 * 60, 1);
      expect((await loadToday(db, today)).meds.single.open, isEmpty);
      expect((await db.medFacts()).expand((f) => f.intakes), hasLength(2));
    });

    test('eine Einnahme mit späterer Uhrzeit deckt keine vergangene Zeit ab', () async {
      final old = await med();
      await db.takeAsNeeded(old, DateTime.parse('$today 16:00'), 1);
      final at = DateTime.parse('$today 10:05');
      final seen = await db.coveredBy(old, [8 * 60, 20 * 60], at);
      expect([for (final (_, slot) in seen) slot], [null]);
      final fixed = await db.switchMed(old, asNeeded: false, slots: [8 * 60, 20 * 60], at: at);
      expect((await loadToday(db, today)).meds.single.open, [8 * 60, 20 * 60]);
      expect([(await taken(fixed)).length, (await taken(old)).length], [0, 1]);
    });

    test('nur eine Zeit vorbei: die zweite Einnahme bleibt beim alten Eintrag und geht nicht verloren', () async {
      final (old, _) = await morning();
      await db.takeAsNeeded(old, DateTime.parse('$today 11:00'), 0.5);
      final at = DateTime.parse('$today 11:05');
      final seen = await db.coveredBy(old, [8 * 60, 20 * 60], at);
      expect([for (final (t, slot) in seen) (t.amount, slot)], [(1, 8 * 60), (0.5, null)]);
      final fixed = await db.switchMed(old, asNeeded: false, slots: [8 * 60, 20 * 60], at: at);
      expect([(await taken(fixed)).length, (await taken(old)).length], [1, 1]);
      expect((await loadToday(db, today)).meds.single.open, [20 * 60]);
      final card = await asNeeded(meds: await db.medFacts(), medId: fixed, nowMs: at.millisecondsSinceEpoch);
      expect(card!.pieces, 1.5);
    });

    test('die vorgezogene Abenddosis wird nach hin und zurück nicht noch einmal angeboten', () async {
      final first = await med(asNeeded: false, slots: [8 * 60, 20 * 60]);
      await db.take(first, today, 8 * 60, 1);
      await db.take(first, today, 20 * 60, 1);
      final needed = await db.switchMed(first, asNeeded: true, at: DateTime.now());
      final at = DateTime.parse('$today 18:00');
      await db.switchMed(needed, asNeeded: false, slots: [8 * 60, 20 * 60], at: at);
      expect((await loadToday(db, today)).meds.single.open, isEmpty);
    });

    test('verschiedene Stückzahlen: bei Bedarf gilt eine, nach dem Zurückstellen auch', () async {
      const med = MedsCompanion(name: Value('Mittel B'), dose: Value('5 mg'), perIntake: Value(1));
      final id = await db.saveMed(med.copyWith(startDay: Value(today)), const [480, 1200], pieces: [1, 2]);
      final need = await db.switchMed(id, asNeeded: true, at: DateTime.now());
      expect((await db.med(need)).perIntake, 1);
      final back = await db.switchMed(need, asNeeded: false, slots: const [480, 1200], at: DateTime.now());
      expect((await db.medFacts()).firstWhere((f) => f.id == back).slots.single.pieces, isEmpty);
    });

    test('die Grenze geht mit und kommt beim Zurückstellen wieder', () async {
      final old = await med(max: 2);
      final fixed = await db.switchMed(old, asNeeded: false, slots: [8 * 60], at: DateTime.now());
      final back = await db.med(await db.switchMed(fixed, asNeeded: true, at: DateTime.now()));
      expect((back.asNeeded, back.maxIn24h), (true, 2));
    });

    test('ein Doppeltipp legt nur einen Nachfolger an, auch neben dem Wiederaufnehmen', () async {
      final old = await med(asNeeded: false, slots: [8 * 60]);
      final ids = await Future.wait([
        db.switchMed(old, asNeeded: true, at: DateTime.now()),
        db.switchMed(old, asNeeded: true, at: DateTime.now()),
        db.restartMed(old),
      ]);
      expect(ids.toSet(), hasLength(1));
      expect(await db.select(db.meds).get(), hasLength(2));
      expect([for (final m in await db.liveMeds()) m.id], [ids.first]);
    });

    test('schon abgesetzt: der Absetztag bleibt', () async {
      final old = await med(asNeeded: false, slots: [8 * 60]);
      final gone = daysBefore(today, 5);
      await (db.update(db.meds)..where((m) => m.id.equals(old))).write(
        MedsCompanion(deletedDay: Value(gone), deletedAt: Value(DateTime.now())),
      );
      await db.switchMed(old, asNeeded: true, at: DateTime.now());
      expect((await db.med(old)).deletedDay, gone);
    });
  });
}
