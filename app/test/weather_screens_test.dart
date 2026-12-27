import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/settings/look_screen.dart';
import 'package:schritt/features/today/day_cover.dart';
import 'package:schritt/features/today/today_screen.dart';
import 'package:schritt/main.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/src/rust/api/weather.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/weather/weather.dart';

import 'fakes.dart';

const Place goettingen = (name: 'Göttingen', region: 'Niedersachsen', country: 'Deutschland', lat: 51.5, lon: 9.9);
const Place berg = (name: 'Göttingen', region: '', country: 'Österreich', lat: 47.1, lon: 13.2);

void main() {
  late AppDb db;
  late FakeNotifier notifier;
  late FakeWeather service;
  late Weather weather;
  late DateTime clock;
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const storage = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  final store = <String, String>{};

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    final figtree = FontLoader('Figtree');
    for (final cut in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) {
      figtree.addFont(rootBundle.load('assets/fonts/Figtree-$cut.ttf'));
    }
    await figtree.load();
  });

  setUp(() async {
    store.clear();
    messenger.setMockMethodCallHandler(storage, (call) async {
      final args = call.arguments as Map;
      if (call.method == 'read') return store[args['key']];
      store[args['key'] as String] = args['value'] as String;
      return null;
    });
    db = await bareDb();
    notifier = FakeNotifier();
    service = FakeWeather()..places = const [goettingen, berg];
    clock = DateTime(2026, 12, 8, 10);
    weather = Weather(service, now: () => clock);
    rootBundle.clear();
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(storage, null);
    return db.close();
  });

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  group('Einstellungen', () {
    Future<void> show(WidgetTester tester, {Brightness brightness = Brightness.light}) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(brightness),
          home: LookScreen(db: db, weather: weather),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> search(WidgetTester tester, String name) async {
      await tester.enterText(find.byType(TextField).last, name);
      await tester.pump();
      await tester.tap(find.text('Suchen'));
      await tester.pump();
    }

    testWidgets('Ort suchen, wählen, entfernen', (tester) async {
      final semantics = tester.ensureSemantics();
      await show(tester);
      expect(find.textContaining('Noch kein Ort.'), findsOneWidget);

      await tester.tap(find.text('Ort fürs Wetter'));
      await tester.pumpAndSettle();
      expect(find.text('Ort entfernen'), findsNothing);
      expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Suchen')).onPressed, isNull);
      await tester.enterText(find.byType(TextField).last, ' Göttingen ');
      await tester.pumpAndSettle();
      expect(service.searched, isEmpty);

      await search(tester, ' Göttingen ');
      await tester.pumpAndSettle();
      expect(service.searched, ['Göttingen']);
      final hit = find.semantics.byLabel(RegExp('Göttingen\nNiedersachsen, Deutschland'));
      expect(hit.evaluate().single, isSemantics(hasTapAction: true));
      expect(find.text('Österreich'), findsOneWidget);

      await tester.tap(find.text('Niedersachsen, Deutschland'));
      await tester.pumpAndSettle();
      expect(find.text('Göttingen, Niedersachsen'), findsOneWidget);
      expect(weather.place, goettingen);
      expect(service.asked, [goettingen]);

      await tester.tap(find.text('Ort fürs Wetter'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ort entfernen'));
      await tester.pumpAndSettle();
      expect(weather.place, isNull);
      expect(find.textContaining('Noch kein Ort.'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('Zustände als liveRegion, nur die letzte Suche zählt', (tester) async {
      final semantics = tester.ensureSemantics();
      await show(tester);
      await tester.tap(find.text('Ort fürs Wetter'));
      await tester.pumpAndSettle();
      void says(String text) => expect(find.semantics.byLabel(text).evaluate().single, isSemantics(isLiveRegion: true));

      final late = service.hold = Completer();
      await search(tester, 'Göttingen');
      says('Sucht …');

      service
        ..hold = null
        ..places = const [];
      await search(tester, 'Qwxyzzz');
      await tester.pumpAndSettle();
      says('Kein Ort gefunden.');
      late.complete();
      await tester.pumpAndSettle();
      expect(find.text('Österreich'), findsNothing);
      says('Kein Ort gefunden.');

      service.broken = true;
      await search(tester, 'Göttingen');
      await tester.pumpAndSettle();
      says('Die Suche hat nicht geklappt. Versuch es später noch mal.');
      semantics.dispose();
    });

    testWidgets('eine Antwort nach dem Schließen stört nicht', (tester) async {
      await show(tester);
      await tester.tap(find.text('Ort fürs Wetter'));
      await tester.pumpAndSettle();
      final late = service.hold = Completer();
      await search(tester, 'Göttingen');
      Navigator.pop(tester.element(find.text('Suchen')));
      await tester.pumpAndSettle();
      late.complete();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('Schalter aus: Ort und Quellen sind weg, in die Datenbank geht nichts', (tester) async {
      await show(tester);
      final before = (await tester.runAsync(db.prefs))!;
      await tester.tap(find.text('Wetterfoto'));
      await tester.pumpAndSettle();
      expect(weather.on, isFalse);
      expect(find.text('Ort fürs Wetter'), findsNothing);
      expect(find.text('Orte: GeoNames'), findsNothing);
      expect((await tester.runAsync(db.prefs))!, before);
      expect(jsonDecode(store['weather']!)['on'], isFalse);
    });

    testWidgets('Quellen sind echte Links', (tester) async {
      final semantics = tester.ensureSemantics();
      final opened = <String>[];
      const channel = MethodChannel('plugins.flutter.io/url_launcher');
      messenger.setMockMethodCallHandler(channel, (call) async {
        opened.add((call.arguments as Map)['url'] as String);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await show(tester);
      for (final text in ['Wetter: Open-Meteo.com', 'Orte: GeoNames']) {
        expect(find.semantics.byLabel(text).evaluate().single, isSemantics(isLink: true, hasTapAction: true));
        await tester.tap(find.text(text));
        await tester.pump();
      }
      expect(opened, ['https://open-meteo.com/', 'https://www.geonames.org/']);
      semantics.dispose();
    });

    for (final brightness in Brightness.values) {
      for (final scale in [1.0, 2.0]) {
        testWidgets('Tippflächen und Namen: ${brightness.name}, Schrift $scale', (tester) async {
          tester.view.physicalSize = const Size(1080, 2340);
          tester.view.devicePixelRatio = 2.75;
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.view.reset);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          final semantics = tester.ensureSemantics();
          await weather.setPlace(goettingen);
          await show(tester, brightness: brightness);
          Future<void> meets() async {
            await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
            await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          }

          await tester.ensureVisible(find.text('Orte: GeoNames'));
          await tester.pumpAndSettle();
          await meets();
          await tester.ensureVisible(find.text('Ort fürs Wetter'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Ort fürs Wetter'));
          await tester.pumpAndSettle();
          await search(tester, 'Göttingen');
          await tester.pumpAndSettle();
          await meets();
          expect(tester.takeException(), isNull);
          semantics.dispose();
        });
      }
    }
  });

  group('Heute', () {
    Future<void> show(WidgetTester tester, {FakeUnlocker? unlocker}) async {
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(onboarded: Value(true))));
      final cal = FakeCalendars();
      final replanner = Replanner(db, notifier, cal)..start();
      addTearDown(replanner.dispose);
      await tester.pumpWidget(
        SchrittApp(
          db: db,
          notifier: notifier,
          calendars: cal,
          replanner: replanner,
          unlocker: unlocker ?? FakeUnlocker(),
          weather: weather,
          now: () => clock,
        ),
      );
      await settle(tester);
    }

    Future<void> away(WidgetTester tester, Duration gone) async {
      for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      clock = clock.add(gone);
      for (final state in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await settle(tester);
    }

    // drift schließt den Einstellungs-Stream der Wurzel per Timer, der muss vor Testende laufen
    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    }

    Photo? photo(WidgetTester tester) => tester.widget<DayCover>(find.byType(DayCover)).scene?.photo;

    void remember({bool on = true}) => store['weather'] = jsonEncode({
      'on': on,
      'place': {'name': 'Göttingen', 'region': '', 'country': '', 'lat': 51.5, 'lon': 9.9},
      'sun': <Object>[],
    });

    testWidgets('ein Abruf plant nichts neu', (tester) async {
      remember();
      service.hold = Completer();
      await show(tester);
      expect(service.asked, hasLength(1));
      expect(photo(tester), Photo.winter);
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);
      final before = notifier.runs;

      service.hold!.complete();
      await settle(tester);
      // der Planer wartet nach einer Änderung in der Datenbank eine halbe Sekunde
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);
      expect(photo(tester), Photo.fog);
      expect(notifier.runs, before);

      // Gegenprobe: ein Schreiben in settings plant neu
      await tester.runAsync(() => db.setGoal(2, '2026-12-08'));
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);
      expect(notifier.runs, greaterThan(before));
      await close(tester);
    });

    testWidgets('Schalter aus zeigt auch bei langsamem Speicher nie ein Foto', (tester) async {
      remember(on: false);
      messenger.setMockMethodCallHandler(storage, (call) async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        return (call.arguments as Map)['key'] == 'weather' ? store['weather'] : null;
      });
      final seen = <Photo?>{};
      await show(tester);
      for (var i = 0; i < 30; i++) {
        if (find.byType(DayCover).evaluate().isNotEmpty) seen.add(photo(tester));
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(seen, {null});
      await close(tester);
    });

    testWidgets('hängt der Speicher, steht Heute trotzdem da', (tester) async {
      messenger.setMockMethodCallHandler(storage, (_) => Completer<Object?>().future);
      await show(tester);
      await tester.pump(const Duration(milliseconds: 300));
      await settle(tester);
      expect(find.descendant(of: find.byType(TodayScreen), matching: find.text('Heute')), findsOneWidget);
      expect(photo(tester), Photo.winter);
      await close(tester);
    });

    testWidgets('Rückkehr fragt nach einer Stunde wieder, unter der Sperre erst nach dem Entsperren', (tester) async {
      remember();
      await show(tester, unlocker: FakeUnlocker(on: true));
      expect(service.asked, hasLength(1));
      await away(tester, const Duration(minutes: 4));
      expect(service.asked, hasLength(1));

      await away(tester, const Duration(hours: 2));
      expect(service.asked, hasLength(1));
      await tester.tap(find.text('Entsperren'));
      await settle(tester);
      expect(service.asked, hasLength(2));
      await close(tester);
    });

    testWidgets('Schalter aus: Apricot-Fläche und keine Anfrage', (tester) async {
      remember(on: false);
      await show(tester);
      expect(photo(tester), isNull);
      expect(service.asked, isEmpty);
      expect(find.byType(TodayScreen), findsOneWidget);
      await close(tester);
    });
  });
}
