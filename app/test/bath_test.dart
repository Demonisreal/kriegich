import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/calendar/calendar.dart' show dayStart;
import 'package:schritt/data/bath.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/bath/bath_screen.dart';
import 'package:schritt/features/today/today.dart' show daysBefore, nextDay;
import 'package:schritt/src/rust/api/bath.dart';
import 'package:schritt/src/rust/api/tasks.dart';
import 'package:schritt/src/rust/api/therapy.dart' show ApptKind;
import 'package:schritt/src/rust/frb_generated.dart';

import 'fakes.dart';

void main() {
  late DatedDb db;
  late String day;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await bareDb();
    await db.savePrefs(
      SettingsCompanion(timeZone: Value(noonZone()), apptsOn: const Value(true), bathOn: const Value(true)),
    );
    day = await db.today();
  });
  tearDown(() => db.close());

  Future<String> task(
    String title, {
    RepeatKind kind = RepeatKind.daily,
    int weekdays = 0,
    int perWeek = 1,
    String? from,
  }) => db.saveTask(
    TasksCompanion(
      title: Value(title),
      area: const Value(Area.koerper),
      repeatKind: Value(kind),
      weekdays: Value(weekdays),
      perWeek: Value(perWeek),
      startDay: Value(from ?? daysBefore(day, 20)),
    ),
    const [],
  );

  Future<void> link(String id) => db.savePrefs(SettingsCompanion(bathTaskId: Value(id)));

  Future<bool> ticked(String id) async => (await db.liveCompletions()).any((c) => c.taskId == id && c.localDay == day);

  test('Schritte ab Werk ergeben 21, 8 und 2 Minuten', () async {
    final rows = await db.openBathSteps();
    final steps = [
      for (final s in rows)
        BathStep(
          id: s.id,
          part_: s.part,
          secs: s.secs,
          long: s.inLong,
          short: s.inShort,
          two: s.inTwo,
          position: s.position,
        ),
    ];
    expect(
      [for (final l in BathLength.values) bathMinutes(steps: steps, length: l, parts: BathPart.values)],
      [21, 8, 2],
    );
    expect(bathRound(steps: steps, length: BathLength.twoMin, parts: BathPart.values), [brushStep]);
  });

  test('Schritte werden nur einmal angelegt, gelöschte kommen nicht wieder', () async {
    await db.openBathSteps();
    await db.customStatement("UPDATE bath_steps SET deleted_at = '2026-12-10T08:00:00.000Z' WHERE id = 'bath-floss'");
    final again = await db.openBathSteps();
    expect(again, hasLength(12));
    expect(again.map((s) => s.id), isNot(contains('bath-floss')));
  });

  for (final length in BathLength.values) {
    test('$length hakt die fällige Aufgabe ab, Rückgängig nimmt beides zurück', () async {
      final id = await task('Duschen');
      await link(id);
      final done = await db.finishBath(length);
      expect((done.tick, done.task), (BathTick.ticked, 'Duschen'));
      expect((await db.bathDone(day), await ticked(id)), (true, true));
      await done.undo();
      expect((await db.bathDone(day), await ticked(id)), (false, false));
    });
  }

  test('schon abgehakt bleibt nach Rückgängig abgehakt', () async {
    final id = await task('Duschen');
    await link(id);
    await db.complete(id, day, 'Europe/Berlin');
    final done = await db.finishBath(BathLength.short);
    expect(done.tick, BathTick.already);
    await done.undo();
    expect((await db.bathDone(day), await ticked(id)), (false, true));
  });

  test('zweite Runde am selben Tag lässt den Haken der ersten stehen', () async {
    final id = await task('Duschen');
    await link(id);
    await db.finishBath(BathLength.short);
    await (await db.finishBath(BathLength.long)).undo();
    expect((await db.bathDone(day), await ticked(id)), (true, true));
  });

  test('nicht fällig hakt nichts ab', () async {
    final id = await task('Duschen', from: nextDay(day));
    await link(id);
    final done = await db.finishBath(BathLength.long);
    expect((done.tick, done.next), (BathTick.later, nextDay(day)));
    expect(await ticked(id), isFalse);
  });

  test('verschoben, weggelegt, Wochenziel, anderer Wochentag', () async {
    // ein Dienstag
    db.day = day = '2026-12-22';
    Future<(BathTick, String?)> round(String id) async {
      await link(id);
      final done = await db.finishBath(BathLength.long);
      expect(await ticked(id), isFalse);
      return (done.tick, done.next);
    }

    final daily = await task('Duschen');
    await db.shiftTask(daily, nextDay(day));
    expect(await round(daily), (BathTick.later, '2026-12-23'));
    final gone = await task('Baden');
    await db.shiftTask(gone, null);
    expect(await round(gone), (BathTick.notDue, null));
    final twice = await task('Haare waschen', kind: RepeatKind.perWeek, perWeek: 1);
    await db.complete(twice, '2026-12-21', 'Europe/Berlin');
    expect(await round(twice), (BathTick.weekDone, null));
    // Bit 3 ist Donnerstag
    final thursday = await task('Rasieren', kind: RepeatKind.weekdays, weekdays: 8);
    expect(await round(thursday), (BathTick.later, '2026-12-24'));
  });

  test('Runde über 04:00: es zählt der Tag beim Abschluss, Rückgängig trifft denselben', () async {
    db.day = '2026-12-22';
    final id = await task('Duschen', from: '2026-12-01');
    await link(id);
    await db.openBathSteps();
    db.day = day = '2026-12-23';
    final done = await db.finishBath(BathLength.long);
    expect((await db.bathDone('2026-12-22'), await db.bathDone('2026-12-23'), await ticked(id)), (false, true, true));
    db.day = '2026-12-24';
    await done.undo();
    expect((await db.bathDone('2026-12-23'), await ticked(id)), (false, false));
  });

  test('ohne Verbindung oder mit gelöschter Aufgabe zählt nur die Runde', () async {
    expect((await db.finishBath(BathLength.long)).tick, BathTick.none);
    final id = await task('Duschen');
    await link(id);
    await db.deleteTask(id);
    expect((await db.finishBath(BathLength.long)).tick, BathTick.none);
  });

  test('scheitert der Haken, bleibt auch keine Runde liegen', () async {
    await link(await task('Duschen'));
    await db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON completions BEGIN SELECT RAISE(ABORT, 'voll'); END");
    await expectLater(db.finishBath(BathLength.long), throwsA(anything));
    expect(await db.bathDone(day), isFalse);
  });

  test('Haushaltssachen stehen nicht zur Wahl', () async {
    await task('Bad putzen', kind: RepeatKind.loose);
    await task('Duschen');
    expect([for (final t in await db.bathTasks()) t.title], ['Duschen']);
  });

  test('erledigte einmalige Aufgaben stehen nicht zur Wahl, offene schon', () async {
    final once = await task('Bad einräumen', kind: RepeatKind.once);
    expect([for (final t in await db.bathTasks()) t.title], ['Bad einräumen']);
    await db.complete(once, daysBefore(day, 2), 'Europe/Berlin');
    expect(await db.bathTasks(), isEmpty);
  });

  group('Friseur', () {
    Future<void> appt(String title, String on, {int hour = 14}) =>
        db.saveAppointment(title: title, at: dayStart(on, hour * 60), kind: ApptKind.other);

    Future<(CareKind, String?)> care() async {
      final c = (await db.barber(day)).care;
      return (c.kind, c.day);
    }

    test('Abstand ab dem letzten Besuch', () async {
      expect(await care(), (CareKind.unknown, null));
      await db.savePrefs(SettingsCompanion(barberDay: Value(daysBefore(day, 41))));
      expect(await care(), (CareKind.later, nextDay(day)));
      await db.savePrefs(SettingsCompanion(barberDay: Value(daysBefore(day, 42))));
      expect(await care(), (CareKind.due, null));
    });

    test('Termin, Frage danach, Ja und Nein', () async {
      final past = daysBefore(day, 3);
      await appt('Zahnarzt', daysBefore(day, 1));
      await appt('FRISEUR Mitte', past);
      expect(await care(), (CareKind.ask, past));
      final undo = await db.saveBarber(SettingsCompanion(barberAsked: Value(past)));
      expect(await care(), (CareKind.unknown, null));
      await undo();
      await db.saveBarber(SettingsCompanion(barberDay: Value(past)));
      expect((await care()).$1, CareKind.later);
      final soon = daysBefore(day, -5);
      await appt('Friseur', soon);
      expect(await care(), (CareKind.booked, soon));
      expect((await db.barber(day)).at!.hour, 14);
    });

    test('nach „War heute da“ steht der Termin von heute nicht mehr an', () async {
      await appt('Friseur', day);
      expect(await care(), (CareKind.booked, day));
      await db.saveBarber(SettingsCompanion(barberDay: Value(day)));
      expect((await care()).$1, CareKind.later);
    });

    test('„Gerade nicht“ gilt 30 Tage, Rückgängig und ein Besuch heben es auf', () async {
      db.day = day = '2026-12-22';
      await db.savePrefs(const SettingsCompanion(barberDay: Value('2026-10-01')));
      final undo = await db.saveBarber(const SettingsCompanion(barberQuiet: Value('2027-01-21')));
      expect((await db.barber(day)).quiet, '2027-01-21');
      expect(await bathStatus(db, day), (text: 'So viel, wie heute geht', due: false));
      expect((await db.barber('2027-01-20')).quiet, '2027-01-21');
      expect((await db.barber('2027-01-21')).quiet, isNull);
      expect(await bathStatus(db, '2027-01-21'), (text: 'Friseur wäre dran', due: true));
      await undo();
      expect((await db.barber(day)).quiet, isNull);
      await db.saveBarber(const SettingsCompanion(barberQuiet: Value('2027-01-21')));
      await db.saveBarber(const SettingsCompanion(barberDay: Value('2026-12-22')));
      expect((await db.prefs()).barberQuiet, isNull);
    });

    test('Termine aus: kein Termin wird erwähnt', () async {
      await appt('Friseur', daysBefore(day, 3));
      await db.savePrefs(const SettingsCompanion(apptsOn: Value(false)));
      expect(await care(), (CareKind.unknown, null));
    });
  });

  test('Stand der Kachel', () async {
    expect(await bathStatus(db, day), (text: 'So viel, wie heute geht', due: false));
    await db.finishBath(BathLength.twoMin);
    expect(await bathStatus(db, day), (text: 'Heute gemacht', due: false));
    await db.savePrefs(SettingsCompanion(barberDay: Value(daysBefore(day, 60))));
    expect(await bathStatus(db, day), (text: 'Heute gemacht', due: false));
    expect(await bathStatus(db, nextDay(day)), (text: 'Friseur wäre dran', due: true));
    await db.savePrefs(const SettingsCompanion(bathOn: Value(false)));
    expect(await bathStatus(db, day), (text: 'Aus', due: false));
  });
}
