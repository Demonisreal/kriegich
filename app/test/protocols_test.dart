import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/calendar/calendar.dart' show dayStart;
import 'package:schritt/data/db.dart';
import 'package:schritt/debug/sample_data.dart';
import 'package:schritt/features/help/help_screen.dart';
import 'package:schritt/features/history/activities_screen.dart';
import 'package:schritt/features/history/anxiety_sheet.dart';
import 'package:schritt/features/history/evening_check.dart';
import 'package:schritt/features/history/history.dart';
import 'package:schritt/features/history/history_screen.dart';
import 'package:schritt/features/history/labels.dart';
import 'package:schritt/features/history/review_screen.dart';
import 'package:schritt/features/history/day_grid.dart' show WeekCells, mondayOf;
import 'package:schritt/features/today/today.dart';
import 'package:schritt/features/shell/section_card.dart';
import 'package:schritt/src/rust/api/stats.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';

// widgetWithText fände die Karte „Stimmung“ über die Legende ein zweites Mal
Finder card(String heading) => find.byWidgetPredicate((w) => w is SectionCard && w.heading == heading);

// oben im Bild läge das Ziel unter der durchsichtigen Leiste
Future<void> toMiddle(WidgetTester tester, Finder finder) =>
    Scrollable.ensureVisible(tester.element(finder), alignment: 0.5);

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

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  Future<void> until(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 50 && finder.evaluate().isEmpty; i++) {
      await settle(tester);
    }
    expect(finder, findsWidgets);
  }

  Widget app(Widget home) => MaterialApp(theme: buildTheme(Brightness.light), home: home);

  Future<void> opener(WidgetTester tester, Future<void> Function(BuildContext) open) async {
    await tester.pumpWidget(
      app(
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(onPressed: () => open(context), child: const Text('auf')),
          ),
        ),
      ),
    );
    await tester.tap(find.text('auf'));
    await settle(tester);
  }

  test('leere Stichwörter werden null, der Tag ist der App-Tag', () async {
    final prefs = await db.prefs();
    final night = dayStart(today, prefs.dayStartMin).subtract(const Duration(hours: 2));
    await db.addAnxiety(at: night, strength: 6, trigger: '  ', helped: ' Atmen ');
    final row = (await db.anxietyBetween(daysBefore(today, 2), today)).single;
    expect((row.day, row.trigger, row.helped), (daysBefore(today, 1), null, 'Atmen'));
  });

  test('Eintrag ohne „nachher“ zählt nicht für die Wirkung', () async {
    await db.setGoal(1, daysBefore(today, 5));
    final walk = await db.addActivity('Spazieren');
    for (final (back, after) in [(4, 4), (3, 4), (2, null)]) {
      await db
          .into(db.activityLog)
          .insert(
            ActivityLogCompanion.insert(
              id: newId(),
              activityId: walk,
              day: daysBefore(today, back),
              startedAt: DateTime.now(),
              before: const Value(2),
              after: Value(after),
              updatedAt: DateTime.now(),
            ),
          );
    }
    final input = (await statsInput(db, today, daysBefore(today, 5)))!;
    final effect = (await stats(input: input)).activities.single;
    expect((effect.complete, effect.diff), (2, null));
  });

  testWidgets('was die Angst auslöst und was hilft', (tester) async {
    await tester.runAsync(() async {
      await db.savePrefs(const SettingsCompanion(onboarded: Value(true), anxietyOn: Value(true)));
      await db.setGoal(1, daysBefore(today, 20));
      final noon = dayStart(today, 240).add(const Duration(hours: 8));
      Future<void> fear(int back, int strength, {String? trigger, String? helped, int? after}) => db.addAnxiety(
        at: noon.subtract(Duration(days: back)),
        strength: strength,
        trigger: trigger,
        helped: helped,
        after: after,
      );
      for (final (i, strength) in [8, 7, 7, 6, 7, 7].indexed) {
        await fear(2 + i, strength, trigger: 'Bahn');
      }
      for (final (i, strength) in [8, 7, 6].indexed) {
        await fear(9 + i, strength, helped: 'Atmen', after: strength - 3);
      }
    });
    await tester.pumpWidget(app(HistoryScreen(db: db)));
    await until(tester, find.text('30 Tage'));
    await tester.scrollUntilVisible(
      find.text('Atmen: danach im Schnitt 3 weniger'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Bahn: 6-mal, Stärke im Schnitt 7'), findsOneWidget);
    expect(find.textContaining('Stärke 8, danach 5'), findsOneWidget);
  });

  group('Angst-Sheet', () {
    testWidgets('Speichern erst mit Stärke, Zeit auf gestern änderbar', (tester) async {
      final now = DateTime(2026, 12, 9, 15, 20);
      String? id;
      await opener(tester, (context) async => id = await showAnxietySheet(context, db, now: () => now));
      final save = find.widgetWithText(FilledButton, 'Speichern');
      expect(tester.widget<FilledButton>(save).onPressed, isNull);

      await tester.tap(find.bySemanticsLabel('Stärke 7'));
      await tester.tap(find.text('Gestern'));
      await tester.enterText(find.byType(TextField).first, 'Bahn ');
      await tester.pump();
      await tester.ensureVisible(save);
      await tester.tap(save);
      await settle(tester);

      expect(id, isNotNull);
      final row = (await tester.runAsync(() => db.anxietyBetween('2026-12-01', '2026-12-31')))!.single;
      expect(
        (row.at, row.strength, row.trigger, row.helped, row.minutes),
        (DateTime(2026, 12, 8, 15, 20), 7, 'Bahn', null, null),
      );
    });

    testWidgets('mehrere Auslöser und Hilfen, eigene Wörter werden Chips', (tester) async {
      tester.view
        ..physicalSize = const Size(400, 3000)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await opener(tester, (context) => showAnxietySheet(context, db));
      await tester.tap(find.bySemanticsLabel('Stärke 7'));
      await tester.tap(find.text('Bahn'));
      await tester.tap(find.text('Viele Menschen'));
      await tester.enterText(find.byType(TextField).first, ' Lärm ');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Lärm')).selected, isTrue);
      // steht schon da, also kein zweites Mal
      await tester.enterText(find.byType(TextField).first, 'bahn');
      await tester.tap(find.text('Atmen'));
      await tester.enterText(find.byType(TextField).last, 'Fenster auf');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Speichern'));
      await settle(tester);
      final row = (await tester.runAsync(() => db.anxietyBetween(daysBefore(today, 1), today)))!.single;
      expect((row.trigger, row.helped), ('Bahn\nViele Menschen\nLärm', 'Atmen\nFenster auf'));
    });

    testWidgets('ergänzen: alles steht da, Zeitpunkt und Tag bleiben', (tester) async {
      tester.view
        ..physicalSize = const Size(400, 3000)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      // nachts um zwei gehört zum Tag davor, auch wenn der Tag inzwischen um eins beginnt
      final at = DateTime(2026, 12, 9, 2);
      final row = (await tester.runAsync(() async {
        await db.addAnxiety(at: at, strength: 6, minutes: 20, trigger: 'Aufzug', after: 4);
        await db.savePrefs(const SettingsCompanion(dayStartMin: Value(60)));
        return (await db.anxietyBetween('2026-12-01', '2026-12-31')).single;
      }))!;
      expect(row.day, '2026-12-08');
      await opener(tester, (context) => showAnxietySheet(context, db, row: row));
      expect(find.text('Eintrag ergänzen'), findsOneWidget);
      expect(find.text(momentText(at)), findsOneWidget);
      expect(find.text('Gestern'), findsNothing);
      expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Aufzug')).selected, isTrue);
      final save = find.widgetWithText(FilledButton, 'Speichern');
      expect(tester.widget<FilledButton>(save).onPressed, isNull);

      await tester.tap(find.text('Musik'));
      await tester.tap(find.text('Abwarten'));
      await tester.pump();
      await tester.tap(save);
      await settle(tester);
      final later = (await tester.runAsync(() => db.anxietyBetween('2026-12-01', '2026-12-31')))!.single;
      expect((later.id, later.at, later.day), (row.id, at, '2026-12-08'));
      expect((later.strength, later.minutes, later.after), (6, 20, 4));
      expect((later.trigger, later.helped), ('Aufzug', 'Musik\nAbwarten'));
    });

    testWidgets('bei 200 % Schrift auf Handybreite kein Überlauf', (tester) async {
      tester.view
        ..physicalSize = const Size(360, 720)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: MediaQuery(
            data: const MediaQueryData(size: Size(360, 720), textScaler: TextScaler.linear(2)),
            child: Scaffold(
              body: AnxietySheet(db: db, now: DateTime(2026, 12, 9, 15)),
            ),
          ),
        ),
      );
      await tester.scrollUntilVisible(find.text('Speichern'), 200, scrollable: find.byType(Scrollable).first);
      expect(tester.takeException(), isNull);
    });
  });

  group('Hilfe-Seite', () {
    Future<void> help(WidgetTester tester, {required bool on}) async {
      await tester.runAsync(() => db.savePrefs(SettingsCompanion(anxietyOn: Value(on))));
      final t = (await tester.runAsync(() => loadToday(db, today)))!;
      await tester.pumpWidget(app(HelpScreen(db: db, today: ValueNotifier<Today?>(t))));
      await settle(tester);
    }

    testWidgets('„Angst notieren“ fehlt mit Angst-Protokoll aus', (tester) async {
      await help(tester, on: false);
      expect(find.text('Angst notieren'), findsNothing);
    });

    testWidgets('„Angst notieren“ unter den Telefonnummern öffnet das Sheet', (tester) async {
      await help(tester, on: true);
      await tester.scrollUntilVisible(find.text('Angst notieren'), 200);
      await settle(tester);
      await tester.ensureVisible(find.text('Angst notieren'));
      await settle(tester);
      await tester.tap(find.text('Angst notieren'));
      await settle(tester);
      expect(find.byType(AnxietySheet), findsOneWidget);
    });
  });

  group('Verlauf', () {
    testWidgets('ein Eintrag lässt sich antippen und ergänzen, die Hilfe steht da, Rückgängig', (tester) async {
      tester.view
        ..physicalSize = const Size(1080, 2400)
        ..devicePixelRatio = 2.7;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(onboarded: Value(true), anxietyOn: Value(true)));
        await db.setGoal(1, daysBefore(today, 5));
        await db.addAnxiety(
          at: dayStart(today, 240).subtract(const Duration(hours: 10)),
          strength: 6,
          trigger: 'Bahn\nLärm',
        );
      });
      await tester.pumpWidget(app(HistoryScreen(db: db)));
      await until(tester, find.text('30 Tage'));
      final entry = find.textContaining('Stärke 6 · Bahn, Lärm');
      await tester.scrollUntilVisible(entry, 200, scrollable: find.byType(Scrollable).first);
      await toMiddle(tester, entry);
      await tester.pumpAndSettle();
      expect(find.text(addToEntry), findsOneWidget);
      await tester.tap(entry);
      await until(tester, find.text('Eintrag ergänzen'));
      await tester.ensureVisible(find.text('Atmen'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Atmen'));
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Speichern'));
      await until(tester, find.textContaining('Bahn, Lärm · geholfen: Atmen'));
      await tester.tap(find.text('Rückgängig'));
      for (var i = 0; i < 20 && find.textContaining('geholfen').evaluate().isNotEmpty; i++) {
        await settle(tester);
      }
      final row = (await tester.runAsync(() => db.anxietyBetween(daysBefore(today, 2), today)))!.single;
      expect((row.trigger, row.helped), ('Bahn\nLärm', null));
    });

    testWidgets('Angst: Zahlen, Auslöser, Wischen löscht mit Rückgängig; Aktivitäten mit Wirkung', (tester) async {
      tester.view
        ..physicalSize = const Size(1080, 2400)
        ..devicePixelRatio = 2.7;
      addTearDown(tester.view.reset);
      await tester.runAsync(() => fillSample(db, today: today));
      await tester.pumpWidget(app(HistoryScreen(db: db)));
      await until(tester, find.text('30 Tage'));

      final heading = card(anxietyHeading);
      await tester.scrollUntilVisible(heading, 300);
      await tester.scrollUntilVisible(find.textContaining(RegExp(r'^6 Einträge, Stärke im Schnitt \d,\d$')), 100);
      expect(find.textContaining(RegExp(r'^Bahn: 4-mal, Stärke im Schnitt ')), findsOneWidget);

      final rows = find.byType(Dismissible);
      final before = rows.evaluate().length;
      await toMiddle(tester, rows.first);
      await tester.pumpAndSettle();
      await tester.drag(rows.first, const Offset(-600, 0));
      await until(tester, find.text('Gelöscht.'));
      expect(find.textContaining(RegExp(r'^5 Einträge')), findsOneWidget);
      expect((await tester.runAsync(() => db.anxietyBetween(daysBefore(today, 30), today)))!, hasLength(5));
      await tester.tap(find.text('Rückgängig'));
      await until(tester, find.textContaining(RegExp(r'^6 Einträge')));
      expect((await tester.runAsync(() => db.anxietyBetween(daysBefore(today, 30), today)))!, hasLength(6));
      expect(rows.evaluate().length, before);

      await tester.scrollUntilVisible(find.text('Alle Aktivitäten'), 200);
      expect(find.text(betterAfterLead), findsOneWidget);
      expect(find.textContaining(RegExp(r'^Spazieren \(\+\d,\d\)$')), findsOneWidget);
    });

    testWidgets('Bereiche aus: kein Abschnitt Angst und Aktivitäten', (tester) async {
      await tester.runAsync(() async {
        await fillSample(db, today: today);
        await db.savePrefs(const SettingsCompanion(anxietyOn: Value(false), activitiesOn: Value(false)));
      });
      await tester.pumpWidget(app(HistoryScreen(db: db)));
      await until(tester, find.text('30 Tage'));
      await tester.scrollUntilVisible(card(lookBackHeading), 200);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -2000));
      await tester.pumpAndSettle();
      expect(card(anxietyHeading), findsNothing);
      expect(card(activitiesHeading), findsNothing);
    });
  });

  group('Aktivitäten', () {
    testWidgets('anlegen, vorher eintragen, nachher oben beantworten', (tester) async {
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(activitiesOn: Value(true))));
      tester.view.physicalSize = const Size(1080, 4000);
      tester.view.devicePixelRatio = 2.7;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(app(ActivitiesScreen(db: db)));
      await settle(tester);
      expect(find.text(noActivities), findsOneWidget);

      await tester.tap(find.text('Aktivität'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'Spazieren');
      await tester.pump();
      await tester.tap(find.text('Anlegen'));
      await settle(tester);

      await tester.tap(find.text('Spazieren'));
      await tester.pump();
      expect(find.text(nowQuestion), findsOneWidget);
      // Doppeltipp, bevor die Zeile neu gezeichnet ist: nur ein Eintrag
      await tester.tap(find.text('schwer'));
      await tester.tap(find.text('schwer'), warnIfMissed: false);
      await settle(tester);

      expect(find.text(afterQuestion('Spazieren')), findsOneWidget);
      await tester.tap(find.text('gut'));
      await settle(tester);
      expect(find.text(afterQuestion('Spazieren')), findsNothing);
      final row = (await tester.runAsync(() => db.activityLogBetween(today, today)))!.single;
      expect((row.before, row.after), (2, 4));
    });

    testWidgets('Nachher-Frage im Abend-Check nur am selben App-Tag', (tester) async {
      final row = (await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(activitiesOn: Value(true)));
        return db.startActivity(await db.addActivity('Lesen'), 2);
      }))!;
      final question = find.text(afterQuestion('Lesen'));

      await opener(tester, (context) => showEveningCheck(context, db, daysBefore(today, 1)));
      expect(question, findsNothing);
      await tester.tapAt(const Offset(10, 10));
      await settle(tester);

      await opener(tester, (context) => showEveningCheck(context, db, today));
      expect(question, findsOneWidget);
      await tester.ensureVisible(question);
      await tester.pumpAndSettle();
      // die Stimmung des Tages hat dieselben Pillen weiter oben
      final pill = find.widgetWithText(ChoiceChip, 'sehr gut').last;
      await tester.ensureVisible(pill);
      await tester.tap(pill);
      await tester.ensureVisible(find.text('Fertig'));
      await tester.tap(find.text('Fertig'));
      await settle(tester);

      final rows = (await tester.runAsync(() => db.activityLogBetween(today, today)))!;
      expect(rows.single.id, row);
      expect(rows.single.after, 5);
      // nur die Nachher-Frage beantwortet: Stimmung und Schlaf bleiben leer
      final (mood, slept) = (await tester.runAsync(() => db.dayLog(today)))!;
      expect((mood, slept), (null, null));

      await tester.tap(find.text('Rückgängig'));
      await settle(tester);
      expect((await tester.runAsync(() => db.openActivities(today)))!, hasLength(1));
    });
  });

  testWidgets('Wochenrückblick ohne Wort: guter Moment aus der Aktivität, nur mit Bereich an', (tester) async {
    final monday = daysBefore(mondayOf(today), 7);
    await tester.runAsync(() async {
      await db.savePrefs(const SettingsCompanion(activitiesOn: Value(true)));
      await db.setGoal(1, daysBefore(monday, 3));
      final walk = await db.addActivity('Spazieren');
      for (final (d, before, after) in [(1, 3, 4), (3, 2, 4)]) {
        await db
            .into(db.activityLog)
            .insert(
              ActivityLogCompanion.insert(
                id: newId(),
                activityId: walk,
                day: daysBefore(monday, -d),
                startedAt: DateTime.now(),
                before: Value(before),
                after: Value(after),
                updatedAt: DateTime.now(),
              ),
            );
      }
    });
    await tester.pumpWidget(app(ReviewScreen(db: db, monday: monday)));
    await until(tester, find.textContaining('Ein guter Moment'));
    expect(find.text(goodActivityText(daysBefore(monday, -3), 'Spazieren', 2, 4)), findsOneWidget);

    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(activitiesOn: Value(false))));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(app(ReviewScreen(db: db, monday: monday)));
    await until(tester, find.byType(WeekCells));
    expect(find.textContaining('Ein guter Moment'), findsNothing);
  });

  test('Texte ohne Wertung und ohne Vergleich', () {
    final texts = [
      anxietyHeading,
      activitiesHeading,
      nowQuestion,
      noActivities,
      activitiesHint,
      anxietyCount(1, 4),
      anxietyCount(6, 5.5),
      triggerText(const TriggerStat(word: 'Bahn', count: 6, meanStrength: 7)),
      helpText(const HelpStat(word: 'Atmen', count: 3, meanDrop: 3)),
      betterAfterLead,
      betterAfter('Spazieren', 1.2),
      afterQuestion('Lesen'),
      anxietyLine(DateTime(2026, 12, 3, 14, 30), 6, 20, 'Bahn'),
      goodActivityText('2026-12-03', 'Spazieren', 2, 4),
    ];
    final banned = RegExp(r'verpasst|nicht geschafft|schlecht|schlimm|%|!|als letzte|mehr als|weniger als|besser als');
    for (final t in texts) {
      expect(banned.hasMatch(t), isFalse, reason: t);
    }
    expect(anxietyCount(6, 5.5), '6 Einträge, Stärke im Schnitt 5,5');
    expect(
      triggerText(const TriggerStat(word: 'Bahn', count: 3, meanStrength: 6.7)),
      'Bahn: 3-mal, Stärke im Schnitt 6,7',
    );
    expect(betterAfter('Spazieren', 1.2), 'Spazieren (+1,2)');
    expect(
      anxietyLine(DateTime(2026, 12, 3, 14, 30), 6, 20, 'Bahn'),
      '3.\u00a0Dezember, 14:30 · Stärke 6 · 20 min · Bahn',
    );
    expect(
      goodActivityText('2026-12-03', 'Spazieren', 2, 4),
      'Ein guter Moment: Donnerstag, Spazieren (vorher 2, nachher 4).',
    );
  });
}
