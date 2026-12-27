import 'dart:io' show Directory;
import 'dart:math' show min;

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/history/history.dart' show statsInput;
import 'package:schritt/features/meds/med_editor_screen.dart';
import 'package:schritt/features/meds/med_list.dart';
import 'package:schritt/features/meds/meds_screen.dart';
import 'package:schritt/features/shell/shell.dart';
import 'package:schritt/features/tasks/count_stepper.dart';
import 'package:schritt/features/tasks/templates.dart';
import 'package:schritt/features/tasks/labels.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/features/today/track.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/src/rust/api/remind.dart';
import 'package:schritt/src/rust/api/motivation.dart';
import 'package:schritt/src/rust/api/stats.dart' show stats;
import 'package:schritt/src/rust/api/tag.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';

// 2026-12-07 ist ein Montag
const mo = '2026-12-07', di = '2026-12-08';

MedsCompanion metoprolol(String start, {int warnDays = 7}) => MedsCompanion(
  name: const Value('Metoprolol'),
  dose: const Value('50 mg'),
  perIntake: const Value(1),
  warnDays: Value(warnDays),
  startDay: Value(start),
);

void main() {
  late AppDb db;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    tzdata.initializeTimeZones();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });

  setUp(() async {
    db = await bareDb();
    rootBundle.clear();
  });
  tearDown(() => db.close());

  Future<double> left() async => (await stock(
    med: (await db.medFacts()).single,
    nowMs: DateTime.now().millisecondsSinceEpoch,
    day: await db.today(),
  ))!.left;

  test('Einnahme, Rückgängig und neue Zählung über die DB', () async {
    final id = await db.saveMed(metoprolol(mo), [8 * 60 + 30], count: 12);
    expect(await left(), 12);
    // Zählung und Einnahme in derselben Millisekunde gelten nicht als „danach“
    await Future<void>.delayed(const Duration(milliseconds: 5));

    await db.take(id, mo, 8 * 60 + 30, 1);
    await db.take(id, mo, 8 * 60 + 30, 1);
    expect(await left(), 11);

    await db.undoTake(id, mo, 8 * 60 + 30);
    expect(await left(), 12);
    await db.take(id, mo, 8 * 60 + 30, 1);
    expect(await left(), 11);

    await Future<void>.delayed(const Duration(milliseconds: 5));
    await db.addCount(id, 30);
    expect(await left(), 30);
    expect((await db.medFacts()).single.counts, hasLength(2));
  });

  test('Einnahmezeiten: eine Änderung gilt ab heute, am selben Tag ersetzt sie die erste', () async {
    final id = await db.saveMed(metoprolol(mo), [8 * 60]);
    final day = await db.today();
    await db.saveMed(MedsCompanion(id: Value(id)), [9 * 60]);
    await db.saveMed(MedsCompanion(id: Value(id)), [9 * 60, 20 * 60]);

    final slots = (await db.medFacts()).single.slots;
    expect([for (final s in slots) '${s.fromDay} ${s.slotsMin.join(',')}'], ['$mo 480', '$day 540,1200']);
  });

  test('nach dem Aufwachen: steht vorn, zählt ab Tagesbeginn, und ist im Zettel ohne Uhrzeit', () async {
    await db.setMedsOn(true, mo);
    final id = await db.saveMed(metoprolol(mo), [30, 8 * 60, wakeSlot]);
    final evening = await db.saveMed(metoprolol(mo).copyWith(name: const Value('Abends')), [20 * 60]);
    var today = await loadToday(db, di);
    expect([for (final m in today.meds) m.med.id], [id, evening]);
    expect(today.meds.first.open, [wakeSlot, 8 * 60, 30]);
    await db.take(id, di, wakeSlot, 1);
    today = await loadToday(db, di);
    expect(today.meds.firstWhere((m) => m.med.id == id).nextSlot, 8 * 60);
    expect(
      [slotLabel(wakeSlot), slotLabel(8 * 60), slotAt(wakeSlot)],
      ['nach dem Aufwachen', '08:00', 'nach dem Aufwachen'],
    );
  });

  test('erstes Öffnen zählt je App-Tag einmal, ein verschlafener Wecker weckt nicht', () async {
    final first = DateTime(2026, 12, 8, 7, 5);
    await db.noteOpened(first);
    await db.noteOpened(DateTime(2026, 12, 8, 12));
    // 03:00 gehört noch zum 8.
    await db.noteOpened(DateTime(2026, 12, 9, 3));
    expect((await db.prefs()).openedAt, first);
    await db.noteOpened(DateTime(2026, 12, 9, 6));
    expect((await db.prefs()).openedAt, DateTime(2026, 12, 9, 6));

    WakeLogCompanion ring(int hour, RingEnd how) => WakeLogCompanion.insert(
      id: '$hour',
      alarmId: 'a',
      startedAt: DateTime(2026, 12, 8, hour),
      endedAt: DateTime(2026, 12, 8, hour, 4),
      how: how,
    );
    await db.addWakeLog([ring(6, RingEnd.missed), ring(7, RingEnd.photo), ring(9, RingEnd.escape)]);
    expect(await db.alarmOff(di), DateTime(2026, 12, 8, 7, 4));
    expect(await db.alarmOff(mo), isNull);
  });

  test('Medikamentenliste: alphabetisch, nichts doppelt, jede Form mit Stärke', () async {
    final meds = await loadKnownMeds();
    String plain(String s) => s.toLowerCase().replaceAll('ä', 'a').replaceAll('ö', 'o').replaceAll('ü', 'u');
    final names = [for (final m in meds) plain(m.name)];
    expect(names, [...names]..sort());
    expect(names.toSet(), hasLength(meds.length));
    for (final m in meds) {
      expect(m.forms, isNotEmpty, reason: m.name);
      expect({for (final f in m.forms) f.name}, hasLength(m.forms.length), reason: m.name);
      for (final f in m.forms) {
        expect(f.strengths, isNotEmpty, reason: '${m.name} ${f.name}');
        expect(f.strengths.toSet(), hasLength(f.strengths.length), reason: '${m.name} ${f.name}');
        // so lang darf das Feld „Dosis“ sein
        for (final s in f.strengths) {
          expect(doseOf(f, s).length, lessThanOrEqualTo(20), reason: '${m.name} $s');
        }
      }
      expect(m.name.length, lessThanOrEqualTo(40));
      expect(m.effects.toSet(), hasLength(m.effects.length), reason: m.name);
      expect(m.effects.length, lessThanOrEqualTo(18), reason: m.name);
    }
    expect(oftenPicked.where((name) => !meds.any((m) => m.name == name)), isEmpty);
    expect([for (final m in searchMeds(meds, 'BELOC')) m.name], ['Metoprolol']);
    expect(searchMeds(meds, 'cande').first.name, 'Candesartan');
  });

  test('Nebenwirkungen finden den Wirkstoff auch über Handelsnamen und mit Zusatz', () async {
    final meds = await loadKnownMeds();
    final candesartan = meds.firstWhere((m) => m.name == 'Candesartan').effects;
    expect(candesartan, contains('Schwindel'));
    for (final typed in ['Candesartan', ' candesartan 8 mg', 'Candesartan-ratiopharm', 'Atacand']) {
      expect(effectsOf(meds, typed), candesartan, reason: typed);
    }
    for (final m in meds) {
      for (final known in [m.name, ...m.brands]) {
        expect(effectsOf(meds, known), m.effects, reason: known);
      }
    }
    // Kombipräparate und Namensvettern mit anderem Wirkstoff
    final other = [
      'Concor plus',
      'Ramipril/HCT',
      'Paracetamol comp',
      'Dolormin GS',
      'Dolormin für Frauen',
      'Lorano Pro',
    ];
    for (final typed in ['', 'Candes', 'Candesartanix', 'Mein Tee', 'Bisoprolol + Amlodipin', ...other]) {
      expect(effectsOf(meds, typed), isEmpty, reason: typed);
    }
  });

  test('Medikament zählt zum Tagesziel, Abhaken nimmt die nächste offene Einnahme', () async {
    await db.setGoal(1, mo);
    await db.setMedsOn(true, mo);
    final id = await db.saveMed(metoprolol(mo), [8 * 60, 20 * 60]);

    var today = await loadToday(db, di);
    expect(today.meds.single.nextSlot, 8 * 60);
    expect(today.standing!.today, DayStatus.open);

    await db.take(id, di, today.meds.single.nextSlot!, 1);
    today = await loadToday(db, di);
    expect(today.meds.single.nextSlot, 20 * 60);
    expect(today.standing!.doneToday, 0);

    await db.take(id, di, today.meds.single.nextSlot!, 1);
    today = await loadToday(db, di);
    expect(today.meds.single.done, isTrue);
    expect(today.meds.single.lastTaken, 20 * 60);
    expect(today.standing!.doneToday, 1);
    expect(today.standing!.today, DayStatus.reached);
  });

  test('Bereich aus blendet aus, ohne die Vergangenheit zu ändern', () async {
    await db.setGoal(1, mo);
    await db.setMedsOn(true, mo);
    final id = await db.saveMed(metoprolol(mo), [8 * 60]);
    await db.take(id, mo, 8 * 60, 1);
    expect((await loadToday(db, di)).standing!.total, 1);

    await db.setMedsOn(false, di);
    var today = await loadToday(db, di);
    expect(today.meds, isEmpty);
    expect(today.standing!.total, 1);
    expect(await db.medsOn(mo), isTrue);

    await db.setMedsOn(true, di);
    today = await loadToday(db, di);
    expect(today.meds.single.med.id, id);
  });

  test('Absetzen nimmt es ab heute heraus, Rückgängig holt es zurück', () async {
    final day = await db.today();
    await db.setMedsOn(true, mo);
    final id = await db.saveMed(metoprolol(mo), [8 * 60]);

    await db.stopMed(id);
    expect((await loadToday(db, day)).meds, isEmpty);
    expect((await db.medFacts()).single.deletedDay, day);

    await db.resumeMed(id);
    expect((await loadToday(db, day)).meds.single.med.id, id);
  });

  group('Dosis-Änderung', () {
    late String id;
    setUp(() async => id = await db.saveMed(metoprolol(mo), [8 * 60]));

    Future<void> dose(String dose, {String? from}) =>
        db.saveMed(MedsCompanion(id: Value(id), dose: Value(dose)), [8 * 60], doseFrom: from);
    Future<List<String>> steps() async => [
      for (final c in await db.doseChangesOf(id)) '${c.day} ${c.fromDose} > ${c.toDose}',
    ];

    test('eine Zeile mit dem gewählten Tag, sonst keine', () async {
      expect(await steps(), isEmpty);
      await dose('50mg');
      await db.saveMed(MedsCompanion(id: Value(id)), [9 * 60], doseFrom: di);
      expect(await steps(), isEmpty);

      await dose('100 mg', from: di);
      expect(await steps(), ['$di 50mg > 100 mg']);
      await db.saveMed(MedsCompanion(id: Value(id), perIntake: const Value(1.5)), [9 * 60], doseFrom: '2026-12-10');
      final last = (await db.doseChangesOf(id)).last;
      expect((last.fromDose, last.toDose, last.fromPerIntake, last.toPerIntake), ('100 mg', '100 mg', 1, 1.5));
    });

    test('zweite Änderung am selben Tag berichtigt die erste, zurück zur alten Dosis löscht sie', () async {
      await dose('1000 mg', from: di);
      await dose('100 mg', from: di);
      expect(await steps(), ['$di 50 mg > 100 mg']);
      await dose('50 mg', from: di);
      expect(await steps(), isEmpty);
    });

    test('gelöscht und später neu am selben Tag: davor steht die Dosis vor der neuen Änderung', () async {
      await dose('100 mg', from: di);
      await db.deleteDoseChange((await db.doseChangesOf(id)).single.id);
      await dose('150 mg', from: di);
      expect(await steps(), ['$di 100 mg > 150 mg']);
      expect(await db.select(db.doseChanges).get(), hasLength(1));
    });

    test('Verschieben, Löschen und Rückgängig', () async {
      await dose('100 mg', from: di);
      final first = (await db.doseChangesOf(id)).single.id;
      await db.moveDoseChange(first, '2026-12-10');
      expect(await steps(), ['2026-12-10 50 mg > 100 mg']);

      final moved = (await db.doseChangesOf(id)).single.id;
      expect(moved, isNot(first));
      // die gelöschte Zeile am alten Tag lebt wieder auf
      await db.moveDoseChange(moved, di);
      expect(await steps(), ['$di 50 mg > 100 mg']);
      expect((await db.doseChangesOf(id)).single.id, first);

      await db.deleteDoseChange(first);
      expect(await db.doseChangesBetween(mo, '2026-12-31'), isEmpty);
      await db.deleteDoseChange(first, deleted: false);
      expect(await steps(), ['$di 50 mg > 100 mg']);
    });
  });

  test('Wieder aufnehmen: neuer Eintrag ab heute, die Pause bleibt ohne Fälligkeit', () async {
    final day = await db.today();
    final start = daysBefore(day, 10);
    final stopped = daysBefore(day, 5);
    await db.setGoal(1, start);
    await db.setMedsOn(true, start);
    final old = await db.saveMed(metoprolol(start, warnDays: 3), [8 * 60], count: 20);
    await db.saveMed(MedsCompanion(id: Value(old)), [9 * 60, 21 * 60]);
    for (var d = start; d != stopped; d = nextDay(d)) {
      await db.take(old, d, 8 * 60, 1);
    }
    await (db.update(db.meds)..where((m) => m.id.equals(old))).write(
      MedsCompanion(deletedDay: Value(stopped), deletedAt: Value(DateTime.now())),
    );
    final before = (await loadToday(db, day)).standing!;
    expect(before.total, 5);
    expect((await db.stoppedMeds()).map((m) => m.id), [old]);

    final id = await db.restartMed(old);
    final med = await db.med(id);
    expect((med.name, med.dose, med.perIntake, med.warnDays), ('Metoprolol', '50 mg', 1.0, 3));
    expect((med.startDay, med.restartOf, med.deletedAt), (day, old, null));
    expect((await db.medSlotsOn(day))[id], [9 * 60, 21 * 60]);
    expect((await db.med(old)).deletedDay, stopped);
    expect(await db.stoppedMeds(), isEmpty);
    expect((await db.medFacts()).singleWhere((f) => f.id == id).restartOf, old);
    expect((await db.medFacts()).singleWhere((f) => f.id == id).counts, isEmpty);
    final after = (await loadToday(db, day)).standing!;
    expect((after.total, after.streak), (before.total, before.streak));

    await db.stopMed(id);
    expect((await db.stoppedMeds()).map((m) => m.id), [id]);
  });

  group('am selben Tag abgesetzt und wieder aufgenommen', () {
    late String day;
    setUp(() async {
      day = await db.today();
      await db.setGoal(1, day);
      await db.setMedsOn(true, day);
    });

    test('die genommene Einnahme geht mit, die spätere bleibt offen', () async {
      final old = await db.saveMed(metoprolol(day), [12 * 60, 20 * 60]);
      await db.take(old, day, 12 * 60, 1);
      final taken = (await db.medFacts()).single.intakes.single;
      await db.stopMed(old);
      final before = (await loadToday(db, day)).standing!.total;
      final id = await db.restartMed(old);

      final today = await loadToday(db, day);
      expect(today.meds.single.med.id, id);
      expect(today.meds.single.open, [20 * 60]);
      expect(today.standing!.total, before);
      final facts = {for (final f in await db.medFacts()) f.id: f.intakes};
      expect(facts[old], isEmpty);
      final moved = facts[id]!.single;
      expect((moved.slotMin, moved.amount, moved.takenAtMs), (12 * 60, 1.0, taken.takenAtMs));

      final notifier = FakeNotifier();
      final replanner = Replanner(db, notifier, FakeCalendars(), now: () => berlin(day, 7));
      addTearDown(replanner.dispose);
      await replanner.replan();
      Iterable<Ping> between(int from, int to) => notifier.scheduled.where(
        (p) =>
            p.atMs >= berlin(day, from).millisecondsSinceEpoch &&
            p.atMs < berlin(day, to).millisecondsSinceEpoch &&
            [PingKind.med, PingKind.medQuiet].contains(p.kind),
      );
      expect(between(7, 20), isEmpty);
      expect(between(20, 23), isNotEmpty);

      // Treue zählt nur abgeschlossene Tage, darum von morgen aus gesehen
      final input = (await statsInput(db, nextDay(day), day))!;
      final chain = (await stats(input: input)).adherence.single;
      // der alte Eintrag lief keinen Tag und hat keine Einnahme mehr, damit beginnt die Kette beim neuen
      expect((chain.medId, chain.latestId), (id, id));
      expect((chain.due, chain.taken), (2, 1));
    });

    test('alles genommen: der Tag bleibt geschafft und zählt einmal', () async {
      final old = await db.saveMed(metoprolol(day), [8 * 60]);
      await db.take(old, day, 8 * 60, 1);
      await db.stopMed(old);
      expect((await loadToday(db, day)).standing!.total, 1);
      await db.restartMed(old);
      final today = await loadToday(db, day);
      expect((today.standing!.total, today.standing!.doneToday), (1, 1));
      expect(today.meds.single.done, isTrue);
    });

    test('ein Doppeltipp legt nur einen Nachfolger an', () async {
      final old = await db.saveMed(metoprolol(day), [8 * 60]);
      await db.take(old, day, 8 * 60, 1);
      await db.stopMed(old);
      final ids = await Future.wait([db.restartMed(old), db.restartMed(old)]);
      expect(ids.toSet(), hasLength(1));
      expect(await db.select(db.meds).get(), hasLength(2));
      expect(await db.stoppedMeds(), isEmpty);
      expect((await db.medFacts()).singleWhere((f) => f.id == ids.first).intakes, hasLength(1));
    });
  });

  test('Einnahme-Pings kommen auch ohne Erinnerungen und fallen nach dem Abhaken weg', () async {
    // Mittwoch, 09:30 in Berlin
    final now = DateTime.utc(2026, 12, 9, 8, 30);
    const mi = '2026-12-09';
    final noon = DateTime.utc(2026, 12, 9, 11).millisecondsSinceEpoch;
    final notifier = FakeNotifier();
    final replanner = Replanner(db, notifier, FakeCalendars(), now: () => now);
    addTearDown(replanner.dispose);
    await db.savePrefs(const SettingsCompanion(remindersOn: Value(false)));
    await db.setGoal(1, '2026-12-01');
    await db.setMedsOn(true, '2026-12-01');
    final id = await db.saveMed(metoprolol('2026-12-01'), [12 * 60]);

    await replanner.replan();
    expect(notifier.scheduled.where((p) => p.atMs == noon).single.kind, PingKind.med);

    await db.take(id, mi, 12 * 60, 1);
    await replanner.replan();
    expect(notifier.scheduled.where((p) => p.atMs >= noon && p.atMs < noon + 3 * 3600000), isEmpty);
    expect(notifier.scheduled.where((p) => p.kind == PingKind.med), isNotEmpty);
  });

  test('nach dem Aufwachen: der Planer kennt den Wecker, dann sein Ende', () async {
    final day = await db.today();
    await db.setGoal(1, day);
    await db.setMedsOn(true, day);
    final id = await db.saveMed(metoprolol(day), [wakeSlot]);
    await db.customStatement(
      'INSERT INTO wake_targets (id, name, threshold, updated_at) '
      "VALUES ('t', 'Wasserkocher', 0.7, '2026-12-01T08:00:00.000Z')",
    );
    await db.saveAlarm(
      AlarmsCompanion(timeMin: const Value(9 * 60), weekdays: const Value(127), targetId: const Value('t')),
    );
    final notifier = FakeNotifier();
    var now = berlin(day, 5);
    final dir = Directory.systemTemp.createTempSync('schritt_meds_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final replanner = Replanner(
      db,
      notifier,
      FakeCalendars(),
      waker: FakeWaker(),
      vision: FakeVision(),
      dir: dir,
      now: () => now,
    );
    addTearDown(replanner.dispose);
    Future<DateTime> first() async {
      await replanner.replan();
      return DateTime.fromMillisecondsSinceEpoch(
        notifier.scheduled.where((p) => p.kind == PingKind.med).map((p) => p.atMs).reduce(min),
      );
    }

    expect(await first(), berlin(day, 9, 10));
    now = berlin(day, 9, 5);
    await db.addWakeLog([
      WakeLogCompanion.insert(
        id: 'w',
        alarmId: 'a',
        startedAt: berlin(day, 9),
        endedAt: berlin(day, 9, 4),
        how: RingEnd.photo,
      ),
    ]);
    expect(await first(), berlin(day, 9, 14));
    await db.take(id, day, wakeSlot, 1);
    expect((await first()).isAfter(berlin(day, 23)), isTrue);
  });

  test('heute verschobene Einnahmezeit: die Einnahme von vorher deckt die neue, offen bleibt die nächste', () async {
    final day = await db.today();
    await db.setMedsOn(true, mo);
    final id = await db.saveMed(metoprolol(mo), [8 * 60, 20 * 60]);
    await db.take(id, day, 8 * 60, 1);
    await db.saveMed(MedsCompanion(id: Value(id)), [9 * 60, 20 * 60]);

    final m = (await loadToday(db, day)).meds.single;
    expect(m.slots, [9 * 60, 20 * 60]);
    expect(m.nextSlot, 20 * 60);
  });

  test('Einnahme um 00:30 gehört bei Tagesgrenze 04:00 ans Ende des App-Tags', () async {
    final day = await db.today();
    await db.setMedsOn(true, mo);
    final night = await db.saveMed(metoprolol(mo).copyWith(name: const Value('Nachts')), [30]);
    final both = await db.saveMed(metoprolol(mo), [30, 8 * 60]);

    var meds = (await loadToday(db, day)).meds;
    expect([for (final m in meds) m.med.id], [both, night]);
    expect(meds.first.nextSlot, 8 * 60);

    await db.take(both, day, meds.first.nextSlot!, 1);
    meds = (await loadToday(db, day)).meds;
    expect(meds.firstWhere((m) => m.med.id == both).nextSlot, 30);
  });

  test('nach der Einnahme heute abgesetzt: der Tag zählt weiter', () async {
    final day = await db.today();
    await db.setGoal(1, day);
    await db.setMedsOn(true, day);
    final id = await db.saveMed(metoprolol(day), [8 * 60]);
    await db.take(id, day, 8 * 60, 1);
    await db.stopMed(id);

    final today = await loadToday(db, day);
    expect(today.meds, isEmpty);
    expect(today.standing!.today, DayStatus.reached);
    expect(today.standing!.total, 1);
  });

  test('Bereich am selben Tag an und nach der Einnahme aus: die Einnahme zählt', () async {
    final day = await db.today();
    await db.setGoal(1, day);
    await db.setMedsOn(true, day);
    final id = await db.saveMed(metoprolol(day), [8 * 60]);
    await db.take(id, day, 8 * 60, 1);

    await db.setMedsOn(false, day);
    expect((await loadToday(db, day)).standing!.total, 1);
    await db.setMedsOn(true, day);
    final today = await loadToday(db, day);
    expect(today.standing!.total, 1);
    expect(today.meds.single.done, isTrue);
  });

  test('Bereich aus: keine Einnahme-Pings und kein Bestandshinweis', () async {
    final notifier = FakeNotifier();
    // addCount stempelt mit der echten Uhr, darum hier keine feste Zeit
    final replanner = Replanner(db, notifier, FakeCalendars());
    addTearDown(replanner.dispose);
    final day = await db.today();
    await db.setGoal(1, day);
    await db.setMedsOn(true, day);
    await db.saveMed(metoprolol(day), [12 * 60], count: 2);

    await replanner.replan();
    expect(notifier.scheduled.map((p) => p.kind), containsAll([PingKind.med, PingKind.stock]));

    await db.setMedsOn(false, day);
    await replanner.replan();
    expect(
      notifier.scheduled.where((p) => [PingKind.med, PingKind.medQuiet, PingKind.stock].contains(p.kind)),
      isEmpty,
    );
  });

  test('mit Bereich an fehlt die Vorlage „Medikamente nehmen“', () async {
    bool offered(List<TemplateGroup> groups) =>
        groups.any((g) => g.templates.any((t) => t.title == 'Medikamente nehmen'));
    expect(offered(await loadTemplates(db: db)), isTrue);
    await db.setMedsOn(true, await db.today());
    expect(offered(await loadTemplates(db: db)), isFalse);
    expect(offered(await loadTemplates()), isTrue);
  });

  test('halbe Stück und Reichweite als Text', () {
    expect([pieces(0.5), pieces(1), pieces(1.5), pieces(12)], ['½', '1', '1½', '12']);
    expect(stockLine('Metoprolol', const Stock(left: 7, daysLeft: 7, low: true)), 'Metoprolol reicht noch 7 Tage');
    expect(stockLine('Metoprolol', const Stock(left: 1, daysLeft: 1, low: true)), 'Metoprolol reicht noch 1 Tag');
    expect(stockLine('Metoprolol', const Stock(left: -2, daysLeft: 0, low: true)), 'Metoprolol ist aufgebraucht');
  });

  group('Oberfläche', () {
    late FakeNotifier notifier;

    setUp(() => notifier = FakeNotifier());

    // Laden heißt hier viele Abfragen hintereinander, jede braucht echte Zeit und danach einen Frame
    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump();
      }
      await tester.pumpAndSettle();
    }

    Widget app(Widget home) => MaterialApp(
      theme: buildTheme(Brightness.light),
      locale: const Locale('de'),
      supportedLocales: const [Locale('de')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: home,
    );

    testWidgets('Heute: Gruppe Medikamente, Abhaken senkt den Bestand, Rückgängig hebt ihn', (tester) async {
      final semantics = tester.ensureSemantics();
      final day = todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(onboarded: Value(true)));
        await db.setGoal(1, day);
        await db.setMedsOn(true, day);
        await db.saveMed(metoprolol(day), [8 * 60 + 30], count: 7);
        await Future<void>.delayed(const Duration(milliseconds: 5));
      });
      await tester.pumpWidget(
        app(
          Shell(
            db: db,
            notifier: notifier,
            calendars: FakeCalendars(),
            unlocker: FakeUnlocker(),
            replanner: Replanner(db, notifier, FakeCalendars()),
          ),
        ),
      );
      await settle(tester);

      expect(find.bySemanticsLabel('Medikamente'), findsOneWidget);
      expect(find.bySemanticsLabel('Aufgaben'), findsOneWidget);
      expect(find.text('50 mg · 08:30'), findsOneWidget);
      expect(find.text('Metoprolol reicht noch 7 Tage'), findsOneWidget);
      expect(find.textContaining('Ziel 0/1', findRichText: true), findsOneWidget);

      await tester.tap(find.bySemanticsLabel('Metoprolol um 08:30 abhaken'));
      await settle(tester);
      expect(find.text('Genommen: Metoprolol'), findsOneWidget);
      expect(find.text('Metoprolol reicht noch 6 Tage'), findsOneWidget);
      expect(find.text('50 mg · für heute genommen'), findsOneWidget);
      expect(find.textContaining('geschafft', findRichText: true), findsOneWidget);

      await tester.tap(find.text('Rückgängig'));
      await settle(tester);
      expect(find.text('Metoprolol reicht noch 7 Tage'), findsOneWidget);
      expect(find.bySemanticsLabel('Metoprolol um 08:30 abhaken'), findsOneWidget);
      semantics.dispose();
    });

    Future<void> showToday(WidgetTester tester, List<int> slots, {bool takenFirst = false}) async {
      final day = todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(onboarded: Value(true), notifyAsked: Value(true)));
        await db.setGoal(1, day);
        await db.setMedsOn(true, day);
        final id = await db.saveMed(metoprolol(day), slots);
        if (takenFirst) await db.take(id, day, slots.first, 1);
      });
      await tester.pumpWidget(
        app(
          Shell(
            db: db,
            notifier: notifier,
            calendars: FakeCalendars(),
            unlocker: FakeUnlocker(),
            replanner: Replanner(db, notifier, FakeCalendars()),
          ),
        ),
      );
      await settle(tester);
    }

    testWidgets('voller Haken nimmt die letzte Einnahme zurück', (tester) async {
      final semantics = tester.ensureSemantics();
      await showToday(tester, [8 * 60], takenFirst: true);
      expect(find.text('50 mg · für heute genommen'), findsOneWidget);

      await tester.tap(find.bySemanticsLabel('Metoprolol, für heute genommen. Zurücknehmen'));
      await settle(tester);
      expect(find.bySemanticsLabel('Metoprolol um 08:00 abhaken'), findsOneWidget);
      expect((await tester.runAsync(db.medFacts))!.single.intakes, isEmpty);
      semantics.dispose();
    });

    testWidgets('zweiter schneller Tipp nimmt nicht gleich die nächste Einnahme mit, die Snackbar nennt die Zeit', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await showToday(tester, [8 * 60, 20 * 60]);

      await tester.tap(find.bySemanticsLabel('Metoprolol um 08:00 abhaken'));
      await settle(tester);
      expect(find.text('Genommen: Metoprolol, 08:00'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Metoprolol um 20:00 abhaken'));
      await settle(tester);
      expect((await tester.runAsync(db.medFacts))!.single.intakes, hasLength(1));
      semantics.dispose();
    });

    testWidgets('ist nichts mehr offen, verschwinden die sichtbaren Einnahme-Benachrichtigungen von heute', (
      tester,
    ) async {
      final day = todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);
      final first = DateTime.parse('${day}T00:00:00Z').difference(DateTime.utc(2026)).inDays * 1000;
      notifier.shown.addAll([first + 900, first + 901, first + 999, first + 1900]);
      await showToday(tester, [8 * 60, 20 * 60], takenFirst: true);
      expect(notifier.shown, contains(first + 900));

      await tester.tap(find.byType(CheckRing).first);
      await settle(tester);
      expect(notifier.shown, {first + 999, first + 1900});
    });

    testWidgets('Medikamenten-Editor fragt beim Zurück nach, wenn etwas geändert ist', (tester) async {
      await tester.pumpWidget(
        app(
          Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  Navigator.push(context, MaterialPageRoute<void>(builder: (_) => MedEditorScreen(db: db))),
              child: const Text('öffnen'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('öffnen'));
      await settle(tester);
      await tester.tap(find.text('Anderes Medikament'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'z. B. Ibuprofen'), 'Metoprolol');
      await tester.pump();
      // pageBack sucht den englischen Tooltip „Back“
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('Änderungen verwerfen?'), findsOneWidget);

      await tester.tap(find.text('Weiter bearbeiten'));
      await tester.pumpAndSettle();
      expect(find.byType(MedEditorScreen), findsOneWidget);

      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Verwerfen'));
      await tester.pumpAndSettle();
      expect(find.byType(MedEditorScreen), findsNothing);
      expect(await tester.runAsync(db.liveMeds), isEmpty);
    });

    Future<Med> openEditor(WidgetTester tester, String start) async {
      final med = (await tester.runAsync(() async => db.med(await db.saveMed(metoprolol(start), [8 * 60]))))!;
      await tester.pumpWidget(
        app(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => MedEditorScreen(db: db, med: med),
                ),
              ),
              child: const Text('öffnen'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('öffnen'));
      await settle(tester);
      return med;
    }

    final doseField = find.widgetWithText(TextField, 'z. B. 50 mg');
    const question = 'Ab wann gilt die neue Dosis?';

    testWidgets('neue Dosis: der Dialog steht auf heute, der gewählte Tag landet in der Zeile', (tester) async {
      final day = (await tester.runAsync(db.today))!;
      final med = await openEditor(tester, daysBefore(day, 60));
      await tester.enterText(doseField, '100 mg');
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      expect(find.text(question), findsOneWidget);
      expect(find.text('50\u00a0mg auf 100\u00a0mg'), findsOneWidget);
      expect(find.text(dateLabel(day)), findsOneWidget);

      await tester.tap(find.text('Abbrechen'));
      await settle(tester);
      expect(find.byType(MedEditorScreen), findsOneWidget);
      expect((await tester.runAsync(() => db.med(med.id)))!.dose, '50 mg');

      await tester.tap(find.text('Speichern'));
      await settle(tester);
      await tester.tap(find.text(dateLabel(day)));
      await tester.pumpAndSettle();
      final picker = tester.widget<DatePickerDialog>(find.byType(DatePickerDialog));
      expect(picker.firstDate, DateTime.parse(daysBefore(day, 59)));
      expect(picker.lastDate, DateTime.parse(day));
      Navigator.pop(tester.element(find.byType(DatePickerDialog)), DateTime.parse(daysBefore(day, 3)));
      await tester.pumpAndSettle();
      expect(find.text(dateLabel(daysBefore(day, 3))), findsOneWidget);

      await tester.tap(find.text('Speichern').last);
      await settle(tester);
      expect(find.byType(MedEditorScreen), findsNothing);
      final change = (await tester.runAsync(() => db.doseChangesOf(med.id)))!.single;
      expect((change.day, change.fromDose, change.toDose), (daysBefore(day, 3), '50 mg', '100 mg'));
    });

    testWidgets('„Nur Schreibweise geändert“ speichert ohne Dosis-Änderung', (tester) async {
      final day = (await tester.runAsync(db.today))!;
      final med = await openEditor(tester, daysBefore(day, 60));
      await tester.enterText(doseField, '50mg');
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      await tester.tap(find.text('Nur Schreibweise geändert'));
      await settle(tester);
      expect(find.byType(MedEditorScreen), findsNothing);
      expect((await tester.runAsync(() => db.med(med.id)))!.dose, '50mg');
      expect(await tester.runAsync(() => db.doseChangesOf(med.id)), isEmpty);
    });

    testWidgets('zweite Änderung: frühestens am Tag der ersten, auch wenn der schon morgen ist', (tester) async {
      final day = (await tester.runAsync(db.today))!;
      final med = await openEditor(tester, daysBefore(day, 60));
      for (final (first, last) in [(daysBefore(day, 5), day), (nextDay(day), nextDay(day))]) {
        await tester.runAsync(() async {
          for (final c in await db.doseChangesOf(med.id)) {
            await db.deleteDoseChange(c.id);
          }
          await db.saveMed(MedsCompanion(id: Value(med.id), dose: const Value('50 mg')), [8 * 60]);
          await db.saveMed(MedsCompanion(id: Value(med.id), dose: const Value('75 mg')), [8 * 60], doseFrom: first);
        });
        await tester.enterText(doseField, '100 mg');
        await tester.tap(find.text('Speichern'));
        await settle(tester);
        await tester.tap(find.text(dateLabel(last)));
        await tester.pumpAndSettle();
        final picker = tester.widget<DatePickerDialog>(find.byType(DatePickerDialog));
        expect((picker.firstDate, picker.lastDate), (DateTime.parse(first), DateTime.parse(last)));
        Navigator.pop(tester.element(find.byType(DatePickerDialog)));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Abbrechen'));
        await settle(tester);
      }
    });

    testWidgets('am Starttag fragt der Editor nicht', (tester) async {
      final med = await openEditor(tester, (await tester.runAsync(db.today))!);
      await tester.enterText(doseField, '100 mg');
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      expect(find.text(question), findsNothing);
      expect(find.byType(MedEditorScreen), findsNothing);
      expect((await tester.runAsync(() => db.med(med.id)))!.dose, '100 mg');
      expect(await tester.runAsync(() => db.doseChangesOf(med.id)), isEmpty);
    });

    testWidgets('bei 200 % Schrift passt der Dialog zur Dosis', (tester) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 2.75;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final day = (await tester.runAsync(db.today))!;
      await openEditor(tester, daysBefore(day, 60));
      await tester.enterText(doseField, '100 mg');
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      expect(find.text(question), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Heute: mit fälligem Medikament fragt die App einmal nach Benachrichtigungen', (tester) async {
      final day = todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);
      notifier.allowed = false;
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(onboarded: Value(true), remindersOn: Value(false)));
        await db.setGoal(1, day);
        await db.setMedsOn(true, day);
        await db.saveMed(metoprolol(day), [8 * 60]);
      });
      await tester.pumpWidget(
        app(
          Shell(
            db: db,
            notifier: notifier,
            calendars: FakeCalendars(),
            unlocker: FakeUnlocker(),
            replanner: Replanner(db, notifier, FakeCalendars()),
          ),
        ),
      );
      await settle(tester);
      expect(find.text('Erinnerungen'), findsOneWidget);
      expect((await tester.runAsync(db.prefs))!.notifyAsked, isTrue);
    });

    testWidgets('die erste Uhrzeit ersetzt die Vorauswahl, von Hand gewählt bleibt beides', (tester) async {
      bool waking() => tester.widget<FilterChip>(find.byType(FilterChip)).selected;
      Future<void> addTime() async {
        await tester.ensureVisible(find.text('Uhrzeit'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Uhrzeit'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
      }

      await tester.pumpWidget(app(MedEditorScreen(db: db)));
      await settle(tester);
      await tester.tap(find.text('Anderes Medikament'));
      await tester.pumpAndSettle();
      expect(waking(), isTrue);
      await addTime();
      expect(waking(), isFalse);
      expect(find.text('08:00'), findsOneWidget);
      expect(find.textContaining('ist jetzt aus.'), findsOneWidget);

      await tester.ensureVisible(find.byType(FilterChip));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(FilterChip));
      await tester.pump();
      expect(find.textContaining('ist jetzt aus.'), findsNothing);
      await addTime();
      expect(waking(), isTrue);
    });

    testWidgets('Editor warnt beim Speichern vor einer Einnahme in der Ruhezeit', (tester) async {
      await tester.pumpWidget(app(MedEditorScreen(db: db)));
      await settle(tester);
      await tester.tap(find.text('Anderes Medikament'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Speichern'));
      await tester.pump();
      expect(find.text('Gib dem Medikament noch einen Namen.'), findsOneWidget);

      await tester.enterText(find.widgetWithText(TextField, 'z. B. Ibuprofen'), 'Metoprolol');
      await tester.ensureVisible(find.text('Nach dem Aufwachen'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Nach dem Aufwachen'));
      await tester.pump();
      await tester.tap(find.text('Speichern'));
      await tester.pump();
      expect(find.text('Leg noch fest, wann du es nimmst.'), findsOneWidget);

      await tester.tap(find.text('Uhrzeit'));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.keyboard_outlined));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(of: find.byType(TimePickerDialog), matching: find.byType(TextField)).first,
        '23',
      );
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('23:00'));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Einnahme um 23:00, ändern'), findsOneWidget);

      await tester.tap(find.text('Speichern'));
      await settle(tester);
      expect(find.text('Einnahme um 23:00'), findsOneWidget);
      expect(find.text('Liegt in deiner Ruhezeit. Die Erinnerung kommt leise.'), findsOneWidget);

      await tester.tap(find.text('So speichern'));
      await settle(tester);
      final med = (await tester.runAsync(db.liveMeds))!.single;
      expect(med.name, 'Metoprolol');
      expect((await tester.runAsync(() => db.medSlotsOn(med.startDay)))![med.id], [23 * 60]);
    });

    Future<void> add(WidgetTester tester, {double scale = 1}) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 2.75;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(app(MedEditorScreen(db: db)));
      await settle(tester);
    }

    final search = find.widgetWithText(TextField, 'Wirkstoff oder Handelsname');
    bool chosen(WidgetTester tester, String label) =>
        tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, label)).selected;

    testWidgets('neu: suchen über den Handelsnamen, Form, Stärke, nach dem Aufwachen', (tester) async {
      await add(tester);
      expect(find.text('Häufige Medikamente'), findsOneWidget);
      expect(find.text('Ibuprofen'), findsOneWidget);
      await tester.enterText(search, 'beloc');
      await tester.pump();
      expect(find.text('Ibuprofen'), findsNothing);
      await tester.tap(find.text('Metoprolol'));
      await tester.pumpAndSettle();

      expect(find.text('Stärken, die es gibt'), findsNothing);
      await tester.tap(find.text('Tablette'));
      await tester.pumpAndSettle();
      expect(find.text('Welche für dich gilt, steht auf deiner Packung oder im Medikationsplan.'), findsOneWidget);
      // keine Stärke ist vorgeschlagen
      for (final s in ['50 mg', '100 mg', 'Andere Stärke']) {
        expect(chosen(tester, s), isFalse, reason: s);
      }
      await tester.tap(find.text('50 mg'));
      await tester.pump();
      expect(chosen(tester, '50 mg'), isTrue);
      expect(find.textContaining('Ohne beides um 09:00.'), findsOneWidget);

      await tester.tap(find.text('Speichern'));
      await settle(tester);
      final med = (await tester.runAsync(db.liveMeds))!.single;
      expect((med.name, med.dose), ('Metoprolol', '50 mg'));
      expect((await tester.runAsync(() => db.medSlotsOn(med.startDay)))![med.id], [wakeSlot]);
    });

    testWidgets('neu: „Andere Stärke“ mit eigenem Feld, eine andere Form nimmt die Stärke zurück', (tester) async {
      await add(tester);
      await tester.enterText(search, 'Venlafaxin');
      await tester.pump();
      await tester.tap(find.widgetWithText(ListTile, 'Venlafaxin'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Retardkapsel'));
      await tester.pump();
      await tester.tap(find.text('75 mg'));
      await tester.pump();
      await tester.tap(find.text('Tablette'));
      await tester.pump();
      expect(chosen(tester, '75 mg'), isFalse);
      await tester.tap(find.text('Andere Stärke'));
      await tester.pump();
      // ein Hinweis im Knoten des Felds ginge auf Android verloren
      expect(tester.getSemantics(find.textContaining('Welche für dich gilt')).flagsCollection.isTextField, isFalse);
      expect(tester.getSemantics(doseField).label, 'Dosis\nz. B. 50 mg');
      await tester.enterText(doseField, '50 mg');
      await tester.pump();
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      expect((await tester.runAsync(db.liveMeds))!.single.dose, '50 mg');
    });

    testWidgets('neu: „Anderes Medikament“ übernimmt den getippten Namen', (tester) async {
      await add(tester);
      await tester.enterText(search, 'Vortioxetin');
      await tester.pump();
      expect(find.text('Nicht in der Liste.'), findsOneWidget);
      await tester.tap(find.text('Anderes Medikament'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextField, 'Vortioxetin'), findsOneWidget);
      await tester.enterText(doseField, '10 mg');
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      final med = (await tester.runAsync(db.liveMeds))!.single;
      expect((med.name, med.dose), ('Vortioxetin', '10 mg'));
    });

    testWidgets('neu: Zurück aus „Ändern“ führt zum Medikament, die Stärke bleibt', (tester) async {
      await add(tester);
      await tester.tap(find.text('Paracetamol'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Kapsel'));
      await tester.pump();
      await tester.tap(find.text('500 mg'));
      await tester.pump();
      await tester.tap(find.text('Ändern'));
      await tester.pumpAndSettle();
      expect(search, findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(chosen(tester, '500 mg'), isTrue);
    });

    testWidgets('neu: lange Reihen bei 200 % Schrift, jede Stärke ist tippbar', (tester) async {
      for (final (name, form, last) in [
        ('Amitriptylin', 'Tablette', '88,38 mg'),
        ('Omeprazol', 'Magensaftresistente Kapsel', '40 mg'),
        ('Vitamin D3', 'Weichkapsel', '20.000 I.E.'),
      ]) {
        await tester.pumpWidget(const SizedBox());
        await add(tester, scale: 2);
        await tester.enterText(search, name);
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(ListTile, name == 'Vitamin D3' ? 'Vitamin D3 (Colecalciferol)' : name));
        await tester.pumpAndSettle();
        await Scrollable.ensureVisible(tester.element(find.text(form)), alignment: 0.5);
        await tester.pumpAndSettle();
        await tester.tap(find.text(form));
        await tester.pumpAndSettle();
        final chip = find.widgetWithText(ChoiceChip, last);
        await tester.scrollUntilVisible(chip, 100, scrollable: find.byType(Scrollable).first);
        await tester.pumpAndSettle();
        expect(tester.getSize(chip).height, greaterThanOrEqualTo(48));
        await tester.tap(chip);
        await tester.pump();
        expect(chosen(tester, last), isTrue);
        expect(tester.takeException(), isNull, reason: name);
      }
    });

    testWidgets('neues Medikament: der Hinweis, wenn es knapp wird, kommt erst mit einem Bestand', (tester) async {
      await tester.pumpWidget(app(MedEditorScreen(db: db)));
      await settle(tester);
      await tester.tap(find.text('Anderes Medikament'));
      await tester.pumpAndSettle();
      final count = find.widgetWithText(TextField, 'Stück, z. B. 28');
      await tester.scrollUntilVisible(count, 100, scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
      // ein Hinweis im Knoten des Felds ginge auf Android verloren
      expect(tester.getSemantics(find.textContaining('Leer lassen')).flagsCollection.isTextField, isFalse);
      expect(tester.getSemantics(count).label, 'Bestand jetzt\nStück, z. B. 28');
      expect(find.text('Hinweis, wenn es knapp wird'), findsNothing);

      await tester.enterText(count, '28');
      await tester.pump();
      expect(find.text('Hinweis, wenn es knapp wird'), findsOneWidget);

      await tester.enterText(count, '');
      await tester.pump();
      expect(find.text('Hinweis, wenn es knapp wird'), findsNothing);
    });

    testWidgets('Neue Packung speichert eine Zählung', (tester) async {
      final day = todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);
      final med = (await tester.runAsync(() async {
        final id = await db.saveMed(metoprolol(day), [8 * 60]);
        return db.med(id);
      }))!;
      await tester.pumpWidget(app(MedEditorScreen(db: db, med: med)));
      await settle(tester);
      // bis unter den Knopf, sonst liegt er hinter „Speichern“
      await tester.scrollUntilVisible(find.text('Absetzen'), 100, scrollable: find.byType(Scrollable).first);
      expect(find.text('Noch kein Bestand gezählt.'), findsOneWidget);
      // ohne Zählung gibt es keinen Hinweis einzustellen
      expect(find.text('ab 7 Tagen Rest'), findsNothing);

      await tester.tap(find.text('Neue Packung'));
      await tester.pumpAndSettle();
      await tester.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), '30');
      await tester.pump();
      await tester.tap(find.text('Speichern').last);
      await settle(tester);
      expect(find.text('Noch 30 Stück, das reicht 30 Tage.'), findsOneWidget);
      expect(find.text('ab 7 Tagen Rest'), findsOneWidget);
    });

    testWidgets('bei 200 % Schrift laufen Heute und Editor ohne Überlauf', (tester) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 2.75;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final day = todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(onboarded: Value(true)));
        await db.setGoal(1, day);
        await db.setMedsOn(true, day);
        await db.saveMed(
          metoprolol(day).copyWith(name: const Value('Paracetamol Tropfen zur Nacht'), perIntake: const Value(1.5)),
          [8 * 60, 20 * 60],
          count: 2,
        );
        // um 04:00 beginnt der App-Tag, so liegt die Zählung vor der festen Uhr und vor der echten
        await db.update(db.medCounts).write(MedCountsCompanion(countedAt: Value(berlin(day, 4))));
      });
      await tester.pumpWidget(
        app(
          Shell(
            db: db,
            notifier: notifier,
            calendars: FakeCalendars(),
            unlocker: FakeUnlocker(),
            replanner: Replanner(db, notifier, FakeCalendars()),
            // abends schöbe die Zeile „Wie war dein Tag?“ das Medikament bei 200 % aus dem Bild
            now: () => berlin(day, 7),
          ),
        ),
      );
      await settle(tester);
      expect(find.text('Paracetamol Tropfen zur Nacht reicht keinen ganzen Tag mehr'), findsOneWidget);
      expect(find.text('50 mg · 1½ Stück · 08:00 · 0 von 2 genommen'), findsOneWidget);

      await tester.ensureVisible(find.text('Paracetamol Tropfen zur Nacht'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paracetamol Tropfen zur Nacht'));
      await settle(tester);
      final list = find.descendant(of: find.byType(MedEditorScreen), matching: find.byType(Scrollable)).first;
      await tester.scrollUntilVisible(find.byTooltip('Ein halbes mehr'), 200, scrollable: list);
      expect(tester.getSize(find.byTooltip('Ein halbes mehr')), const Size(48, 48));
      await tester.scrollUntilVisible(
        find.text('Noch 2 Stück, das reicht keinen ganzen Tag mehr.'),
        200,
        scrollable: list,
      );
      await tester.scrollUntilVisible(find.text('Absetzen'), 200, scrollable: list);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Medikamente: der Schalter schreibt den Bereich, an zeigt Liste und Knopf', (tester) async {
      await tester.pumpWidget(app(MedsScreen(db: db, live: ValueNotifier(null))));
      await settle(tester);
      expect(find.text('Medikament'), findsNothing);

      await tester.scrollUntilVisible(find.text('Medikamente in Kriegich'), 100);
      await tester.tap(find.text('Medikamente in Kriegich'));
      await settle(tester);
      expect(await tester.runAsync(() async => db.medsOn(await db.today())), isTrue);
      await tester.scrollUntilVisible(find.text('Medikament'), 100);
      expect(find.text('Noch keins eingetragen'), findsOneWidget);

      // an verschwindet der Schalter von der Seite, aus geht es unter „Bereiche“
      expect(find.text('Medikamente in Kriegich'), findsNothing);
      await tester.runAsync(() async => db.setMedsOn(false, await db.today()));
      await settle(tester);
      expect(find.text('Medikamente in Kriegich'), findsOneWidget);
    });

    testWidgets('Medikamente: Zeile zum Bestand wie auf Heute, folgt jeder Einnahme', (tester) async {
      final day = todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);
      late String id;
      await tester.runAsync(() async {
        await db.setMedsOn(true, day);
        id = await db.saveMed(metoprolol(day), [8 * 60 + 30], count: 7);
        await db.saveMed(metoprolol(day).copyWith(name: const Value('Ibuprofen')), [9 * 60]);
        await Future<void>.delayed(const Duration(milliseconds: 5));
      });
      await tester.pumpWidget(app(MedsScreen(db: db, live: ValueNotifier(null))));
      await settle(tester);
      expect(find.text('50 mg · 08:30'), findsOneWidget);
      expect(find.text('Bestand reicht noch 7 Tage'), findsOneWidget);
      // Ibuprofen wird nicht gezählt, dort fehlt die Zeile
      expect(find.textContaining('Bestand reicht'), findsOneWidget);
      await tester.runAsync(() => db.take(id, day, 8 * 60 + 30, 1));
      await settle(tester);
      expect(find.text('Bestand reicht noch 6 Tage'), findsOneWidget);
    });

    testWidgets('Stepper: „+“ bleibt beim Hochzählen unter dem Daumen', (tester) async {
      var days = 1;
      await tester.pumpWidget(
        app(
          Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => CountStepper(
                label: 'Hinweis ab',
                count: days,
                min: 1,
                max: 30,
                text: (n) => n == 1 ? 'ab 1 Tag Rest' : 'ab $n Tagen Rest',
                lessTip: 'Ein Tag weniger',
                moreTip: 'Ein Tag mehr',
                onChanged: (n) => setState(() => days = n),
              ),
            ),
          ),
        ),
      );
      final at = tester.getCenter(find.byTooltip('Ein Tag mehr'));
      // „1 Tag“ zu „2 Tagen“ und 9 zu 10 sind die Sprünge, bei denen der Text breiter wird
      for (var i = 0; i < 11; i++) {
        await tester.tap(find.byTooltip('Ein Tag mehr'));
        await tester.pump();
        expect(tester.getCenter(find.byTooltip('Ein Tag mehr')), at);
      }
      expect(days, 12);
    });
  });
}
