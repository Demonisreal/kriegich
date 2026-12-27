import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/foundation.dart' show ChangeNotifier, ValueListenable;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/sleep_plan.dart';
import 'package:schritt/features/history/charts.dart';
import 'package:schritt/features/history/sleep_diary.dart';
import 'package:schritt/features/sleep/sleep_screen.dart';
import 'package:schritt/features/today/today.dart' show Today, daysBefore;
import 'package:schritt/src/rust/api/therapy.dart' show SleepTimes;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/watch/watch.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';

// ein Dienstag
const day = '2026-12-08';

class NewDay extends ChangeNotifier implements ValueListenable<Today?> {
  @override
  Today? get value => null;

  void come() => notifyListeners();
}

void main() {
  const storage = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  late DatedDb db;
  late DateTime now;
  late FakeHealth health;
  late Watch watch;
  late NewDay live;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    rootBundle.clear();
    db = await dbOn(day);
    await db.savePrefs(const SettingsCompanion(sleepOn: Value(true), watchOn: Value(true)));
    now = berlin(day, 9);
    health = FakeHealth();
    live = NewDay();
    watch = Watch(db, health, now: () => now);
    final kept = <String, String>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(storage, (call) async {
      final entry = call.arguments as Map;
      if (call.method == 'write') kept[entry['key'] as String] = entry['value'] as String;
      return call.method == 'read' ? kept[entry['key']] : null;
    });
  });
  tearDown(() => db.close());

  Future<T> run<T>(WidgetTester tester, Future<T> Function() ask) async => (await tester.runAsync(ask)) as T;

  Future<void> night(int back, {int slept = 420, int inBed = 480, int? awake}) {
    final d = daysBefore(day, back);
    final up = berlin(d, 7).millisecondsSinceEpoch;
    return db.saveSleepDiary(
      d,
      SleepTimes(bedAtMs: up - inBed * 60000, upAtMs: up, minutes: slept),
      awakeMin: awake,
    );
  }

  Future<void> guess(int back, int minutes) => db
      .into(db.sleep)
      .insert(SleepCompanion.insert(id: 'g$back', day: daysBefore(day, back), minutes: minutes, updatedAt: now));

  Future<SleepRow?> stored(WidgetTester tester, int back) =>
      run(tester, () async => (await db.dayLog(daysBefore(day, back))).$2);

  Future<void> open(
    WidgetTester tester, {
    Brightness look = Brightness.light,
    double scale = 1,
    Size size = const Size(412, 3600),
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        debugShowCheckedModeBanner: false,
        theme: buildTheme(look),
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        supportedLocales: const [Locale('de')],
        builder: (context, page) => RepaintBoundary(
          key: pictureFrame,
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: AndroidScaler(scale)),
            child: page!,
          ),
        ),
        home: SleepScreen(db: db, live: live, onWake: () {}, watch: watch, now: () => now),
      ),
    );
    await settled(tester, db);
    await settled(tester, db);
  }

  // ohne Abfrage: die Übernahme der Uhr hält die Datenbank, bis ein pump sie weiterlässt
  Future<void> calm(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pumpAndSettle();
    }
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await calm(tester);
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  Finder row(String label) => find.bySemanticsLabel(RegExp('^Nacht zum $label.*ändern\$'));

  testWidgets('die Nacht der Uhr steht ohne Programm oben, mit Zeiten und Herkunft', (tester) async {
    health.sleeps = [watchNight(day)];
    await run(tester, watch.refresh);
    await open(tester);
    final (from, to) = watchClock(day);
    expect(find.text('Letzte Nacht'), findsOneWidget);
    expect(find.text('Nacht zum Dienstag, 8.\u00a0Dezember'), findsOneWidget);
    expect(find.text('7\u00a0h\u00a013'), findsWidgets);
    expect(find.text('$from bis $to'), findsOneWidget);
    expect(find.text('17 min wach gelegen · von der Uhr'), findsOneWidget);
    expect(find.text('Neue Nächte kommen von allein von der Uhr, sobald du Kriegich öffnest.'), findsOneWidget);
    expect(find.text('Nacht eintragen'), findsNothing);
    expect(find.text('Schlafprogramm'), findsOneWidget);
    // eine einzelne Nacht hat keinen Schnitt
    expect(find.byType(Bars), findsNothing);
    await close(tester);
  });

  testWidgets('ohne Nacht ein ruhiger Satz und der Knopf, der das Tagebuch öffnet', (tester) async {
    await run(tester, () => db.savePrefs(const SettingsCompanion(watchOn: Value(false))));
    await open(tester);
    expect(find.text('Für letzte Nacht steht noch nichts da.'), findsOneWidget);
    expect(find.text('Die Nacht zum'), findsNothing);
    expect(find.byType(ChoiceChip), findsNothing);
    await tap(tester, find.text('Nacht eintragen'));
    expect(find.text(nightQuestion), findsOneWidget);
    await close(tester);
  });

  testWidgets('kommt die Uhr, während die Seite offen ist, steht die Nacht gleich da', (tester) async {
    await run(tester, watch.refresh);
    await open(tester);
    expect(find.textContaining('Öffne in Samsung Health'), findsOneWidget);
    health.sleeps = [for (var i = 0; i < 9; i++) watchNight(daysBefore(day, i))];
    await run(tester, () => watch.refresh(soon: true));
    await settled(tester, db);
    expect(find.textContaining('Samsung Health'), findsNothing);
    expect(find.text('Im Schnitt 7\u00a0h\u00a013'), findsOneWidget);
    expect(row('Dienstag, 8.\u00a0Dezember'), findsOneWidget);
    await close(tester);
  });

  testWidgets('sieben und dreißig Nächte: Lücken bleiben Lücken, der Rest klappt auf', (tester) async {
    await run(tester, () async {
      await night(0, slept: 400);
      await night(2, slept: 500);
      for (var i = 7; i < 18; i++) {
        await night(i);
      }
      await night(30);
    });
    await open(tester);
    Bars bars() => tester.widget<Bars>(find.byType(Bars));
    expect(bars().values, [null, null, null, null, 500, null, 400]);
    expect((bars().first, bars().last), ('2026-12-02', day));
    expect(find.text('Im Schnitt 7\u00a0h\u00a030'), findsOneWidget);
    expect(find.text('Aus 2 Nächten. Lücken sind Nächte ohne Eintrag.'), findsOneWidget);
    expect(find.textContaining(RegExp('^Alle')), findsNothing);

    await tap(tester, find.text('30 Nächte'));
    expect(bars().values, hasLength(30));
    expect(bars().values.nonNulls, hasLength(13));
    expect(bars().first, '2026-11-09');
    expect(row(''), findsNWidgets(7));
    await tap(tester, find.text('Alle 13 zeigen'));
    expect(row(''), findsNWidgets(13));
    await tap(tester, find.text('Weniger zeigen'));
    expect(row(''), findsNWidgets(7));
    await close(tester);
  });

  testWidgets('liegt alles länger zurück, führt ein Satz zu den dreißig', (tester) async {
    await run(tester, () => night(12));
    await open(tester);
    expect(find.text('In den letzten 7 Nächten steht nichts da. Wähl oben 30.'), findsOneWidget);
    await tap(tester, find.text('30 Nächte'));
    expect(row('Donnerstag, 26.\u00a0November'), findsOneWidget);
    await close(tester);
  });

  testWidgets('eine Nacht ganz ohne Schlaf ist im Diagramm keine Lücke', (tester) async {
    await run(tester, () => night(0, slept: 0));
    await run(tester, () => night(1));
    await open(tester);
    expect(tester.widget<Bars>(find.byType(Bars)).values, [null, null, null, null, null, 420, 1]);
    await close(tester);
  });

  testWidgets('eine Nacht ohne Zeiten zeigt nur Dauer und Herkunft', (tester) async {
    await run(tester, () => guess(0, 390));
    await open(tester);
    expect(find.text('aus dem Abend-Check'), findsNWidgets(2));
    expect(find.textContaining(' bis '), findsNothing);
    await close(tester);
  });

  testWidgets('die Zeile öffnet das Tagebuch für ihren Tag, löschen und Rückgängig', (tester) async {
    await run(tester, () async {
      await night(0);
      await night(3, slept: 300);
    });
    await open(tester);
    await tap(tester, row('Samstag, 5.\u00a0Dezember'));
    expect(find.widgetWithText(BottomSheet, 'Nacht zum Samstag, 5.\u00a0Dezember'), findsOneWidget);
    await tap(tester, find.text('Eintrag löschen'));
    expect(await stored(tester, 3), isNull);
    expect(row('Samstag, 5.\u00a0Dezember'), findsNothing);
    await tap(tester, find.text('Rückgängig'));
    expect((await stored(tester, 3))!.minutes, 300);
    expect(row('Samstag, 5.\u00a0Dezember'), findsOneWidget);
    await close(tester);
  });

  testWidgets('scheitert das Speichern, bleiben Tagebuch und Nacht stehen', (tester) async {
    await run(tester, () => night(0));
    await open(tester);
    await run(
      tester,
      () => db.customStatement("CREATE TRIGGER voll BEFORE UPDATE ON sleep BEGIN SELECT RAISE(ABORT, 'voll'); END"),
    );
    await tap(tester, find.text('Nacht ändern'));
    await tap(tester, find.text('Eintrag löschen'));
    expect(find.text(notSaved), findsOneWidget);
    expect(find.byType(SleepDiary), findsOneWidget);
    expect((await stored(tester, 0))!.minutes, 420);
    await close(tester);
  });

  testWidgets('Schlaf aus: nur der Schalter, eingeschaltet stehen die Nächte wieder da', (tester) async {
    await run(tester, () async {
      await night(0);
      await db.savePrefs(const SettingsCompanion(sleepOn: Value(false), sleepPlanOn: Value(true)));
    });
    await open(tester);
    expect(find.text('Letzte Nacht'), findsNothing);
    expect(row(''), findsNothing);
    expect(find.text('Nicht angefangen'), findsOneWidget);
    await tap(tester, find.byType(Switch));
    expect(find.text('Letzte Nacht'), findsOneWidget);
    await tap(tester, find.text('Rückgängig'));
    expect(find.text('Letzte Nacht'), findsNothing);
    await close(tester);
  });

  testWidgets('mit laufendem Programm steht „Nacht eintragen“ nur einmal da', (tester) async {
    await run(tester, () async {
      await db.savePrefs(const SettingsCompanion(sleepPlanOn: Value(true), sleepDiaryOn: Value(true)));
      await db.startProgram(day: day, until: daysBefore(day, -41), up: 1230, floor: 540, rules: const []);
    });
    await open(tester);
    expect(find.text('Nacht eintragen'), findsOneWidget);
    expect(find.text('Woche 1 von 6'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Letzte Nacht')).dy,
      lessThan(tester.getTopLeft(find.text('Aufstehen ab 08:30')).dy),
    );
    await close(tester);
  });

  group('Uhr', () {
    testWidgets('ausgeschaltet: ein Tipp schaltet ein, fragt nach dem Recht und holt die Nächte', (tester) async {
      await run(tester, () => db.savePrefs(const SettingsCompanion(watchOn: Value(false))));
      health
        ..now = HealthState.denied
        ..grants = true
        ..sleeps = [watchNight(day), watchNight(daysBefore(day, 1))];
      await run(tester, watch.refresh);
      await open(tester);
      final fetch = find.widgetWithText(OutlinedButton, 'Schlaf von der Uhr holen');
      expect(tester.getSize(fetch).height, greaterThanOrEqualTo(48));
      await tap(tester, fetch);
      expect(health.calls, ['ask']);
      expect(fetch, findsNothing);
      expect(find.text('7\u00a0h\u00a013'), findsWidgets);
      expect((await run(tester, db.prefs)).watchOn, isTrue);
      await close(tester);
    });

    testWidgets('scheitert das Einschalten, bleibt der Knopf stehen', (tester) async {
      await run(tester, () => db.savePrefs(const SettingsCompanion(watchOn: Value(false))));
      await run(tester, watch.refresh);
      await open(tester);
      await run(
        tester,
        () =>
            db.customStatement("CREATE TRIGGER voll BEFORE UPDATE ON settings BEGIN SELECT RAISE(ABORT, 'voll'); END"),
      );
      await tap(tester, find.text('Schlaf von der Uhr holen'));
      expect(find.text(notSaved), findsOneWidget);
      expect(find.text('Schlaf von der Uhr holen'), findsOneWidget);
      await close(tester);
    });

    testWidgets('gibt es kein Health Connect, steht dort nichts', (tester) async {
      await run(tester, () => db.savePrefs(const SettingsCompanion(watchOn: Value(false))));
      health.now = HealthState.missing;
      await run(tester, watch.refresh);
      await open(tester);
      expect(find.textContaining('Uhr'), findsNothing);
      await close(tester);
    });

    for (final (state, broken, text) in [
      (HealthState.denied, false, 'Kriegich darf deinen Schlaf noch nicht lesen.'),
      (HealthState.outdated, false, 'Health Connect fehlt oder ist zu alt.'),
      (HealthState.ready, true, 'Health Connect antwortet gerade nicht.'),
    ]) {
      testWidgets('eingeschaltet, aber es fehlt etwas: $text', (tester) async {
        health
          ..now = state
          ..broken = broken;
        await run(tester, watch.refresh);
        await run(tester, () => night(0));
        await open(tester);
        expect(find.text(text), findsOneWidget);
        expect(find.textContaining('kommen von allein'), findsNothing);
        await close(tester);
      });
    }

    testWidgets('fehlt nur die letzte Nacht, sagt der Satz, wie sie noch kommt', (tester) async {
      health.sleeps = [watchNight(daysBefore(day, 1))];
      await run(tester, watch.refresh);
      await open(tester);
      expect(
        find.text(
          'Meldet die Uhr noch etwas, steht es beim nächsten Öffnen da. Zuletzt kam die Nacht zum 7.\u00a0Dezember.',
        ),
        findsOneWidget,
      );
      expect(find.text('Nacht eintragen'), findsOneWidget);
      await close(tester);
    });

    testWidgets('in Samsung Health freigegeben: nach der Rückkehr steht die Nacht gleich da', (tester) async {
      await run(tester, watch.refresh);
      await open(tester);
      expect(find.textContaining('Öffne in Samsung Health'), findsOneWidget);
      health.sleeps = [watchNight(day)];
      now = now.add(const Duration(minutes: 3));
      for (final state in [AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await calm(tester);
      expect(find.textContaining('Samsung Health'), findsNothing);
      expect(find.text('7\u00a0h\u00a013'), findsWidgets);
      await close(tester);
    });
  });

  testWidgets('eine gelöschte Nacht der Uhr kommt nicht wieder, der Satz verspricht es auch nicht', (tester) async {
    health.sleeps = [watchNight(day)];
    await run(tester, watch.refresh);
    await open(tester);
    await tap(tester, find.text('Nacht ändern'));
    await tap(tester, find.text('Eintrag löschen'));
    await run(tester, () => watch.refresh(soon: true));
    await calm(tester);
    expect(find.text('Für letzte Nacht steht noch nichts da.'), findsOneWidget);
    expect(find.textContaining('Meldet die Uhr'), findsNothing);
    expect(find.textContaining('kommen von allein'), findsNothing);
    await close(tester);
  });

  testWidgets('bis 04:00 gilt die Nacht davor als letzte', (tester) async {
    await run(tester, () => night(1, slept: 333));
    now = berlin(day, 3, 59);
    await open(tester);
    expect(find.text('Nacht zum Montag, 7.\u00a0Dezember'), findsOneWidget);
    expect(find.text('5\u00a0h\u00a033'), findsWidgets);
    now = berlin(day, 4);
    live.come();
    await settled(tester, db);
    expect(find.text('Nacht zum Dienstag, 8.\u00a0Dezember'), findsOneWidget);
    expect(find.text('Für letzte Nacht steht noch nichts da.'), findsOneWidget);
    await close(tester);
  });

  testWidgets('über die Zeitumstellung fehlt kein Tag, Schlaf am Tag behält seine Zeiten', (tester) async {
    const sunday = '2026-10-25';
    now = berlin('2026-10-27', 18);
    final (from, to) = (berlin(sunday, 8), berlin(sunday, 15, 30));
    await run(tester, () async {
      await db.saveSleepDiary(
        sunday,
        SleepTimes(bedAtMs: from.millisecondsSinceEpoch, upAtMs: to.millisecondsSinceEpoch, minutes: 450),
      );
      final up = berlin('2026-10-26', 7).millisecondsSinceEpoch;
      await db.saveSleepDiary('2026-10-26', SleepTimes(bedAtMs: up - 480 * 60000, upAtMs: up, minutes: 480));
    });
    await open(tester);
    expect(tester.widget<Bars>(find.byType(Bars)).values, [null, null, null, null, 450, 480, null]);
    String at(DateTime t) => t.toIso8601String().substring(11, 16);
    expect(find.textContaining('${at(from)} bis ${at(to)}'), findsOneWidget);
    await close(tester);
  });

  testWidgets('kein Urteil: auch kurze Nächte bekommen nur ihre Zahl', (tester) async {
    await run(tester, () async {
      for (var i = 0; i < 7; i++) {
        await night(i, slept: 150);
      }
    });
    await open(tester);
    for (final t in tester.widgetList<Text>(find.byType(Text))) {
      expect(t.data ?? '', isNot(matches(RegExp('zu wenig|zu kurz|Ziel|besser|schlecht|%'))));
    }
    expect(tester.widget<Bars>(find.byType(Bars)).goal, isNull);
    await close(tester);
  });

  for (final (kind, look, scale, size) in [
    ('hell', Brightness.light, 1.0, const Size(412, 2300)),
    ('dunkel', Brightness.dark, 1.0, const Size(412, 2300)),
    ('200', Brightness.light, 2.0, const Size(360, 5200)),
  ]) {
    testWidgets('Tippflächen, Kontrast, Namen für TalkBack: $kind', (tester) async {
      final semantics = tester.ensureSemantics();
      Future<void> page(String name, [Size? high]) async {
        await open(tester, look: look, scale: scale, size: high ?? size);
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        await takePicture(tester, '${name}_$kind');
      }

      final phone = Size(size.width, 892);
      await run(tester, () => db.savePrefs(const SettingsCompanion(watchOn: Value(false))));
      await run(tester, watch.refresh);
      await page('leer', phone);
      await close(tester);

      await run(tester, () async {
        await db.savePrefs(const SettingsCompanion(watchOn: Value(true)));
        for (var i = 1; i < 28; i++) {
          if (i % 6 != 4) await night(i, slept: 330 + i * 47 % 170);
        }
        await guess(4, 390);
      });
      health.sleeps = [watchNight(day)];
      await run(tester, watch.refresh);
      await page('oben', phone);
      expect(
        find.bySemanticsLabel(RegExp(r'^Nacht zum Dienstag, 8\.\sDezember, 7\sh\s13, .* bis .*, von der Uhr, ändern$')),
        findsOneWidget,
      );
      expect(find.bySemanticsLabel(RegExp('^Diagramm der letzten 7 Nächte')), findsOneWidget);
      await page('voll');
      await tap(tester, find.text('30 Nächte'));
      await takePicture(tester, 'dreissig_$kind');
      expect(tester.takeException(), isNull);
      await tap(tester, row('Freitag, 4.\u00a0Dezember'));
      tester.view.physicalSize = phone;
      await tester.pumpAndSettle();
      await takePicture(tester, 'tagebuch_$kind');
      expect(tester.takeException(), isNull);
      await close(tester);

      health.now = HealthState.denied;
      await run(tester, () => watch.refresh(soon: true));
      await page('recht_fehlt', phone);
      await close(tester);
      await run(tester, () => db.savePrefs(const SettingsCompanion(sleepOn: Value(false))));
      await page('aus', phone);
      semantics.dispose();
      await close(tester);
    });
  }
}
