import 'dart:async';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/pulse.dart';
import 'package:schritt/features/history/charts.dart' show PulseChart;
import 'package:schritt/features/pulse/labels.dart';
import 'package:schritt/features/pulse/pulse_screen.dart';
import 'package:schritt/features/sleep/sleep_screen.dart';
import 'package:schritt/features/today/today.dart' show dateLabel, daysBefore;
import 'package:schritt/features/trips/trips.dart' show clockOf;
import 'package:schritt/src/rust/api/pulse.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/watch/daily.dart';
import 'package:schritt/watch/watch.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fake_daily.dart';
import 'fakes.dart';
import 'pictures.dart';

// ein Dienstag
const day = '2026-12-08';

// die Seite zeigt die Uhr des Handys, der Testlauf auch die in UTC
String at(int hour, [int min = 0]) => clockOf(berlin(day, hour, min));

void main() {
  const storage = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  late DatedDb db;
  late DateTime now;
  late FakeHealth health;
  late Watch watch;
  late FakeDaily source;
  late Daily daily;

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
    await db.savePrefs(const SettingsCompanion(sleepOn: Value(true), watchOn: Value(true), pulseOn: Value(true)));
    now = berlin(day, 14, 20);
    health = FakeHealth()..sleeps = [for (var i = 0; i < 12; i++) watchNight(daysBefore(day, i))];
    watch = Watch(db, health, now: () => now);
    source = FakeDaily();
    daily = Daily(db, source, watch, now: () => now);
    final kept = <String, String>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(storage, (call) async {
      final entry = call.arguments as Map;
      if (call.method == 'write') kept[entry['key'] as String] = entry['value'] as String;
      return call.method == 'read' ? kept[entry['key']] : null;
    });
  });
  tearDown(() => db.close());

  Future<T> run<T>(WidgetTester tester, Future<T> Function() ask) async => (await tester.runAsync(ask)) as T;

  void worn() {
    source
      ..quarters = [...wornDays(day, 11), ...wornDay(day, until: 13)]
      ..readings = [for (var i = 1; i < 5; i++) OxygenReading(atMs: ms(berlin(day, i)), percent: 95)]
      ..sessions = [
        move(day, 10, 5, 35),
        move(daysBefore(day, 1), 17, 40, 75, kind: 8),
        for (final (i, kind) in const [70, 79, 36, 56, 83].indexed)
          move(daysBefore(day, 3 + 2 * i), 15, 10, 30, kind: kind),
      ];
    for (final s in source.sessions) {
      source.beats[s.startMs] = 104;
    }
  }

  // die Übernahme hält die Datenbank, bis ein pump sie weiterlässt
  Future<void> calm(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pumpAndSettle();
    }
  }

  Future<void> show(
    WidgetTester tester,
    Widget page, {
    Brightness look = Brightness.light,
    double scale = 1,
    Size size = const Size(412, 2400),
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
        builder: (context, child) => RepaintBoundary(
          key: pictureFrame,
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: AndroidScaler(scale)),
            child: child!,
          ),
        ),
        home: page,
      ),
    );
    await calm(tester);
  }

  Future<void> open(WidgetTester tester, {Brightness look = Brightness.light, double scale = 1, Size? size}) => show(
    tester,
    PulseScreen(db: db, daily: daily, now: () => now),
    look: look,
    scale: scale,
    size: size ?? const Size(412, 2400),
  );

  Future<void> sleepPage(WidgetTester tester) => show(
    tester,
    SleepScreen(db: db, onWake: () {}, watch: watch, now: () => now),
    size: const Size(412, 3600),
  );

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

  Iterable<String> texts(WidgetTester tester) => [
    for (final t in tester.widgetList<Text>(find.byType(Text))) t.data ?? t.textSpan!.toPlainText(),
  ];
  List<List<int?>> lines(WidgetTester tester) => [
    for (final c in tester.widgetList<PulseChart>(find.byType(PulseChart))) c.awake,
  ];

  group('mit Werten', () {
    testWidgets('Puls heute, Bewegung und der Zeitraum stehen da', (tester) async {
      worn();
      await open(tester);
      expect(find.text('Zuletzt: Spazieren heute'), findsOneWidget);
      expect(find.text('Heute am Tag etwa\u00a078. Letzte Nacht im Schlaf etwa\u00a056.'), findsOneWidget);
      expect(find.text('Schläge in der Minute. Stand ${at(14)}'), findsOneWidget);
      expect(find.text('Diese Woche 2-mal, zusammen 1\u00a0h\u00a050.'), findsOneWidget);
      expect(find.text('Spazieren, 35\u00a0min'), findsOneWidget);
      expect(find.text('Heute, ${at(10, 5)}'), findsOneWidget);
      expect(find.text('Gestern, ${at(17, 40)}'), findsOneWidget);
      expect(find.text('Alle 7 zeigen'), findsOneWidget);
      expect(find.textContaining('Am Tag meist etwa'), findsOneWidget);
      expect(find.text(justNumbers), findsOneWidget);
      final [today, week] = lines(tester);
      // 14 Uhr läuft noch, davor ist ab vier alles da außer sechs
      expect((today.length, today.nonNulls.length, week.length), (24, 9, 7));
      await takePicture(tester, 'voll-hell');
      await tap(tester, find.text('30 Tage'));
      expect(lines(tester).last, hasLength(30));
      await tap(tester, find.text('Alle 7 zeigen'));
      expect(find.text('Weniger zeigen'), findsOneWidget);
      await close(tester);
    });

    for (final (name, look, scale, size) in const [
      ('voll-dunkel', Brightness.dark, 1.0, Size(412, 2400)),
      ('voll-schmal', Brightness.light, 1.0, Size(360, 2400)),
      ('voll-200', Brightness.light, 2.0, Size(360, 4600)),
    ]) {
      testWidgets('nichts läuft über: $name', (tester) async {
        worn();
        source.sessions.add(move(day, 8, 0, 20, kind: 36));
        await open(tester, look: look, scale: scale, size: size);
        expect(tester.takeException(), isNull);
        if (scale == 2) {
          expect(find.text('Heute am Tag etwa\u00a078.\nLetzte Nacht im Schlaf etwa\u00a056.'), findsOneWidget);
        }
        await takePicture(tester, name);
        await close(tester);
      });
    }

    testWidgets('TalkBack hört die Sätze und überspringt die Linien', (tester) async {
      final semantics = tester.ensureSemantics();
      worn();
      await open(tester);
      expect(find.bySemanticsLabel(RegExp('^Heute am Tag etwa')), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('schneller|langsamer|04:00')), findsNothing);
      expect(
        tester.getSemantics(find.text('Spazieren, 35\u00a0min')),
        isSemantics(label: 'Spazieren, 35\u00a0min\nHeute, ${at(10, 5)}', isButton: true, hasTapAction: true),
      );
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await close(tester);
      semantics.dispose();
    });

    testWidgets('das Blatt zum Training, „Zählt nicht“ und „Rückgängig“', (tester) async {
      worn();
      await open(tester);
      await tap(tester, find.text('Spazieren, 35\u00a0min'));
      expect(find.text(dateLabel(day)), findsOneWidget);
      expect(find.text('${at(10, 5)} bis ${at(10, 40)} · 35\u00a0min'), findsOneWidget);
      expect(find.text('Puls im Schnitt etwa\u00a0104'), findsOneWidget);
      expect(
        tester.getSize(find.byType(BottomSheet)).width,
        tester.view.physicalSize.width / tester.view.devicePixelRatio,
      );
      await takePicture(tester, 'training');
      await tap(tester, find.text('Zählt nicht'));
      expect(find.text(workoutDropped), findsOneWidget);
      expect(find.text('Spazieren, 35\u00a0min'), findsNothing);
      expect(find.text('Zuletzt: Radfahren gestern'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      expect(find.text('Spazieren, 35\u00a0min'), findsOneWidget);
      await close(tester);
    });

    testWidgets('ausgeblendet steht nirgends mehr eine Zahl, die Linien bleiben', (tester) async {
      worn();
      await open(tester);
      await tap(tester, find.text('Zahlen ausblenden'));
      expect(find.text(numbersHidden), findsOneWidget);
      expect(texts(tester).where((t) => t.contains('etwa') || t.contains('Schläge')), isEmpty);
      expect(find.byType(PulseChart), findsNWidgets(2));
      await takePicture(tester, 'ohne-zahlen');
      await tap(tester, find.text('Spazieren, 35\u00a0min'));
      expect(find.textContaining('Puls im Schnitt'), findsNothing);
      await close(tester);
      await sleepPage(tester);
      expect(find.textContaining('im Schlaf etwa'), findsNothing);
      expect(find.text(looseWatch), findsNothing);
      expect(await run(tester, () => db.beatAsleep(daysBefore(day, 7), daysBefore(day, 1))), isNull);
      await close(tester);
      await open(tester);
      await tap(tester, find.text('Zahlen zeigen'));
      expect(find.textContaining('Heute am Tag etwa'), findsOneWidget);
      await close(tester);
    });

    testWidgets('TalkBack hört zur Linie einen Satz, ausgeblendet ohne die Zahlen', (tester) async {
      final semantics = tester.ensureSemantics();
      worn();
      await open(tester);
      expect(find.bySemanticsLabel(RegExp('^Werte an')), findsNothing);
      await tap(tester, find.text('Zahlen ausblenden'));
      expect(find.bySemanticsLabel('Werte an 7 von 7 Tagen. Die Zahlen sind ausgeblendet.'), findsOneWidget);
      await tap(tester, find.text('30 Tage'));
      expect(find.bySemanticsLabel('Werte an 11 von 30 Tagen. Die Zahlen sind ausgeblendet.'), findsOneWidget);
      await close(tester);
      semantics.dispose();
    });

    testWidgets('mit Zahlen, aber zu wenig für „meist“, sagt TalkBack trotzdem etwas zur Linie', (tester) async {
      final semantics = tester.ensureSemantics();
      source.quarters = [
        for (final back in const [3, 12, 13]) ...wornDay(daysBefore(day, back)),
      ];
      await open(tester);
      expect(find.bySemanticsLabel(RegExp(r'^Werte an \d von 7 Tagen\.$')), findsOneWidget);
      await close(tester);
      semantics.dispose();
    });

    testWidgets('die Kachel nennt nie eine Messzahl', (tester) async {
      worn();
      await run(tester, daily.refresh);
      expect(await run(tester, () => moveStatus(db, now: now)), 'Zuletzt: Spazieren heute');
      expect(await run(tester, () => moveStatus(db, now: berlin('2026-12-11', 9))), 'Zuletzt: Spazieren am Dienstag');
      expect(
        await run(tester, () => moveStatus(db, now: berlin('2026-12-20', 9))),
        'Zuletzt: Spazieren am 8.\u00a0Dezember',
      );
      await run(tester, () => db.savePrefs(const SettingsCompanion(pulseOn: Value(false))));
      expect(await run(tester, () => moveStatus(db, now: now)), 'Aus');
    });
  });

  group('wenig Werte', () {
    testWidgets('von heute noch nichts: gestern mit seiner Linie', (tester) async {
      source.quarters = wornDays(day, 5);
      await open(tester);
      expect(
        find.textContaining('Von heute ist noch nichts da, das kommt von allein. Gestern am Tag etwa'),
        findsOneWidget,
      );
      expect(find.text('Schläge in der Minute. Gestern'), findsOneWidget);
      expect(find.textContaining('Stand'), findsNothing);
      expect(lines(tester).first.nonNulls.length, greaterThan(12));
      await takePicture(tester, 'gestern');
      await close(tester);
    });

    testWidgets('um 01:10, die Uhr erst ab 20 Uhr am Arm: „noch wenig da“, ohne Zahl und Stand von heute', (
      tester,
    ) async {
      now = berlin('2026-12-09', 1, 10);
      source.quarters = [
        ...wornDays(day, 5),
        for (var h = 20; h < 24; h++) ...hour(day, h, [74]),
      ];
      await open(tester);
      expect(find.textContaining('Von heute ist noch wenig da'), findsOneWidget);
      expect(find.textContaining('Heute am Tag'), findsNothing);
      expect(find.textContaining('Stand'), findsNothing);
      await close(tester);
    });

    testWidgets('heute und gestern fast nichts: die Uhr lag wohl am Ladegerät', (tester) async {
      source.quarters = [
        ...hour(daysBefore(day, 1), 11, [80]),
        ...hour(day, 9, [77]),
      ];
      await open(tester);
      expect(find.text(littleNow), findsOneWidget);
      expect(find.textContaining('etwa'), findsNothing);
      expect(lines(tester).single.nonNulls, [77]);
      await takePicture(tester, 'einzelner-wert');
      await close(tester);
    });

    testWidgets('nur Puls aus Trainings sieht genauso ordentlich aus', (tester) async {
      source
        ..quarters = [
          for (final (back, h, bpm) in const [(0, 10, 104), (1, 17, 121), (3, 15, 98)])
            ...hour(daysBefore(day, back), h, [bpm]),
        ]
        ..sessions = [move(day, 10, 5, 35), move(daysBefore(day, 1), 17, 40, 75, kind: 8)];
      await open(tester);
      expect(find.byType(PulseChart), findsOneWidget);
      expect(tester.takeException(), isNull);
      await takePicture(tester, 'nur-training');
      await close(tester);
    });
  });

  group('Zustände', () {
    testWidgets('nie gefragt: ein Knopf, der nur nach diesem Bereich fragt', (tester) async {
      source
        ..rights = {}
        ..grants = bodyKinds;
      worn();
      await open(tester);
      expect(find.text(inviteText), findsOneWidget);
      expect(find.text(inviteHow), findsOneWidget);
      expect(find.text(justNumbers), findsNothing);
      await takePicture(tester, 'nie-gefragt');
      await tap(tester, find.text('Von der Uhr holen'));
      expect(source.asked, [bodyKinds]);
      expect(find.text(inviteText), findsNothing);
      expect(find.textContaining('Heute am Tag etwa'), findsOneWidget);
      await close(tester);
    });

    testWidgets('alles abgelehnt: erst „Erlauben“, nach dem zweiten Nein geht es nach Android', (tester) async {
      source.rights = {};
      await open(tester);
      await tap(tester, find.text('Von der Uhr holen'));
      expect(find.text('Kriegich darf deinen Puls und dein Training noch nicht lesen.'), findsOneWidget);
      await tap(tester, find.text('Erlauben'));
      expect(find.textContaining(askNoMore), findsOneWidget);
      await takePicture(tester, 'abgelehnt');
      await tap(tester, find.text('In Android öffnen'));
      expect(health.calls, ['settings']);
      await close(tester);
    });

    for (final (gap, text) in [
      (DailyKind.pulse, 'Kriegich darf deinen Puls noch nicht lesen.'),
      (DailyKind.workouts, 'Kriegich darf dein Training noch nicht lesen.'),
    ]) {
      testWidgets('es fehlt nur $gap, der Rest steht da', (tester) async {
        worn();
        source.rights = {...bodyKinds}..remove(gap);
        await open(tester);
        expect(find.text(text), findsOneWidget);
        expect(find.text('Erlauben'), findsOneWidget);
        expect(find.textContaining('Spazieren, 35'), gap == DailyKind.pulse ? findsOneWidget : findsNothing);
        expect(find.textContaining('Heute am Tag'), gap == DailyKind.pulse ? findsNothing : findsOneWidget);
        await close(tester);
      });
    }

    testWidgets('fehlt nur der Sauerstoff, steht das allein unter „Woher kommt das?“', (tester) async {
      worn();
      source
        ..rights = {DailyKind.pulse, DailyKind.workouts}
        ..grants = {DailyKind.oxygen};
      await open(tester);
      expect(find.textContaining('noch nicht lesen'), findsNothing);
      await tap(tester, find.text('Woher kommt das?'));
      expect(find.text('Kriegich darf deinen Sauerstoff noch nicht lesen.'), findsOneWidget);
      await takePicture(tester, 'woher');
      await tap(tester, find.text('Erlauben'));
      expect(source.asked, [
        {DailyKind.oxygen},
      ]);
      expect(find.textContaining('noch nicht lesen'), findsNothing);
      await tap(tester, find.text('Health Connect öffnen'));
      expect(health.calls, ['settings']);
      await close(tester);
    });

    for (final (phone, text, button, call) in const [
      (HealthState.missing, 'Auf diesem Handy gibt es Health Connect nicht.', null, null),
      (HealthState.outdated, 'Health Connect fehlt oder ist zu alt.', 'Im Play Store öffnen', 'store'),
    ]) {
      testWidgets(text, (tester) async {
        source.phone = phone;
        await open(tester);
        expect(find.text(text), findsOneWidget);
        expect(find.text('Von der Uhr holen'), findsNothing);
        if (button != null) await tap(tester, find.text(button));
        expect(health.calls, [?call]);
        await close(tester);
      });
    }

    testWidgets('noch nie etwas da: jedes Öffnen der Seite liest, danach nicht mehr', (tester) async {
      await open(tester);
      expect(find.text(nothingEver), findsOneWidget);
      await close(tester);
      worn();
      await open(tester);
      expect(find.textContaining('Heute am Tag etwa'), findsOneWidget);
      await close(tester);
      source.read.clear();
      await open(tester);
      expect(source.read, isEmpty);
      await close(tester);
    });

    testWidgets('erlaubt, aber noch nie etwas da: „So geht es“ öffnet die Anleitung', (tester) async {
      await open(tester);
      expect(find.text(nothingEver), findsOneWidget);
      await tap(tester, find.text('So geht es'));
      expect(find.text(howHeading), findsOneWidget);
      await close(tester);
    });

    testWidgets('Training da, kein Puls', (tester) async {
      source.sessions = [move(day, 10, 5, 35)];
      await open(tester);
      expect(find.text(noBeatEver), findsOneWidget);
      expect(find.text('Diese Woche einmal, 35\u00a0min.'), findsOneWidget);
      await close(tester);
    });

    testWidgets('das Lesen scheitert: was da ist, bleibt, und es geht noch mal', (tester) async {
      worn();
      await run(tester, daily.refresh);
      source.broken.add(DailyKind.pulse);
      await run(tester, () => daily.refresh(soon: true));
      await open(tester);
      expect(find.text(readFailed), findsOneWidget);
      expect(find.textContaining('Heute am Tag etwa'), findsOneWidget);
      await takePicture(tester, 'fehler');
      source.broken.clear();
      await tap(tester, find.text('Noch mal versuchen'));
      expect(find.text(readFailed), findsNothing);
      expect(find.text(readingNow), findsNothing);
      await close(tester);
    });

    testWidgets('Bereich aus: ein Schalter, und an liest er gleich', (tester) async {
      worn();
      await run(tester, () => db.savePrefs(const SettingsCompanion(pulseOn: Value(false))));
      await open(tester);
      expect(find.text(pulseOff), findsOneWidget);
      expect(source.read, isEmpty);
      await tap(tester, find.byType(Switch));
      expect(find.textContaining('Heute am Tag etwa'), findsOneWidget);
      await close(tester);
    });

    testWidgets('gleich nach dem Einschalten geht jeder Knopf, auch wenn das Lesen hängt', (tester) async {
      worn();
      await run(tester, daily.refresh);
      await run(tester, () => db.savePrefs(const SettingsCompanion(pulseOn: Value(false))));
      await open(tester);
      source.hold = Completer();
      await tap(tester, find.byType(Switch));
      expect(daily.reading, isTrue);
      await tap(tester, find.text('Spazieren, 35\u00a0min'));
      expect(find.text('Zählt nicht'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await calm(tester);
      await tap(tester, find.text('Zahlen ausblenden'));
      expect(find.text(numbersHidden), findsOneWidget);
      source.hold!.complete();
      await calm(tester);
      expect(daily.reading, isFalse);
      await close(tester);
    });

    testWidgets('die Seite ist schon zu, wenn das Lesen fertig wird', (tester) async {
      worn();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: PulseScreen(db: db, daily: daily, now: () => now),
        ),
      );
      await close(tester);
      await calm(tester);
      expect(tester.takeException(), isNull);
    });
  });

  group('Seite „Schlaf“', () {
    testWidgets('zwei Zeilen unter der Herkunft, nur bei „Letzte Nacht“', (tester) async {
      worn();
      await run(tester, daily.refresh);
      await sleepPage(tester);
      expect(find.text('Puls im Schlaf etwa\u00a056'), findsOneWidget);
      expect(find.text('Sauerstoff im Schlaf etwa\u00a095\u00a0%'), findsOneWidget);
      expect(find.text(looseWatch), findsOneWidget);
      await takePicture(tester, 'schlaf');
      await close(tester);
    });

    testWidgets('fehlt ein Wert, fehlt seine Zeile; Bereich aus nimmt beide weg', (tester) async {
      worn();
      source.quarters = [];
      await run(tester, daily.refresh);
      await sleepPage(tester);
      expect(find.textContaining('Puls im Schlaf'), findsNothing);
      expect(find.textContaining('Sauerstoff im Schlaf'), findsOneWidget);
      await run(tester, () => db.savePrefs(const SettingsCompanion(pulseOn: Value(false))));
      await calm(tester);
      expect(find.textContaining('Sauerstoff im Schlaf'), findsNothing);
      await close(tester);
    });
  });
}
