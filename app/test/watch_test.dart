import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/history/evening_check.dart';
import 'package:schritt/features/history/sleep_diary.dart';
import 'package:schritt/features/settings/areas_screen.dart';
import 'package:schritt/features/settings/missing.dart';
import 'package:schritt/features/today/today.dart' show dayAndMonth, daysBefore;
import 'package:schritt/src/rust/api/therapy.dart' show SleepTimes, Substance;
import 'package:schritt/src/rust/api/watch.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/watch/watch.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';

void main() {
  const storage = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  late AppDb db;
  late String day;
  late FakeHealth health;
  late Watch watch;
  late DateTime clock;
  late Map<String, String> kept;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadFonts();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });

  setUp(() async {
    db = await bareDb();
    await db.savePrefs(const SettingsCompanion(sleepOn: Value(true), watchOn: Value(true), sleepPlanOn: Value(true)));
    day = await db.today();
    clock = DateTime.now();
    kept = {};
    health = FakeHealth()..sleeps = [watchNight(day)];
    watch = Watch(db, health, now: () => clock);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(storage, (call) async {
      final entry = call.arguments as Map;
      if (call.method == 'write') kept[entry['key'] as String] = entry['value'] as String;
      return call.method == 'read' ? kept[entry['key']] : null;
    });
  });
  tearDown(() => db.close());

  Future<SleepRow?> night([String? on]) async => (await db.dayLog(on ?? day)).$2;
  Future<List<SleepRow>> rows() => db.select(db.sleep).get();

  group('Übernahme', () {
    test('die Nacht steht mit Zeiten und wach gelegen da', () async {
      await watch.refresh();
      final n = (await night())!;
      expect(
        (n.minutes, n.source, n.awakeMin, n.watchMin, n.wakings, n.rested),
        (433, SleepSource.watch, 17, 433, null, null),
      );
      expect(n.bedAt!.isAtSameMomentAs(berlin(daysBefore(day, 1), 23, 20)), isTrue);
      expect(n.upAt!.isAtSameMomentAs(berlin(day, 6, 50)), isTrue);
      expect((watch.state, watch.failed, watch.last!.day), (HealthState.ready, false, day));
    });

    test('ohne Schalter oder ohne Bereich Schlaf wird nichts gelesen', () async {
      for (final off in const [
        SettingsCompanion(watchOn: Value(false)),
        SettingsCompanion(watchOn: Value(true), sleepOn: Value(false)),
      ]) {
        await db.savePrefs(off);
        await watch.refresh(soon: true);
        expect((watch.state, health.asked.length, (await rows()).length), (null, 0, 0));
      }
    });

    test('dieselbe Nacht noch mal schreibt nichts, eine nachträglich längere schon', () async {
      await watch.refresh();
      final first = await night();
      await watch.refresh(soon: true);
      expect(await night(), first);

      final longer = watchNight(day);
      health.sleeps = [
        WatchSession(startMs: longer.startMs, endMs: longer.endMs + 600000, staged: true, awake: longer.awake),
      ];
      await watch.refresh(soon: true);
      expect((await rows()).single.minutes, 443);
    });

    test('jedes Mal die letzten 30 Tage', () async {
      await watch.refresh();
      await watch.refresh(soon: true);
      expect(health.asked, hasLength(2));
      for (final (from, to) in health.asked) {
        expect(to.difference(from).inHours / 24, inInclusiveRange(28, 31));
      }
    });

    test('eine ältere Nacht, die Samsung Health erst später weitergibt, kommt noch an', () async {
      await watch.refresh();
      final old = daysBefore(day, 20);
      expect(await night(old), isNull);
      health.sleeps = [watchNight(old), watchNight(day)];
      await watch.refresh(soon: true);
      expect((await night(old))!.source, SleepSource.watch);
      expect(await rows(), hasLength(2));
    });

    test('gedrosselt: mit der Nacht von heute stündlich, ohne alle zehn Minuten', () async {
      health.sleeps = [];
      Future<int> after(int min) async {
        clock = clock.add(Duration(minutes: min));
        await watch.refresh();
        return health.asked.length;
      }

      expect([await after(0), await after(5), await after(6)], [1, 1, 2]);
      health.sleeps = [watchNight(day)];
      expect([await after(11), await after(30), await after(31)], [3, 3, 4]);
    });

    test('der Zeitpunkt liegt beim Handy und gilt nach einem Neustart weiter', () async {
      await watch.refresh();
      final stand = jsonDecode(kept['watch']!) as Map;
      expect(stand, {'syncedAt': clock.millisecondsSinceEpoch, 'denials': 0});
      await Watch(db, health, now: () => clock).refresh();
      expect(health.asked, hasLength(1));
      kept['watch'] = 'kaputt';
      await Watch(db, health, now: () => clock).refresh();
      expect(health.asked, hasLength(2));
    });

    test('kommt das Recht zurück, wird gleich gelesen', () async {
      health.sleeps = [];
      await watch.refresh();
      health.now = HealthState.denied;
      await watch.refresh();
      health
        ..now = HealthState.ready
        ..sleeps = [watchNight(day)];
      await watch.refresh();
      expect(await rows(), hasLength(1));
    });

    test('unter der Sperre wird nichts gelesen, danach gleich', () async {
      watch.held = true;
      await watch.refresh(soon: true);
      expect(health.asked, isEmpty);
      watch.held = false;
      await watch.refresh();
      expect(await rows(), hasLength(1));
    });

    test('wird mitten im Lesen gesperrt, kommt nichts mehr an', () async {
      const tick = Duration(milliseconds: 20);
      health.holdState = Completer();
      var run = watch.refresh(soon: true);
      await Future<void>.delayed(tick);
      watch.held = true;
      health.holdState!.complete();
      await run;
      expect(health.asked, isEmpty);

      watch.held = false;
      health.hold = Completer();
      run = watch.refresh(soon: true);
      await Future<void>.delayed(tick);
      expect(health.asked, hasLength(1));
      watch.held = true;
      health.hold!.complete();
      await run;
      expect(await rows(), isEmpty);

      watch.held = false;
      await watch.refresh();
      expect(await rows(), hasLength(1));
    });

    test('geht die Datenbank beim Lesen zu, bleibt der Fehler hier', () async {
      health.hold = Completer();
      final run = watch.refresh(soon: true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await db.close();
      health.hold!.complete();
      await expectLater(run, completes);
      expect(watch.failed, isTrue);
    });

    test('ein Doppeltipp auf „Erlauben“ ist eine Frage und eine Ablehnung', () async {
      health
        ..now = HealthState.denied
        ..holdAsk = Completer();
      final both = Future.wait([watch.ask(), watch.ask()]);
      health.holdAsk!.complete();
      await both;
      expect(health.calls, ['ask']);
      expect(watch.blocked, isFalse);
      health.holdAsk = null;
      await watch.ask();
      expect(watch.blocked, isTrue);
    });

    test('nach einer Reise steht dieselbe Nacht nicht an zwei Tagen', () async {
      await watch.refresh();
      final first = await night();
      // in New York endet sie um 00:50 am Vortag
      await db.savePrefs(const SettingsCompanion(timeZone: Value('America/New_York')));
      await watch.refresh(soon: true);
      expect(await rows(), [first]);
      await db.restoreSleep(day, null);
      await watch.refresh(soon: true);
      expect((await rows()).where((n) => n.deletedAt == null), isEmpty);
    });

    test('zwei zugleich schreiben die Nacht nur einmal', () async {
      health.hold = Completer();
      final both = Future.wait([watch.refresh(soon: true), watch.refresh(soon: true)]);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(health.asked, hasLength(1));
      health.hold!.complete();
      await both;
      expect(await rows(), hasLength(1));
    });

    test('antwortet Health Connect nicht, bleibt alles stehen und der nächste Versuch wartet nicht', () async {
      await watch.refresh();
      health.broken = true;
      await watch.refresh(soon: true);
      expect((watch.failed, (await rows()).length), (true, 1));
      expect((jsonDecode(kept['watch']!) as Map).keys, unorderedEquals(['syncedAt', 'denials']));
      health.broken = false;
      await watch.refresh(soon: true);
      expect(watch.failed, isFalse);
    });
  });

  group('Vorrang', () {
    Future<void> diary({int minutes = 400}) async {
      final n = await night();
      final bed = n?.bedAt ?? berlin(daysBefore(day, 1), 23);
      final up = n?.upAt ?? berlin(day, 6);
      await db.saveSleepDiary(
        day,
        SleepTimes(bedAtMs: bed.millisecondsSinceEpoch, upAtMs: up.millisecondsSinceEpoch, minutes: minutes),
        rested: 4,
      );
    }

    test('eine Schätzung aus dem Abend-Check weicht der Uhr und bleibt als gelöscht stehen', () async {
      await db.saveDayLog(day, const DayLogDraft(sleepMin: 450));
      await watch.refresh();
      expect((await night())!.minutes, 433);
      expect([
        for (final n in await rows()) (n.minutes, n.deletedAt == null),
      ], unorderedEquals([(450, false), (433, true)]));
    });

    test('ein Schlaf bis 03:30 lässt die Schätzung von gestern stehen und wartet auf den neuen Tag', () async {
      final yesterday = daysBefore(day, 1);
      WatchSession slept(DateTime bed, DateTime up) => WatchSession(
        startMs: bed.millisecondsSinceEpoch,
        endMs: up.millisecondsSinceEpoch,
        staged: true,
        awake: const [],
      );
      await db.saveDayLog(yesterday, const DayLogDraft(sleepMin: 420));
      final early = slept(berlin(yesterday, 22), berlin(day, 3, 30));
      health.sleeps = [early];
      clock = berlin(day, 3, 35);
      await watch.refresh(soon: true);
      expect([for (final n in await rows()) (n.day, n.minutes, n.deletedAt)], [(yesterday, 420, null)]);

      health.sleeps = [early, slept(berlin(day, 4, 30), berlin(day, 8))];
      clock = berlin(day, 8, 30);
      await watch.refresh(soon: true);
      expect([
        for (final n in await rows()) (n.day, n.minutes, n.deletedAt),
      ], unorderedEquals([(yesterday, 420, null), (day, 540, null)]));
    });

    test('kam die Uhr dazwischen, bleibt der getippte Schlaf als gelöscht im Export', () async {
      await watch.refresh();
      await db.saveDayLog(day, const DayLogDraft(sleepMin: 420));
      expect([
        for (final n in await rows()) (n.minutes, n.source, n.deletedAt == null),
      ], unorderedEquals([(420, SleepSource.manual, false), (433, SleepSource.watch, true)]));
    });

    test('eine unberührte Schätzung steht danach nicht doppelt da', () async {
      await db.saveDayLog(day, const DayLogDraft(sleepMin: 420));
      await watch.refresh();
      await db.saveDayLog(day, const DayLogDraft(mood: 3, sleepMin: 420, sleepFrom: SleepSource.manual));
      expect(await rows(), hasLength(2));
    });

    test('das Schlaftagebuch bleibt stehen, vor und nach der Übernahme', () async {
      await diary();
      await watch.refresh();
      expect((await rows()).single.watchMin, 433);
      expect(((await night())!.minutes, (await night())!.source), (400, SleepSource.diary));
      await watch.refresh(soon: true);
      expect((await rows()).single.minutes, 400);
    });

    test('was Mika nach der Übernahme ändert, überschreibt die Uhr nie wieder', () async {
      await watch.refresh();
      await diary(minutes: 380);
      final longer = watchNight(day);
      health.sleeps = [
        WatchSession(startMs: longer.startMs, endMs: longer.endMs + 600000, staged: true, awake: const []),
      ];
      await watch.refresh(soon: true);
      expect(((await night())!.minutes, (await night())!.rested), (380, 4));
    });

    test('nach einer Reise kommt eine geänderte Nacht nicht am Nachbartag noch einmal', () async {
      await watch.refresh();
      final SleepRow(:bedAt, :upAt) = (await night())!;
      await db.saveSleepDiary(
        day,
        SleepTimes(
          bedAtMs: bedAt!.add(const Duration(minutes: 30)).millisecondsSinceEpoch,
          upAtMs: upAt!.millisecondsSinceEpoch,
          minutes: 380,
        ),
        rested: 4,
      );
      final mine = await rows();
      await db.savePrefs(const SettingsCompanion(timeZone: Value('America/New_York')));
      await watch.refresh(soon: true);
      expect(await rows(), mine);
    });

    test('kommt die letzte Nacht erst auf Reisen an, überschreibt sie die davor nicht', () async {
      final nights = [for (var i = 3; i >= 1; i--) watchNight(daysBefore(day, i))];
      health.sleeps = nights;
      await watch.refresh();
      final home = await rows();
      expect(home, hasLength(3));
      await db.savePrefs(const SettingsCompanion(timeZone: Value('America/New_York')));
      health.sleeps = [...nights, watchNight(day)];
      for (var i = 0; i < 3; i++) {
        await watch.refresh(soon: true);
      }
      expect(await rows(), home);
      await db.savePrefs(const SettingsCompanion(timeZone: Value('Europe/Berlin')));
      await watch.refresh(soon: true);
      expect((await rows()).map((n) => n.day), [for (var i = 3; i >= 0; i--) daysBefore(day, i)]);
    });

    test('gelöscht bleibt gelöscht, Rückgängig holt die Nacht der Uhr zurück', () async {
      await watch.refresh();
      final before = await night();
      await db.restoreSleep(day, null);
      await watch.refresh(soon: true);
      expect(await night(), isNull);
      expect(watch.last!.day, day);
      await db.restoreSleep(day, before);
      await watch.refresh(soon: true);
      expect(((await night())!.source, (await night())!.minutes), (SleepSource.watch, 433));
    });

    test('kommt die Nacht, während der Abend-Check offen ist, bleibt sie', () async {
      final open = await db.dayLogBefore(day);
      await watch.refresh();
      await db.saveDayLog(day, const DayLogDraft(mood: 3));
      expect((await night())!.minutes, 433);
      await db.restoreDayLog(day, open);
      expect((await night())!.minutes, 433);
    });
  });

  group('Abend-Check erledigt', () {
    Future<void> only({bool mood = false, bool consumption = false}) => db.savePrefs(
      SettingsCompanion(
        moodOn: Value(mood),
        consumptionOn: Value(consumption),
        symptomsOn: const Value(false),
        bodyOn: const Value(false),
        ratingsOn: const Value(false),
        dbtOn: const Value(false),
      ),
    );

    test('die Uhr beantwortet die Frage nach dem Tag nicht', () async {
      await only(consumption: true);
      await watch.refresh();
      expect((await db.checkDone(day), await db.dayEntered(day)), (false, false));
      // was der Abend-Check sonst fragt, erledigt ihn; der Schlaf ist ja schon da
      await db.saveDayLog(
        day,
        const DayLogDraft(sleepMin: 433, sleepFrom: SleepSource.watch, consumption: {Substance.caffeine: 2}),
      );
      expect((await db.checkDone(day), await db.dayEntered(day)), (true, true));
    });

    test('fragt der Abend-Check nur nach dem Schlaf, hat die Uhr alles gesagt', () async {
      await only();
      await watch.refresh();
      expect(await db.checkDone(day), isTrue);
    });

    test('eine Schätzung, die der Uhr weicht, war trotzdem eine Antwort', () async {
      await only(mood: true);
      await db.saveDayLog(day, const DayLogDraft(sleepMin: 420));
      expect(await db.checkDone(day), isTrue);
      await watch.refresh();
      expect(((await night())!.source, await db.checkDone(day)), (SleepSource.watch, true));
      await watch.refresh(soon: true);
      expect(await db.checkDone(day), isTrue);
    });

    test('zurückgenommen ist nicht beantwortet, auch wenn die Uhr dazwischenkam', () async {
      await only(mood: true);
      final before = await db.saveDayLog(day, const DayLogDraft(sleepMin: 420));
      await watch.refresh();
      await db.restoreDayLog(day, before);
      expect(((await night())!.source, await db.checkDone(day)), (SleepSource.watch, false));

      final late = await db.saveDayLog(day, const DayLogDraft(sleepMin: 390));
      expect(await db.checkDone(day), isTrue);
      await db.restoreDayLog(day, late);
      expect(await db.checkDone(day), isFalse);
    });

    test('vor der Uhr gelöscht zählt nicht als Antwort', () async {
      await only(mood: true);
      await db.saveDayLog(day, const DayLogDraft(sleepMin: 420));
      await db.saveDayLog(day, const DayLogDraft());
      await watch.refresh();
      expect(await db.checkDone(day), isFalse);
    });
  });

  group('Oberfläche', () {
    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pumpAndSettle();
      }
    }

    Future<void> show(WidgetTester tester, Widget page, {Brightness look = Brightness.light}) async {
      await tester.pumpWidget(
        RepaintBoundary(
          key: pictureFrame,
          child: MaterialApp(
            key: UniqueKey(),
            theme: buildTheme(look),
            locale: const Locale('de'),
            supportedLocales: const [Locale('de')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: page,
          ),
        ),
      );
      await settle(tester);
    }

    Future<void> areas(WidgetTester tester, {double scale = 1}) async {
      tester.view.physicalSize = const Size(411 * 3, 9000);
      tester.view.devicePixelRatio = 3;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await show(tester, AreasScreen(db: db, boegen: () async => const [], watch: watch));
      await tester.scrollUntilVisible(find.text(watchName), 400, scrollable: find.byType(Scrollable).first);
      await tester.ensureVisible(find.text(watchName));
      await tester.pumpAndSettle();
    }

    testWidgets('erst der Schalter fragt nach dem Recht, das zweite Nein führt nach Android', (tester) async {
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(watchOn: Value(false))));
      health.now = HealthState.denied;
      await areas(tester);
      expect(health.calls, isEmpty);
      expect(find.byType(OutlinedButton), findsNothing);

      await tester.tap(find.text(watchName));
      await settle(tester);
      expect((await tester.runAsync(db.prefs))!.watchOn, isTrue);
      expect(health.calls, ['ask']);
      expect(watchMissing(watch), 'Schlaf von der Uhr ist nicht erlaubt');

      await tester.tap(find.text('Erlauben'));
      await settle(tester);
      expect(health.calls, ['ask', 'ask']);
      expect(find.text('Erlauben'), findsNothing);
      expect(find.textContaining('auf die App-Berechtigungen und dann auf Kriegich'), findsOneWidget);
      await takePicture(tester, 'uhr-gesperrt');
      await tester.tap(find.text('In Android öffnen'));
      expect(health.calls.last, 'settings');

      // dort erlaubt und zurück
      health.now = HealthState.ready;
      for (final state in [AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await settle(tester);
      expect(find.text('Zuletzt: Nacht zum ${dayAndMonth(day)}, ${nightText(433)}.'), findsOneWidget);
      expect(watch.blocked, isFalse);
      expect(watchMissing(watch), isNull);
    });

    testWidgets('jeder Zustand hat Satz und Knopf, auch bei 200 %', (tester) async {
      final semantics = tester.ensureSemantics();
      health.sleeps = [];
      for (final (state, broken, text, button, spoken) in [
        (HealthState.missing, false, 'gibt es Health Connect nicht', null, null),
        (
          HealthState.outdated,
          false,
          'fehlt oder ist zu alt',
          'Im Play Store öffnen',
          'Health Connect im Play Store öffnen',
        ),
        (HealthState.denied, false, 'noch nicht lesen', 'Erlauben', 'Schlaf lesen erlauben'),
        (HealthState.ready, true, 'antwortet gerade nicht', 'Noch mal versuchen', 'Schlaf noch mal lesen'),
        (HealthState.ready, false, 'Noch kein Schlaf da', null, null),
      ]) {
        for (final scale in [1.0, 2.0]) {
          health
            ..now = state
            ..broken = broken;
          watch = Watch(db, health, now: () => clock);
          kept.clear();
          await areas(tester, scale: scale);
          expect(tester.takeException(), isNull, reason: '$state $scale');
          await takePicture(tester, 'uhr-${state.name}${broken ? '-stumm' : ''}-$scale');
          expect(find.textContaining(text), findsOneWidget, reason: '$state');
          if (button == null) {
            expect(find.byType(OutlinedButton), findsNothing);
          } else {
            expect(find.bySemanticsLabel(spoken!), findsOneWidget);
            expect(tester.getSize(find.widgetWithText(OutlinedButton, button)).height, greaterThanOrEqualTo(48));
          }
        }
      }
      semantics.dispose();
    });

    testWidgets('das Tagebuch ist vorausgefüllt, Bestätigen ändert keine Minute', (tester) async {
      await tester.runAsync(watch.refresh);
      await show(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showSleepDiary(context, db, day, onUndo: () {}),
              child: const Text('Öffnen'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Öffnen'));
      await settle(tester);
      expect(find.text(nightWatched), findsOneWidget);
      expect(find.text(watchClock(day).$1), findsOneWidget);
      await takePicture(tester, 'uhr-tagebuch');
      expect(find.text('Eintrag löschen'), findsOneWidget);
      await tester.ensureVisible(find.text('etwas'));
      await tester.tap(find.text('etwas'));
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      final n = (await tester.runAsync(night))!;
      expect((n.minutes, n.awakeMin, n.rested, n.source, n.watchMin), (433, 17, 3, SleepSource.diary, 433));
    });

    Future<void> button(
      WidgetTester tester,
      void Function(BuildContext) open, {
      Brightness look = Brightness.light,
    }) async {
      await show(
        tester,
        look: look,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(onPressed: () => open(context), child: const Text('Öffnen')),
          ),
        ),
      );
      await tester.tap(find.text('Öffnen'));
      await settle(tester);
    }

    Future<void> pick(WidgetTester tester, Finder chip, int hour) async {
      await tester.ensureVisible(chip);
      await tester.tap(chip);
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.keyboard_outlined));
      await tester.pumpAndSettle();
      final fields = find.descendant(of: find.byType(TimePickerDialog), matching: find.byType(TextField));
      await tester.enterText(fields.first, '$hour');
      await tester.enterText(fields.last, '0');
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
    }

    for (final early in [true, false]) {
      testWidgets('Rückgängig im Tagebuch löscht nie die Uhr, sie kam ${early ? 'davor' : 'danach'}', (tester) async {
        await button(tester, (context) => showSleepDiary(context, db, day, onUndo: () {}));
        await pick(tester, find.text('Uhrzeit wählen').first, 23);
        await pick(tester, find.text('Uhrzeit wählen'), 6);
        if (early) await tester.runAsync(watch.refresh);
        await tester.tap(find.text('Speichern'));
        await settle(tester);
        if (!early) await tester.runAsync(watch.refresh);
        expect((await tester.runAsync(night))!.source, SleepSource.diary);
        await tester.tap(find.text('Rückgängig'));
        await settle(tester);
        await tester.runAsync(() => watch.refresh(soon: true));
        final n = await tester.runAsync(night);
        expect((n?.source, n?.minutes), (SleepSource.watch, 433));
      });
    }

    testWidgets('„Von der Uhr holen“ schaltet ein, fragt und füllt das offene Tagebuch', (tester) async {
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(watchOn: Value(false))));
      health
        ..now = HealthState.denied
        ..grants = true;
      await tester.runAsync(watch.refresh);
      await button(tester, (context) => showSleepDiary(context, db, day, watch: watch, onUndo: () {}));
      await pick(tester, find.text('Uhrzeit wählen').first, 22);
      final fetch = find.widgetWithText(OutlinedButton, 'Von der Uhr holen');
      expect(tester.getSize(fetch).height, greaterThanOrEqualTo(48));
      await tester.ensureVisible(fetch);
      await tester.tap(fetch);
      await settle(tester);
      expect(health.calls, ['ask']);
      expect(find.text(nightWatched), findsOneWidget);
      expect(find.text(watchClock(day).$1), findsOneWidget);
      expect(find.text(watchClock(day).$2), findsOneWidget);
      expect(find.byType(OutlinedButton), findsNothing);
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      final n = (await tester.runAsync(night))!;
      expect((n.minutes, n.awakeMin, n.source, n.watchMin), (433, 17, SleepSource.diary, 433));
      await tester.tap(find.text('Rückgängig'));
      await settle(tester);
      expect((await tester.runAsync(night))!.source, SleepSource.watch);
    });

    testWidgets('fehlt noch etwas, steht es im Tagebuch, und nach der Rückkehr ist die Nacht da', (tester) async {
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(watchOn: Value(false))));
      health.sleeps = [];
      await tester.runAsync(watch.refresh);
      await button(tester, (context) => showSleepDiary(context, db, day, watch: watch, onUndo: () {}));
      await tester.tap(find.text('Von der Uhr holen'));
      await settle(tester);
      expect(find.textContaining('Öffne in Samsung Health'), findsOneWidget);
      health.sleeps = [watchNight(day)];
      for (final state in [AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await settle(tester);
      expect(find.text(watchClock(day).$1), findsOneWidget);
      expect(find.textContaining('Samsung Health'), findsNothing);
    });

    testWidgets('findet die Uhr nichts, bleiben selbst gewählte Zeiten eigene', (tester) async {
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(watchOn: Value(false))));
      health.sleeps = [];
      await tester.runAsync(watch.refresh);
      await button(tester, (context) => showSleepDiary(context, db, day, watch: watch, onUndo: () {}));
      await pick(tester, find.text('Uhrzeit wählen').first, 22);
      await pick(tester, find.text('Uhrzeit wählen'), 7);
      final fetch = find.text('Von der Uhr holen');
      await tester.ensureVisible(fetch);
      await tester.tap(fetch);
      await settle(tester);
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      expect((await tester.runAsync(night))!.timesOwn, isTrue);
    });

    testWidgets('eine selbst gewählte Uhrzeit überschreibt die Uhr nicht von allein', (tester) async {
      health.sleeps = [];
      await tester.runAsync(watch.refresh);
      await button(tester, (context) => showSleepDiary(context, db, day, watch: watch, onUndo: () {}));
      await pick(tester, find.text('Uhrzeit wählen').first, 22);
      health.sleeps = [watchNight(day)];
      await tester.runAsync(() => watch.refresh(soon: true));
      await settle(tester);
      expect(find.text('22:00'), findsOneWidget);
      expect(find.text(watchClock(day).$1), findsNothing);
    });

    testWidgets('Knopf und Hinweis im Tagebuch passen auch dunkel und bei 200 %', (tester) async {
      final semantics = tester.ensureSemantics();
      tester.view.physicalSize = const Size(411 * 3, 891 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      for (final (look, scale) in [(Brightness.light, 1.0), (Brightness.dark, 1.0), (Brightness.light, 2.0)]) {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        await tester.runAsync(() => db.savePrefs(const SettingsCompanion(watchOn: Value(false))));
        health
          ..now = HealthState.denied
          ..sleeps = [];
        watch = Watch(db, health, now: () => clock);
        kept.clear();
        await tester.runAsync(watch.refresh);
        await button(
          tester,
          (context) => showSleepDiary(context, db, day, watch: watch, onUndo: () {}),
          look: look,
        );
        expect(find.bySemanticsLabel('Schlaf von der Uhr holen'), findsOneWidget);
        await takePicture(tester, 'tagebuch-knopf-${look.name}-$scale');
        await tester.tap(find.text('Von der Uhr holen'));
        await settle(tester);
        expect(find.bySemanticsLabel('Schlaf lesen erlauben'), findsOneWidget);
        await takePicture(tester, 'tagebuch-fehlt-${look.name}-$scale');
        await tester.tap(find.text('Erlauben'));
        await settle(tester);
        await takePicture(tester, 'tagebuch-gesperrt-${look.name}-$scale');
        expect(find.text('In Android öffnen'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
      semantics.dispose();
    });

    testWidgets('ohne Health Connect fehlt der Knopf im Tagebuch', (tester) async {
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(watchOn: Value(false))));
      health.now = HealthState.missing;
      await tester.runAsync(watch.refresh);
      await button(tester, (context) => showSleepDiary(context, db, day, watch: watch, onUndo: () {}));
      expect(find.byType(OutlinedButton), findsNothing);
      expect(find.textContaining('Health Connect'), findsNothing);
    });

    testWidgets('kommt die Uhr, während der Abend-Check offen ist, sagt die Snackbar es', (tester) async {
      await button(tester, (context) => showEveningCheck(context, db, day, onUndo: () {}));
      await tester.ensureVisible(find.byTooltip('Eine halbe Stunde mehr'));
      await tester.tap(find.byTooltip('Eine halbe Stunde mehr'));
      await tester.runAsync(watch.refresh);
      await tester.tap(find.text('Fertig'));
      await settle(tester);
      expect(find.text('Eingetragen. Der Schlaf ist von der Uhr.'), findsOneWidget);
      expect((await tester.runAsync(rows))!.where((n) => n.source == SleepSource.manual).single.minutes, 420);
    });

    testWidgets('der Abend-Check nennt die Uhr und fasst die Nacht nicht an', (tester) async {
      await tester.runAsync(watch.refresh);
      await show(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showEveningCheck(context, db, day, onUndo: () {}),
              child: const Text('Öffnen'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Öffnen'));
      await settle(tester);
      expect(find.text('${nightText(433)} · von der Uhr'), findsOneWidget);
      await takePicture(tester, 'uhr-abend-check');
      await tester.ensureVisible(find.text('Fertig'));
      await tester.tap(find.text('Fertig'));
      await settle(tester);
      expect((await tester.runAsync(rows))!.single.source, SleepSource.watch);
    });
  });

  test('der Kanal liest Zustand und Sitzungen so, wie Kotlin sie schickt', () async {
    const android = MethodChannel('schritt/health');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    Object? sent;
    messenger.setMockMethodCallHandler(android, (call) async {
      sent = call.arguments;
      return switch (call.method) {
        'state' => 'outdated',
        'ask' => true,
        _ => [
          {
            'start': 1000,
            'end': 9000,
            'staged': true,
            'awake': [
              [2000, 3000],
              [4000, 5000],
            ],
          },
        ],
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(android, null));
    const connect = HealthConnect();
    expect(await connect.state(), HealthState.outdated);
    expect(await connect.ask(), isTrue);
    final s = (await connect.sessions(
      DateTime.fromMillisecondsSinceEpoch(5),
      DateTime.fromMillisecondsSinceEpoch(9),
    )).single;
    expect(sent, [5, 9]);
    expect((s.startMs, s.endMs, s.staged), (1000, 9000, true));
    expect([for (final a in s.awake) (a.fromMs, a.toMs)], [(2000, 3000), (4000, 5000)]);
  });
}
