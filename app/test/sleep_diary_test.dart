import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/history/sleep_diary.dart';
import 'package:schritt/features/today/today.dart' show daysBefore;
import 'package:schritt/src/rust/api/watch.dart' show WatchNight;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';

void main() {
  late AppDb db;
  late String day;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });

  setUp(() async {
    db = AppDb(NativeDatabase.memory());
    day = await db.today();
  });
  tearDown(() => db.close());

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        locale: const Locale('de'),
        supportedLocales: const [Locale('de')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showSleepDiary(context, db, day, onUndo: () {}),
              child: const Text('Öffnen'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Öffnen'));
    await settle(tester);
  }

  Future<void> tapSeen(WidgetTester tester, Finder finder, {int times = 1}) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    for (var i = 0; i < times; i++) {
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }
  }

  Future<void> pick(WidgetTester tester, String name, String hour, String minute) async {
    await tapSeen(tester, find.bySemanticsLabel(RegExp('^$name.*(wählen|ändern)\$')));
    await tester.tap(find.byIcon(Icons.keyboard_outlined));
    await tester.pumpAndSettle();
    final fields = find.descendant(of: find.byType(TimePickerDialog), matching: find.byType(TextField));
    await tester.enterText(fields.first, hour);
    await tester.enterText(fields.last, minute);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
  }

  FilledButton saveButton(WidgetTester tester) =>
      tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Speichern'));

  testWidgets('23:15 bis 07:00, 30 min und 20 min wach: 415 Minuten aus dem Tagebuch', (tester) async {
    await open(tester);
    expect(saveButton(tester).onPressed, isNull);
    await pick(tester, 'Ins Bett', '23', '15');
    expect(saveButton(tester).onPressed, isNull);
    // der erste Tipp setzt 15 min, danach geht es in Fünfern
    await tapSeen(tester, find.byTooltip('Fünf Minuten mehr bis zum Einschlafen'), times: 4);
    await tapSeen(tester, find.byTooltip('Einmal mehr wach'), times: 2);
    await tapSeen(tester, find.byTooltip('Fünf Minuten mehr wach gelegen'), times: 3);
    await pick(tester, 'Aufgestanden', '07', '00');
    await tapSeen(tester, find.text('etwas'));
    await tester.tap(find.text('Speichern'));
    await settle(tester);

    expect(find.text('Eingetragen.'), findsOneWidget);
    final (_, slept) = (await tester.runAsync(() => db.dayLog(day)))!;
    expect((slept!.minutes, slept.source), (415, SleepSource.diary));
    expect((slept.latencyMin, slept.wakings, slept.awakeMin, slept.rested), (30, 2, 20, 3));
    expect(slept.bedAt!.isAtSameMomentAs(berlin(daysBefore(day, 1), 23, 15)), isTrue);
    expect(slept.upAt!.isAtSameMomentAs(berlin(day, 7)), isTrue);

    await tester.tap(find.text('Rückgängig'));
    await settle(tester);
    expect((await tester.runAsync(() => db.dayLog(day)))!.$2, isNull);
  });

  testWidgets('nur die zwei Uhrzeiten reichen; passen sie nicht, steht der Hinweis da', (tester) async {
    await open(tester);
    await pick(tester, 'Ins Bett', '08', '00');
    await pick(tester, 'Aufgestanden', '07', '00');
    await tester.tap(find.text('Speichern'));
    await settle(tester);
    expect(find.text(nightMismatch), findsOneWidget);
    expect((await tester.runAsync(() => db.select(db.sleep).get()))!, isEmpty);

    await pick(tester, 'Ins Bett', '01', '00');
    expect(find.text(nightMismatch), findsNothing);
    await tester.tap(find.text('Speichern'));
    await settle(tester);
    final (_, slept) = (await tester.runAsync(() => db.dayLog(day)))!;
    expect(
      (slept!.minutes, slept.latencyMin, slept.wakings, slept.awakeMin, slept.rested),
      (360, null, null, null, null),
    );
  });

  testWidgets('eigene Zeiten erst, wenn beide gewählt sind, auch unverändert', (tester) async {
    final up = berlin(day, 7).millisecondsSinceEpoch;
    await tester.runAsync(
      () =>
          db.saveWatchNights([WatchNight(day: day, bedAtMs: up - 480 * 60000, upAtMs: up, minutes: 450, awakeMin: 30)]),
    );
    Future<bool> own() async => (await tester.runAsync(() => db.dayLog(day)))!.$2!.timesOwn;
    await open(tester);
    expect(find.text(nightWatched), findsOneWidget);
    await pick(tester, 'Ins Bett', '23', '00');
    expect(find.text(nightWatched), findsOneWidget);
    await tester.tap(find.text('Speichern'));
    await settle(tester);
    expect(await own(), isFalse);

    await tester.tap(find.text('Öffnen'));
    await settle(tester);
    await pick(tester, 'Ins Bett', '23', '00');
    await pick(tester, 'Aufgestanden', '07', '00');
    expect(find.text(nightOwn), findsOneWidget);
    await tester.tap(find.text('Speichern'));
    await settle(tester);
    expect(await own(), isTrue);
  });

  for (final plan in [true, false]) {
    testWidgets('Satz über den Zeiten, Schlafprogramm ${plan ? 'an' : 'aus'}', (tester) async {
      final up = berlin(day, 7).millisecondsSinceEpoch;
      await tester.runAsync(() async {
        await db.savePrefs(SettingsCompanion(sleepPlanOn: Value(plan)));
        await db.saveWatchNights([
          WatchNight(day: day, bedAtMs: up - 480 * 60000, upAtMs: up, minutes: 450, awakeMin: 30),
        ]);
      });
      const before = 'Die Zeiten sind von der Uhr. Ändere, was nicht stimmt.';
      await open(tester);
      expect(find.text(plan ? nightWatched : before), findsOneWidget);
      await pick(tester, 'Ins Bett', '22', '00');
      await pick(tester, 'Aufgestanden', '07', '00');
      expect(find.text(plan ? nightOwn : before), findsOneWidget);
      await pick(tester, 'Aufgestanden', '08', '00');
      await tester.tap(find.text('Eintrag löschen'));
      await settle(tester);
      await tester.tap(find.text('Rückgängig'));
      await settle(tester);

      // einmal nur eine Zeit geändert: aus dem Tagebuch, aber noch nicht ganz seine
      await tester.tap(find.text('Öffnen'));
      await settle(tester);
      await pick(tester, 'Ins Bett', '22', '30');
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      await tester.tap(find.text('Öffnen'));
      await settle(tester);
      expect(
        find.text(
          plan ? 'Tipp beide Zeiten an, wenn du deine eintragen willst.' : 'Nötig sind nur die zwei Uhrzeiten.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Von der Uhr:'), findsNothing);
    });
  }

  testWidgets('ersetzt den Schlaf aus dem Abend-Check, Rückgängig holt ihn zurück', (tester) async {
    await tester.runAsync(() => db.saveDayLog(day, const DayLogDraft(sleepMin: 450)));
    await open(tester);
    await pick(tester, 'Ins Bett', '23', '00');
    await pick(tester, 'Aufgestanden', '07', '00');
    await tester.tap(find.text('Speichern'));
    await settle(tester);
    expect((await tester.runAsync(() => db.select(db.sleep).get()))!.single.minutes, 480);
    await tester.tap(find.text('Rückgängig'));
    await settle(tester);
    final slept = (await tester.runAsync(() => db.select(db.sleep).get()))!.single;
    expect((slept.minutes, slept.source, slept.bedAt, slept.deletedAt), (450, SleepSource.manual, null, null));
  });

  testWidgets('bei 200 % kein Überlauf, „Speichern“ steht ohne Scrollen da', (tester) async {
    tester.view.physicalSize = const Size(411 * 3, 914 * 3);
    tester.view.devicePixelRatio = 3;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await open(tester);
    expect(tester.takeException(), isNull);
    expect(tester.getRect(find.widgetWithText(FilledButton, 'Speichern')).bottom, lessThanOrEqualTo(914));
    expect(tester.getSize(find.byType(ActionChip).first).height, greaterThanOrEqualTo(48));
  });
}
