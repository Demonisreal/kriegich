import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/history/labels.dart' show homeworkHeading;
import 'package:schritt/features/shell/section_bar.dart';
import 'package:schritt/features/shell/shell.dart';
import 'package:schritt/features/tasks/all_tasks_screen.dart';
import 'package:schritt/features/tasks/editor_screen.dart';
import 'package:schritt/features/tasks/labels.dart';
import 'package:schritt/features/tasks/shift_sheet.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/features/today/track.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/src/rust/api/motivation.dart' show DayStatus;
import 'package:schritt/src/rust/api/tasks.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';

const long = 'Unterlagen für die Krankenkasse heraussuchen, kopieren und mit dem Anschreiben zur Post bringen';

void main() {
  late AppDb db;
  late String today;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    rootBundle.clear();
    db = await bareDb();
    await db.savePrefs(const SettingsCompanion(onboarded: Value(true), notifyAsked: Value(true)));
    today = await db.today();
  });
  tearDown(() => db.close());

  String later(int days) => daysBefore(today, -days);

  Future<String> task({
    String title = 'Keller aufräumen',
    RepeatKind kind = RepeatKind.once,
    String? start,
    int weekdays = 0,
    int perWeek = 0,
    int everyN = 0,
    bool homework = false,
    List<String> steps = const [],
  }) => db.saveTask(
    TasksCompanion(
      title: Value(title),
      area: const Value(Area.haushalt),
      repeatKind: Value(kind),
      weekdays: Value(weekdays),
      perWeek: Value(perWeek),
      everyN: Value(everyN),
      homework: Value(homework),
      startDay: Value(start ?? today),
    ),
    [for (final s in steps) StepDraft(s)],
  );

  Future<List<(String, String?)>> rows(WidgetTester tester) async => (await tester.runAsync(
    () async => [
      for (final r in await (db.select(db.taskAways)..where((a) => a.deletedAt.isNull())).get()) (r.fromDay, r.toDay),
    ],
  ))!;

  bool seen(Finder f) => f.evaluate().isNotEmpty;

  Future<void> until(WidgetTester tester, bool Function() there) async {
    for (var i = 0; i < 100 && !there(); i++) {
      await settled(tester, db);
    }
    expect(there(), isTrue);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await settled(tester, db);
  }

  void phone(WidgetTester tester, {double scale = 1, Size size = const Size(412, 1800)}) {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
  }

  Widget app(Widget home, {Brightness look = Brightness.light, double? grown}) => MaterialApp(
    key: UniqueKey(),
    debugShowCheckedModeBanner: false,
    theme: buildTheme(look),
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    supportedLocales: const [Locale('de')],
    builder: (context, page) => RepaintBoundary(
      key: pictureFrame,
      child: grown == null
          ? page!
          : MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: AndroidScaler(grown)),
              child: page!,
            ),
    ),
    home: home,
  );

  // sonst meldet sich drift nach dem Test noch einmal
  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  Future<void> edit(WidgetTester tester, String? id, {Brightness look = Brightness.light, double? grown}) async {
    final page = (await tester.runAsync(
      () async => EditorScreen(
        db: db,
        prefs: await db.prefs(),
        task: id == null ? null : await db.task(id),
        steps: id == null ? const [] : await db.steps(taskId: id),
      ),
    ))!;
    await tester.pumpWidget(
      app(
        const Scaffold(body: Text('drunter')),
        look: look,
        grown: grown,
      ),
    );
    tester.state<NavigatorState>(find.byType(Navigator)).push(MaterialPageRoute<Edited>(builder: (_) => page));
    await settled(tester, db);
  }

  final shiftButton = find.widgetWithText(OutlinedButton, 'Verschieben');
  final backButton = find.widgetWithText(OutlinedButton, 'Zurückholen');
  final title = find.byType(TextField).first;

  Future<void> shiftTo(WidgetTester tester, String word) async {
    await tap(tester, shiftButton);
    await tap(tester, find.text(word));
  }

  Future<void> blockWrites(WidgetTester tester, String on) => tester.runAsync(
    () => db.customStatement("CREATE TRIGGER voll BEFORE $on ON task_aways BEGIN SELECT RAISE(ABORT, 'voll'); END"),
  );
  Future<void> unblock(WidgetTester tester) => tester.runAsync(() => db.customStatement('DROP TRIGGER voll'));

  group('Sheet', () {
    // 2026-12-21 ist ein Montag
    for (var n = 0; n < 7; n++) {
      final day = daysBefore('2026-12-21', -n);
      testWidgets('„Samstag“ am ${dayShort[n]}: ${n < 3 ? 'da' : 'fehlt'}', (tester) async {
        phone(tester);
        ShiftTo? picked;
        await tester.pumpWidget(
          app(
            Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () async => picked = await showShiftSheet(context, day: day),
                  child: const Text('öffnen'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('öffnen'));
        await tester.pumpAndSettle();
        for (final word in ['Morgen', 'Übermorgen', 'Anderer Tag', 'Weglegen']) {
          expect(find.text(word), findsOneWidget);
        }
        expect(find.text('Samstag'), n < 3 ? findsOneWidget : findsNothing);
        await tester.tap(find.text(n < 3 ? 'Samstag' : 'Übermorgen'));
        await tester.pumpAndSettle();
        expect(picked!(day).day, n < 3 ? '2026-12-26' : daysBefore(day, -2));
        // lag das Sheet länger offen, wären die Tage bis heute sonst im Nachhinein verpasst
        if (n < 3) {
          expect(picked!('2026-12-28'), (day: '2026-12-28', done: 'Heute wieder dran.'));
          expect(picked!('2026-12-26').done, 'Auf Samstag verschoben.');
        }
        expect(picked!(day).done, n < 3 ? 'Auf Samstag verschoben.' : 'Auf übermorgen verschoben.');
      });
    }
  });

  group('Editor', () {
    for (final (name, kind, weekdays, perWeek, everyN, there) in [
      ('einmalig', RepeatKind.once, 0, 0, 0, true),
      ('alle 7 Tage', RepeatKind.everyNDays, 0, 0, 7, true),
      ('2× pro Woche', RepeatKind.perWeek, 0, 2, 0, true),
      ('täglich', RepeatKind.daily, 0, 0, 0, false),
      ('bestimmte Wochentage', RepeatKind.weekdays, 127, 0, 0, false),
      ('bei Gelegenheit', RepeatKind.loose, 0, 0, 7, false),
    ]) {
      testWidgets('$name: „Verschieben“ ${there ? 'steht oben' : 'fehlt'}', (tester) async {
        phone(tester);
        final id = await tester.runAsync(() => task(kind: kind, weekdays: weekdays, perWeek: perWeek, everyN: everyN));
        await edit(tester, id);
        expect(shiftButton, there ? findsOneWidget : findsNothing);
        expect(backButton, findsNothing);
        if (there) {
          expect(tester.getBottomLeft(shiftButton).dy, lessThan(tester.getTopLeft(find.text('Was steht an?')).dy));
          expect(find.descendant(of: shiftButton, matching: find.byIcon(Icons.event_rounded)), findsOneWidget);
        }
        await close(tester);
      });
    }

    testWidgets('fehlt bei neuen, erledigten und heute nicht fälligen Aufgaben', (tester) async {
      phone(tester);
      final (done, resting) = (await tester.runAsync(() async {
        final done = await task();
        await db.complete(done, today, 'Europe/Berlin');
        final resting = await task(kind: RepeatKind.everyNDays, everyN: 7, start: daysBefore(today, 9));
        await db.complete(resting, daysBefore(today, 2), 'Europe/Berlin');
        return (done, resting);
      }))!;
      for (final id in [null, done, resting]) {
        await edit(tester, id);
        expect(shiftButton, findsNothing);
        expect(find.textContaining('Wieder dran'), findsNothing);
      }
      await close(tester);
    });

    testWidgets('auf morgen: sofort geschrieben, der Editor und alles Ungespeicherte bleiben', (tester) async {
      phone(tester);
      final id = (await tester.runAsync(() => task(steps: ['Kisten holen'])))!;
      await edit(tester, id);
      await tester.enterText(title, 'Keller ausmisten');
      await tap(tester, find.widgetWithText(ChoiceChip, 'Körper'));
      await tester.enterText(find.widgetWithText(TextField, 'Kisten holen'), 'Säcke holen');
      await shiftTo(tester, 'Morgen');

      expect(find.text('Auf morgen verschoben.'), findsOneWidget);
      expect(find.text('Wieder dran am ${shortDay(later(1))}'), findsOneWidget);
      expect(await rows(tester), [(today, later(1))]);
      expect((await tester.runAsync(() => db.task(id)))!.title, 'Keller aufräumen');
      expect(find.text('Keller ausmisten'), findsOneWidget);
      expect(find.text('Säcke holen'), findsOneWidget);
      expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Körper')).selected, isTrue);

      await tap(tester, find.text('Speichern'));
      expect(find.text('drunter'), findsOneWidget);
      final saved = (await tester.runAsync(() => db.task(id)))!;
      expect((saved.title, saved.area), ('Keller ausmisten', Area.koerper));
      expect(await rows(tester), [(today, later(1))]);
      await close(tester);
    });

    testWidgets('noch einmal verschieben ändert nur das Ende, Rückgängig holt den alten Tag', (tester) async {
      phone(tester);
      final id = (await tester.runAsync(task))!;
      await tester.runAsync(() => db.shiftTask(id, later(5)));
      await edit(tester, id);
      expect(find.text('Wieder dran am ${shortDay(later(5))}'), findsOneWidget);
      await shiftTo(tester, 'Übermorgen');
      expect(find.text('Wieder dran am ${shortDay(later(2))}'), findsOneWidget);
      expect(await rows(tester), [(today, later(2))]);
      await tap(tester, find.text('Rückgängig'));
      expect(find.text('Wieder dran am ${shortDay(later(5))}'), findsOneWidget);
      expect(await rows(tester), [(today, later(5))]);
      await close(tester);
    });

    testWidgets('weglegen, zurückholen und beides zurücknehmen', (tester) async {
      phone(tester);
      await edit(tester, await tester.runAsync(task));
      await shiftTo(tester, 'Weglegen');
      expect(find.text('Weggelegt.'), findsOneWidget);
      expect(find.text('Weggelegt'), findsOneWidget);
      expect(await rows(tester), [(today, null)]);
      expect(find.descendant(of: backButton, matching: find.byIcon(Icons.undo_rounded)), findsOneWidget);
      // schon weggelegt, da hilft nur ein Tag
      await tap(tester, shiftButton);
      expect(find.text('Morgen'), findsOneWidget);
      await tester.tapAt(const Offset(200, 20));
      await settled(tester, db);

      await tap(tester, backButton);
      expect(find.text('Zurückgeholt.'), findsOneWidget);
      expect(find.text('Weggelegt'), findsNothing);
      expect(shiftButton, findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      expect(find.text('Weggelegt'), findsOneWidget);
      expect(await rows(tester), [(today, null)]);
      await close(tester);
    });

    testWidgets('„Anderer Tag“ fängt morgen an, Abbrechen führt ins Sheet zurück', (tester) async {
      phone(tester);
      await edit(tester, await tester.runAsync(task));
      await tap(tester, shiftButton);
      await tap(tester, find.text('Anderer Tag'));
      expect(find.text('Wieder dran am'), findsOneWidget);
      final calendar = tester.widget<CalendarDatePicker>(find.byType(CalendarDatePicker));
      expect(calendar.firstDate, DateTime.parse(later(1)));
      await tap(tester, find.text('Abbrechen'));
      expect(find.text('Übermorgen'), findsOneWidget);
      expect(await rows(tester), isEmpty);

      await tap(tester, find.text('Anderer Tag'));
      await tap(tester, find.text('OK'));
      expect(find.text('Auf ${shortDay(later(1))} verschoben.'), findsOneWidget);
      expect(await rows(tester), [(today, later(1))]);
      await close(tester);
    });

    testWidgets('Rückgängig geht auch, wenn der Editor schon zu ist', (tester) async {
      phone(tester);
      await edit(tester, await tester.runAsync(task));
      await shiftTo(tester, 'Morgen');
      await tap(tester, find.byType(BackButton));
      expect(find.text('drunter'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      expect(await rows(tester), isEmpty);
      await close(tester);
    });

    testWidgets('kurz vor 04:00 geöffnet, danach getippt: „Morgen“ zählt ab dem neuen Tag', (tester) async {
      phone(tester);
      // die beiden Zonen liegen immer genau einen Tag auseinander
      Future<void> zone(String name) => db.savePrefs(SettingsCompanion(timeZone: Value(name)));
      final (id, before) = (await tester.runAsync(() async {
        await zone('Pacific/Honolulu');
        final before = await db.today();
        return (await task(start: before), before);
      }))!;
      await edit(tester, id);
      await tap(tester, shiftButton);
      await tester.runAsync(() => zone('Pacific/Kiritimati'));
      await tap(tester, find.text('Morgen'));
      final now = daysBefore(before, -1);
      expect(await rows(tester), [(now, daysBefore(now, -1))]);
      expect(find.text('Wieder dran am ${shortDay(daysBefore(now, -1))}'), findsOneWidget);
      await close(tester);
    });

    testWidgets('Schreibfehler: nichts verschoben, ein Satz, danach geht es', (tester) async {
      phone(tester);
      final id = (await tester.runAsync(task))!;
      await edit(tester, id);
      await tester.enterText(title, 'Keller ausmisten');
      await blockWrites(tester, 'INSERT');
      await shiftTo(tester, 'Morgen');
      expect(find.text(notSaved), findsOneWidget);
      expect(find.textContaining('Wieder dran'), findsNothing);
      expect(find.text('Keller ausmisten'), findsOneWidget);
      expect(await rows(tester), isEmpty);
      await unblock(tester);
      await shiftTo(tester, 'Morgen');
      expect(await rows(tester), [(today, later(1))]);

      await blockWrites(tester, 'UPDATE');
      await tap(tester, backButton);
      expect(find.text(notSaved), findsOneWidget);
      expect(find.text('Wieder dran am ${shortDay(later(1))}'), findsOneWidget);
      await unblock(tester);
      await close(tester);
    });

    testWidgets('zwei schnelle Tipps auf „Morgen“ lassen den Editor offen', (tester) async {
      phone(tester);
      await edit(tester, await tester.runAsync(task));
      await tap(tester, shiftButton);
      final finger = tester.getCenter(find.text('Morgen'));
      await tester.tapAt(finger);
      await tester.tapAt(finger);
      await settled(tester, db);
      expect(find.byType(EditorScreen), findsOneWidget);
      expect(await rows(tester), [(today, later(1))]);
      await close(tester);
    });

    testWidgets('„Rückgängig“ steht nie länger da, als es wirkt', (tester) async {
      phone(tester);
      await edit(tester, await tester.runAsync(task));
      await shiftTo(tester, 'Morgen');
      await shiftTo(tester, 'Übermorgen');
      expect(find.text('Auf morgen verschoben.'), findsNothing);
      expect(find.text('Rückgängig'), findsOneWidget);
      await blockWrites(tester, 'UPDATE');
      await shiftTo(tester, 'Weglegen');
      expect(find.text(notSaved), findsOneWidget);
      expect(find.text('Rückgängig'), findsNothing);
      await unblock(tester);
      await tap(tester, backButton);
      expect(find.text('Zurückgeholt.'), findsOneWidget);
      expect(find.text('Rückgängig'), findsOneWidget);
      await tap(tester, find.text('Speichern'));
      expect(find.text('drunter'), findsOneWidget);
      expect(find.text('Rückgängig'), findsNothing);
      await close(tester);
    });

    testWidgets('andere Wiederholung: der Editor sagt vorher, dass sie dann nicht mehr verschoben ist', (tester) async {
      phone(tester);
      const note = 'Speicherst du das so, ist sie nicht mehr verschoben.';
      final id = (await tester.runAsync(task))!;
      await edit(tester, id);
      await shiftTo(tester, 'Morgen');
      expect(find.text(note), findsNothing);
      await tap(tester, find.text('Täglich'));
      expect(find.text(note), findsOneWidget);
      await tap(tester, find.text('Einmal'));
      expect(find.text(note), findsNothing);
      await tap(tester, find.text('Täglich'));
      await tap(tester, find.text('Speichern'));
      expect(find.text('drunter'), findsOneWidget);
      expect(await rows(tester), [(today, today)]);
      expect((await tester.runAsync(() => loadToday(db, today)))!.openIds, [id]);
      await close(tester);
    });
  });

  group('Aufgaben', () {
    Widget all() => AllTasksScreen(key: UniqueKey(), db: db, live: ValueNotifier(null), selected: true);
    Finder back(String title) => find.bySemanticsLabel('$title zurückholen');

    testWidgets('Weggelegtes steht in einem eigenen Abschnitt am Ende', (tester) async {
      phone(tester);
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(homeworkOn: Value(true)));
        await db.shiftTask(await task(title: 'Altglas'), null);
        await db.shiftTask(await task(title: 'Atemübung', homework: true), null);
        await task(title: 'Lüften', kind: RepeatKind.daily);
        await task(title: 'Gefühle notieren', homework: true);
        await db.shiftTask(await task(title: 'Steuer'), later(3));
      });
      await tester.pumpWidget(app(all()));
      await settled(tester, db);
      double top(String text) => tester.getTopLeft(find.text(text)).dy;
      final heads = [
        top('Lüften'),
        top(homeworkHeading),
        top('Gefühle notieren'),
        top('Weggelegt'),
        top('Altglas'),
        top('Atemübung'),
      ];
      expect(heads, orderedEquals([...heads]..sort()));
      expect(top('Steuer'), lessThan(top(homeworkHeading)));
      expect(find.text('Haushalt · einmalig · weggelegt'), findsNWidgets(2));
      expect(find.text('Haushalt · einmalig · in 3 Tagen'), findsOneWidget);
      expect(find.widgetWithText(TextButton, 'Zurückholen'), findsNWidgets(2));
      await close(tester);
    });

    testWidgets('zurückholen mit Rückgängig, ohne Weggelegtes fehlt der Abschnitt', (tester) async {
      phone(tester);
      final semantics = tester.ensureSemantics();
      await tester.runAsync(() async => db.shiftTask(await task(title: 'Altglas'), null));
      await tester.pumpWidget(app(all()));
      await settled(tester, db);
      await tap(tester, back('Altglas'));
      expect(find.text('Zurückgeholt: Altglas'), findsOneWidget);
      expect(find.text('Weggelegt'), findsNothing);
      expect(find.text('Haushalt · einmalig'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      expect(find.text('Weggelegt'), findsOneWidget);
      expect(await rows(tester), [(today, null)]);
      semantics.dispose();
      await close(tester);
    });

    testWidgets('ein Doppeltipp holt nicht auch die nächste zurück', (tester) async {
      phone(tester);
      await tester.runAsync(() async {
        for (final t in ['Altglas', 'Steuer', 'Keller']) {
          await db.shiftTask(await task(title: t), null);
        }
      });
      await tester.pumpWidget(app(all()));
      await settled(tester, db);
      final button = find.widgetWithText(TextButton, 'Zurückholen');
      final finger = tester.getCenter(button.first);
      await tester.tapAt(finger);
      await settled(tester, db);
      await tester.tapAt(tester.getCenter(button.first));
      await tester.tapAt(tester.getCenter(find.widgetWithText(TrackRow, 'Steuer')));
      await settled(tester, db);
      expect(find.byType(EditorScreen), findsNothing);
      expect((await rows(tester)).where((r) => r.$2 == null), hasLength(2));
      await close(tester);
    });

    testWidgets('Schreibfehler beim Zurückholen: sie bleibt weggelegt, danach geht es', (tester) async {
      phone(tester);
      await tester.runAsync(() async => db.shiftTask(await task(), null));
      await tester.pumpWidget(app(all()));
      await settled(tester, db);
      final button = find.widgetWithText(TextButton, 'Zurückholen');
      await blockWrites(tester, 'UPDATE');
      await tap(tester, button);
      expect(find.text(notSaved), findsOneWidget);
      expect(find.text('Weggelegt'), findsOneWidget);
      await unblock(tester);
      await tap(tester, button);
      expect(find.text('Weggelegt'), findsNothing);
      await close(tester);
    });
  });

  group('Heute', () {
    Future<void> show(WidgetTester tester) async {
      phone(tester);
      final notifier = FakeNotifier();
      await tester.pumpWidget(
        app(
          Shell(
            db: db,
            notifier: notifier,
            calendars: FakeCalendars(),
            unlocker: FakeUnlocker(),
            replanner: Replanner(
              db,
              notifier,
              FakeCalendars(),
              waker: FakeWaker(),
              vision: FakeVision(),
              dir: Directory.systemTemp,
            ),
            now: () => berlin(today, 12),
            boegen: () async => const [],
          ),
        ),
      );
      await until(tester, () => seen(find.byType(SectionBar)));
      await settled(tester, db);
    }

    testWidgets('einzige Aufgabe verschoben: freier Tag, die Folge bleibt, Rückgängig auf „Heute“', (tester) async {
      await tester.runAsync(() async {
        final yesterday = daysBefore(today, 1);
        await db.setGoal(1, yesterday);
        final id = await task(title: 'Lüften', start: yesterday);
        await db.complete(id, yesterday, 'Europe/Berlin');
        await task();
      });
      await show(tester);
      final streak = (await tester.runAsync(() => loadToday(db, today)))!.standing!.streak;
      await tap(tester, find.widgetWithText(TrackRow, 'Keller aufräumen'));
      await shiftTo(tester, 'Morgen');
      await tap(tester, find.byType(BackButton));
      await until(tester, () => seen(find.text('Heute steht nichts an.')));
      final free = (await tester.runAsync(() => loadToday(db, today)))!.standing!;
      expect((free.today, free.streak), (DayStatus.free, streak));
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.widgetWithText(TrackRow, 'Keller aufräumen')));
      await close(tester);
    });

    testWidgets('verschoben und gespeichert: ein Satz ohne „Rückgängig“', (tester) async {
      await tester.runAsync(() async {
        await task();
        await task(title: 'Lüften', kind: RepeatKind.daily);
      });
      await show(tester);
      await tap(tester, find.widgetWithText(TrackRow, 'Keller aufräumen'));
      await shiftTo(tester, 'Morgen');
      await tap(tester, find.text('Speichern'));
      expect(find.byType(EditorScreen), findsNothing);
      await until(tester, () => seen(find.text('Gespeichert. Heute steht sie nicht an.')));
      expect(find.text('Rückgängig'), findsNothing);
      await close(tester);
    });
  });

  for (final (kind, look, scale, size) in [
    ('hell', Brightness.light, null, const Size(412, 892)),
    ('dunkel', Brightness.dark, null, const Size(412, 892)),
    ('200', Brightness.light, 2.0, const Size(360, 780)),
  ]) {
    testWidgets('kein Überlauf und 48er Tippflächen, $kind', (tester) async {
      phone(tester, scale: scale ?? 1, size: size);
      final semantics = tester.ensureSemantics();
      Future<void> check(String name) async {
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        await takePicture(tester, 'verschieben_${name}_$kind');
      }

      final id = (await tester.runAsync(() => task(title: long)))!;
      await edit(tester, id, look: look, grown: scale);
      await check('faellig');
      await tap(tester, shiftButton);
      await check('sheet');
      await tap(tester, find.text('Anderer Tag'));
      expect(tester.takeException(), isNull);
      await takePicture(tester, 'verschieben_kalender_$kind');
      await tap(tester, find.text('Abbrechen'));
      await tap(tester, find.text('Übermorgen'));
      await check('snackbar');
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await check('verschoben');
      final list = find.descendant(of: find.byType(EditorScreen), matching: find.byType(Scrollable)).first;
      await tester.scrollUntilVisible(find.text('Täglich'), 200, scrollable: list);
      await tap(tester, find.text('Täglich'));
      await tester.scrollUntilVisible(find.textContaining('nicht mehr verschoben'), 100, scrollable: list);
      await tester.ensureVisible(find.textContaining('nicht mehr verschoben'));
      await tester.pumpAndSettle();
      await check('hinweis');

      await tester.runAsync(() async {
        await db.shiftTask(id, null);
        await db.shiftTask(await task(title: 'Altglas'), null);
        await task(title: 'Lüften', kind: RepeatKind.daily);
      });
      await tester.pumpWidget(
        app(
          AllTasksScreen(db: db, live: ValueNotifier(null), selected: true),
          look: look,
          grown: scale,
        ),
      );
      await settled(tester, db);
      if (scale != null) {
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -500));
        await tester.pumpAndSettle();
      }
      expect(tester.takeException(), isNull);
      await takePicture(tester, 'verschieben_aufgaben_$kind');
      semantics.dispose();
      await close(tester);
    });
  }
}
