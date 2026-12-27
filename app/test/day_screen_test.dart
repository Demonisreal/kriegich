import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/late.dart';
import 'package:schritt/data/signs.dart';
import 'package:schritt/features/history/day.dart';
import 'package:schritt/features/history/day_grid.dart';
import 'package:schritt/features/history/day_screen.dart';
import 'package:schritt/features/history/evening_check.dart';
import 'package:schritt/features/history/history_screen.dart';
import 'package:schritt/features/history/labels.dart';
import 'package:schritt/features/history/review_screen.dart';
import 'package:schritt/features/meds/as_needed.dart' show noClock, takenWhen;
import 'package:schritt/features/today/today.dart';
import 'package:schritt/src/rust/api/motivation.dart';
import 'package:schritt/src/rust/api/tasks.dart' show RepeatKind;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';
import 'pictures.dart';

const morning = 8 * 60, evening = 20 * 60;

void main() {
  late DatedDb db;
  late String today, yesterday;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });

  setUp(() async {
    db = await bareDb();
    today = await db.today();
    yesterday = daysBefore(today, 1);
    await db.savePrefs(const SettingsCompanion(moodOn: Value(false), sleepOn: Value(false)));
    await db.setMedsOn(true, daysBefore(today, 30));
  });
  tearDown(() => db.close());

  DateTime noonOf(String day) => DateTime.parse('$day 12:00:00');

  String ago(int days) => daysBefore(today, days);

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  Future<void> open(WidgetTester tester, Widget screen, {Brightness look = Brightness.light}) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(look),
        builder: (_, child) => RepaintBoundary(key: pictureFrame, child: child),
        home: screen,
      ),
    );
    await settle(tester);
  }

  // ein Tipp ohne die Sperre gegen Doppeltipps
  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.scrollUntilVisible(finder, 200, scrollable: find.byType(Scrollable).first);
    await Scrollable.ensureVisible(tester.element(finder), alignment: 0.5);
    await tester.pumpAndSettle();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1050)));
    await tester.tap(finder);
    await settle(tester);
  }

  Future<String> task(
    String title, {
    RepeatKind kind = RepeatKind.daily,
    int since = 11,
    List<int> done = const [],
  }) async {
    final id = await db.saveTask(
      TasksCompanion(
        title: Value(title),
        area: const Value(Area.koerper),
        repeatKind: Value(kind),
        everyN: const Value(7),
        startDay: Value(ago(since)),
      ),
      const [],
    );
    final prefs = await db.prefs();
    for (final d in done) {
      final at = noonOf(ago(d));
      await db
          .into(db.completions)
          .insert(
            CompletionsCompanion.insert(
              id: '$id $d',
              taskId: id,
              localDay: ago(d),
              timeZone: prefs.timeZone,
              doneAt: at,
            ),
          );
    }
    return id;
  }

  Future<String> med(String name, List<int> slots, {List<double>? pieces}) => db.saveMed(
    MedsCompanion(name: Value(name), dose: const Value('50 mg'), perIntake: const Value(1), startDay: Value(ago(20))),
    slots,
    pieces: pieces,
  );

  Future<Standing> stand() async => (await loadToday(db, today)).standing!;

  testWidgets('gestern nachtragen gibt das Token zurück, Rückgängig nimmt es wieder', (tester) async {
    // elf Tage lang täglich, gestern hat die App gerettet
    await tester.runAsync(() async {
      await db.setGoal(1, ago(11));
      await task('Spülen', done: [for (var d = 2; d <= 11; d++) d]);
    });
    expect((await tester.runAsync(stand))!.tokens, 1);
    await open(tester, DayScreen(db: db, day: yesterday));
    expect(find.text('Gestern'), findsOneWidget);
    expect(find.text('Gerettet'), findsOneWidget);
    await tap(tester, find.text(doneYesterday));
    expect(find.text('Für gestern eingetragen: Spülen. $tokenBack'), findsOneWidget);
    expect(find.text('Erreicht'), findsOneWidget);
    expect(find.text(alsoDone), findsNothing);
    final late = (await tester.runAsync(stand))!;
    expect((late.tokens, late.points, late.streak, late.total), (2, 1, 11, 11));
    expect(late.today, DayStatus.open);

    await tester.tap(find.text('Rückgängig'));
    await settle(tester);
    expect(find.text('Gerettet'), findsOneWidget);
    expect(find.text(doneYesterday), findsOneWidget);
    expect((await tester.runAsync(stand))!.tokens, 1);
  });

  testWidgets('nur heute Nachgetragenes lässt sich zurücknehmen, Haushalt steht nicht zur Wahl', (tester) async {
    await tester.runAsync(() async {
      await db.setGoal(1, ago(5));
      await task('Gestern abgehakt', done: [1]);
      await task('Noch offen');
      await task('Fenster putzen', kind: RepeatKind.loose);
    });
    await open(tester, DayScreen(db: db, day: yesterday));
    expect(find.text('Gestern abgehakt'), findsOneWidget);
    expect(find.text('Fenster putzen'), findsNothing);
    expect(find.text('Zurücknehmen'), findsNothing);
    // ohne Rettung kommt auch kein Token zurück
    await tap(tester, find.text(doneYesterday));
    expect(find.text('Für gestern eingetragen: Noch offen'), findsOneWidget);
    await tap(tester, find.text('Zurücknehmen'));
    expect(find.text(doneYesterday), findsOneWidget);
    expect((await tester.runAsync(db.liveCompletions))!.single.localDay, yesterday);
  });

  testWidgets('ein Doppeltipp trägt nicht die nächste Aufgabe mit ein', (tester) async {
    await tester.runAsync(() async {
      await db.setGoal(1, ago(5));
      await task('Eins');
      await task('Zwei');
    });
    var now = Duration.zero;
    await open(tester, DayScreen(db: db, day: yesterday, elapsed: () => now));
    await tester.tap(find.text(doneYesterday).first);
    for (var i = 0; i < 500 && find.text(doneYesterday).evaluate().length > 1; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 3)));
      await tester.pump();
    }
    // jetzt liegt dort schon die nächste
    now = const Duration(milliseconds: 350);
    await tester.tap(find.text(doneYesterday));
    await settle(tester);
    expect(await tester.runAsync(db.liveCompletions), hasLength(1));

    // „Rückgängig“ meint gestern, auch wenn schon ein anderer Tag offen ist
    await tester.scrollUntilVisible(find.text('Tag davor'), 200, scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text('Tag davor'));
    await settle(tester);
    await tester.tap(find.text('Rückgängig'));
    await settle(tester);
    expect(await tester.runAsync(db.liveCompletions), isEmpty);
  });

  testWidgets('ältere Tage zeigen nur, was da ist', (tester) async {
    await tester.runAsync(() async {
      await db.setGoal(1, ago(5));
      await task('Spülen', done: [3]);
      await med('Mittel A', [morning]);
    });
    await open(tester, DayScreen(db: db, day: ago(3)));
    expect(find.text(fullDay(ago(3), today)), findsOneWidget);
    expect(find.text('Spülen'), findsOneWidget);
    for (final day in [3, 4]) {
      if (day == 4) await tap(tester, find.text('Tag davor'));
      for (final text in [alsoDone, alsoTaken, doneYesterday, takenYesterday, unfoldLate, 'Zurücknehmen']) {
        expect(find.text(text), findsNothing, reason: '$day $text');
      }
    }
    expect(find.text(dayEmpty), findsOneWidget);
    // vor dem ersten Tag geht es nicht weiter
    await tap(tester, find.text('Tag davor'));
    expect(find.text('Tag davor'), findsNothing);
    for (var i = 0; i < 5; i++) {
      await tap(tester, find.text('Tag danach'));
    }
    expect(find.text('Heute'), findsOneWidget);
    expect(find.text('Tag danach'), findsNothing);
  });

  testWidgets('Medikamente: Zeiten und Zahlen von gestern, heute Genommenes steht dabei', (tester) async {
    final id = (await tester.runAsync(() async {
      await db.setGoal(1, ago(5));
      final id = await med('Mittel A', [morning, evening], pieces: [1, 2]);
      await db.take(id, yesterday, morning, 1);
      await db.take(id, today, morning, 1);
      return id;
    }))!;
    await open(tester, DayScreen(db: db, day: yesterday));
    expect(find.text('08:00 · 1\u00a0Stück'), findsOneWidget);
    expect(find.text('20:00 · 2\u00a0Stück'), findsOneWidget);
    expect(find.textContaining('Heute schon eingetragen: '), findsOneWidget);
    expect(find.text(lateTakenHint), findsOneWidget);
    await tap(tester, find.text(takenYesterday));
    expect(find.text('Für gestern eingetragen: Mittel A, 20:00'), findsOneWidget);
    expect(find.text('20:00 · 2\u00a0Stück · $noClock'), findsOneWidget);
    expect(find.text('Zurücknehmen'), findsOneWidget);
    final row = (await tester.runAsync(() => db.select(db.intakes).get()))!.singleWhere((t) => !t.timeKnown);
    expect((row.medId, row.localDay, row.slotMin, row.amount), (id, yesterday, evening, 2.0));
    await tap(tester, find.text('Zurücknehmen'));
    expect(find.text(takenYesterday), findsOneWidget);
  });

  testWidgets('gestern gezählt: erst fragen, ob davor oder danach genommen', (tester) async {
    final id = (await tester.runAsync(() async {
      await db.setGoal(1, ago(5));
      final id = await med('Mittel A', [evening]);
      final when = noonOf(yesterday);
      await db
          .into(db.medCounts)
          .insert(MedCountsCompanion.insert(id: 'z', medId: id, amount: 20, countedAt: when, updatedAt: when));
      return id;
    }))!;
    Future<double> left() async => (await tester.runAsync(
      () async => stock(
        med: (await db.medFacts()).firstWhere((f) => f.id == id),
        nowMs: DateTime.now().millisecondsSinceEpoch,
        day: today,
      ),
    ))!.left;
    await open(tester, DayScreen(db: db, day: yesterday));
    await tap(tester, find.text(takenYesterday));
    expect(find.text(countQuestion), findsOneWidget);
    // zwischen Mitternacht und 04:00 heißt der Tag davor nicht mehr „gestern“
    final when = takenWhen(noonOf(yesterday), DateTime.now());
    expect(find.text('Gezählt: 20\u00a0Stück, $when.'), findsOneWidget);
    // Schließen trägt nichts ein
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tapAt(const Offset(20, 20));
    await settle(tester);
    expect(find.text(takenYesterday), findsOneWidget);
    for (final (answer, rest) in [(beforeCount, 20.0), (afterCount, 19.0)]) {
      await tap(tester, find.text(takenYesterday));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text(answer));
      await settle(tester);
      expect(await left(), rest, reason: answer);
      await tap(tester, find.text('Zurücknehmen'));
    }
  });

  testWidgets('Ruhetag gestern: Offenes erst nach „Doch etwas abhaken“', (tester) async {
    await tester.runAsync(() async {
      await db.setGoal(1, ago(3));
      await task('Spülen', since: 3);
      await task('Lüften', since: 3);
      await db.addTokenEvent(TokenKind.pause, forDay: yesterday, onDay: yesterday);
    });
    await open(tester, DayScreen(db: db, day: yesterday));
    expect(find.text('Ruhetag oder Pause'), findsOneWidget);
    expect(find.text(alsoDone), findsNothing);
    await tap(tester, find.text(unfoldLate));
    expect(find.text(doneYesterday), findsNWidgets(2));
    await tap(tester, find.text(doneYesterday).first);
    // die andere bleibt aufgeklappt
    expect(find.text(doneYesterday), findsOneWidget);
    expect(find.textContaining(tokenBack), findsNothing);
  });

  testWidgets('ohne fällige Aufgaben stehen offene Einnahmen gleich da, in der kleineren Ansicht zugeklappt', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await db.setGoal(1, ago(3));
      await med('Mittel A', [morning]);
    });
    await open(tester, DayScreen(db: db, day: yesterday));
    expect(find.text(takenYesterday), findsOneWidget);
    await tester.runAsync(() => db.startSmallView(yesterday, 1));
    await open(tester, DayScreen(db: db, day: yesterday));
    expect(find.text(takenYesterday), findsNothing);
    expect(find.text(unfoldLate), findsOneWidget);
  });

  for (final (paused, status, now) in [
    (false, DayStatus.pause, 'Heute ist jetzt Pause statt Ruhetag.'),
    (true, DayStatus.open, 'Heute ist kein Ruhetag mehr.'),
  ]) {
    testWidgets('nimmt der Nachtrag das Token vom Ruhetag, steht es da: $now', (tester) async {
      await tester.runAsync(() async {
        // ein Donnerstag, die freie Pause gibt es je Woche einmal
        db.day = today = '2027-01-14';
        yesterday = ago(1);
        await db.setGoal(1, ago(10));
        // sieben Tage geben ein Token, die zwei Lücken danach sind für eins zu viel
        await db.setAuto(false, ago(10));
        await db.setAuto(true, yesterday);
        await task('Spülen', since: 10, done: [if (!paused) 3, for (var d = 4; d <= 10; d++) d]);
        if (paused) await db.addTokenEvent(TokenKind.pause, forDay: ago(3), onDay: ago(3));
        await db.addTokenEvent(TokenKind.rest, forDay: today, onDay: today);
      });
      expect((await tester.runAsync(stand))!.today, DayStatus.rest);
      await open(tester, DayScreen(db: db, day: yesterday));
      await tap(tester, find.text(doneYesterday));
      final told = 'Für gestern eingetragen: Spülen. $now Das Token ist jetzt für den 12.\u00a0Januar da.';
      expect(find.text(told), findsOneWidget);
      expect((await tester.runAsync(stand))!.today, status);
      expect((await tester.runAsync(() => loadDay(db, '2027-01-12')))!.status, DayStatus.rescued);
      await tester.tap(find.text('Rückgängig'));
      await settle(tester);
      expect((await tester.runAsync(stand))!.today, DayStatus.rest);
    });
  }

  for (final auto in [false, true]) {
    testWidgets(
      'heute nichts mehr fällig: das Token vom Ruhetag ist wieder da${auto ? ', das von gestern auch' : ''}',
      (tester) async {
        final brief = (await tester.runAsync(() async {
          // ein Donnerstag; mittwochs und donnerstags ist sonst nichts fällig
          db.day = today = '2027-01-14';
          yesterday = ago(1);
          await db.setGoal(1, ago(13));
          await db.setAuto(auto, ago(13));
          final daily = await task(
            'Spülen',
            kind: RepeatKind.weekdays,
            since: 13,
            done: [2, 3, 4, 5, 6, 9, 10, 11, 12, 13],
          );
          await (db.update(
            db.tasks,
          )..where((t) => t.id.equals(daily))).write(const TasksCompanion(weekdays: Value(1 | 2 | 16 | 32 | 64)));
          await db.customStatement('UPDATE task_rules SET weekdays = ? WHERE task_id = ?', [
            1 | 2 | 16 | 32 | 64,
            daily,
          ]);
          final brief = await task('Brief einwerfen', kind: RepeatKind.once, since: 1);
          await db.addTokenEvent(TokenKind.rest, forDay: today, onDay: today);
          return brief;
        }))!;
        final before = (await tester.runAsync(stand))!;
        expect((before.today, before.yesterday), (DayStatus.rest, auto ? DayStatus.rescued : DayStatus.missed));
        await open(tester, DayScreen(db: db, day: yesterday));
        await tap(tester, find.text(doneYesterday));
        final told = [
          'Für gestern eingetragen: Brief einwerfen.',
          if (auto) tokenBack,
          'Heute ist kein Ruhetag mehr. Das Token dafür ist wieder da.',
        ].join(' ');
        expect(find.text(told), findsOneWidget);
        final now = (await tester.runAsync(stand))!;
        expect((now.today, now.tokens - before.tokens), (DayStatus.free, auto ? 2 : 1));
        await tester.runAsync(() => db.undo(brief, yesterday));
        expect((await tester.runAsync(stand))!.today, DayStatus.rest);
      },
    );
  }

  testWidgets('bleibt der Ruhetag heute, steht nichts dazu da', (tester) async {
    await tester.runAsync(() async {
      await db.setGoal(1, ago(8));
      await task('Spülen', since: 8, done: [for (var d = 2; d <= 8; d++) d]);
      await db.setAuto(false, ago(8));
      await db.addTokenEvent(TokenKind.rest, forDay: today, onDay: today);
    });
    expect((await tester.runAsync(stand))!.today, DayStatus.rest);
    await open(tester, DayScreen(db: db, day: yesterday));
    await tap(tester, find.text(doneYesterday));
    expect(find.text('Für gestern eingetragen: Spülen'), findsOneWidget);
    expect((await tester.runAsync(stand))!.today, DayStatus.rest);
  });

  testWidgets('über die Tagesgrenze offen: nichts wird geschrieben, dann neu geladen', (tester) async {
    Future<void> zone(String name) => tester.runAsync(() => db.savePrefs(SettingsCompanion(timeZone: Value(name))));
    await zone('Etc/GMT+12');
    final day = daysBefore((await tester.runAsync(db.today))!, 1);
    await tester.runAsync(() async {
      await db.setGoal(1, ago(5));
      await task('Spülen');
    });
    await open(tester, DayScreen(db: db, day: day));
    expect(find.text('Gestern'), findsOneWidget);
    await zone('Pacific/Kiritimati');
    await tap(tester, find.text(doneYesterday));
    expect(find.text(lateNewDay), findsOneWidget);
    expect(find.text(doneYesterday), findsNothing);
    expect(await tester.runAsync(db.liveCompletions), isEmpty);
  });

  testWidgets('Stimmung und Schlaf öffnen den Abend-Check von gestern', (tester) async {
    await tester.runAsync(() async {
      await db.setGoal(1, ago(5));
      await db.savePrefs(const SettingsCompanion(moodOn: Value(true), sleepOn: Value(true)));
    });
    await open(tester, DayScreen(db: db, day: yesterday));
    await tap(tester, find.text('Stimmung und Schlaf eintragen'));
    expect(find.byType(EveningCheck), findsOneWidget);
    expect(find.text('Wie war gestern?'), findsOneWidget);
  });

  testWidgets('Kästchen: je Tag ein Knopf für TalkBack, vor dem ersten Tag und nach heute keiner', (tester) async {
    final semantics = tester.ensureSemantics();
    final tapped = <String>[];
    await open(
      tester,
      Scaffold(
        body: WeekCells(
          monday: '2026-12-14',
          days: const [null, DayStatus.reached, DayStatus.missed, DayStatus.rescued, DayStatus.open, null, null],
          today: 4,
          onDay: tapped.add,
        ),
      ),
    );
    expect(find.bySemanticsLabel('Dienstag, 15.\u00a0Dezember, erreicht'), findsOneWidget);
    expect(find.bySemanticsLabel('Mittwoch, 16.\u00a0Dezember'), findsOneWidget);
    expect(find.bySemanticsLabel('Donnerstag, 17.\u00a0Dezember, gerettet'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Montag|Samstag|Sonntag|Woche ab')), findsNothing);
    final box = tester.getRect(find.byType(WeekCells));
    final width = box.width / 7;
    for (var i = 0; i < 7; i++) {
      // ganz am Rand, in der Lücke zwischen zwei Kästchen
      await tester.tapAt(Offset(box.left + i * width + 1, box.center.dy));
    }
    expect(tapped, ['2026-12-15', '2026-12-16', '2026-12-17', '2026-12-18']);
    expect(box.height, greaterThanOrEqualTo(48));
    semantics.dispose();
  });

  testWidgets('Raster, Rückblick und Verlauf sind nach dem Nachtragen neu geladen', (tester) async {
    final semantics = tester.ensureSemantics();
    final id = (await tester.runAsync(() async {
      await db.setGoal(1, ago(3));
      return task('Spülen', since: 3);
    }))!;
    final reached = RegExp('^${RegExp.escape(dayLabel(yesterday, DayStatus.reached))}');
    final before = find.bySemanticsLabel(dayLabel(yesterday, DayStatus.missed));
    const statuses = [DayStatus.missed, DayStatus.missed, DayStatus.missed, DayStatus.open];
    for (final screen in [
      GridScreen(db: db, statuses: statuses, today: today),
      ReviewScreen(db: db, monday: mondayOf(yesterday)),
    ]) {
      await tester.runAsync(() => db.undo(id, yesterday));
      await open(tester, screen);
      await tester.tap(before);
      await settle(tester);
      await tap(tester, find.text(doneYesterday));
      await tester.tap(find.byType(BackButton));
      await settle(tester);
      expect(find.bySemanticsLabel(reached), findsOneWidget, reason: '${screen.runtimeType}');
      // „Rückgängig“ steht noch da, obwohl die Seite zu ist
      await tester.tap(find.text('Rückgängig'));
      await settle(tester);
      expect(before, findsOneWidget, reason: '${screen.runtimeType}');
    }

    await open(tester, HistoryScreen(db: db));
    await tap(tester, find.text(yesterdayLate));
    expect(find.byType(DayScreen), findsOneWidget);
    await tap(tester, find.text(doneYesterday));
    await tester.tap(find.byType(BackButton));
    await settle(tester);
    expect(find.text(yesterdayLate), findsNothing);
    await tester.tap(find.text('Rückgängig'));
    await settle(tester);
    expect(find.text(yesterdayLate), findsOneWidget);
    semantics.dispose();
  });

  for (final (name, look, scale) in [
    ('hell', Brightness.light, 1.0),
    ('dunkel', Brightness.dark, 1.0),
    ('gross', Brightness.light, 2.0),
  ]) {
    testWidgets('Tippflächen, Kontrast und Schrift: $name', (tester) async {
      await loadFonts(always: true);
      tester.view.physicalSize = const Size(393, 1500);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.runAsync(() async {
        await db.setGoal(2, ago(11));
        await db.savePrefs(const SettingsCompanion(moodOn: Value(true), sleepOn: Value(true)));
        await task('Zähne putzen', done: [for (var d = 1; d <= 11; d++) d]);
        await task('Frische Luft', done: [for (var d = 2; d <= 11; d++) d]);
        await task('Unterlagen für das Bürgeramt heraussuchen');
        final id = await med('Mittel A', [morning, evening], pieces: [1, 2]);
        await db.takeLate(id, yesterday, evening, 2);
        await db.take(id, today, morning, 1);
      });
      Future<void> check(String what) async {
        expect(tester.takeException(), isNull, reason: what);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        await takePicture(tester, 'gestern_${what}_$name');
      }

      final semantics = tester.ensureSemantics();
      await open(
        tester,
        DayScreen(db: db, day: yesterday),
        look: look,
      );
      await check('gestern');
      await open(
        tester,
        DayScreen(db: db, day: ago(3)),
        look: look,
      );
      await check('aelter');
      await open(tester, HistoryScreen(db: db), look: look);
      expect(tester.takeException(), isNull);
      await takePicture(tester, 'gestern_verlauf_$name');
      semantics.dispose();
    });
  }
}
