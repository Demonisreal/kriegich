import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/history/check_fields.dart' show ConsumptionRow, nothingYet;
import 'package:schritt/features/history/evening_check.dart';
import 'package:schritt/features/history/labels.dart' show effectsAdded;
import 'package:schritt/features/history/sleep_diary.dart' show nightQuestion;
import 'package:schritt/features/today/today.dart' show dayAndMonth, daysBefore;
import 'package:schritt/src/rust/api/therapy.dart' show Complaint, SleepTimes, Substance;
import 'package:schritt/src/rust/api/watch.dart' show WatchNight;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';

void main() {
  late AppDb db;
  late String day;
  var undone = 0;

  setUpAll(() async {
    tzdata.initializeTimeZones();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });

  setUp(() async {
    db = await bareDb();
    day = await db.today();
    undone = 0;
    // der Cache hält die Diagnosen-Future aus dem vorigen Test
    rootBundle.clear();
  });
  tearDown(() => db.close());

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showEveningCheck(context, db, day, onUndo: () => undone++),
              child: const Text('Öffnen'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Öffnen'));
    await settle(tester);
  }

  Future<void> done(WidgetTester tester) async {
    await tester.ensureVisible(find.text('Fertig'));
    await tester.tap(find.text('Fertig'));
    await settle(tester);
  }

  Future<(List<Mood>, List<SleepRow>)> everything(WidgetTester tester) async =>
      (await tester.runAsync(() async => (await db.select(db.moods).get(), await db.select(db.sleep).get())))!;

  testWidgets('abgeschaltete Felder fehlen', (tester) async {
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(sleepOn: Value(false))));
    await open(tester);
    expect(find.text('Stimmung'), findsOneWidget);
    expect(find.text('Antrieb'), findsOneWidget);
    expect(find.text('Ein Wort dazu'), findsOneWidget);
    expect(find.text('Schlaf letzte Nacht'), findsNothing);

    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(moodOn: Value(false), sleepOn: Value(true))));
    await tester.tapAt(const Offset(10, 10));
    await settle(tester);
    await tester.tap(find.text('Öffnen'));
    await settle(tester);
    expect(find.text('Stimmung'), findsNothing);
    expect(find.text('Antrieb'), findsNothing);
    expect(find.text('Schlaf letzte Nacht'), findsOneWidget);
  });

  testWidgets('„Fertig“ ohne Änderung schreibt nichts', (tester) async {
    await open(tester);
    await done(tester);
    expect(find.text('Alles ist freiwillig.'), findsNothing);
    expect(find.text('Eingetragen.'), findsNothing);
    final (moods, sleep) = await everything(tester);
    expect(moods, isEmpty);
    expect(sleep, isEmpty);
  });

  testWidgets('Zurück fragt nur nach, wenn etwas ausgefüllt ist', (tester) async {
    await open(tester);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text('Fertig'), findsNothing);

    await open(tester);
    await tester.tap(find.text('schwer'));
    await tester.pump();
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text('Änderungen verwerfen?'), findsOneWidget);
    await tester.tap(find.text('Weiter bearbeiten'));
    await settle(tester);
    await done(tester);
    expect((await everything(tester)).$1.single.mood, 2);
  });

  testWidgets('Rückgängig nach dem ersten Eintrag des Tages lässt nichts stehen', (tester) async {
    await open(tester);
    await tester.tap(find.text('schwer'));
    await tester.pump();
    await done(tester);
    expect(find.text('Eingetragen.'), findsOneWidget);
    expect((await tester.runAsync(() => db.checkDone(day)))!, isTrue);

    await tester.tap(find.text('Rückgängig'));
    await settle(tester);
    expect((await tester.runAsync(() => db.checkDone(day)))!, isFalse);
    expect(undone, 1);
  });

  testWidgets('Rückgängig nach einer Änderung stellt den alten Stand her', (tester) async {
    await tester.runAsync(() => db.saveDayLog(day, const DayLogDraft(mood: 2, drive: 1, word: 'müde', sleepMin: 420)));
    await open(tester);
    await tester.tap(find.text('gut').first);
    await tester.tap(find.text('Leeren'));
    await tester.pump();
    await done(tester);
    final (changed, cleared) = (await tester.runAsync(() => db.dayLog(day)))!;
    expect((changed!.mood, cleared), (4, null));

    await tester.tap(find.text('Rückgängig'));
    await settle(tester);
    final (mood, slept) = (await tester.runAsync(() => db.dayLog(day)))!;
    expect((mood!.mood, mood.drive, mood.word, slept!.minutes), (2, 1, 'müde', 420));
    final (moods, sleep) = await everything(tester);
    expect(moods, hasLength(1));
    expect(sleep, hasLength(1));
  });

  testWidgets('ein entfernter Wert setzt deletedAt', (tester) async {
    await tester.runAsync(() => db.saveDayLog(day, const DayLogDraft(mood: 3)));
    await open(tester);
    expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'geht so')).selected, isTrue);
    await tester.tap(find.text('geht so'));
    await tester.pump();
    await done(tester);

    final (moods, _) = await everything(tester);
    expect(moods.single.deletedAt, isNotNull);
    expect((await tester.runAsync(() => db.checkDone(day)))!, isFalse);
  });

  testWidgets('zweites Öffnen zeigt die Werte, Wort und Schlaf eingeschlossen', (tester) async {
    await open(tester);
    await tester.tap(find.text('gut').first);
    await tester.tap(find.text('etwas'));
    await tester.tap(find.text('Ein Wort dazu'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), '  Sonne ');
    await tester.ensureVisible(find.byTooltip('Eine halbe Stunde mehr'));
    await tester.tap(find.byTooltip('Eine halbe Stunde mehr'));
    await tester.pump();
    await done(tester);
    final (mood, slept) = (await tester.runAsync(() => db.dayLog(day)))!;
    expect((mood!.mood, mood.drive, mood.word, slept!.minutes), (4, 3, 'Sonne', 420));

    await tester.tap(find.text('Öffnen'));
    await settle(tester);
    bool picked(String w) => tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, w).first).selected;
    expect(picked('gut'), isTrue);
    expect(picked('etwas'), isTrue);
    expect(find.text('Sonne'), findsOneWidget);
    expect(find.text('7 h'), findsOneWidget);
  });

  testWidgets('Schlaf startet bei „–“, der erste Tipp setzt 7 h, „Leeren“ setzt zurück', (tester) async {
    final semantics = tester.ensureSemantics();
    await open(tester);
    final stepper = find.semantics.byLabel('Schlaf');
    expect(find.text('–'), findsOneWidget);
    expect(find.bySemanticsLabel('Schlaf, noch nicht eingetragen'), findsOneWidget);
    expect(tester.widget<TextButton>(find.widgetWithText(TextButton, 'Leeren')).onPressed, isNull);

    await tester.tap(find.byTooltip('Eine halbe Stunde weniger'));
    await tester.pump();
    expect(find.text('7 h'), findsOneWidget);
    await tester.tap(find.byTooltip('Eine halbe Stunde mehr'));
    await tester.pump();
    expect(find.text('7 h 30'), findsOneWidget);
    expect(stepper.evaluate().first, isSemantics(label: 'Schlaf', value: '7 h 30'));

    await tester.tap(find.text('Leeren'));
    await tester.pump();
    expect(find.text('–'), findsOneWidget);
    await done(tester);
    final (_, sleep) = await everything(tester);
    expect(sleep, isEmpty);
    semantics.dispose();
  });

  testWidgets('425 min bleiben stehen, bis der Stepper sich bewegt', (tester) async {
    await tester.runAsync(() => db.saveDayLog(day, const DayLogDraft(sleepMin: 425)));
    final (_, before) = await everything(tester);
    await open(tester);
    await done(tester);
    final (_, untouched) = await everything(tester);
    expect(untouched.single.updatedAt, before.single.updatedAt);

    await tester.tap(find.text('Öffnen'));
    await settle(tester);
    await tester.tap(find.text('gut').first);
    await done(tester);
    expect((await tester.runAsync(() => db.dayLog(day)))!.$2!.minutes, 425);

    await tester.tap(find.text('Öffnen'));
    await settle(tester);
    await tester.tap(find.byTooltip('Eine halbe Stunde mehr'));
    await tester.pump();
    await done(tester);
    expect((await tester.runAsync(() => db.dayLog(day)))!.$2!.minutes, 450);
  });

  testWidgets('abgeschalteter Schlaf behält seinen Wert, wenn nur die Stimmung neu kommt', (tester) async {
    await tester.runAsync(() async {
      await db.saveDayLog(day, const DayLogDraft(sleepMin: 450));
      await db.savePrefs(const SettingsCompanion(sleepOn: Value(false)));
    });
    await open(tester);
    await tester.tap(find.text('sehr gut'));
    await done(tester);
    final (mood, slept) = (await tester.runAsync(() => db.dayLog(day)))!;
    expect((mood!.mood, slept!.minutes), (5, 450));
  });

  testWidgets('Nebenwirkung beim Nachtragen von gestern bekommt gestern, Rückgängig nimmt sie zurück', (tester) async {
    final med = (await tester.runAsync(() async {
      final today = day;
      day = daysBefore(today, 1);
      await db.setMedsOn(true, day);
      return db.saveMed(
        MedsCompanion(name: const Value('Metoprolol'), perIntake: const Value(1), startDay: Value(day)),
        [8 * 60],
      );
    }))!;
    await open(tester);
    await tester.ensureVisible(find.text('Nebenwirkung'));
    await tester.tap(find.text('Nebenwirkung'));
    for (var i = 0; i < 40 && find.text('Was merkst du?').evaluate().isEmpty; i++) {
      await settle(tester);
    }
    await tester.enterText(find.byType(TextField).last, 'Schwindel');
    await tester.pump();
    await tester.ensureVisible(find.text('leicht'));
    await tester.tap(find.text('leicht'));
    await tester.pump();
    await tester.ensureVisible(find.widgetWithText(FilledButton, 'Speichern'));
    await tester.tap(find.widgetWithText(FilledButton, 'Speichern'));
    await settle(tester);

    expect((await tester.runAsync(() => db.sideEffectsOf(med)))!.single.day, day);
    expect(find.text(effectsAdded(1)), findsOneWidget);
    await tester.ensureVisible(find.bySemanticsLabel('Letzte Nebenwirkung zurücknehmen'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Letzte Nebenwirkung zurücknehmen'));
    await settle(tester);
    expect(find.text(effectsAdded(1)), findsNothing);
    expect((await tester.runAsync(() => db.sideEffectsOf(med)))!, isEmpty);
  });

  testWidgets('mehrere Nebenwirkungen auf einmal, ein „Rückgängig“ für alle, auch nur mit abgesetztem Mittel', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1110, 6000);
    addTearDown(tester.view.reset);
    final med = (await tester.runAsync(() async {
      await db.setMedsOn(true, day);
      final id = await db.saveMed(
        MedsCompanion(name: const Value('Metoprolol'), perIntake: const Value(1), startDay: Value(daysBefore(day, 20))),
        [8 * 60],
      );
      await db.stopMed(id);
      return id;
    }))!;
    await open(tester);
    await tester.tap(find.text('Nebenwirkung'));
    for (var i = 0; i < 40 && find.text('Was merkst du?').evaluate().isEmpty; i++) {
      await settle(tester);
    }
    expect(find.text('Metoprolol, abgesetzt am ${dayAndMonth(day)}'), findsOneWidget);
    for (final (what, strength) in [('Übelkeit', 'leicht'), ('Müdigkeit', 'stark')]) {
      await tester.tap(find.text(what));
      await tester.pump();
      await tester.tap(find.bySemanticsLabel('$what: $strength'));
      await tester.pump();
    }
    await tester.tap(find.widgetWithText(FilledButton, 'Speichern'));
    await settle(tester);
    final saved = (await tester.runAsync(() => db.sideEffectsOf(med)))!;
    expect({for (final e in saved) e.what: e.strength}, {'Übelkeit': 1, 'Müdigkeit': 3});
    expect(find.text(effectsAdded(2)), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Letzte 2 Nebenwirkungen zurücknehmen'));
    await settle(tester);
    expect((await tester.runAsync(() => db.sideEffectsOf(med)))!, isEmpty);
  });

  testWidgets('bei 200 % Schrift auf Handybreite kein Überlauf, auch mit Wort und Schlaf', (tester) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.runAsync(
      () => db.saveDayLog(day, DayLogDraft(mood: 1, drive: 5, word: 'x' * 40, sleepMin: 14 * 60 - 30)),
    );
    await open(tester);
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('Leeren'));
    await tester.pumpAndSettle();
    expect(tester.getSize(find.widgetWithText(TextButton, 'Leeren')).height, greaterThanOrEqualTo(48));
    expect(tester.takeException(), isNull);
  });

  Future<T> run<T>(WidgetTester tester, Future<T> Function() ask) async => (await tester.runAsync(ask)) as T;

  Future<void> fieldsOn(WidgetTester tester) => run(
    tester,
    () =>
        db.savePrefs(const SettingsCompanion(consumptionOn: Value(true), symptomsOn: Value(true), bodyOn: Value(true))),
  );

  Future<void> diagnosed(WidgetTester tester, String key) => run(
    tester,
    () => db.saveDiagnose(DiagnosesCompanion(key: Value(key), label: Value(key), suspected: const Value(false))),
  );

  // 23:15 bis 07:00 mit 30 min bis zum Einschlafen und 20 min wach
  Future<void> diaryNight(WidgetTester tester) => run(tester, () {
    final up = DateTime.parse(day).add(const Duration(hours: 7));
    return db.saveSleepDiary(
      day,
      SleepTimes(
        bedAtMs: up.subtract(const Duration(hours: 7, minutes: 45)).millisecondsSinceEpoch,
        upAtMs: up.millisecondsSinceEpoch,
        minutes: 415,
      ),
      latencyMin: 30,
      wakings: 2,
      awakeMin: 20,
      rested: 3,
    );
  });

  Future<void> tapSeen(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testWidgets('alle Bereiche bei 200 %: „Fertig“ steht ohne Scrollen da, zwei Tipps reichen', (tester) async {
    tester.view.physicalSize = const Size(411 * 3, 914 * 3);
    tester.view.devicePixelRatio = 3;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await fieldsOn(tester);
    await diagnosed(tester, 'bipolar');
    await open(tester);

    final foot = tester.getRect(find.widgetWithText(FilledButton, 'Fertig'));
    expect(foot.bottom, lessThanOrEqualTo(914));
    expect(foot.height, greaterThanOrEqualTo(48));
    await tester.tap(find.text('schwer'));
    await tester.pump();
    // die Testschrift ist viel breiter als die echte, nur damit liefe die Snackbar über
    tester.platformDispatcher.clearTextScaleFactorTestValue();
    await tester.tap(find.text('Fertig'));
    await settle(tester);

    final (moods, sleep) = await everything(tester);
    expect((moods.single.mood, moods.single.elevated), (2, null));
    expect(sleep, isEmpty);
    expect(await run(tester, () => db.select(db.consumption).get()), isEmpty);
    expect(await run(tester, () => db.select(db.symptoms).get()), isEmpty);
    expect(await run(tester, () => db.select(db.appetite).get()), isEmpty);
  });

  testWidgets('aufgeklappte Felder laufen bei 200 % nicht über, „Fertig“ bleibt stehen', (tester) async {
    tester.view.physicalSize = const Size(411 * 3, 914 * 3);
    tester.view.devicePixelRatio = 3;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await fieldsOn(tester);
    await open(tester);
    for (final title in ['Appetit', 'Konsum', 'Beschwerden']) {
      await tapSeen(tester, find.text(title));
    }
    expect(tester.takeException(), isNull);
    expect(tester.getRect(find.widgetWithText(FilledButton, 'Fertig')).bottom, lessThanOrEqualTo(914));
    for (final tip in ['Eine Tasse mehr', 'Ein Glas weniger']) {
      expect(tester.getSize(find.byTooltip(tip)).shortestSide, greaterThanOrEqualTo(48));
    }
  });

  testWidgets('Konsum: zweimal „+“ gibt 2 Tassen, „–“ gleich „kein Alkohol“; am Tag danach „wie gestern“', (
    tester,
  ) async {
    await fieldsOn(tester);
    await open(tester);
    await tapSeen(tester, find.text('Konsum'));
    await tapSeen(tester, find.byTooltip('Eine Tasse mehr'));
    await tapSeen(tester, find.byTooltip('Eine Tasse mehr'));
    await tapSeen(tester, find.byTooltip('Ein Glas weniger'));
    expect(find.text('2\u00a0Tassen, kein Alkohol'), findsOneWidget);
    await done(tester);
    Future<Map<Substance, int>> drunk(String on) =>
        run(tester, () async => {for (final c in await db.consumptionBetween(on, on)) c.kind: c.amount});
    expect(await drunk(day), {Substance.caffeine: 2, Substance.alcohol: 0});

    // denselben Eintrag einen Tag zurück, dann ist heute wieder leer
    await run(tester, () => db.update(db.consumption).write(ConsumptionCompanion(day: Value(daysBefore(day, 1)))));
    await tester.tap(find.text('Öffnen'));
    await settle(tester);
    await tester.ensureVisible(find.text('Konsum'));
    expect(find.descendant(of: find.byType(ConsumptionRow), matching: find.text(nothingYet)), findsOneWidget);
    final again = find.widgetWithText(ActionChip, 'Wie gestern: 2\u00a0Tassen, kein Alkohol');
    await tapSeen(tester, again);
    expect(again, findsNothing);
    expect(find.text('2\u00a0Tassen, kein Alkohol'), findsOneWidget);
    await done(tester);
    expect(await drunk(day), {Substance.caffeine: 2, Substance.alcohol: 0});
  });

  testWidgets('„Weiteres“ steht nur über eingeklappten Zeilen', (tester) async {
    await open(tester);
    expect(find.text('Weiteres'), findsNothing);
    await done(tester);
    await fieldsOn(tester);
    await tester.tap(find.text('Öffnen'));
    await settle(tester);
    expect(find.text('Weiteres'), findsOneWidget);
    final y = [
      for (final t in ['Schlaf letzte Nacht', 'Weiteres', 'Appetit', 'Konsum']) tester.getTopLeft(find.text(t)).dy,
    ];
    expect(y, orderedEquals([...y]..sort()));
    await done(tester);
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(moodOn: Value(false), sleepOn: Value(false))));
    await tester.tap(find.text('Öffnen'));
    await settle(tester);
    expect(find.text('Appetit'), findsOneWidget);
    expect(find.text('Weiteres'), findsNothing);
  });

  testWidgets('Rückgängig stellt Konsum, Beschwerden und Appetit zurück, das Gewicht bleibt', (tester) async {
    await fieldsOn(tester);
    await run(
      tester,
      () => db.saveDayLog(day, const DayLogDraft(mood: 3, consumption: {Substance.caffeine: 1}, appetite: 3)),
    );
    await run(tester, () => db.saveWeight(day, 81400));
    await open(tester);
    await tapSeen(tester, find.text('Appetit'));
    await tapSeen(tester, find.bySemanticsLabel('Appetit, viel'));
    await tapSeen(tester, find.text('Konsum'));
    await tapSeen(tester, find.byTooltip('Eine Tasse mehr'));
    await tapSeen(tester, find.text('Beschwerden'));
    await tapSeen(tester, find.bySemanticsLabel('Kopf, mittel'));
    expect(find.text('Kopf mittel'), findsOneWidget);
    await done(tester);
    final (draft: changed, mood: _, slept: _, guessed: _) = await run(tester, () => db.dayLogBefore(day));
    expect(
      changed,
      const DayLogDraft(mood: 3, appetite: 5, consumption: {Substance.caffeine: 2}, symptoms: {Complaint.head: 2}),
    );

    await tester.tap(find.text('Rückgängig'));
    await settle(tester);
    final (draft: back, mood: _, slept: _, guessed: _) = await run(tester, () => db.dayLogBefore(day));
    expect(back, const DayLogDraft(mood: 3, consumption: {Substance.caffeine: 1}, appetite: 3));
    expect((await run(tester, () => db.select(db.symptoms).get())).single.deletedAt, isNotNull);
    expect((await run(tester, () => db.weightsBetween(day, day))).single.weightG, 81400);
  });

  test('Konsum löschen und neu eintragen bleibt eine Zeile, Nachher-Werte kommen mit Rückgängig zurück', () async {
    await db.saveDayLog(day, const DayLogDraft(consumption: {Substance.alcohol: 2}));
    final first = (await db.select(db.consumption).get()).single.id;
    await db.saveDayLog(day, const DayLogDraft());
    expect((await db.select(db.consumption).get()).single.deletedAt, isNotNull);
    await db.saveDayLog(day, const DayLogDraft(consumption: {Substance.alcohol: 1}));
    final row = (await db.select(db.consumption).get()).single;
    expect((row.id, row.amount, row.deletedAt), (first, 1, null));

    final activity = await db.addActivity('Lesen');
    await db
        .into(db.activityLog)
        .insert(
          ActivityLogCompanion.insert(
            id: 'a',
            activityId: activity,
            day: day,
            startedAt: DateTime.now(),
            after: const Value(2),
            updatedAt: DateTime.now(),
          ),
        );
    Future<int?> after() async => (await db.select(db.activityLog).get()).single.after;
    final before = await db.saveDayLog(day, const DayLogDraft(after: {'a': 4}));
    expect(await after(), 4);
    await db.restoreDayLog(day, before);
    expect(await after(), 2);
  });

  testWidgets('„Ungewöhnlich aufgedreht?“ nur mit Diagnose Bipolar, nichts vorgewählt', (tester) async {
    await diagnosed(tester, 'depression');
    await open(tester);
    expect(find.text(elevatedQuestion), findsNothing);
    await done(tester);

    await diagnosed(tester, 'bipolar');
    await tester.tap(find.text('Öffnen'));
    await settle(tester);
    expect(find.text(elevatedQuestion), findsOneWidget);
    for (final answer in ['ja', 'nein']) {
      expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, answer)).selected, isFalse);
    }
  });

  testWidgets('nur „aufgedreht“ getippt: gespeichert, aber der Tag gilt nicht als eingetragen', (tester) async {
    await diagnosed(tester, 'bipolar');
    await open(tester);
    await tapSeen(tester, find.bySemanticsLabel('$elevatedQuestion, ja'));
    await done(tester);
    final (moods, _) = await everything(tester);
    expect((moods.single.elevated, moods.single.mood, moods.single.deletedAt), (true, null, null));
    expect(await run(tester, () => db.checkDone(day)), isFalse);
  });

  testWidgets('Nacht im Tagebuch gelöscht: Rückgängig holt sie, „Fertig“ schreibt sie nicht neu', (tester) async {
    await diaryNight(tester);
    Future<SleepRow?> night() async => (await run(tester, () => db.dayLog(day))).$2;
    Future<void> delete() async {
      await tapSeen(tester, find.text('Ändern'));
      await settle(tester);
      await tapSeen(tester, find.text('Eintrag löschen'));
      await settle(tester);
    }

    await open(tester);
    await delete();
    expect(await night(), isNull);
    expect(find.text('6 h 55 · aus dem Schlaftagebuch'), findsNothing);
    await tapSeen(tester, find.bySemanticsLabel('Gelöschten Schlaf zurückholen'));
    await settle(tester);
    expect((await night())!.latencyMin, 30);
    expect(find.text('6 h 55 · aus dem Schlaftagebuch'), findsOneWidget);

    await delete();
    await tapSeen(tester, find.text('schwer'));
    await done(tester);
    expect(await night(), isNull);
    expect((await run(tester, () => db.dayLog(day))).$1!.mood, 2);
  });

  test('ohne Stimmung und Schlaf gilt der Tag im Verlauf mit den übrigen Feldern als eingetragen', () async {
    await db.savePrefs(const SettingsCompanion(consumptionOn: Value(true)));
    await db.saveDayLog(day, const DayLogDraft(consumption: {Substance.caffeine: 2}));
    expect(await db.dayEntered(day), isFalse);
    await db.savePrefs(const SettingsCompanion(moodOn: Value(false), sleepOn: Value(false)));
    expect(await db.dayEntered(day), isTrue);
    expect(await db.checkDone(day), isFalse);
    // abgeschaltet zählt ein alter Eintrag nicht
    await db.savePrefs(const SettingsCompanion(consumptionOn: Value(false), bodyOn: Value(true)));
    expect(await db.dayEntered(day), isFalse);
  });

  testWidgets('Schlaf aus dem Tagebuch: kein Stepper, „Ändern“ und „Fertig“ behalten die Korrektur', (tester) async {
    await diaryNight(tester);
    expect(await run(tester, () => db.checkDone(day)), isFalse);
    await open(tester);
    expect(find.text('6 h 55 · aus dem Schlaftagebuch'), findsOneWidget);
    expect(find.byTooltip('Eine halbe Stunde mehr'), findsNothing);

    await tapSeen(tester, find.text('Ändern'));
    await settle(tester);
    expect(find.text(nightQuestion), findsOneWidget);
    expect(find.text('23:15'), findsOneWidget);
    await tapSeen(tester, find.byTooltip('Fünf Minuten weniger bis zum Einschlafen'));
    await tapSeen(tester, find.text('Speichern'));
    await settle(tester);
    expect(find.text('7 h · aus dem Schlaftagebuch'), findsOneWidget);

    await tester.tap(find.text('gut').first);
    await done(tester);
    final (mood, slept) = await run(tester, () => db.dayLog(day));
    expect((mood!.mood, slept!.minutes, slept.latencyMin, slept.source), (4, 420, 25, SleepSource.diary));

    await tester.tap(find.text('Rückgängig'));
    await settle(tester);
    final (none, still) = await run(tester, () => db.dayLog(day));
    expect((none, still!.minutes), (null, 420));
  });

  testWidgets('steht nur der frühe Abend da, fragt der Abend-Check nach der Nacht und nimmt Mikas Zahl', (
    tester,
  ) async {
    int at(int hour) => berlin(daysBefore(day, 1), hour).millisecondsSinceEpoch;
    await tester.runAsync(
      () => db.saveWatchNights([WatchNight(day: day, bedAtMs: at(19), upAtMs: at(20), minutes: 60, awakeMin: 0)]),
    );
    await open(tester);
    expect(find.textContaining('von der Uhr'), findsNothing);
    await tester.ensureVisible(find.byTooltip('Eine halbe Stunde mehr'));
    await tester.tap(find.byTooltip('Eine halbe Stunde mehr'));
    await tester.pump();
    await done(tester);
    expect(find.text('Eingetragen.'), findsOneWidget);
    final (_, slept) = await run(tester, () => db.dayLog(day));
    expect((slept!.source, slept.minutes), (SleepSource.manual, 420));

    await tester.tap(find.text('Rückgängig'));
    await settle(tester);
    final (_, evening) = await run(tester, () => db.dayLog(day));
    expect((evening!.source, evening.minutes), (SleepSource.watch, 60));
  });
}
