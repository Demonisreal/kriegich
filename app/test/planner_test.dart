import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/car.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/focus.dart';
import 'package:schritt/data/money.dart';
import 'package:schritt/data/signs.dart';
import 'package:schritt/data/trips.dart';
import 'package:schritt/features/car/due.dart' show carPayload;
import 'package:schritt/features/shell/shell.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/notify/notifier.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/notify/texts.dart';
import 'package:schritt/src/rust/api/money.dart' show MoneyFlow, NoticeUnit;
import 'package:schritt/src/rust/api/remind.dart';
import 'package:schritt/src/rust/api/tag.dart';
import 'package:schritt/src/rust/api/tasks.dart';
import 'package:schritt/src/rust/api/therapy.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';

// Mittwoch, 09:30 in Berlin
final now = DateTime.utc(2026, 12, 9, 8, 30);
const mi = '2026-12-09';
final miIndex = DateTime.utc(2026, 12, 9).difference(DateTime.utc(2026)).inDays;

void main() {
  late AppDb db;
  late FakeNotifier notifier;
  late Replanner replanner;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });

  setUp(() async {
    db = await bareDb();
    notifier = FakeNotifier();
    replanner = Replanner(db, notifier, FakeCalendars(), now: () => now);
    rootBundle.clear();
  });
  tearDown(() async {
    replanner.dispose();
    await db.close();
  });

  Future<String> task(String title, Reminder level, {int? at, String start = '2026-12-01'}) => db.saveTask(
    TasksCompanion(
      title: Value(title),
      repeatKind: const Value(RepeatKind.daily),
      startDay: Value(start),
      reminderLevel: Value(level),
      timeMin: Value(at),
    ),
    [],
  );

  Iterable<Ping> onWednesday() => notifier.scheduled.where((p) => p.id ~/ 1000 == miIndex);

  bool mentions(Iterable<Ping> pings, String id) => pings.any((p) => p.taskIds.contains(id));

  group('mit Ziel', () {
    late String airing;
    late String laundry;

    setUp(() async {
      await db.setGoal(1, '2026-12-01');
      airing = await task('Lüften', Reminder.persistent);
      laundry = await task('Wäsche', Reminder.normal, at: 14 * 60);
    });

    test('Abhaken plant ohne die Aufgabe', () async {
      await replanner.replan();
      expect(mentions(onWednesday(), airing), isTrue);

      await db.complete(airing, mi, 'Europe/Berlin');
      await replanner.replan();
      expect(mentions(onWednesday(), airing), isFalse);
      expect(mentions(onWednesday(), laundry), isTrue);
      expect(notifier.scheduled.every((p) => p.atMs > now.millisecondsSinceEpoch), isTrue);
    });

    test('ein stummer Tag plant keine Aufgaben-Pings', () async {
      await db.addTokenEvent(TokenKind.quiet, forDay: mi, onDay: mi);
      await replanner.replan();
      expect(onWednesday(), isEmpty);
      // morgen zählt wieder
      expect(notifier.scheduled, isNotEmpty);
    });

    test('remindersOn aus plant keine Aufgaben-Pings', () async {
      await db.savePrefs(const SettingsCompanion(remindersOn: Value(false)));
      await replanner.replan();
      expect(notifier.runs, 1);
      expect(notifier.scheduled, isEmpty);
    });

    test('gleicher Plan setzt nichts neu, erst eine Änderung', () async {
      await replanner.replan();
      final first = notifier.scheduled.length;
      expect(first, greaterThan(0));
      await replanner.replan();
      expect(notifier.runs, 1);
      expect(notifier.scheduled, hasLength(first));

      notifier.exact = false;
      await replanner.replan();
      expect(notifier.runs, 2);

      await db.complete(airing, mi, 'Europe/Berlin');
      await replanner.replan();
      expect(notifier.runs, 3);

      // nach dem Neustart weiß der Planer nicht, was beim Plugin liegt
      await Replanner(db, notifier, FakeCalendars(), now: () => now).replan();
      expect(notifier.runs, 4);
    });

    test('räumt bei jedem Lauf weg, was vor dem App-Tag liegt, auch ohne neuen Plan', () async {
      var at = now;
      final own = Replanner(db, notifier, FakeCalendars(), now: () => at);
      await own.replan();
      await own.replan();
      expect(notifier.runs, 1);
      expect(notifier.cleared, [mi, mi]);
      // 03:59 und 04:00 in Berlin
      at = DateTime.utc(2026, 12, 10, 2, 59);
      await own.replan();
      at = DateTime.utc(2026, 12, 10, 3);
      await own.replan();
      expect(notifier.cleared.skip(2), [mi, '2026-12-10']);
    });

    test('Losgehen von kurz vor 04:00 darf bis 04:20 stehen bleiben', () async {
      for (final (minute, leave) in [(0, true), (19, true), (20, false)]) {
        await Replanner(db, notifier, FakeCalendars(), now: () => DateTime.utc(2026, 12, 9, 3, minute)).replan();
        expect(notifier.spared.leave, leave, reason: '04:$minute');
      }
    });

    test('eine Terminmeldung vom Vortag bleibt, bis der Termin beginnt', () async {
      // die Ruhezeit rechnet in der Zeit des Geräts
      DateTime at(int hour, [int minute = 0]) => DateTime(2026, 12, 9, hour, minute);
      await db.savePrefs(
        const SettingsCompanion(apptsOn: Value(true), quietFromMin: Value(22 * 60), quietToMin: Value(8 * 60)),
      );
      for (final (start, clock, prep) in [
        (at(4, 30), at(4, 29), true),
        (at(4, 30), at(4, 30), false),
        // 07:00 ist Ruhezeit, gemeldet um 21:59
        (at(9), at(8, 59), true),
        (at(9), at(9), false),
        // gemeldet heute um 13:00
        (at(15), at(9), false),
        // gemeldet erst heute Abend
        (at(33), at(9), false),
      ]) {
        await db.delete(db.appointments).go();
        await db.saveAppointment(kind: ApptKind.psychiatry, title: 'Dr. Berg', at: start);
        await Replanner(db, notifier, FakeCalendars(), now: () => clock).replan();
        expect(notifier.spared.prep, prep, reason: '$start um $clock');
      }
    });

    test('scheitert das Wegräumen, stehen die Erinnerungen trotzdem', () async {
      notifier.failClear = true;
      await replanner.replan();
      expect(onWednesday(), isNotEmpty);
    });

    test('Termin gelöscht und neu zur selben Zeit: der Ping zeigt auf den neuen', () async {
      final at = now.add(const Duration(hours: 5));
      final old = await db.saveAppointment(kind: ApptKind.psychiatry, title: 'Dr. Berg', at: at);
      await replanner.replan();
      expect(notifier.scheduled.where((p) => p.kind == PingKind.prep), isEmpty);

      await db.savePrefs(const SettingsCompanion(apptsOn: Value(true)));
      await replanner.replan();
      expect(notifier.scheduled.singleWhere((p) => p.kind == PingKind.prep).taskIds, [old]);

      await db.deleteAppointment(old);
      final fresh = await db.saveAppointment(kind: ApptKind.psychiatry, title: 'Dr. Berg', at: at);
      final runs = notifier.runs;
      await replanner.replan();
      expect(notifier.runs, runs + 1);
      final prep = notifier.scheduled.singleWhere((p) => p.kind == PingKind.prep);
      expect(prep.taskIds, [fresh]);
      expect(prep.atMs.toInt(), at.subtract(const Duration(hours: 2)).millisecondsSinceEpoch);
      expect(notifier.payloads[prep.id], 'prep:$fresh@${at.millisecondsSinceEpoch}');
    });

    test('der Payload nennt nur IDs, und ein neues Mittel zur selben Zeit löst den alten ab', () async {
      await db.setMedsOn(true, mi);
      Future<String> med(String name) =>
          db.saveMed(MedsCompanion(name: Value(name), perIntake: const Value(1), startDay: Value(mi)), const [12 * 60]);
      final old = await med('Testmittel');
      await replanner.replan();
      String? payload(PingKind kind) => notifier.payloads[onWednesday().firstWhere((p) => p.kind == kind).id];
      expect(payload(PingKind.med), startsWith('${rowPayload}med-$old'));
      expect(payload(PingKind.task), '$rowPayload$airing');
      expect(payload(PingKind.evening), eveningPayload);
      expect(notifier.payloads.values.nonNulls.where((p) => p.contains('Testmittel') || p.contains('Lüften')), isEmpty);

      await (db.update(
        db.meds,
      )..where((m) => m.id.equals(old))).write(MedsCompanion(deletedAt: Value(now), deletedDay: const Value(mi)));
      final fresh = await med('Anderes');
      final runs = notifier.runs;
      await replanner.replan();
      expect(notifier.runs, runs + 1);
      expect(payload(PingKind.med), startsWith('${rowPayload}med-$fresh'));
    });

    test('Lauf während Lauf wird genau einmal nachgeholt', () async {
      final hold = notifier.hold = Completer();
      final first = replanner.replan();
      while (notifier.runs == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await db.complete(airing, mi, 'Europe/Berlin');
      await replanner.replan();
      await replanner.replan();
      notifier.hold = null;
      hold.complete();
      await first;
      expect(notifier.runs, 2);
      expect(mentions(onWednesday(), airing), isFalse);
    });

    test('der mittlere Ping scheitert: die Medikamente danach stehen, beim nächsten Lauf kommt er nach', () async {
      await db.setMedsOn(true, mi);
      await db.saveMed(
        MedsCompanion(name: const Value('Testmittel'), perIntake: const Value(1), startDay: Value(mi)),
        const [21 * 60],
      );
      await replanner.replan();
      final all = [...onWednesday()]..sort((a, b) => a.atMs.compareTo(b.atMs));
      final intake = all.lastWhere((p) => p.kind == PingKind.med);
      final middle = all[all.indexOf(intake) - 1];
      expect(all.first.id, isNot(middle.id));

      notifier.failPing = (p) => p.id == middle.id;
      final cal = _CountedCalendars();
      final own = Replanner(db, notifier, cal, now: () => now);
      await db.savePrefs(const SettingsCompanion(calendarOn: Value(true)));
      await own.replan();
      expect([for (final p in onWednesday()) p.id], containsAll([all.first.id, intake.id]));
      expect([for (final p in onWednesday()) p.id], isNot(contains(middle.id)));
      expect(cal.asks, greaterThan(1));

      notifier.failPing = null;
      await own.replan();
      expect([for (final p in onWednesday()) p.id], contains(middle.id));
      final runs = notifier.runs;
      await own.replan();
      expect(notifier.runs, runs);
    });

    test('mehrere schnelle Änderungen ergeben einen Lauf', () async {
      replanner.start();
      for (final goal in [2, 3, 1]) {
        await db.setGoal(goal, '2026-12-10');
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      await Future<void>.delayed(const Duration(milliseconds: 900));
      expect(notifier.runs, 1);
    });
  });

  group('Timer', () {
    late String airing;

    setUp(() async {
      await db.setGoal(1, '2026-12-01');
      airing = await task('Lüften', Reminder.off);
      await db.setMedsOn(true, mi);
      await db.saveMed(const MedsCompanion(name: Value('Testmittel'), perIntake: Value(1), startDay: Value(mi)), const [
        12 * 60,
      ]);
      notifier.focusShown = true;
    });

    Future<void> run(String taskId) => db
        .into(db.focusRuns)
        .insertOnConflictUpdate(
          FocusRunsCompanion.insert(
            id: const Value(1),
            taskId: Value(taskId),
            localDay: mi,
            startedAt: now,
            endsAt: now.add(const Duration(minutes: 10)),
            minutes: 10,
          ),
        );
    List<Ping> focus() => [
      for (final p in notifier.scheduled)
        if (p.kind == PingKind.focus) p,
    ];
    bool meds() => onWednesday().any((p) => p.kind == PingKind.med);

    test('eine laufende Sitzung meldet sich zu ihrem Ende, ein Neustart der App plant sie wieder', () async {
      await run(airing);
      await replanner.replan();
      final ping = focus().single;
      expect(ping.atMs.toInt(), now.add(const Duration(minutes: 10)).millisecondsSinceEpoch);
      expect((notifier.payloads[ping.id], notifier.focusShown), (null, true));
      await Replanner(db, notifier, FakeCalendars(), now: () => now).replan();
      expect((focus().length, meds()), (1, true));
    });

    test('fehlt die Aufgabe, ist sie gelöscht oder schon erledigt, planen Medikamente trotzdem', () async {
      final gone = await task('Wäsche', Reminder.off);
      await db.deleteTask(gone);
      final done = await task('Müll', Reminder.off);
      await db.complete(done, mi, 'Europe/Berlin');
      for (final id in ['gibt es nicht', gone, done]) {
        notifier.focusShown = true;
        await run(id);
        await Replanner(db, notifier, FakeCalendars(), now: () => now).replan();
        expect((focus().length, meds(), notifier.focusShown), (0, true, false), reason: id);
      }
    });

    test('Starten plant den Ping von selbst, Abschließen und Abbrechen räumen ihn aus der Leiste', () async {
      Future<void> soon() => Future<void>.delayed(const Duration(milliseconds: 1200));
      final entry = (await loadToday(db, mi, now: () => now)).open.single;
      replanner.start();
      for (final end in [() => db.finishFocus(now, 'Europe/Berlin', early: true), db.stopFocus]) {
        await db.undo(airing, mi);
        await db.startFocus(entry, day: mi, now: now);
        await soon();
        expect(focus(), hasLength(1));
        notifier.focusShown = true;
        await end();
        await soon();
        expect((focus().length, notifier.focusShown), (0, false));
      }
    });

    test('eine zweite Zeile hält das Planen nicht auf', () async {
      await run(airing);
      await db.customStatement(
        'INSERT INTO focus_runs (task_id, local_day, started_at, ends_at, minutes) '
        'SELECT task_id, local_day, started_at, ends_at, minutes FROM focus_runs',
      );
      await replanner.replan();
      expect((focus().length, meds()), (1, true));
    });

    test('eine Runde mit Fotos meldet der Planer nicht, eine Sitzung ohne Aufgabe auch nicht', () async {
      for (final other in ['gap_min = 5', 'task_id = NULL', "gap_min = 5, task_id = NULL, run_id = 'r'"]) {
        notifier.scheduled.clear();
        await run(airing);
        await db.customStatement('UPDATE focus_runs SET $other');
        await Replanner(db, notifier, FakeCalendars(), now: () => now).replan();
        expect((focus().length, meds()), (0, true), reason: other);
        expect(await db.select(db.focusRuns).get(), hasLength(1), reason: other);
        await db.customStatement('DELETE FROM focus_runs');
      }
    });

    test('eine Sitzung mit kaputtem Tag oder kaputter Zeit geht weg, Medikamente planen trotzdem', () async {
      for (final broken in ["local_day = 'kaputt'", "ends_at = 'kaputt'", "started_at = ''"]) {
        notifier
          ..scheduled.clear()
          ..focusShown = true;
        await run(airing);
        await db.customStatement('UPDATE focus_runs SET $broken');
        await Replanner(db, notifier, FakeCalendars(), now: () => now).replan();
        expect((focus().length, meds(), notifier.focusShown), (0, true, false), reason: broken);
        expect(await db.select(db.focusRuns).get(), isEmpty, reason: broken);
      }
    });

    test('lässt sich die kaputte Sitzung nicht löschen, planen Medikamente auch', () async {
      await run(airing);
      await db.customStatement("UPDATE focus_runs SET local_day = 'kaputt'");
      await db.customStatement(
        "CREATE TRIGGER voll BEFORE DELETE ON focus_runs BEGIN SELECT RAISE(ABORT, 'kein Platz'); END",
      );
      await replanner.replan();
      expect((focus().length, meds()), (0, true));
    });

    test('Abhaken und Löschen nehmen den Ping zurück', () async {
      for (final end in [() => db.complete(airing, mi, 'Europe/Berlin'), () => db.deleteTask(airing)]) {
        await run(airing);
        await db.undo(airing, mi);
        notifier.focusShown = true;
        await replanner.replan();
        expect(focus(), hasLength(1));
        await end();
        await replanner.replan();
        expect((focus().length, notifier.focusShown), (0, false));
      }
    });

    test('lässt sich die Leiste nicht lesen, stehen die Medikamente trotzdem', () async {
      notifier.failClear = true;
      await replanner.replan();
      expect(meds(), isTrue);
    });
  });

  test('vor dem ersten Ziel bleibt nichts geplant', () async {
    await task('Lüften', Reminder.persistent);
    await replanner.replan();
    expect(notifier.runs, 1);
    expect(notifier.scheduled, isEmpty);
  });

  group('Wege und Fristen', () {
    // Freitag 10:00, los um 09:20
    final friday = DateTime(2026, 12, 11, 10);

    Future<String> trip({DateTime? at, String title = 'Zahnarztpraxis'}) async {
      await db.saveTrip(
        TripsCompanion(
          title: Value(title),
          at: Value(at ?? friday),
          wayMin: const Value(30),
          readyMin: const Value(45),
          breakfastMin: const Value(0),
          bufferMin: const Value(10),
          items: const Value('[]'),
        ),
      );
      return (await db.lastTrips()).first.id;
    }

    // letzter Tag zum Kündigen ist der 23. Dezember
    Future<String> contract() => db.saveMoneyItem(
      const MoneyItemsCompanion(
        title: Value('Fitnessstudio'),
        cents: Value(2990),
        flow: Value(MoneyFlow.cost),
        anchorDay: Value('2026-12-01'),
        termEnd: Value('2027-01-23'),
        noticeCount: Value(1),
        noticeUnit: Value(NoticeUnit.months),
        renewMonths: Value(12),
      ),
    );

    setUp(
      () => db.savePrefs(
        SettingsCompanion(
          timeZone: Value(friday.timeZoneOffset == Duration.zero ? 'UTC' : 'Europe/Berlin'),
          tripsOn: const Value(true),
          moneyOn: const Value(true),
          quietFromMin: const Value(22 * 60),
          quietToMin: const Value(480),
        ),
      ),
    );

    List<DateTime> times(String channel) => [
      for (final n in notifier.notices)
        if (n.channel.id == channel) n.at.toLocal(),
    ];

    test('kommen auch ohne Tagesziel und nennen nie Titel, Ort oder Betrag', () async {
      await trip();
      await contract();
      await replanner.replan();
      expect(times('trips'), hasLength(2));
      expect(times('trips').last, DateTime(2026, 12, 11, 9));
      expect(times('deadlines'), [DateTime(2026, 12, 9, 12), DateTime(2026, 12, 20, 12)]);
      final spoken = [for (final n in notifier.notices) '${n.title} ${n.body} ${n.channel.name}'].join(' ');
      for (final word in ['Zahnarzt', 'Fitness', '29', '10:00', '€']) {
        expect(spoken, isNot(contains(word)));
      }
      expect({for (final n in notifier.notices) n.id}, hasLength(notifier.notices.length));
      expect(notifier.scheduled, isEmpty);
    });

    test('Termin verschoben: die alte Zeit ist weg, die neue steht da', () async {
      final appt = await db.saveAppointment(kind: ApptKind.psychiatry, title: 'Dr. Berg', at: friday);
      await db.saveTrip(
        TripsCompanion(
          title: const Value('Dr. Berg'),
          at: Value(friday),
          appointmentId: Value(appt),
          wayMin: const Value(30),
          readyMin: const Value(45),
          breakfastMin: const Value(0),
          bufferMin: const Value(10),
          items: const Value('[]'),
        ),
      );
      await replanner.replan();
      expect(times('trips').last, DateTime(2026, 12, 11, 9));
      await db.saveAppointment(
        id: appt,
        kind: ApptKind.psychiatry,
        title: 'Dr. Berg',
        at: friday.add(const Duration(days: 3, hours: 4)),
      );
      await replanner.replan();
      expect(times('trips').where((t) => t.day == 11 || t.day == 10), isEmpty);
      expect(times('trips').last, DateTime(2026, 12, 14, 13));
      await db.deleteAppointment(appt);
      await replanner.replan();
      expect(notifier.notices, isEmpty);
    });

    test('gleicher Plan setzt nichts neu', () async {
      await trip();
      await replanner.replan();
      await replanner.replan();
      expect(notifier.runs, 1);
      await trip(title: 'Sport', at: friday.add(const Duration(hours: 8)));
      await replanner.replan();
      expect(notifier.runs, 2);
    });

    test('TÜV: zweimal, ohne ein Wort zum Auto, und am Tag der Vertragsfrist mit eigener Nummer', () async {
      await db.savePrefs(const SettingsCompanion(carOn: Value(true)));
      await db.saveMoneyItem(MoneyItemsCompanion(id: Value(await contract()), termEnd: const Value('2027-01-24')));
      await db.changeCar(const CarsCompanion(title: Value('Golf'), inspection: Value('2026-12')));
      await replanner.replan();
      expect(times('deadlines'), [DateTime(2026, 12, 10, 12), DateTime(2026, 12, 21, 12), DateTime(2026, 12, 21, 12)]);
      expect({for (final n in notifier.notices) n.id}, hasLength(3));
      await db.changeCar(const CarsCompanion(inspection: Value('2027-01')));
      await db.deleteMoneyItem((await db.liveMoneyItems()).single.id);
      await replanner.replan();
      expect(times('deadlines'), [DateTime(2027, 1, 3, 12)]);
      final spoken = [for (final n in notifier.notices) '${n.title} ${n.body} ${n.channel.name}'].join(' ');
      for (final word in ['Auto', 'Golf', 'TÜV', 'Plakette', 'Januar', '€']) {
        expect(spoken, isNot(contains(word)));
      }
      expect(notifier.notices.single.payload, carPayload);
    });

    test('nach „Als Aufgabe anlegen“ meldet sich der TÜV nicht mehr', () async {
      await db.savePrefs(const SettingsCompanion(carOn: Value(true)));
      await db.changeCar(const CarsCompanion(inspection: Value('2026-12')));
      await replanner.replan();
      expect(times('deadlines'), [DateTime(2026, 12, 21, 12)]);
      await db.planInspection((await db.nextCarAsk(DateTime(2026, 12, 9, 8)))!);
      await replanner.replan();
      expect(times('deadlines'), isEmpty);
    });

    test('„Heute geht nichts“ schiebt die Frist, die schon gekommen ist nicht noch einmal', () async {
      await contract();
      final (first, later) = (DateTime(2026, 12, 9, 12), DateTime(2026, 12, 20, 12));
      await db.addTokenEvent(TokenKind.quiet, forDay: mi, onDay: mi);
      for (final (hour, expected) in [
        (8, [DateTime(2026, 12, 10, 12), later]),
        (13, [first, later]),
      ]) {
        await db.update(db.tokenEvents).write(TokenEventsCompanion(createdAt: Value(DateTime(2026, 12, 9, hour))));
        await replanner.replan();
        expect(times('deadlines'), expected, reason: 'um $hour');
      }
    });

    test('Erinnerungen aus: keine Frist, Losgehen kommt trotzdem', () async {
      await trip();
      await contract();
      await db.savePrefs(const SettingsCompanion(remindersOn: Value(false)));
      await replanner.replan();
      expect(times('deadlines'), isEmpty);
      expect(times('trips'), isNotEmpty);
    });

    test('Bereiche aus ändern an Erinnerungen und Medikamenten nichts', () async {
      await db.setGoal(1, '2026-12-01');
      await task('Lüften', Reminder.persistent);
      await db.savePrefs(const SettingsCompanion(tripsOn: Value(false), moneyOn: Value(false)));
      await replanner.replan();
      final before = [for (final p in notifier.scheduled) (p.id, p.atMs)];
      expect(before, isNotEmpty);
      await trip();
      await contract();
      await replanner.replan();
      expect(notifier.notices, isEmpty);
      expect([for (final p in notifier.scheduled) (p.id, p.atMs)], before);
    });

    for (final (table, gone, stays) in [('money_items', 'deadlines', 'trips'), ('trips', 'trips', 'deadlines')]) {
      test('scheitert $table, kommen Erinnerungen und der andere Bereich trotzdem', () async {
        await db.setGoal(1, '2026-12-01');
        await task('Lüften', Reminder.persistent);
        await trip();
        await contract();
        await replanner.replan();
        final before = [for (final p in notifier.scheduled) (p.id, p.atMs)];
        final other = times(stays);
        expect(other, isNotEmpty);

        await db.customStatement('ALTER TABLE $table RENAME TO kaputt');
        notifier.exact = false;
        await replanner.replan();
        expect(times(gone), isEmpty);
        expect(times(stays), other);
        expect([for (final p in notifier.scheduled) (p.id, p.atMs)], before);
      });
    }

    test('eine Meldung scheitert: alles andere steht, der Kalender gleicht ab, danach neuer Versuch', () async {
      await db.setGoal(1, '2026-12-01');
      await task('Lüften', Reminder.persistent);
      await trip();
      await contract();
      final cal = _CountedCalendars();
      final own = Replanner(db, notifier, cal, now: () => now);
      await db.savePrefs(const SettingsCompanion(calendarOn: Value(true)));
      notifier.failNotice = (n) => n.channel.id == 'trips';
      await own.replan();
      expect(times('trips'), isEmpty);
      expect(times('deadlines'), hasLength(2));
      expect(notifier.scheduled, isNotEmpty);
      expect(cal.asks, greaterThan(1));

      notifier.failNotice = null;
      await own.replan();
      expect(times('trips'), hasLength(2));
      await own.replan();
      expect(notifier.runs, 2);
    });

    test('was in den nächsten Minuten kommt, steht vor den Erinnerungen, der Rest danach', () async {
      await db.setGoal(1, '2026-12-01');
      await task('Lüften', Reminder.persistent);
      // los in einer halben Stunde, die Meldung in zehn Minuten
      final ping = now.toLocal().add(const Duration(minutes: 10));
      await trip(at: ping.add(const Duration(hours: 1)));
      await contract();
      await replanner.replan();
      expect(notifier.scheduled, isNotEmpty);
      final soon = notifier.notices.firstWhere((n) => n.at.toLocal() == ping);
      final late = notifier.notices.last;
      expect(notifier.order.first, soon.id);
      expect(notifier.order.indexOf(late.id), greaterThan(notifier.order.indexOf(notifier.scheduled.last.id)));
    });

    test('von mehr als vierzig bleiben die frühesten vierzig', () async {
      for (var i = 0; i < 45; i++) {
        await trip(title: 'Weg $i', at: DateTime(2026, 12, 11 + i, 10));
      }
      await replanner.replan();
      final all = times('trips');
      expect(all, hasLength(40));
      expect(all, [...all]..sort());
      expect((all.first.day, all.last.isBefore(DateTime(2027))), (10, true));
    });

    test('ein Ruhetag heute schiebt die Frist nur, wenn er wirklich gilt', () async {
      await contract();
      await db.setGoal(1, '2026-12-01');
      await task('Lüften', Reminder.persistent);
      final later = DateTime(2026, 12, 20, 12);
      for (final (monday, expected) in [
        (false, DateTime(2026, 12, 10, 12)),
        // ohne Token gibt es eine freie Pause je Woche, die ist dann schon weg
        (true, DateTime(2026, 12, 9, 12)),
      ]) {
        await db.delete(db.tokenEvents).go();
        if (monday) await db.addTokenEvent(TokenKind.pause, forDay: '2026-12-07', onDay: '2026-12-07');
        await db.addTokenEvent(TokenKind.rest, forDay: mi, onDay: mi);
        await db.update(db.tokenEvents).write(TokenEventsCompanion(createdAt: Value(DateTime(2026, 12, 9, 8))));
        await replanner.replan();
        expect(times('deadlines'), [expected, later], reason: monday ? 'Pause verbraucht' : 'Pause frei');
      }
      // die kleinere Ansicht macht den Ruhetag nicht gültig
      await db.startSmallView(mi, 3);
      await replanner.replan();
      expect(times('deadlines'), [DateTime(2026, 12, 9, 12), later]);
    });
  });

  test('Texte gibt es für jede Art, ein Bündel sagt, wie viele noch drin sind', () async {
    final texts = await PingTexts.load();
    final kinds = jsonDecode(await rootBundle.loadString('assets/reminders/de.json')) as Map<String, dynamic>;
    for (final kind in PingKind.values) {
      final count = (kinds[kind.name] as List).length;
      final seen = <String>{};
      // am App-Tag 0 ist die Variante einfach n
      for (var n = 0; n < count; n++) {
        final text = texts.of(Ping(atMs: 0, id: n, kind: kind, evening: false, taskIds: const [], count: 1));
        expect(text.title, isNot(contains('!')));
        expect(text.body, isNot(contains('!')));
        expect(text.more, isNull);
        seen.add('${text.title} ${text.body}');
      }
      expect(seen, hasLength(count), reason: kind.name);
    }
    final bundle = Ping(atMs: 0, id: miIndex * 1000, kind: PingKind.task, evening: false, taskIds: const [], count: 3);
    expect(texts.of(bundle).more, 'und 2 weitere');
  });

  test('wohin ein Tipp führt', () {
    Ping ping(PingKind kind, {bool evening = false, List<String> tasks = const []}) =>
        Ping(atMs: 0, id: 0, kind: kind, evening: evening, taskIds: tasks, count: 1);
    for (final (one, meds, payload) in [
      (ping(PingKind.task, tasks: ['a', 'b']), <String>[], 'row:a,b'),
      (ping(PingKind.followup, tasks: ['a']), <String>[], 'row:a'),
      (ping(PingKind.med, tasks: ['a'], evening: true), ['m'], 'row:med-m,a'),
      (ping(PingKind.medQuiet), ['m', 'n'], 'row:med-m,med-n'),
      (ping(PingKind.stock, tasks: ['a']), ['m'], 'stock:med-m'),
      (ping(PingKind.evening, tasks: ['a'], evening: true), <String>[], eveningPayload),
      (ping(PingKind.sparse), <String>[], null),
      (ping(PingKind.prep, tasks: ['t']), <String>[], 'prep:t'),
      (ping(PingKind.task, tasks: [for (var i = 0; i < 12; i++) '$i']), <String>[], 'row:0,1,2,3,4,5,6,7,8,9'),
    ]) {
      expect(pingPayload(one, meds), payload);
    }
    final appt = DateTime.fromMillisecondsSinceEpoch(1797000000000);
    expect(pingPayload(ping(PingKind.prep, tasks: ['t']), const [], appt: appt), 'prep:t@1797000000000');
  });

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  Future<void> show(WidgetTester tester, {String? launch}) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Shell(
          db: db,
          notifier: notifier,
          calendars: FakeCalendars(),
          unlocker: FakeUnlocker(),
          replanner: replanner,
          launchPayload: launch,
        ),
      ),
    );
    await settle(tester);
  }

  Future<void> seed(WidgetTester tester, Reminder level) async {
    final day = todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);
    await tester.runAsync(() async {
      await db.savePrefs(const SettingsCompanion(onboarded: Value(true)));
      await db.setGoal(1, day);
      await task('Lüften', level, start: day);
    });
  }

  testWidgets('der Payload evening öffnet das Token-Sheet, beim Start und beim Tipp', (tester) async {
    await seed(tester, Reminder.off);
    await show(tester, launch: eveningPayload);
    expect(find.text('Heute geht nichts'), findsOneWidget);
    expect(find.text('Abbrechen'), findsOneWidget);

    await tester.tap(find.text('Abbrechen'));
    await settle(tester);
    expect(find.text('Heute geht nichts'), findsNothing);

    notifier.tapped.add(eveningPayload);
    await settle(tester);
    expect(find.text('Heute geht nichts'), findsOneWidget);
  });

  testWidgets('fragt einmal nach Benachrichtigungen, wenn eine Aufgabe eine Erinnerung hat', (tester) async {
    notifier.allowed = false;
    await seed(tester, Reminder.normal);
    await show(tester);
    expect(find.text('Erinnerungen'), findsOneWidget);

    await tester.tap(find.text('Weiter'));
    await settle(tester);
    expect(notifier.asked, 1);
    expect(find.text('Erinnerungen'), findsNothing);
    expect((await tester.runAsync(db.prefs))!.notifyAsked, isTrue);
  });

  testWidgets('nach der Erlaubnis folgt die Akku-Ausnahme', (tester) async {
    notifier
      ..allowed = false
      ..battery = false;
    await seed(tester, Reminder.normal);
    await show(tester);

    await tester.tap(find.text('Weiter'));
    await settle(tester);
    expect(notifier.asked, 1);
    expect(find.text('Im Hintergrund erreichbar'), findsOneWidget);

    await tester.tap(find.text('Ausnahme erlauben'));
    await settle(tester);
    expect(notifier.batteryAsked, 1);
    expect(find.text('Im Hintergrund erreichbar'), findsNothing);
  });

  testWidgets('Nicht jetzt schließt, ohne zu fragen, und kommt nicht wieder', (tester) async {
    notifier
      ..allowed = false
      ..battery = false;
    await seed(tester, Reminder.normal);
    await show(tester);

    await tester.tap(find.text('Nicht jetzt'));
    await settle(tester);
    expect(find.text('Erinnerungen'), findsNothing);
    expect(notifier.asked, 0);
    expect(notifier.batteryAsked, 0);

    await tester.runAsync(
      () => task('Wäsche', Reminder.normal, start: todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240)),
    );
    await settle(tester);
    expect(find.text('Erinnerungen'), findsNothing);
  });
}

class _CountedCalendars extends FakeCalendars {
  var asks = 0;

  @override
  Future<bool> permitted() async {
    asks++;
    return super.permitted();
  }
}
