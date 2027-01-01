import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/history/activities_screen.dart';
import 'package:schritt/features/history/appointments_screen.dart';
import 'package:schritt/features/history/evening_check.dart';
import 'package:schritt/features/history/labels.dart';
import 'package:schritt/features/history/pdf_parts.dart';
import 'package:schritt/features/history/prep_screen.dart';
import 'package:schritt/features/shell/section_card.dart';
import 'package:schritt/features/shell/suggestions.dart';
import 'package:schritt/features/settings/areas_screen.dart';
import 'package:schritt/features/tasks/all_tasks_screen.dart';
import 'package:schritt/features/tasks/editor_screen.dart';
import 'package:schritt/features/therapy/ratings.dart';
import 'package:schritt/features/therapy/therapy_screen.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/features/today/today_screen.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/src/rust/api/tasks.dart';
import 'package:schritt/src/rust/api/therapy.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';

void main() {
  late AppDb db;
  late String today;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });

  setUp(() async {
    db = await bareDb();
    today = await db.today();
    await db.setGoal(1, daysBefore(today, 60));
    await db.savePrefs(
      const SettingsCompanion(
        onboarded: Value(true),
        apptsOn: Value(true),
        activitiesOn: Value(true),
        sessionOn: Value(true),
        homeworkOn: Value(true),
        situationsOn: Value(true),
        ratingsOn: Value(true),
      ),
    );
    rootBundle.clear();
  });
  tearDown(() => db.close());

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  Future<void> until(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 50 && finder.evaluate().isEmpty; i++) {
      await settle(tester);
    }
    expect(finder, findsWidgets);
  }

  Future<void> gone(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 50 && finder.evaluate().isNotEmpty; i++) {
      await settle(tester);
    }
    expect(finder, findsNothing);
  }

  // hoch genug, damit Listen alles bauen
  Future<void> show(WidgetTester tester, Widget home, Finder ready, {double scale = 1}) async {
    tester.view.physicalSize = const Size(1110, 15000);
    tester.view.devicePixelRatio = 2.7;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: buildTheme(Brightness.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: home,
      ),
    );
    await until(tester, ready);
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    // so lange ist eine neue Frage auf „Heute“ gegen Doppeltipps gesperrt
    await tester.pump(const Duration(milliseconds: 420));
    await tester.tap(finder);
    await settle(tester);
  }

  Finder field(String label) => find.descendant(
    of: find.byWidgetPredicate((w) => w is Semantics && w.properties.label == label),
    matching: find.byType(TextField),
  );

  Future<String> session(int back, {int hour = 14}) => db.saveAppointment(
    title: 'Frau Kranz Psychotherapie',
    at: berlin(daysBefore(today, back), hour),
    kind: ApptKind.therapy,
  );

  Future<String> homework({List<int> done = const []}) async {
    final id = await db.saveTask(
      TasksCompanion(
        title: const Value('Gedankenprotokoll'),
        repeatKind: const Value(RepeatKind.daily),
        startDay: Value(daysBefore(today, 40)),
        homework: const Value(true),
      ),
      const [],
    );
    for (final back in done) {
      await db.complete(id, daysBefore(today, back), 'Europe/Berlin');
    }
    return id;
  }

  Future<String> activity(String name, int back) async {
    final id = await db.addActivity(name);
    await db
        .into(db.activityLog)
        .insert(
          ActivityLogCompanion.insert(
            id: 'log-$name-$back',
            activityId: id,
            day: daysBefore(today, back),
            startedAt: berlin(daysBefore(today, back), 12),
            before: const Value(2),
            after: const Value(3),
            updatedAt: DateTime.now(),
          ),
        );
    return id;
  }

  group('Nach der Stunde', () {
    Future<void> heute(WidgetTester tester, int hour, int min) async {
      final notifier = FakeNotifier();
      await show(
        tester,
        TodayScreen(
          key: UniqueKey(),
          db: db,
          notifier: notifier,
          calendars: FakeCalendars(),
          live: ValueNotifier(null),
          selected: true,
          replanner: Replanner(db, notifier, FakeCalendars()),
          now: () => berlin(today, hour, min),
          boegen: () async => const [],
        ),
        find.text('Heute'),
      );
    }

    testWidgets('70 Minuten nach Beginn: Zeile, vier Skalen, Text, danach ist sie weg', (tester) async {
      final id = (await tester.runAsync(() => session(0)))!;
      await heute(tester, 14, 50);
      expect(find.text(sessionQuestion), findsNothing);

      await heute(tester, 15, 10);
      await until(tester, find.text(sessionQuestion));
      await tap(tester, find.bySemanticsLabel('Eintragen, $sessionQuestion'));
      for (final statement in sessionStatements) {
        expect(find.text(statement), findsOneWidget);
      }
      final save = find.widgetWithText(FilledButton, 'Speichern');
      expect(tester.widget<FilledButton>(save).onPressed, isNull);

      await tester.enterText(field(takeawayQuestion), 'Kleine Schritte zählen');
      await tester.pump();
      expect(tester.widget<FilledButton>(save).onPressed, isNotNull);
      await tap(tester, find.bySemanticsLabel('${sessionStatements.first}, ganz'));
      await tap(tester, save);
      await settle(tester);

      final kept = (await tester.runAsync(() => db.sessionReview(id)))!;
      expect((kept.understood, kept.topics, kept.takeaway), (5, null, 'Kleine Schritte zählen'));
      await gone(tester, find.text(sessionQuestion));

      await tap(tester, find.text('Rückgängig'));
      expect(await tester.runAsync(() => db.sessionReview(id)), isNull);
      await until(tester, find.text(sessionQuestion));
    });

    testWidgets('zwei Stunden an einem Tag: Doppeltipp auf „Nein danke“ trifft nur die erste', (tester) async {
      await tester.runAsync(() async {
        await session(0, hour: 9);
        await session(0, hour: 11);
      });
      await heute(tester, 15, 10);
      final no = find.bySemanticsLabel('Nein danke, $sessionQuestion');
      await until(tester, no);
      await tester.tap(no);
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 20));
        if (no.evaluate().isNotEmpty) await tester.tap(no);
      }
      await settle(tester);
      expect(find.text(sessionQuestion), findsOneWidget);
    });

    testWidgets('„Nein danke“ blendet nur diese Stunde aus, Bereich aus zeigt nichts', (tester) async {
      await tester.runAsync(() => session(0));
      await heute(tester, 15, 10);
      await tap(tester, find.bySemanticsLabel('Nein danke, $sessionQuestion'));
      await gone(tester, find.text(sessionQuestion));

      await tester.runAsync(() => session(0, hour: 11));
      await heute(tester, 15, 10);
      await until(tester, find.text(sessionQuestion));

      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(sessionOn: Value(false))));
      await heute(tester, 15, 10);
      expect(find.text(sessionQuestion), findsNothing);
    });

    testWidgets('Termine: Knopf nur an vergangenen Stunden, ändern statt neu, löschen mit Rückgängig', (tester) async {
      final id = (await tester.runAsync(() async {
        await db.saveAppointment(title: 'Dr. Berg', at: berlin(daysBefore(today, 3), 9), kind: ApptKind.psychiatry);
        await session(-5);
        final id = await session(7);
        await db.saveSessionReview(id, overall: 4, takeaway: 'Pausen');
        return id;
      }))!;
      await show(tester, AppointmentsScreen(db: db), find.text(sessionHeading));
      expect(find.bySemanticsLabel(RegExp('^$sessionHeading, .*, eingetragen\$')), findsOneWidget);

      await tap(tester, find.text(sessionHeading));
      expect(find.text('Pausen'), findsOneWidget);
      await tap(tester, find.bySemanticsLabel('${sessionStatements.last}, ziemlich'));
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      expect((await tester.runAsync(() => db.select(db.sessionReviews).get()))!.single.overall, isNull);

      await tap(tester, find.text(sessionHeading));
      await tap(tester, find.text('Eintrag löschen'));
      expect(await tester.runAsync(() => db.sessionReview(id)), isNull);
      await tap(tester, find.text('Rückgängig').last);
      expect((await tester.runAsync(() => db.sessionReview(id)))!.takeaway, 'Pausen');
    });
  });

  testWidgets('Doppeltipp auf eine Stunde öffnet ein Sheet, in Therapie wie in Terminen', (tester) async {
    await tester.runAsync(() => session(3));
    for (final (screen, row) in [
      (TherapyScreen(db: db), find.text('Rückblick eintragen')),
      (AppointmentsScreen(db: db), find.text(sessionHeading)),
    ]) {
      await show(tester, screen, row);
      // beide Tipps, bevor die Datenbank antwortet
      final press = tester.widget<InkWell>(find.ancestor(of: row, matching: find.byType(InkWell)).first).onTap!;
      press();
      press();
      await settle(tester);
      expect(find.byType(BottomSheet), findsOneWidget);
      await tester.binding.handlePopRoute();
      await settle(tester);
      // danach geht es wieder auf
      await tap(tester, row);
      expect(find.byType(BottomSheet), findsOneWidget);
    }
  });

  testWidgets('nur Älteres da: die Leertexte sprechen von den letzten 30 Tagen', (tester) async {
    await tester.runAsync(() async {
      await session(40);
      await homework(done: [38]);
    });
    await show(tester, TherapyScreen(db: db), find.text('Gedankenprotokoll'));
    expect(find.text('Keine Stunde in den letzten 30 Tagen.'), findsOneWidget);
    expect(find.text('kein Eintrag in den letzten 30 Tagen'), findsOneWidget);
    expect(find.text('Keine Situation in den letzten 30 Tagen.'), findsOneWidget);
    // der Knopf steht über allen Abschnitten
    expect(
      tester.getRect(find.widgetWithText(FilledButton, 'Situation')).bottom,
      lessThan(tester.getRect(find.text(sessionsHeading)).top),
    );

    await tester.runAsync(() => db.addSituation(at: DateTime.now(), situation: 'Streit am Telefon'));
    await show(tester, TherapyScreen(db: db), find.text('Streit am Telefon'));
    expect(find.text('Keine Situation in den letzten 30 Tagen.'), findsNothing);
  });

  group('Hausaufgabe', () {
    testWidgets('Vorbereitung fragt je Hausaufgabe seit der letzten Stunde, die Notiz kommt ins PDF', (tester) async {
      final (next, task) = (await tester.runAsync(() async {
        await session(7);
        final task = await homework(done: [9, 7, 5, 4, 2, 1]);
        await homework();
        return (await session(-1), task);
      }))!;
      await show(tester, PrepScreen(db: db, id: next), find.text('PDF teilen'));
      // die vom Tag der letzten Stunde und davor zählen nicht, die zweite Aufgabe hat keine Erledigung
      expect(find.text('Gedankenprotokoll: 4-mal erledigt. Wie lief es?'), findsOneWidget);
      await tester.enterText(field('Gedankenprotokoll: Wie lief es?'), 'Ging leichter');
      await settle(tester);

      final note = (await tester.runAsync(() => db.taskNotesBetween(daysBefore(today, 30), today)))!.single;
      expect((note.taskId, note.day, note.note), (task, daysBefore(today, 1), 'Ging leichter'));
      final shown = (await tester.runAsync(
        () => loadPdfData(
          db,
          PdfTemplate.therapy,
          daysBefore(today, 6),
          daysBefore(today, 1),
          today: today,
          diagnoses: false,
        ),
      ))!;
      expect(therapyHomeworkLines(shown), [
        ['Gedankenprotokoll: 4-mal erledigt.', '${dayAndMonth(daysBefore(today, 1))}: Ging leichter'],
      ]);

      // der Text steht nach dem Zurückkommen noch da
      await show(tester, PrepScreen(db: db, id: next), find.text('PDF teilen'));
      expect(find.text('Ging leichter'), findsOneWidget);
    });

    testWidgets('Vorbereitung: nach der nächsten Erledigung steht die frühere Notiz mit Datum da', (tester) async {
      final (next, task) = (await tester.runAsync(() async {
        final task = await homework(done: [20, 3, 1]);
        await session(7);
        await db.saveTaskNote(task, daysBefore(today, 20), 'Vor der Stunde');
        await db.saveTaskNote(task, daysBefore(today, 3), 'Im Bus');
        await db.saveTaskNote(task, daysBefore(today, 1), 'Ging leichter');
        return (await session(-1), task);
      }))!;
      await tester.runAsync(() => db.complete(task, today, 'Europe/Berlin'));
      await show(tester, PrepScreen(db: db, id: next), find.text('PDF teilen'));
      final box = tester.widget<TextField>(field('Gedankenprotokoll: Wie lief es?'));
      expect(box.controller!.text, isEmpty);
      expect(find.text('${dayAndMonth(daysBefore(today, 1))}: Ging leichter'), findsOneWidget);
      expect(find.text('${dayAndMonth(daysBefore(today, 3))}: Im Bus'), findsOneWidget);
      expect(find.textContaining('Vor der Stunde'), findsNothing);
    });

    testWidgets('andere Termine und Bereich aus: keine Frage', (tester) async {
      final (berg, kranz) = (await tester.runAsync(() async {
        await homework(done: [1]);
        final at = berlin(daysBefore(today, -1), 9);
        return (await db.saveAppointment(title: 'Dr. Berg', at: at, kind: ApptKind.psychiatry), await session(-1));
      }))!;
      await show(tester, PrepScreen(db: db, id: berg), find.text('PDF teilen'));
      expect(find.textContaining(homeworkQuestion), findsNothing);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(homeworkOn: Value(false))));
      await show(tester, PrepScreen(db: db, id: kranz), find.text('PDF teilen'));
      expect(find.textContaining(homeworkQuestion), findsNothing);
    });

    testWidgets('Editor läuft bei 200 % Schrift nicht über', (tester) async {
      final prefs = (await tester.runAsync(db.prefs))!;
      await show(tester, EditorScreen(db: db, prefs: prefs), find.text('Vorlagen'), scale: 2);
      for (final kind in ['An bestimmten Tagen', 'Pro Woche', 'Alle … Tage']) {
        await tap(tester, find.text(kind));
        expect(tester.takeException(), isNull, reason: kind);
      }
    });

    testWidgets('Editor: Schalter wählt „Kontakt“ vor, „Alle Aufgaben“ hat eine eigene Überschrift', (tester) async {
      final prefs = (await tester.runAsync(db.prefs))!;
      await show(tester, EditorScreen(db: db, prefs: prefs), find.text('Vorlagen'));
      await tester.enterText(field('Titel'), 'Atemübung');
      await tap(tester, find.text('Therapie-Hausaufgabe'));
      expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Kontakt')).selected, isTrue);
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      await settle(tester);
      final saved = (await tester.runAsync(db.liveTasks))!.single;
      expect((saved.homework, saved.area), (true, Area.kontakt));

      await tester.runAsync(
        () => db.saveTask(
          TasksCompanion(title: const Value('Müll'), repeatKind: const Value(RepeatKind.daily), startDay: Value(today)),
          const [],
        ),
      );
      await show(tester, AllTasksScreen(db: db, live: ValueNotifier(null), selected: true), find.text('Müll'));
      final heads = [
        for (final t in ['Müll', homeworkHeading, 'Atemübung']) tester.getTopLeft(find.text(t)).dy,
      ];
      expect(heads, orderedEquals([...heads]..sort()));

      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(homeworkOn: Value(false))));
      await show(tester, AllTasksScreen(db: db, live: ValueNotifier(null), selected: true), find.text('Müll'));
      expect(find.text(homeworkHeading), findsNothing);
      expect(find.text('Atemübung'), findsOneWidget);
    });

    testWidgets('Therapie-Bildschirm: Notiz je Erledigung, mit Rückgängig', (tester) async {
      final task = (await tester.runAsync(() => homework(done: [3, 1])))!;
      await show(tester, TherapyScreen(db: db), find.text('2-mal erledigt'));
      await tap(tester, find.text('Gedankenprotokoll'));
      expect(find.text(dateLabel(daysBefore(today, 3))), findsNothing);
      await tap(tester, find.text('2-mal ohne Notiz'));
      await tap(tester, find.text(dateLabel(daysBefore(today, 3))));
      await tester.enterText(find.byType(TextField), 'Im Bus geschrieben');
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      await until(tester, find.text('2-mal erledigt, 1\u00a0Notiz'));
      expect(find.text('Im Bus geschrieben'), findsOneWidget);
      expect(find.text('einmal ohne Notiz'), findsOneWidget);
      final notes = (await tester.runAsync(() => db.taskNotesBetween(daysBefore(today, 30), today)))!;
      expect((notes.single.taskId, notes.single.day), (task, daysBefore(today, 3)));
      await tap(tester, find.text('Rückgängig'));
      await until(tester, find.text('2-mal erledigt'));
    });
  });

  testWidgets('Situation eintragen, sie steht in der Liste und im PDF; löschen mit Rückgängig', (tester) async {
    await show(tester, TherapyScreen(db: db), find.text('Situation'));
    await tap(tester, find.widgetWithText(FilledButton, 'Situation'));
    final save = find.widgetWithText(FilledButton, 'Speichern');
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    await tester.enterText(field('Situation'), 'Streit am Telefon');
    await tester.enterText(field('Gefühl'), 'Angst');
    await tap(tester, find.bySemanticsLabel('Stärke 7'));
    await tester.enterText(field('Gedanke'), 'Ich hab was falsch gemacht');
    await tester.enterText(field('Verhalten'), 'Nicht zurückgerufen');
    await tap(tester, save);
    await until(tester, find.text('Streit am Telefon'));
    expect(find.text('Gefühl: Angst, Stärke\u00a07'), findsOneWidget);
    expect(find.text('Gedanke: Ich hab was falsch gemacht'), findsOneWidget);

    final shown = (await tester.runAsync(
      () => loadPdfData(
        db,
        PdfTemplate.therapy,
        daysBefore(today, 14),
        daysBefore(today, 1),
        today: today,
        diagnoses: false,
      ),
    ))!;
    final [head, ...lines] = therapySituationLines(shown).single;
    expect(head, endsWith(': Streit am Telefon'));
    expect(lines, [
      'Gefühl: Angst, Stärke\u00a07',
      'Gedanke: Ich hab was falsch gemacht',
      'Verhalten: Nicht zurückgerufen',
    ]);

    final before = (await tester.runAsync(() => db.situationsBetween('', today)))!.single;
    await tap(tester, find.text('Streit am Telefon'));
    await until(tester, find.text('Situation ergänzen'));
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    await tester.enterText(field('Verhalten'), 'Am Abend zurückgerufen');
    await tester.pump();
    await tap(tester, save);
    await until(tester, find.text('Verhalten: Am Abend zurückgerufen'));
    final after = (await tester.runAsync(() => db.situationsBetween('', today)))!.single;
    expect((after.id, after.at, after.day, after.feeling), (before.id, before.at, before.day, 'Angst'));
    await tap(tester, find.text('Rückgängig'));
    await until(tester, find.text('Verhalten: Nicht zurückgerufen'));

    await tap(tester, find.byTooltip('Streit am Telefon löschen'));
    expect(find.text('Streit am Telefon'), findsNothing);
    await tap(tester, find.text('Rückgängig').last);
    await until(tester, find.text('Streit am Telefon'));
  });

  group('Notiz für die nächste Stunde', () {
    final add = find.widgetWithText(OutlinedButton, 'Notiz');
    final save = find.widgetWithText(FilledButton, 'Speichern');

    Future<List<String>> open(WidgetTester tester) async => [
      for (final n in (await tester.runAsync(db.openNotes))!) n.body,
    ];

    testWidgets('ohne Termin notiert, danach steht sie in der Vorbereitung und im PDF', (tester) async {
      await show(tester, TherapyScreen(db: db), find.text(nextSessionHeading));
      expect(find.text('Noch nichts notiert.'), findsOneWidget);
      await tap(tester, add);
      expect(find.text('Steht bei jedem Termin unter „Ansprechen“.'), findsOneWidget);
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
      await tester.enterText(field('Notiz'), ' Streit mit Papa ');
      await tester.pump();
      await tap(tester, save);
      await until(tester, find.text('Notiert.'));
      expect(find.text('Streit mit Papa'), findsOneWidget);
      expect(find.text('Noch nichts notiert.'), findsNothing);

      final next = (await tester.runAsync(() => session(-1)))!;
      await show(tester, PrepScreen(db: db, id: next), find.text('Streit mit Papa'));
      final shown = (await tester.runAsync(
        () => loadPdfData(db, PdfTemplate.therapy, daysBefore(today, 14), today, today: today, diagnoses: false),
      ))!;
      expect(shown.notes.map((n) => n.body), ['Streit mit Papa']);
    });

    testWidgets('Rückgängig nimmt die neue Notiz zurück', (tester) async {
      await show(tester, TherapyScreen(db: db), find.text(nextSessionHeading));
      await tap(tester, add);
      await tester.enterText(field('Notiz'), 'Streit mit Papa');
      await tester.pump();
      await tap(tester, save);
      await until(tester, find.text('Streit mit Papa'));
      await tap(tester, find.text('Rückgängig'));
      await gone(tester, find.text('Streit mit Papa'));
      expect(await open(tester), isEmpty);
    });

    for (final MapEntry(key: way, value: leave) in <String, Future<void> Function(WidgetTester)>{
      'Zurück': (tester) => tester.binding.handlePopRoute(),
      'Tipp daneben': (tester) => tester.tapAt(const Offset(200, 10)),
      'Herunterziehen': (tester) => tester.flingFrom(
        tester.getTopLeft(find.byType(BottomSheet)) + const Offset(200, 24),
        const Offset(0, 400),
        2000,
      ),
    }.entries) {
      testWidgets('$way: Getipptes ist trotzdem notiert, ohne Text bleibt alles still', (tester) async {
        await show(tester, TherapyScreen(db: db), find.text(nextSessionHeading));
        await tap(tester, add);
        await leave(tester);
        await settle(tester);
        expect(find.byType(BottomSheet), findsNothing);
        expect(find.text('Notiert.'), findsNothing);

        await tap(tester, add);
        await tester.enterText(field('Notiz'), 'Mühsam getippt');
        await tester.pump();
        await leave(tester);
        await until(tester, find.text('Notiert.'));
        expect(find.text('Änderungen verwerfen?'), findsNothing);
        expect(await open(tester), ['Mühsam getippt']);
      });
    }

    testWidgets('Vorschläge tragen sofort ein, der eigene Text bleibt; Rückgängig nimmt beides zurück', (tester) async {
      await tester.runAsync(() => db.addNote('Schlaf'));
      await show(tester, TherapyScreen(db: db), find.text('Schlaf'));
      await tap(tester, add);
      // steht schon in der Liste
      expect(find.widgetWithText(MarkedChip, 'Schlaf'), findsNothing);
      await tester.enterText(field('Notiz'), 'Streit mit Papa');
      await tester.pump();
      final idea = find.widgetWithText(MarkedChip, 'Was gut lief');
      await tester.tap(idea);
      await tester.tap(idea);
      await settle(tester);
      expect(find.text('Streit mit Papa'), findsOneWidget);
      expect(await open(tester), unorderedEquals(['Schlaf', 'Was gut lief']));

      await tap(tester, save);
      await until(tester, find.text('Notiert.'));
      expect(await open(tester), unorderedEquals(['Schlaf', 'Was gut lief', 'Streit mit Papa']));
      await tap(tester, find.text('Rückgängig'));
      await gone(tester, find.text('Was gut lief'));
      expect(await open(tester), ['Schlaf']);
    });

    testWidgets('nur ein Vorschlag angetippt: „Speichern“ geht und meldet ihn', (tester) async {
      await show(tester, TherapyScreen(db: db), find.text(nextSessionHeading));
      await tap(tester, add);
      await tap(tester, find.widgetWithText(MarkedChip, 'Was gut lief'));
      await tap(tester, save);
      await until(tester, find.text('Notiert.'));
      expect(await open(tester), ['Was gut lief']);
    });

    testWidgets('Abhaken und Löschen wirken an beiden Stellen, Rückgängig auch', (tester) async {
      final next = (await tester.runAsync(() async {
        await db.addNote('Schlaf');
        return session(-1);
      }))!;
      final check = find.bySemanticsLabel('Schlaf als besprochen abhaken');
      Future<void> therapy() => show(tester, TherapyScreen(db: db), find.text(nextSessionHeading));
      Future<void> prep() => show(tester, PrepScreen(db: db, id: next), find.text(notesHeading));

      await therapy();
      await tap(tester, check);
      await until(tester, find.text('Besprochen.'));
      expect(find.text('Schlaf'), findsNothing);
      await prep();
      expect(find.bySemanticsLabel('Schlaf, besprochen. Zurücknehmen'), findsOneWidget);

      await tap(tester, find.bySemanticsLabel('Schlaf, besprochen. Zurücknehmen'));
      await therapy();
      expect(find.text('Schlaf'), findsOneWidget);
      await tap(tester, check);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, find.text('Schlaf'));
      await prep();
      expect(check, findsOneWidget);

      await therapy();
      await tap(tester, find.byTooltip('Schlaf löschen'));
      await until(tester, find.text('Gelöscht: Schlaf'));
      expect(await open(tester), isEmpty);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, find.text('Schlaf'));
      await prep();
      expect(check, findsOneWidget);
    });

    testWidgets('ein schneller zweiter Tipp trifft nicht die nachgerückte Notiz', (tester) async {
      await tester.runAsync(() async {
        await db.addNote('Schlaf');
        await db.addNote('Streit mit Papa');
      });
      await show(tester, TherapyScreen(db: db), find.text('Schlaf'));
      // ohne Warten dazwischen, die Sperre misst echte Zeit
      await tester.tap(find.bySemanticsLabel('Schlaf als besprochen abhaken'));
      await tester.tap(find.bySemanticsLabel('Streit mit Papa als besprochen abhaken'));
      await gone(tester, find.text('Schlaf'));
      expect(await open(tester), ['Streit mit Papa']);
    });

    testWidgets('beim Löschen genauso', (tester) async {
      await tester.runAsync(() async {
        await db.addNote('Schlaf');
        await db.addNote('Streit mit Papa');
      });
      await show(tester, TherapyScreen(db: db), find.text('Schlaf'));
      await tester.tap(find.byTooltip('Schlaf löschen'));
      await tester.tap(find.byTooltip('Streit mit Papa löschen'));
      await gone(tester, find.text('Schlaf'));
      expect(await open(tester), ['Streit mit Papa']);
    });

    testWidgets('scheitert das Speichern, steht der Text wieder im Sheet', (tester) async {
      await show(tester, TherapyScreen(db: db), find.text(nextSessionHeading));
      await tester.runAsync(
        () => db.customStatement(
          "CREATE TRIGGER voll BEFORE INSERT ON appointment_notes BEGIN SELECT RAISE(ABORT, 'voll'); END",
        ),
      );
      await tap(tester, add);
      await tester.enterText(field('Notiz'), 'Mühsam getippt');
      await tester.pump();
      await tap(tester, save);
      await until(tester, find.text('Das hat nicht geklappt. Versuch es noch mal.'));
      await settle(tester);
      expect(find.text('Mühsam getippt'), findsOneWidget);
      await tester.runAsync(() => db.customStatement('DROP TRIGGER voll'));
      await tap(tester, save);
      await until(tester, find.text('Notiert.'));
      expect(await open(tester), ['Mühsam getippt']);
    });

    testWidgets('was schon offen dasteht, kommt nicht doppelt dazu', (tester) async {
      await tester.runAsync(() => db.addNote('Schlaf'));
      await show(tester, TherapyScreen(db: db), find.text('Schlaf'));
      await tap(tester, add);
      await tester.enterText(field('Notiz'), 'schlaf');
      await tester.pump();
      await tap(tester, save);
      await settle(tester);
      expect(find.byType(BottomSheet), findsNothing);
      expect(await open(tester), ['Schlaf']);
    });

    testWidgets('TalkBack: erst die Überschrift, dann jede Notiz für sich', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(() async {
        await db.addNote('Schlaf');
        await db.addNote('Streit mit Papa');
      });
      await show(tester, TherapyScreen(db: db), find.text('Schlaf'));
      final heard = [for (final n in tester.semantics.simulatedAccessibilityTraversal()) n.label];
      final heading = heard.indexOf(nextSessionHeading);
      expect(heading, isNonNegative);
      expect(heard.indexOf('Schlaf'), greaterThan(heading));
      expect(heard.indexOf('Streit mit Papa'), greaterThan(heard.indexOf('Schlaf')));
      semantics.dispose();
    });

    testWidgets('ein Doppeltipp öffnet ein Sheet', (tester) async {
      await show(tester, TherapyScreen(db: db), find.text(nextSessionHeading));
      final press = tester.widget<OutlinedButton>(add).onPressed!;
      press();
      press();
      await settle(tester);
      expect(find.byType(BottomSheet), findsOneWidget);
    });

    testWidgets('Seite und Sheet: Tippflächen 48 dp und Namen für TalkBack', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(() => db.addNote('Schlaf'));
      await show(tester, TherapyScreen(db: db), find.text('Schlaf'));
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await tap(tester, add);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      semantics.dispose();
    });

    testWidgets('Termine aus: kein Abschnitt', (tester) async {
      await tester.runAsync(() async {
        await db.addNote('Schlaf');
        await db.savePrefs(const SettingsCompanion(apptsOn: Value(false)));
      });
      await show(tester, TherapyScreen(db: db), find.text(situationsHeading));
      expect(find.byWidgetPredicate((w) => w is SectionCard && w.heading == nextSessionHeading), findsNothing);
      expect(find.text('Schlaf'), findsNothing);
    });
  });

  testWidgets('Ältere Situationen: auf Tipp sichtbar und löschbar, mit Rückgängig', (tester) async {
    await tester.runAsync(() => db.addSituation(at: berlin(daysBefore(today, 40), 12), situation: 'Streit am Telefon'));
    await show(tester, TherapyScreen(db: db), find.text('Situation'));
    expect(find.text('Streit am Telefon'), findsNothing);
    await tap(tester, find.text('Ältere zeigen'));
    expect(find.text('Streit am Telefon'), findsOneWidget);

    await tap(tester, find.byTooltip('Streit am Telefon löschen'));
    expect(find.text('Streit am Telefon'), findsNothing);
    expect(find.text('Ältere zeigen'), findsNothing);
    await tap(tester, find.text('Rückgängig').last);
    await until(tester, find.text('Streit am Telefon'));
    await tap(tester, find.text('Ältere ausblenden'));
    expect(find.text('Streit am Telefon'), findsNothing);
  });

  group('Änderungen verwerfen?', () {
    final ways = <String, Future<void> Function(WidgetTester)>{
      'Zurück': (tester) => tester.binding.handlePopRoute(),
      'Tipp daneben': (tester) => tester.tapAt(const Offset(200, 10)),
      'Herunterziehen': (tester) => tester.flingFrom(
        tester.getTopLeft(find.byType(BottomSheet)) + const Offset(200, 24),
        const Offset(0, 400),
        2000,
      ),
    };
    for (final (name, open, label) in [
      ('Stunde', find.text('Rückblick eintragen'), takeawayQuestion),
      ('Situation', find.widgetWithText(FilledButton, 'Situation'), 'Gedanke'),
      ('Notiz', find.text(homeworkQuestion), homeworkQuestion),
    ]) {
      for (final MapEntry(key: way, value: leave) in ways.entries) {
        testWidgets('$name, $way: fragt erst nach einer Änderung', (tester) async {
          await tester.runAsync(() async {
            await session(3);
            await homework(done: [2]);
          });
          await show(tester, TherapyScreen(db: db), find.text('Gedankenprotokoll'));
          await tap(tester, find.text('Gedankenprotokoll'));
          await tap(tester, find.text('einmal ohne Notiz'));
          await tap(tester, open);
          await leave(tester);
          await settle(tester);
          expect(find.byType(BottomSheet), findsNothing);

          await tap(tester, open);
          await tester.enterText(field(label), 'Mühsam getippt');
          await tester.pump();
          await leave(tester);
          await settle(tester);
          await tap(tester, find.text('Weiter bearbeiten'));
          expect(find.text('Mühsam getippt'), findsOneWidget);

          await leave(tester);
          await settle(tester);
          await tap(tester, find.text('Verwerfen'));
          expect(find.byType(BottomSheet), findsNothing);
          expect(find.text('Eingetragen.'), findsNothing);
        });
      }
    }
  });

  group('Bewältigung und Freude', () {
    Future<void> check(WidgetTester tester, String day) async {
      await show(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) =>
                TextButton(onPressed: () => showEveningCheck(context, db, day), child: const Text('auf')),
          ),
        ),
        find.text('auf'),
      );
      await tester.tap(find.text('auf'));
      await until(tester, find.text('Fertig'));
    }

    testWidgets('Abend-Check bietet genau einen Eintrag an, „Anderen bewerten“ alle; Rückgängig nimmt beides zurück', (
      tester,
    ) async {
      final task = (await tester.runAsync(() async {
        final task = await homework(done: [0]);
        await activity('Spazieren', 0);
        await activity('Lesen', 0);
        // Spazieren hat schon eine, dann ist Lesen dran
        await db.rate(const Rated(logId: 'log-Spazieren-0'), (mastery: 4, pleasure: null));
        return task;
      }))!;
      await check(tester, today);
      expect(find.text('Lesen: noch nichts'), findsOneWidget);
      expect(find.text('Gedankenprotokoll'), findsNothing);

      await tap(tester, find.text(ratingsHeading));
      await tap(tester, find.bySemanticsLabel('Lesen, Freude 8'));
      expect(find.text('Lesen: Freude 8'), findsOneWidget);

      await tap(tester, find.text('Anderen bewerten'));
      for (final name in ['Lesen', 'Spazieren', 'Gedankenprotokoll']) {
        expect(find.widgetWithText(ListTile, name), findsWidgets);
      }
      expect(find.text('Bewältigung 4'), findsOneWidget);
      await tap(tester, find.widgetWithText(ListTile, 'Gedankenprotokoll').last);
      await tap(tester, find.bySemanticsLabel('Gedankenprotokoll, Bewältigung 6'));
      await tap(tester, find.text('Fertig'));

      final done = Rated(taskId: task, day: today);
      Future<List<Rating>> kept() async => [
        for (final of in [const Rated(logId: 'log-Lesen-0'), done, const Rated(logId: 'log-Spazieren-0')])
          await db.rating(of),
      ];
      expect(await tester.runAsync(kept), [
        (mastery: null, pleasure: 8),
        (mastery: 6, pleasure: null),
        (mastery: 4, pleasure: null),
      ]);
      await tap(tester, find.text('Rückgängig'));
      expect(await tester.runAsync(kept), [noRating, noRating, (mastery: 4, pleasure: null)]);
    });

    testWidgets('eine offene Aktivität hat nur die Nachher-Frage, bewertet wird sie unten', (tester) async {
      final row = (await tester.runAsync(() async => db.startActivity(await db.addActivity('Malen'), 2)))!;
      await check(tester, today);
      expect(find.text(afterQuestion('Malen')), findsOneWidget);
      expect(find.text(ratingsHeading), findsOneWidget);
      expect(find.text('Malen: noch nichts'), findsOneWidget);
      await tap(tester, find.widgetWithText(ChoiceChip, 'sehr gut').last);
      await tap(tester, find.text(ratingsHeading));
      await tap(tester, find.bySemanticsLabel('Malen, Freude 8'));
      await tap(tester, find.text('Fertig'));
      final kept = (await tester.runAsync(() => db.activityLogBetween(today, today)))!.single;
      expect((kept.id, kept.after, kept.mastery, kept.pleasure), (row, 5, null, 8));
      await tap(tester, find.text('Rückgängig'));
      final back = (await tester.runAsync(() => db.activityLogBetween(today, today)))!.single;
      expect((back.after, back.pleasure), (null, null));
    });

    testWidgets('zugeklappt und unverändert schreibt nichts; aus fehlt die Zeile', (tester) async {
      await tester.runAsync(() => homework(done: [1]));
      await check(tester, daysBefore(today, 1));
      await tap(tester, find.text(ratingsHeading));
      await tap(tester, find.bySemanticsLabel('Gedankenprotokoll, Freude 8'));
      await tap(tester, find.bySemanticsLabel('Gedankenprotokoll, Freude 8'));
      await tap(tester, find.text('Fertig'));
      expect(find.text('Eingetragen.'), findsNothing);
      expect(await tester.runAsync(() => db.select(db.taskRatings).get()), isEmpty);

      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(ratingsOn: Value(false))));
      await check(tester, daysBefore(today, 1));
      expect(find.text(ratingsHeading), findsNothing);
    });

    testWidgets('Aktivitäten: nach der Antwort lässt sich noch bewerten', (tester) async {
      await tester.runAsync(() async => db.startActivity(await db.addActivity('Malen'), 2));
      await show(tester, ActivitiesScreen(db: db), find.text(afterQuestion('Malen')));
      await tap(tester, find.text('gut'));
      expect(find.text(afterQuestion('Malen')), findsOneWidget);
      await tap(tester, find.text(ratingsHeading));
      await tap(tester, find.bySemanticsLabel('Malen, Bewältigung 5'));
      await tap(tester, find.bySemanticsLabel('Malen, Freude 9'));
      final row = (await tester.runAsync(() => db.activityLogBetween(today, today)))!.single;
      expect((row.after, row.mastery, row.pleasure), (4, 5, 9));
    });

    testWidgets('Aktivitäten: Rückgängig holt die vorige Antwort zurück', (tester) async {
      await tester.runAsync(() async => db.startActivity(await db.addActivity('Malen'), 2));
      await show(tester, ActivitiesScreen(db: db), find.text(afterQuestion('Malen')));
      Future<int?> after() async => (await tester.runAsync(() => db.activityLogBetween(today, today)))!.single.after;
      await tap(tester, find.text(moodWords[3]));
      await tap(tester, find.text(moodWords[1]));
      expect(await after(), 2);
      await tap(tester, find.text('Rückgängig').last);
      expect(await after(), 4);
      expect(find.text(afterQuestion('Malen')), findsOneWidget);
    });

    testWidgets('gewöhnliche Aufgaben und Zeilen ohne Schnitt fehlen in Therapie und PDF', (tester) async {
      await tester.runAsync(() async {
        final work = await homework(done: [4, 3, 2]);
        final chore = await db.saveTask(
          TasksCompanion(
            title: const Value('Müll'),
            repeatKind: const Value(RepeatKind.daily),
            startDay: Value(daysBefore(today, 40)),
          ),
          const [],
        );
        for (final back in [4, 3, 2]) {
          await db.complete(chore, daysBefore(today, back), 'Europe/Berlin');
          for (final id in [work, chore]) {
            await db.rate(Rated(taskId: id, day: daysBefore(today, back)), (mastery: 7, pleasure: 6));
          }
        }
        await activity('Lesen', 1);
        await db.rate(const Rated(logId: 'log-Lesen-1'), (mastery: 4, pleasure: 4));
      });
      await show(tester, TherapyScreen(db: db), find.text(ratingsHeading));
      expect(find.widgetWithText(ListTile, 'Bewältigung 7, Freude 6'), findsOneWidget);
      expect(find.text('Müll'), findsNothing);

      final shown = (await tester.runAsync(
        () => loadPdfData(
          db,
          PdfTemplate.therapy,
          daysBefore(today, 14),
          daysBefore(today, 1),
          today: today,
          diagnoses: false,
        ),
      ))!;
      expect(therapyRatingRows(shown), [
        ['Gedankenprotokoll', '3', '7,0', '6,0'],
      ]);
    });

    testWidgets('Schnitt ab drei Bewertungen; eine zurückgenommene Erledigung zählt nicht mehr', (tester) async {
      final task = (await tester.runAsync(() async {
        final task = await homework(done: [4, 3, 2]);
        for (final (back, pleasure) in [(4, 5), (3, 6), (2, 8)]) {
          await db.rate(Rated(taskId: task, day: daysBefore(today, back)), (mastery: 7, pleasure: pleasure));
        }
        return task;
      }))!;
      Widget screen() => TherapyScreen(key: UniqueKey(), db: db);
      await show(tester, screen(), find.text(ratingsHeading));
      expect(find.text('Bewältigung 7, Freude 6,3'), findsOneWidget);

      await tester.runAsync(() => db.undo(task, daysBefore(today, 3)));
      await show(tester, screen(), find.text(ratingsHeading));
      expect(find.textContaining('Bewältigung 7'), findsNothing);
      // die Zeile selbst bleibt
      expect(await tester.runAsync(() => db.taskRatingsBetween(daysBefore(today, 5), today)), hasLength(3));
    });

    test('ohne Stimmung und Schlaf zählt eine Bewertung nur mit lebender Erledigung als eingetragen', () async {
      await db.savePrefs(const SettingsCompanion(moodOn: Value(false), sleepOn: Value(false)));
      final work = await homework(done: [0]);
      expect(await db.dayEntered(today), isFalse);
      await db.rate(Rated(taskId: work, day: today), (mastery: 5, pleasure: null));
      expect(await db.dayEntered(today), isTrue);
      await db.undo(work, today);
      expect(await db.dayEntered(today), isFalse);
      await db.complete(work, today, 'Europe/Berlin');
      expect(await db.dayEntered(today), isTrue);
      // keine Hausaufgabe mehr: der Abend-Check bietet sie nicht mehr an
      await (db.update(db.tasks)..where((t) => t.id.equals(work))).write(const TasksCompanion(homework: Value(false)));
      expect(await db.dayEntered(today), isFalse);
    });

    test('zur Auswahl stehen nur Hausaufgaben und Aktivitäten', () async {
      final chore = await db.saveTask(
        TasksCompanion(title: const Value('Müll'), repeatKind: const Value(RepeatKind.daily), startDay: Value(today)),
        const [],
      );
      await db.complete(chore, today, 'Europe/Berlin');
      final none = await loadRatedEntries(db, today);
      expect((none.entries.length, none.pick), (0, null));

      final work = await homework(done: [0]);
      await activity('Lesen', 0);
      final (:entries, :pick) = await loadRatedEntries(db, today);
      expect([for (final e in entries) e.name], ['Gedankenprotokoll', 'Lesen']);
      expect(pick, const Rated(logId: 'log-Lesen-0'));
      await db.rate(pick!, (mastery: 4, pleasure: 6));
      expect((await loadRatedEntries(db, today)).pick, Rated(taskId: work, day: today));
    });

    test('Bewertungen an zurückgenommenen Erledigungen zählen auch bei der Auswahl nicht', () async {
      final task = await homework(done: [2, 0]);
      final walk = await activity('Spazieren', 0);
      await db.rate(Rated(taskId: task, day: daysBefore(today, 2)), (mastery: 1, pleasure: 1));
      await db.undo(task, daysBefore(today, 2));
      await db
          .into(db.activityLog)
          .insert(
            ActivityLogCompanion.insert(
              id: 'gestern',
              activityId: walk,
              day: daysBefore(today, 1),
              startedAt: DateTime.now(),
              mastery: const Value(3),
              updatedAt: DateTime.now(),
            ),
          );
      final (:entries, :pick) = await loadRatedEntries(db, today);
      expect(entries, hasLength(2));
      expect(pick, Rated(taskId: task, day: today));
    });
  });

  testWidgets('lässt sich Therapie nicht laden, steht ein Satz da statt einer leeren Seite', (tester) async {
    await tester.runAsync(() => db.customStatement('DROP TABLE situations'));
    await show(tester, TherapyScreen(db: db), find.text(historyFailed));
    expect(find.text('PDF teilen'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Bereiche: alle vier einzeln, „Nach der Stunde“ nur mit Terminen', (tester) async {
    final fresh = (await tester.runAsync(bareDb))!;
    addTearDown(fresh.close);
    await show(tester, AreasScreen(db: fresh, boegen: () async => const []), find.text(situationsHeading));
    expect(find.text(sessionHeading), findsNothing);
    await tap(tester, find.text(apptsHeading));
    for (final title in [sessionHeading, homeworkHeading, situationsHeading, ratingsHeading]) {
      expect(tester.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, title)).value, isFalse, reason: title);
      await tap(tester, find.text(title));
      expect(tester.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, title)).value, isTrue, reason: title);
    }
    final prefs = (await tester.runAsync(fresh.prefs))!;
    expect([prefs.sessionOn, prefs.homeworkOn, prefs.situationsOn, prefs.ratingsOn], everyElement(isTrue));
  });

  testWidgets('200 % Schrift: Therapie, Stunde, Situation und Vorbereitung laufen nicht über', (tester) async {
    final next = (await tester.runAsync(() async {
      await db.saveSessionReview(await session(7), overall: 4, takeaway: 'Kleine Schritte zählen auch dann');
      await homework(done: [3, 2, 1]);
      await activity('Spazieren', 0);
      await db.addSituation(at: DateTime.now(), situation: 'Streit am Telefon', feeling: 'Angst', strength: 7);
      await db.addNote('Krankschreibungsverlängerung und wie es danach weitergeht');
      return session(-1);
    }))!;
    final therapy = TherapyScreen(db: db);
    await show(tester, therapy, find.text('Streit am Telefon'), scale: 2);
    await tap(tester, find.text('Kleine Schritte zählen auch dann'));
    expect(find.text(sessionStatements.last), findsOneWidget);
    await show(tester, therapy, find.text('Streit am Telefon'), scale: 2);
    await tap(tester, find.widgetWithText(FilledButton, 'Situation'));
    expect(find.text('Verhalten'), findsWidgets);
    await show(tester, therapy, find.text('Streit am Telefon'), scale: 2);
    await tap(tester, find.widgetWithText(OutlinedButton, 'Notiz'));
    expect(find.text('Oft gefragt'), findsOneWidget);
    await show(tester, PrepScreen(db: db, id: next), find.textContaining(homeworkQuestion), scale: 2);
  });
}
