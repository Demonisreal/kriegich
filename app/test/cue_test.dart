import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/calendar/calendar.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/household/rooms.dart';
import 'package:schritt/features/shell/section_bar.dart';
import 'package:schritt/features/shell/shell.dart';
import 'package:schritt/features/shell/suggestions.dart';
import 'package:schritt/features/tasks/all_tasks_screen.dart';
import 'package:schritt/features/tasks/editor_screen.dart';
import 'package:schritt/features/tasks/labels.dart';
import 'package:schritt/features/today/player.dart';
import 'package:schritt/features/today/track.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/notify/texts.dart';
import 'package:schritt/src/rust/api/remind.dart' show Ping;
import 'package:schritt/src/rust/api/tasks.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';

const breakfast = 'ich gefrühstückt habe';
// genau 60 Zeichen
const longCue = 'ich nach der Arbeit heimkomme und die Schuhe ausgezogen habe';
const longTitle = 'Unterlagen für die Krankenkasse heraussuchen, kopieren und mit dem Anschreiben zur Post bringen';

class _Listening extends FakeNotifier {
  final texts = <PingText>[];

  @override
  Future<void> schedule(Ping ping, PingText text, {required bool exact, String? payload}) async {
    texts.add(text);
    await super.schedule(ping, text, exact: exact, payload: payload);
  }
}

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

  Future<String> task({
    String title = 'Spülmaschine ausräumen',
    String cue = breakfast,
    RepeatKind kind = RepeatKind.daily,
    int everyN = 0,
    int? time,
    bool sync = false,
    bool homework = false,
    List<String> steps = const [],
  }) => db.saveTask(
    TasksCompanion(
      title: Value(title),
      cue: Value(cue),
      area: const Value(Area.haushalt),
      repeatKind: Value(kind),
      everyN: Value(everyN),
      timeMin: Value(time),
      calendarSync: Value(sync),
      homework: Value(homework),
      startDay: Value(today),
    ),
    [for (final s in steps) StepDraft(s)],
  );

  Future<String> cueOf(WidgetTester tester, String id) async => (await tester.runAsync(() => db.task(id)))!.cue;

  Future<void> until(WidgetTester tester, Finder f) async {
    for (var i = 0; i < 100 && f.evaluate().isEmpty; i++) {
      await settled(tester, db);
    }
    expect(f, findsOneWidget);
  }

  void phone(WidgetTester tester, {double scale = 1, Size size = const Size(412, 2600)}) {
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

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await settled(tester, db);
  }

  final title = find.byType(TextField).first;
  final cue = find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == 'Wenn …');
  String typed(WidgetTester tester) => tester.widget<TextField>(cue).controller!.text;

  group('cueText', () {
    for (final (raw, kept) in [
      (breakfast, breakfast),
      ('Wenn $breakfast', breakfast),
      ('wenn $breakfast', breakfast),
      ('WENN $breakfast', breakfast),
      ('  wEnN   $breakfast  ', breakfast),
      ('Wenn wenn Wenn $breakfast', breakfast),
      ('Wenn … $breakfast', breakfast),
      ('Wenn…$breakfast', breakfast),
      ('Wenn: $breakfast', breakfast),
      ('Wenn\u00a0$breakfast', breakfast),
      ('$breakfast, ', breakfast),
      ('$breakfast.', breakfast),
      ('Wenn $breakfast, dann', breakfast),
      ('$breakfast , Dann: ', breakfast),
      ('$breakfast,dann …', breakfast),
      ('$breakfast, dann, dann', breakfast),
      ('ich esse und dann', 'ich esse und dann'),
      ('ich fertig bin, danndann', 'ich fertig bin, danndann'),
      ('$breakfast!', breakfast),
      ('$breakfast?! ', breakfast),
      ('Wenn’s klingelt', 'es klingelt'),
      ("Wenn's klingelt", 'es klingelt'),
      ('WENNS  klingelt', 'es klingelt'),
      ('Wenn wenn’s klingelt', 'es klingelt'),
      ('Wennschon', 'Wennschon'),
      ('ich\ngefrühstückt \n  habe', breakfast),
      ('Wenn\n$breakfast', breakfast),
      ('Wenn $longCue', longCue),
      ('$longCue, dann', longCue),
      ('${'x' * 58}, y', 'x' * 58),
      ('${'x' * 59}👨‍👩‍👧y', '${'x' * 59}👨‍👩‍👧'),
      ('Wenn', ''),
      ('wenn …', ''),
      ('   ', ''),
      ('', ''),
      ('Wenngleich das Wort so anfängt', 'Wenngleich das Wort so anfängt'),
      ('es klingelt, wenn auch leise', 'es klingelt, wenn auch leise'),
    ]) {
      test('„$raw“ wird zu „$kept“', () => expect(cueText(raw), kept));
    }
  });

  group('metaLine', () {
    test('„Wenn“ steht vor der Wiederholung, ohne Text fehlt es, die Erinnerung steht nie da', () async {
      final day = today;
      String line(Task t, {bool cue = true}) => metaLine(
        t,
        dueInfo(
          rule: RepeatRule(kind: t.repeatKind, weekdays: 0, perWeek: 0, everyN: 0),
          start: day,
          day: day,
          done: const [],
          aways: const [],
        ),
        day,
        cue: cue,
      );
      final id = await task();
      await db.saveTask(TasksCompanion(id: Value(id), reminderLevel: const Value(Reminder.persistent)), const []);
      final cued = await db.task(id);
      expect(line(cued), 'Haushalt · Wenn $breakfast · täglich');
      expect(line(cued, cue: false), 'Haushalt · täglich');
      expect(line(await db.task(await task(cue: ''))), 'Haushalt · täglich');
    });
  });

  group('Editor', () {
    testWidgets('neu anlegen: Vorschlag antippen, Satz lesen, speichern', (tester) async {
      phone(tester);
      await edit(tester, null);
      expect(find.text('Wenn-dann'), findsOneWidget);
      expect(find.textContaining(', dann'), findsNothing);
      for (final idea in cueIdeas) {
        expect(find.widgetWithText(ChoiceChip, idea), findsOneWidget);
      }
      await tap(tester, find.widgetWithText(ChoiceChip, breakfast));
      expect(typed(tester), breakfast);
      expect(find.text('Wenn $breakfast, dann …'), findsOneWidget);
      await tester.enterText(title, ' Spülmaschine ausräumen ');
      await tester.pump();
      expect(find.text('Wenn $breakfast, dann: Spülmaschine ausräumen.'), findsOneWidget);
      await tap(tester, find.text('Speichern'));
      expect(find.text('drunter'), findsOneWidget);
      expect([for (final t in (await tester.runAsync(db.allTasks))!) t.cue], [breakfast]);
      await close(tester);
    });

    testWidgets('kein doppelter Punkt nach einem Satzzeichen im Titel', (tester) async {
      phone(tester);
      await edit(tester, await tester.runAsync(() => task(title: 'Raus an die Luft!')));
      expect(find.text('Wenn $breakfast, dann: Raus an die Luft!'), findsOneWidget);
      await close(tester);
    });

    testWidgets('selbst getipptes „wenn“ steht weder im Satz noch in der Datenbank doppelt', (tester) async {
      phone(tester);
      final id = (await tester.runAsync(() => task(cue: '')))!;
      await edit(tester, id);
      await tester.enterText(cue, 'WENN wenn der Bus kommt ');
      await tester.pump();
      expect(find.text('Wenn der Bus kommt, dann: Spülmaschine ausräumen.'), findsOneWidget);
      await tap(tester, find.text('Speichern'));
      expect(await cueOf(tester, id), 'der Bus kommt');
      await close(tester);
    });

    testWidgets('leeren: der Satz geht, gespeichert ist nichts mehr', (tester) async {
      phone(tester);
      final id = (await tester.runAsync(task))!;
      await edit(tester, id);
      expect(typed(tester), breakfast);
      await tester.enterText(cue, '');
      await tester.pump();
      expect(find.textContaining(', dann'), findsNothing);
      await tap(tester, find.text('Speichern'));
      expect(await cueOf(tester, id), '');
      await close(tester);
    });

    testWidgets('nach 60 Zeichen ist Schluss, ohne Zähler', (tester) async {
      phone(tester);
      final id = (await tester.runAsync(() => task(cue: '')))!;
      await edit(tester, id);
      await tester.enterText(cue, 'x' * 80);
      await tester.pump();
      expect(typed(tester), 'x' * 60);
      expect(find.text('60/60'), findsNothing);
      await tap(tester, find.text('Speichern'));
      expect(await cueOf(tester, id), 'x' * 60);
      await close(tester);
    });

    testWidgets('das getippte „Wenn “ zählt nicht zu den 60 Zeichen', (tester) async {
      phone(tester);
      final id = (await tester.runAsync(() => task(cue: '')))!;
      await edit(tester, id);
      await tester.enterText(cue, 'Wenn $longCue und mehr');
      await tester.pump();
      expect(typed(tester), 'Wenn $longCue');
      expect(find.text('Wenn $longCue, dann: Spülmaschine ausräumen.'), findsOneWidget);
      // das „Wenn“ von hinten weglöschen darf den Rest nicht kürzen
      await tester.enterText(cue, 'Wenn$longCue');
      await tester.enterText(cue, 'Wen$longCue');
      await tester.enterText(cue, longCue);
      expect(typed(tester), longCue);
      await tester.enterText(cue, 'Wenn’s ${'x' * 80}');
      expect(typed(tester), 'Wenn’s ${'x' * 57}');
      await tap(tester, find.text('Speichern'));
      expect(await cueOf(tester, id), 'es ${'x' * 57}');
      await close(tester);
    });

    testWidgets('an der Grenze wird kein Emoji zerschnitten', (tester) async {
      phone(tester);
      final id = (await tester.runAsync(() => task(cue: '')))!;
      await edit(tester, id);
      await tester.enterText(cue, 'Wenn ${'x' * 59}👨‍👩‍👧👨‍👩‍👧');
      expect(typed(tester), 'Wenn ${'x' * 59}👨‍👩‍👧');
      await tap(tester, find.text('Speichern'));
      expect(await cueOf(tester, id), '${'x' * 59}👨‍👩‍👧');
      await close(tester);
    });

    testWidgets('ein Satz sagt, wozu die Karte da ist, auf 360 dp in höchstens zwei Zeilen', (tester) async {
      phone(tester, size: const Size(360, 2600));
      await edit(tester, null);
      final why = find.text('Häng die Aufgabe an etwas, das du sowieso machst.');
      expect(why, findsOneWidget);
      expect(tester.getTopLeft(why).dy, greaterThan(tester.getBottomLeft(find.text('Wenn-dann')).dy));
      expect(tester.getBottomLeft(why).dy, lessThan(tester.getTopLeft(find.text(cueIdeas.first)).dy));
      final type = tester.widget<Text>(why).style!;
      expect(tester.getSize(why).height, lessThanOrEqualTo(2 * type.fontSize! * type.height! + 1));
      await close(tester);
    });

    for (final (name, on, press) in [
      ('Speichern', 'UPDATE', 'Speichern'),
      ('Löschen', 'UPDATE', 'Aufgabe löschen'),
      ('neu Anlegen', 'INSERT', 'Speichern'),
    ]) {
      testWidgets('Schreibfehler beim $name: ein Satz, alles Getippte bleibt, danach geht es', (tester) async {
        phone(tester);
        final id = on == 'INSERT' ? null : await tester.runAsync(task);
        await edit(tester, id);
        await tester.enterText(title, 'Geschirr');
        await tester.enterText(cue, 'der Bus kommt');
        await tester.enterText(find.widgetWithText(TextField, 'Kleiner Schritt'), 'Oben');
        await tester.runAsync(
          () => db.customStatement("CREATE TRIGGER voll BEFORE $on ON tasks BEGIN SELECT RAISE(ABORT, 'voll'); END"),
        );
        await tap(tester, find.text(press));
        expect(tester.takeException(), isNull);
        expect(find.text(notSaved), findsOneWidget);
        expect(find.byType(EditorScreen), findsOneWidget);
        for (final kept in ['Geschirr', 'der Bus kommt', 'Oben']) {
          expect(find.widgetWithText(TextField, kept), findsOneWidget);
        }

        await tester.runAsync(() => db.customStatement('DROP TRIGGER voll'));
        await tap(tester, find.text(press));
        expect(find.text('drunter'), findsOneWidget);
        final left = (await tester.runAsync(db.liveTasks))!;
        expect([
          for (final t in left) (t.title, t.cue),
        ], press == 'Speichern' ? [('Geschirr', 'der Bus kommt')] : isEmpty);
        await close(tester);
      });
    }

    testWidgets('Zurück fragt nur, wenn sich das „Wenn“ wirklich geändert hat', (tester) async {
      phone(tester);
      final id = (await tester.runAsync(task))!;
      await edit(tester, id);
      await tester.enterText(cue, 'Wenn $breakfast ');
      await tester.pump();
      await tap(tester, find.byType(BackButton));
      expect(find.text('drunter'), findsOneWidget);

      await edit(tester, id);
      await tester.enterText(cue, 'der Bus kommt');
      await tester.pump();
      await tap(tester, find.byType(BackButton));
      expect(find.text('Änderungen verwerfen?'), findsOneWidget);
      await tap(tester, find.text('Verwerfen'));
      expect(await cueOf(tester, id), breakfast);
      await close(tester);
    });

    testWidgets('eine Vorlage bringt kein „Wenn“ mit und nimmt keins weg', (tester) async {
      phone(tester);
      await edit(tester, null);
      final template = find.widgetWithText(ActionChip, 'Wäsche waschen');
      await tap(tester, template);
      expect(tester.widget<TextField>(title).controller!.text, 'Wäsche waschen');
      expect(typed(tester), '');
      await tester.enterText(cue, 'der Bus kommt');
      await tap(tester, template);
      expect(typed(tester), 'der Bus kommt');
      await close(tester);
    });

    testWidgets('eine Haushaltssache hat das Feld nicht, beim Umzug in einen Raum fällt es weg', (tester) async {
      phone(tester);
      final id = (await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(householdOn: Value(true)));
        await db.addRoom('Bad');
        return task();
      }))!;
      await edit(tester, id);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Bad'));
      expect(find.text('Wenn-dann'), findsNothing);
      expect(cue, findsNothing);
      // verwählt: was dastand, ist noch da
      await tap(tester, find.text('Kein Raum'));
      expect(typed(tester), breakfast);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Bad'));
      await tap(tester, find.text('Speichern'));
      expect(await cueOf(tester, id), '');
      await edit(tester, id);
      expect(find.text('Wenn-dann'), findsNothing);
      await close(tester);
    });

    testWidgets('TalkBack hört „Wenn“ am Feld und den ganzen Satz', (tester) async {
      phone(tester);
      final semantics = tester.ensureSemantics();
      await edit(tester, await tester.runAsync(task));
      expect(find.bySemanticsLabel(RegExp('^Wenn\$')), findsOneWidget);
      expect(find.bySemanticsLabel('Wenn $breakfast, dann: Spülmaschine ausräumen.'), findsOneWidget);
      semantics.dispose();
      await close(tester);
    });
  });

  test('beim Einrichten in einen Raum geschoben: das „Wenn“ bleibt nicht unsichtbar liegen', () async {
    final id = await task(kind: RepeatKind.everyNDays, everyN: 7);
    await moveInto(db, await db.task(id), await db.addRoom('Bad'));
    expect((await db.task(id)).cue, '');
  });

  test('weder Benachrichtigung noch Kalender nennen das „Wenn“', () async {
    final calendars = FakeCalendars();
    final target = await ensureLocalCalendar(calendars);
    await db.setGoal(1, today);
    await db.savePrefs(
      SettingsCompanion(remindersOn: const Value(true), calendarOn: const Value(true), targetCalendarId: Value(target)),
    );
    final id = await task(time: 720, sync: true);
    await db.saveTask(TasksCompanion(id: Value(id), reminderLevel: const Value(Reminder.persistent)), const []);
    final notifier = _Listening();
    final replanner = Replanner(db, notifier, calendars, now: () => berlin(today, 9));
    await replanner.replan();
    replanner.dispose();
    await syncTasks(db, calendars);
    expect(notifier.texts, isNotEmpty);
    expect(notifier.texts.join(), isNot(contains(breakfast)));
    expect({for (final e in calendars.stored) e.title}, {'Spülmaschine ausräumen'});
  });

  Future<void> show(WidgetTester tester, {Brightness look = Brightness.light, double? grown}) async {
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
        look: look,
        grown: grown,
      ),
    );
    await until(tester, find.byType(SectionBar));
    await settled(tester, db);
  }

  Finder within(Finder at, String part) => find.descendant(of: at, matching: find.textContaining(part));

  testWidgets('„Heute“ und „Aufgaben“ zeigen es, der Mini-Player nicht', (tester) async {
    phone(tester, size: const Size(412, 1800));
    await tester.runAsync(task);
    await show(tester);
    final row = find.widgetWithText(TrackRow, 'Spülmaschine ausräumen');
    expect(within(row, 'Haushalt · Wenn $breakfast · täglich'), findsOneWidget);
    expect(within(find.byType(MiniPlayer), 'Haushalt · täglich'), findsOneWidget);
    expect(within(find.byType(MiniPlayer), 'Wenn'), findsNothing);

    await tap(tester, find.descendant(of: find.byType(SectionBar), matching: find.text('Aufgaben')));
    final listed = find.descendant(of: find.byType(AllTasksScreen), matching: row);
    await until(tester, within(listed, 'Haushalt · Wenn $breakfast · täglich'));
    await close(tester);
  });

  testWidgets('jeder Vorschlag steht auf 360 dp ganz da, samt Wiederholung', (tester) async {
    phone(tester, size: const Size(360, 1800));
    await tester.runAsync(() async {
      await db.savePrefs(const SettingsCompanion(remindersOn: Value(true)));
      for (final idea in cueIdeas) {
        final id = await task(title: idea, cue: idea);
        await db.saveTask(TasksCompanion(id: Value(id), reminderLevel: const Value(Reminder.persistent)), const []);
      }
    });
    await show(tester);
    for (final idea in cueIdeas) {
      final meta = within(find.widgetWithText(TrackRow, idea), 'Wenn $idea · täglich');
      expect(tester.renderObject<RenderParagraph>(meta).didExceedMaxLines, isFalse, reason: idea);
    }
    await close(tester);
  });

  testWidgets('auch das längste „Wenn“ steht auf 412 dp in beiden Listen ganz da', (tester) async {
    phone(tester, size: const Size(412, 1800));
    await tester.runAsync(() async {
      await db.savePrefs(const SettingsCompanion(remindersOn: Value(true)));
      final id = await task(cue: longCue);
      await db.saveTask(TasksCompanion(id: Value(id), reminderLevel: const Value(Reminder.persistent)), const []);
    });
    await show(tester);
    const meta = 'Haushalt · Wenn $longCue · täglich';
    expect(tester.renderObject<RenderParagraph>(find.text(meta)).didExceedMaxLines, isFalse);
    await tap(tester, find.descendant(of: find.byType(SectionBar), matching: find.text('Aufgaben')));
    final listed = find.descendant(of: find.byType(AllTasksScreen), matching: find.text(meta));
    await until(tester, listed);
    expect(tester.renderObject<RenderParagraph>(listed).didExceedMaxLines, isFalse);
    await close(tester);
  });

  testWidgets('die nächste Aufgabe mit Teilschritten zeigt weiter ihre Schritte', (tester) async {
    phone(tester, size: const Size(412, 1800));
    await tester.runAsync(() => task(steps: ['Oben', 'Unten']));
    await show(tester);
    final row = find.widgetWithText(TrackRow, 'Spülmaschine ausräumen');
    expect(within(row, 'Haushalt · 0 von 2 Schritten'), findsOneWidget);
    expect(within(row, 'Wenn'), findsNothing);
    await close(tester);
  });

  for (final (kind, look, scale, size) in [
    ('hell', Brightness.light, null, const Size(412, 892)),
    ('dunkel', Brightness.dark, null, const Size(412, 892)),
    ('200', Brightness.light, 2.0, const Size(360, 780)),
    ('200_dunkel', Brightness.dark, 2.0, const Size(360, 780)),
  ]) {
    testWidgets('kein Überlauf, 48er Tippflächen und Kontrast, $kind', (tester) async {
      phone(tester, scale: scale ?? 1, size: size);
      final semantics = tester.ensureSemantics();
      Future<void> check(String name) async {
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        await takePicture(tester, 'wenn_${name}_$kind');
      }

      final id = (await tester.runAsync(() => task(title: longTitle, cue: longCue)))!;
      await edit(tester, null, look: look, grown: scale);
      final list = find.descendant(of: find.byType(EditorScreen), matching: find.byType(Scrollable)).first;
      Future<void> bring(Finder f) async {
        await tester.scrollUntilVisible(f, 200, scrollable: list);
        await Scrollable.ensureVisible(tester.element(f), alignment: 0.05);
        await tester.pumpAndSettle();
      }

      await bring(find.text('Wenn-dann'));
      await check('leer');
      await edit(tester, id, look: look, grown: scale);
      await bring(find.text('Wenn-dann'));
      await check('lang');
      // bei normaler Schrift steht schon alles auf einem Bild
      if (scale != null) {
        await bring(cue);
        await check('satz');
      }

      await tester.runAsync(() => task(title: 'Lüften'));
      await show(tester, look: look, grown: scale);
      expect(tester.takeException(), isNull);
      await takePicture(tester, 'wenn_heute_$kind');
      await tester.pumpWidget(
        app(
          AllTasksScreen(db: db, live: ValueNotifier(null), selected: true),
          look: look,
          grown: scale,
        ),
      );
      await settled(tester, db);
      expect(tester.takeException(), isNull);
      await takePicture(tester, 'wenn_aufgaben_$kind');
      semantics.dispose();
      await close(tester);
    });
  }
}
