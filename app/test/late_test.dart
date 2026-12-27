import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/journeys.dart';
import 'package:schritt/data/late.dart';
import 'package:schritt/features/history/history.dart' show statsInput;
import 'package:schritt/features/meds/as_needed.dart';
import 'package:schritt/features/meds/med_editor_screen.dart' show pieceText;
import 'package:schritt/features/tasks/labels.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/src/rust/api/late.dart';
import 'package:schritt/src/rust/api/motivation.dart';
import 'package:schritt/src/rust/api/tasks.dart' show RepeatKind;
import 'package:schritt/src/rust/frb_generated.dart';

import 'fakes.dart';

const morning = 8 * 60, evening = 20 * 60;

void main() {
  late AppDb db;
  late String today, yesterday;
  late Setting prefs;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });

  setUp(() async {
    db = await bareDb();
    today = await db.today();
    yesterday = daysBefore(today, 1);
    prefs = await db.prefs();
    await db.setMedsOn(true, daysBefore(today, 30));
  });
  tearDown(() => db.close());

  Future<String> task(String title, {String? start}) => db.saveTask(
    TasksCompanion(
      title: Value(title),
      area: const Value(Area.koerper),
      repeatKind: const Value(RepeatKind.daily),
      startDay: Value(start ?? daysBefore(today, 10)),
    ),
    const [],
  );

  Future<String> med(String name, List<int> slots, {double each = 1, bool byNeed = false, double? max}) => db.saveMed(
    MedsCompanion(
      name: Value(name),
      dose: const Value('50 mg'),
      perIntake: Value(each),
      startDay: Value(daysBefore(today, 20)),
      asNeeded: Value(byNeed),
      maxIn24h: Value(max),
    ),
    slots,
  );

  // so viele Minuten nach dem Beginn des App-Tags
  DateTime at(String day, int min) => DateTime.fromMillisecondsSinceEpoch(
    plannedAt(
      day: day,
      slotMin: min,
      quietToMin: prefs.quietToMin,
      timeZone: prefs.timeZone,
      dayStartMin: prefs.dayStartMin,
    ).toInt(),
  );

  Future<void> count(String id, double amount, DateTime when) => db
      .into(db.medCounts)
      .insert(MedCountsCompanion.insert(id: '$when', medId: id, amount: amount, countedAt: when, updatedAt: when));

  Future<double> left(String id) async => (await stock(
    med: (await db.medFacts()).firstWhere((f) => f.id == id),
    nowMs: DateTime.now().millisecondsSinceEpoch,
    day: today,
  ))!.left;

  Future<List<IntakeRow>> taken() async => [
    for (final t in await db.select(db.intakes).get())
      if (t.deletedAt == null) t,
  ];

  // zwischen diesen Zonen liegen 26 Stunden, also immer ein Tageswechsel
  Future<void> zone(String name) => db.savePrefs(SettingsCompanion(timeZone: Value(name)));

  group('Aufgabe', () {
    test('zählt für gestern, der Zeitpunkt ist der echte, und heute bleibt offen', () async {
      await db.setGoal(1, daysBefore(today, 10));
      final id = await task('Spülen');
      expect(await db.completeYesterday(id, yesterday), LateEntry.written);
      final row = (await db.liveCompletions()).single;
      expect(row.localDay, yesterday);
      expect(DateTime.now().difference(row.doneAt).inMinutes, 0);
      expect(enteredLater(row, prefs.dayStartMin), isTrue);
      final seen = await loadToday(db, today);
      expect(seen.open.single.task.id, id);
      expect(seen.standing!.doneToday, 0);
      expect(seen.standing!.yesterday, DayStatus.reached);

      await db.undo(id, yesterday);
      expect((await loadToday(db, today)).standing!.yesterday, isNot(DayStatus.reached));
    });

    test('nur gestern: heute, vorgestern und nach dem Tageswechsel schreibt nichts', () async {
      final id = await task('Spülen', start: daysBefore(today, 40));
      for (final day in [today, daysBefore(today, 2)]) {
        expect(await db.completeYesterday(id, day), LateEntry.newDay);
      }
      await zone('Etc/GMT+12');
      final then = daysBefore(await db.today(), 1);
      await zone('Pacific/Kiritimati');
      expect(await db.completeYesterday(id, then), LateEntry.newDay);
      expect(await db.liveCompletions(), isEmpty);
    });

    test('ein echter Haken von gestern behält seinen Zeitpunkt, ein Doppeltipp bleibt eine Zeile', () async {
      final id = await task('Spülen');
      final was = at(yesterday, 600);
      await db
          .into(db.completions)
          .insert(
            CompletionsCompanion.insert(
              id: 'echt',
              taskId: id,
              localDay: yesterday,
              timeZone: prefs.timeZone,
              doneAt: was,
            ),
          );
      expect(await db.completeYesterday(id, yesterday), LateEntry.there);
      expect((await db.liveCompletions()).single.doneAt.isAtSameMomentAs(was), isTrue);

      final other = await task('Lüften');
      expect(await db.completeYesterday(other, yesterday), LateEntry.written);
      expect(await db.completeYesterday(other, yesterday), LateEntry.there);
      // zurückgenommen und noch mal: dieselbe Zeile lebt wieder
      await db.undo(other, yesterday);
      expect(await db.completeYesterday(other, yesterday), LateEntry.written);
      expect(await db.liveCompletions(), hasLength(2));
    });

    test('Teilschritte von heute bleiben, wie sie sind', () async {
      final id = await db.saveTask(
        TasksCompanion(
          title: const Value('Bad'),
          area: const Value(Area.koerper),
          repeatKind: const Value(RepeatKind.daily),
          startDay: Value(daysBefore(today, 10)),
        ),
        [StepDraft('Spiegel'), StepDraft('Boden')],
      );
      final step = (await db.steps(taskId: id)).first;
      await db.markStep(step.id, today);
      await db.completeYesterday(id, yesterday);
      expect([for (final s in await db.steps(taskId: id)) s.donePeriod], [today, null]);
    });

    test('die Tageszeit in der Auswertung kennt nur Haken vom selben Tag', () async {
      await db.setGoal(1, daysBefore(today, 10));
      final id = await task('Spülen');
      await db.completeYesterday(id, yesterday);
      await db.complete(id, today, prefs.timeZone);
      final input = (await statsInput(db, today, daysBefore(today, 10)))!;
      expect({for (final d in input.tasks.single.doneAt) d.day: d.enteredLater}, {yesterday: true, today: false});
    });
  });

  group('Bestand', () {
    test('nach der letzten Zählung geht es ab, vor ihr nicht', () async {
      final id = await med('Mittel A', [evening], each: 2);
      await count(id, 20, at(daysBefore(today, 2), 600));
      expect(await db.countOn(id, yesterday), isNull);
      final (how, row) = await db.takeLate(id, yesterday, evening, 2);
      expect(how, LateEntry.written);
      expect(await left(id), 18);
      final t = (await taken()).single;
      expect((t.localDay, t.slotMin, t.amount, t.timeKnown), (yesterday, evening, 2.0, false));
      expect(t.takenAt.isAtSameMomentAs(at(yesterday, evening)), isTrue);
      await db.undoIntake(row!);
      expect(await left(id), 20);

      // heute gezählt, da fehlten die Tabletten schon
      final end = daySpan(day: yesterday, timeZone: prefs.timeZone, dayStartMin: prefs.dayStartMin).$2.toInt();
      await count(id, 20, DateTime.fromMillisecondsSinceEpoch(end));
      expect(await db.countOn(id, yesterday), isNull);
      await db.takeLate(id, yesterday, evening, 2);
      expect(await left(id), 20);
    });

    test('am Zähltag entscheidet die Antwort, nicht die geplante Zeit', () async {
      final id = await med('Mittel A', [evening, wakeSlot]);
      // Dosis 20:00, gezählt um 20:30, genommen um 22:00
      await count(id, 20, at(yesterday, evening + 30));
      final counted = (await db.countOn(id, yesterday))!;
      expect(counted.amount, 20);
      final (_, row) = await db.takeLate(id, yesterday, evening, 1, count: counted, afterCount: true);
      expect(await left(id), 19);
      await db.undoIntake(row!);
      await db.takeLate(id, yesterday, evening, 1, count: counted);
      expect(await left(id), 20);
      await db.takeLate(id, yesterday, wakeSlot, 1, count: counted, afterCount: true);
      expect(await left(id), 19);
    });

    test('es gilt die letzte Zählung', () async {
      final id = await med('Mittel A', [evening]);
      await count(id, 30, at(yesterday, 600));
      await count(id, 25, at(yesterday, 1300));
      expect((await db.countOn(id, yesterday))!.amount, 25);
      final end = daySpan(day: yesterday, timeZone: prefs.timeZone, dayStartMin: prefs.dayStartMin).$2.toInt();
      await count(id, 24, DateTime.fromMillisecondsSinceEpoch(end));
      expect(await db.countOn(id, yesterday), isNull);
    });

    test('doppelt getippt, schon genommen, falscher Tag', () async {
      final id = await med('Mittel A', [morning, evening]);
      final real = await db.take(id, yesterday, morning, 1);
      expect(await db.takeLate(id, yesterday, morning, 1), (LateEntry.there, null));
      expect((await db.takeLate(id, yesterday, evening, 1)).$1, LateEntry.written);
      expect(await db.takeLate(id, yesterday, evening, 1), (LateEntry.there, null));
      expect(await db.takeLate(id, today, evening, 1), (LateEntry.newDay, null));
      expect([for (final t in await taken()) t.id], contains(real));
      expect(await taken(), hasLength(2));
    });
  });

  group('24 Stunden', () {
    test('ohne Uhrzeit zählt sie auf der Karte, beim Umstellen und beim gleichnamigen Eintrag mit', () async {
      final old = await med('Mittel A', [morning], each: 2);
      await db.takeLate(old, yesterday, morning, 2);
      // 27 Stunden nach der geplanten Zeit, aber noch keine 24 nach dem Ende des Tages
      final now = at(yesterday, morning).add(const Duration(hours: 27));
      expect([for (final (t, _) in await db.recentIntakes(old, now)) t.slotMin], [morning]);
      final end = daySpan(day: yesterday, timeZone: prefs.timeZone, dayStartMin: prefs.dayStartMin).$2.toInt();
      final gone = DateTime.fromMillisecondsSinceEpoch(end).add(const Duration(hours: 24));
      expect(await db.recentIntakes(old, gone), isEmpty);

      final fresh = await med('Mittel A', const [], byNeed: true, max: 3);
      final next = await db.switchMed(old, asNeeded: true, slots: const [], at: now);
      final facts = await db.medFacts();
      final cards = {for (final c in await loadNeeded(db, facts, now)) c.med.id: c.lines};
      expect(cards[next], contains('Zuletzt eingetragen: gestern, Uhrzeit nicht bekannt'));
      expect(cards[next], contains('Eingetragen in den letzten 24 Stunden: ${pieceText(2)}.'));
      expect(
        cards[fresh],
        contains('Unter dem alten Eintrag steht noch eine Einnahme von gestern, Uhrzeit nicht bekannt.'),
      );
      expect(await asNeededOver(meds: facts, medId: next, atMs: now.millisecondsSinceEpoch, amount: 1), isNull);
    });
  });

  group('Rezept holen', () {
    test('gestern geholt und heute nachgetragen ist nicht „seit der Zählung von heute“ bestellt', () async {
      final title = orderTitle(await db.med(await med('Mittel A', [evening])));
      final id = await task(title);
      await db.completeYesterday(id, yesterday);
      final span = daySpan(day: yesterday, timeZone: prefs.timeZone, dayStartMin: prefs.dayStartMin);
      expect(await db.orderedSince(title, span.$2.toInt(), today), isFalse);
      expect(await db.orderedSince(title, span.$1.toInt(), today), isTrue);
    });
  });
}
