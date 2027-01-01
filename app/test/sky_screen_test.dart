import 'dart:async' show scheduleMicrotask;
import 'dart:io' show Directory;

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/shell/photos.dart';
import 'package:schritt/features/shell/section_card.dart';
import 'package:schritt/features/shell/shell.dart';
import 'package:schritt/features/sky/sky.dart';
import 'package:schritt/features/sky/sky_screen.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/src/rust/api/sky.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/weather/weather.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'keystore.dart';
import 'pictures.dart';

const Place kassel = (name: 'Kassel', region: 'Hessen', country: 'Deutschland', lat: 51.3, lon: 9.5);
const Place newYork = (name: 'New York', region: 'New York', country: 'USA', lat: 40.7, lon: -74.0);
const Place tromso = (name: 'Tromsø', region: 'Troms', country: 'Norwegen', lat: 69.6, lon: 18.9);

class _Clouded extends PlacedWeather {
  _Clouded(super.at, this.cover, this.clock);

  int? cover;
  final DateTime clock;

  @override
  ({List<CloudHour> hours, int fetchedAt})? get clouds => switch (cover) {
    null => null,
    final cover => (
      hours: [
        for (var hour = 0; hour < 48; hour++)
          CloudHour(atMs: (clock.millisecondsSinceEpoch ~/ 3600000 + hour) * 3600000, cover: cover),
      ],
      fetchedAt: clock.millisecondsSinceEpoch,
    ),
  };

  void turn(int? now) {
    cover = now;
    notifyListeners();
  }
}

// neue Wolken, gleich nachdem die alten gelesen sind
class _Overtaken extends _Clouded {
  _Overtaken(Place at, DateTime clock) : super(at, 20, clock);

  @override
  ({List<CloudHour> hours, int fetchedAt})? get clouds {
    if (cover == 20) scheduleMicrotask(() => turn(95));
    return super.clouds;
  }
}

// gezeigt wird die Uhr des Geräts, die Sätze unten stehen in Berliner Zeit
final _inBerlin = DateTime(2027, 7).timeZoneOffset.inHours == 2;

const _view = 'Dafür brauchst du freie Sicht.';

class _Shaky extends DatedDb {
  _Shaky() : super(NativeDatabase.memory());

  var broken = true;

  @override
  Future<Setting> prefs() async => broken ? throw StateError('kaputt') : await super.prefs();
}

void main() {
  late DatedDb db;
  late DateTime clock;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    rootBundle.clear();
    db = await bareDb();
    await db.savePrefs(const SettingsCompanion(skyOn: Value(true), timeZone: Value('Europe/Berlin')));
    clock = berlin('2027-05-12', 18);
  });
  tearDown(() => db.close());

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pumpAndSettle();
    }
  }

  void phone(WidgetTester tester, {double scale = 1, double height = 1500}) {
    tester.view
      ..physicalSize = Size(360, height)
      ..devicePixelRatio = 1
      ..padding = const FakeViewPadding(top: 28, bottom: 24);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
  }

  Future<void> show(
    WidgetTester tester, {
    Weather? weather,
    double scale = 1,
    double height = 1500,
    Brightness look = Brightness.light,
  }) async {
    phone(tester, scale: scale, height: height);
    await tester.pumpWidget(
      RepaintBoundary(
        key: pictureFrame,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildTheme(look),
          home: SkyScreen(key: UniqueKey(), db: db, weather: weather, now: () => clock),
        ),
      ),
    );
    await tester.runAsync(
      () => precacheImage(AssetImage(headPhoto('himmel', DateTime.now())), tester.element(find.byType(SkyScreen))),
    );
    await settle(tester);
  }

  SkyAsk ask(DateTime at) => SkyAsk(
    nowMs: at.millisecondsSinceEpoch,
    timeZone: 'Europe/Berlin',
    dayStartMin: 240,
    lat: kassel.lat,
    lon: kassel.lon,
    clouds: const [],
  );

  test('jeder Satz nennt höchstens eine Uhrzeit, nie von wann bis wann', () {
    final hour = RegExp(r'\d\d:\d\d|\d+\u00a0Uhr|Mitternacht');
    for (var at = DateTime(2027, 1, 1, 13); at.year < 2030; at = DateTime(at.year, at.month, at.day + 3, at.hour)) {
      for (final now in [at, at.add(const Duration(hours: 7)), at.add(const Duration(hours: 12))]) {
        final night = skyNight(ask: ask(now))!;
        final said = [
          skyLead(night, now),
          ...skyNotes(night, now),
          ...compassNotes(night, now),
          for (final spot in skySpots(night, now)) spot.text,
          if (skySunEclipse(ask: ask(now)) case final sun?) sunEclipseText(sun, now),
        ];
        for (final text in said) {
          expect(hour.allMatches(text).length, lessThan(2), reason: '$now $text');
          expect(text, isNot(contains('null')));
        }
      }
    }
  });

  test('Kachel: höchstens zwei Namen, sonst Sterne, Wolken oder „Aus“', () async {
    Future<String> at(String day, {Weather? weather}) =>
        skyStatus(db, weather: weather ?? PlacedWeather(kassel), now: berlin(day, 18));
    expect(await at('2027-05-12'), 'Mond und Jupiter');
    expect(await at('2027-02-17'), 'Mond und Jupiter');
    expect(await at('2027-07-31'), 'Sterne');
    expect(await at('2027-06-21', weather: PlacedWeather(tromso)), 'Bleibt hell');
    expect(await at('2027-05-12', weather: PlacedWeather(newYork)), 'Mondphase');
    expect(await at('2027-05-12', weather: _Clouded(kassel, 95, berlin('2027-05-12', 18))), 'Wohl bewölkt');
    await db.savePrefs(const SettingsCompanion(skyOn: Value(false)));
    expect(await at('2027-05-12'), 'Aus');
  });

  test('Merkur steht nur in seiner Zeile, nie im ersten Satz oder auf der Kachel', () {
    final now = berlin('2030-04-04', 17);
    final night = skyNight(ask: ask(now))!;
    expect(night.planets.map((p) => p.planet), contains(Wanderer.mercury));
    expect([skyShort(night), skyLead(night, now), ...skyNotes(night, now)].join(), isNot(contains('Merkur')));
    expect(skySpots(night, now).map((spot) => spot.name), contains('Merkur'));
  });

  test('Mond: kommt noch, war schon da oder kommt gar nicht', () {
    for (final (at, said) in [
      (berlin('2027-08-02', 9), 'Neumond, am Abend nicht zu sehen.'),
      (berlin('2027-08-03', 1), 'Neumond, heute Nacht nicht zu sehen.'),
      (berlin('2027-01-03', 2), 'Sichel, abnehmend. Geht gegen 04:45 im Südosten auf.'),
      (berlin('2027-01-02', 20), 'Sichel, abnehmend. Geht erst nach Mitternacht auf.'),
      (berlin('2027-01-10', 17), 'Sichel, zunehmend. Tief im Südwesten, ab etwa 17:15, nicht den ganzen Abend. $_view'),
      (berlin('2027-01-10', 18, 30), 'Sichel, zunehmend. Heute Abend nicht mehr zu sehen.'),
      (berlin('2027-01-11', 1), 'Sichel, zunehmend. Heute Nacht nicht mehr zu sehen.'),
    ]) {
      expect(skySpots(skyNight(ask: ask(at))!, at).first.text, said, reason: '$at');
    }
  }, skip: !_inBerlin);

  testWidgets('klarer Abend: erster Satz, Zeilen, Quellen', (tester) async {
    for (final (name, look, scale) in [
      ('klar-hell', Brightness.light, 1.0),
      ('klar-dunkel', Brightness.dark, 1.0),
      ('klar-200', Brightness.light, 2.0),
      ('klar-200-dunkel', Brightness.dark, 2.0),
    ]) {
      await show(
        tester,
        weather: _Clouded(kassel, 10, clock),
        look: look,
        scale: scale,
        height: scale == 1 ? 1300 : 2900,
      );
      expect(tester.takeException(), isNull, reason: name);
      expect(find.text('Der Mond steht heute dicht bei Jupiter.'), findsOneWidget);
      expect(
        find.text('Sterne siehst du heute erst gegen 22:15. Der Mond und Jupiter sind schon vorher da.'),
        findsOneWidget,
      );
      expect(find.text('Es wird wohl klar.'), findsOneWidget);
      expect(find.text('Halbmond, zunehmend. Hoch im Südwesten, ab etwa 21:45.'), findsOneWidget);
      expect(find.text('Gerechnet für Kassel.'), findsOneWidget);
      expect(find.text('Wetter: Open-Meteo, CC BY 4.0'), findsOneWidget);
      expect(find.textContaining('International Meteor'), findsNothing);
      await takePicture(tester, name);
    }
    await tester.tap(find.text('So findest du die Richtung'));
    await settle(tester);
    expect(find.text('Die Sonne geht heute im Nordwesten unter.'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await takePicture(tester, 'klar-200-richtung');
  }, skip: !_inBerlin);

  testWidgets('TalkBack hört Name und Satz zusammen, Karten haben eine Überschrift', (tester) async {
    final handle = tester.ensureSemantics();
    await show(tester, weather: PlacedWeather(kassel));
    expect(
      tester.getSemantics(find.text('Jupiter')),
      isSemantics(label: 'Jupiter\nHoch im Südwesten, ab etwa 21:45. Er ist heller als jeder Stern.'),
    );
    for (final heading in ['Heute Abend', 'Wo du hinschaust']) {
      expect(tester.getSemantics(find.text(heading)), isSemantics(label: heading, isHeader: true));
    }
    handle.dispose();
  }, skip: !_inBerlin);

  testWidgets('bewölkt: Wolken zuerst, keine Sterne ab, andere Überschrift; neue Wolken kommen sofort an', (
    tester,
  ) async {
    final weather = _Clouded(kassel, 95, clock);
    await show(tester, weather: weather);
    expect(find.text('Heute ist es wohl bewölkt.'), findsOneWidget);
    expect(find.text('Über den Wolken stehen der Mond, Jupiter und Mars.'), findsOneWidget);
    expect(find.text('Das steht über den Wolken'), findsOneWidget);
    expect(find.textContaining('Sterne siehst du'), findsNothing);
    await takePicture(tester, 'bewoelkt');

    weather.turn(50);
    await settle(tester);
    expect(find.text('Mal Wolken, mal Lücken.'), findsOneWidget);
    expect(find.text('Wo du hinschaust'), findsOneWidget);
    weather.turn(null);
    await settle(tester);
    expect(find.textContaining('Wolken'), findsNothing);
    expect(find.textContaining('Open-Meteo'), findsNothing);
  });

  testWidgets('Sonnenfinsternis: der Schutzhinweis steht Wort für Wort und immer da', (tester) async {
    const safety =
        'Schau die ganze Zeit nur durch eine geprüfte Sonnenfinsternis-Brille (ISO 12312-2) ohne Kratzer und Risse. '
        'Eine Sonnenbrille reicht nicht. Schau nie durch Kamera, Fernglas oder Fernrohr, auch nicht mit der Brille.';
    for (final (name, at, scale, said) in [
      (
        'sonne-vorher',
        berlin('2027-07-31', 9),
        1.0,
        'Am Montag schiebt sich der Mond vor einen Teil der Sonne, gegen 11:15 am weitesten.',
      ),
      (
        'sonne-heute-200',
        berlin('2027-08-02', 9),
        2.0,
        'Heute schiebt sich der Mond vor einen Teil der Sonne, gegen 11:15 am weitesten.',
      ),
      (
        'sonne-danach',
        berlin('2027-08-02', 11, 30),
        1.0,
        'Heute schiebt sich der Mond vor einen Teil der Sonne. Am weitesten war er gegen 11:15 davor.',
      ),
      (
        'sonne-tief-200',
        berlin('2036-08-21', 12),
        2.0,
        'Heute schiebt sich der Mond vor einen Teil der Sonne, gegen 20\u00a0Uhr am weitesten. $_view',
      ),
      (
        'sonne-tief-danach',
        berlin('2036-08-21', 20, 10),
        1.0,
        'Heute schiebt sich der Mond vor einen Teil der Sonne. Am weitesten war er gegen 20\u00a0Uhr davor.',
      ),
    ]) {
      clock = at;
      await show(tester, weather: PlacedWeather(kassel), scale: scale, height: scale == 1 ? 1500 : 3200);
      final hint = find.text(safety);
      expect(hint, findsOneWidget, reason: name);
      expect(find.ancestor(of: hint, matching: find.byType(ExpansionTile)), findsNothing);
      final (first, then) = (tester.widget<Text>(find.text(said)), tester.widget<Text>(hint));
      expect(then.style, first.style);
      expect((then.maxLines, then.overflow), (null, null));
      expect(tester.getTopLeft(hint).dy, greaterThan(tester.getBottomLeft(find.text(said)).dy));
      final card = find.widgetWithText(SectionCard, 'Sonnenfinsternis');
      expect(find.descendant(of: card, matching: find.byType(Text)), findsNWidgets(3));
      expect(tester.getTopLeft(card).dy, lessThan(tester.getTopLeft(find.text('Heute Abend')).dy));
      expect(find.text("Eclipse Predictions by Fred Espenak, NASA's GSFC"), findsOneWidget);
      expect(tester.takeException(), isNull);
      await takePicture(tester, name);
    }
    clock = berlin('2027-08-03', 9);
    await show(tester, weather: PlacedWeather(kassel));
    expect(find.text('Sonnenfinsternis'), findsNothing);
  }, skip: !_inBerlin);

  testWidgets('Mondfinsternis und Sternschnuppen nennen ihre Quelle', (tester) async {
    clock = berlin('2028-12-31', 17);
    await show(tester, weather: PlacedWeather(kassel));
    expect(
      find.text(
        'Heute wandert der Mond durch den Schatten der Erde. Am dunkelsten ist er gegen 17:45. '
        'Dann schimmert er rötlich.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Espenak'), findsOneWidget);
    await takePicture(tester, 'mondfinsternis');

    clock = berlin('2028-12-13', 18);
    await show(tester, weather: PlacedWeather(kassel));
    expect(find.text('Heute Nacht gibt es mehr Sternschnuppen als sonst, die Geminiden.'), findsOneWidget);
    expect(find.textContaining('Such dir eine dunkle Ecke'), findsOneWidget);
    expect(find.textContaining('International Meteor'), findsOneWidget);

    clock = berlin('2027-12-14', 18);
    await show(tester, weather: PlacedWeather(kassel));
    expect(find.text('Zu sehen sind der Mond und Saturn.'), findsOneWidget);
    expect(find.textContaining('Der Mond ist aber so hell'), findsOneWidget);
  }, skip: !_inBerlin);

  testWidgets('ohne Ort: Mitte von Deutschland, „Ort suchen“ öffnet das Blatt, danach steht er da', (tester) async {
    final weather = PlacedWeather();
    await show(tester, weather: weather);
    expect(find.text(noPlace), findsOneWidget);
    expect(find.text('Jupiter'), findsOneWidget);
    await takePicture(tester, 'ohne-ort');
    await tester.tap(find.text('Ort suchen'));
    await settle(tester);
    expect(find.text('Ort fürs Wetter'), findsOneWidget);
    await tester.tapAt(const Offset(20, 40));
    await settle(tester);
    await weather.setPlace(kassel);
    await settle(tester);
    expect(find.text('Gerechnet für Kassel.'), findsOneWidget);
    expect(find.text('Ort ändern'), findsOneWidget);
  });

  testWidgets('andere Zeitzone ohne Ort oder Ort weit weg: nur Mond und Sternschnuppen', (tester) async {
    await show(tester, weather: PlacedWeather(newYork));
    expect(find.text(farPlace), findsOneWidget);
    expect(find.text('Sichel, zunehmend.'), findsOneWidget);
    expect(find.text('Jupiter'), findsNothing);
    await takePicture(tester, 'ort-weit-weg');

    clock = berlin('2028-12-13', 22);
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(timeZone: Value('America/New_York'))));
    await show(tester, weather: PlacedWeather());
    expect(find.text(needsPlace), findsOneWidget);
    expect(find.text('Heute Nacht gibt es mehr Sternschnuppen als sonst, die Geminiden.'), findsOneWidget);
    expect(find.textContaining(RegExp(r'\d\d:\d\d')), findsNothing);
    expect(find.text('Heute Abend'), findsOneWidget);

    clock = berlin('2028-12-14', 1);
    await show(tester, weather: PlacedWeather());
    expect(find.text('Heute Nacht'), findsOneWidget);
    expect(find.text('Heute Abend'), findsNothing);
  });

  testWidgets('weit im Norden wird es nicht dunkel, ohne erfundene Uhrzeit', (tester) async {
    clock = berlin('2027-06-21', 18);
    await show(tester, weather: PlacedWeather(tromso));
    expect(find.text('Heute wird es nicht richtig dunkel.'), findsOneWidget);
    expect(find.textContaining('Sterne siehst du'), findsNothing);
    await tester.tap(find.text('So findest du die Richtung'));
    await settle(tester);
    expect(find.textContaining('Die Sonne'), findsNothing);
  });

  testWidgets('nach Mitternacht gilt noch dieselbe Nacht', (tester) async {
    clock = berlin('2027-05-13', 1);
    await show(tester, weather: PlacedWeather(kassel));
    expect(find.text('Heute Nacht'), findsOneWidget);
    expect(find.text('Für Sterne ist es schon dunkel genug.'), findsOneWidget);
    clock = berlin('2027-05-13', 5);
    await show(tester, weather: PlacedWeather(kassel));
    expect(find.text('Heute Abend'), findsOneWidget);
  }, skip: !_inBerlin);

  testWidgets('Kontrast und Tippflächen stimmen, auch mit Finsternis und ohne Ort', (tester) async {
    final handle = tester.ensureSemantics();
    clock = berlin('2027-08-02', 9);
    for (final look in Brightness.values) {
      for (final weather in [PlacedWeather(kassel), PlacedWeather()]) {
        await show(tester, weather: weather, look: look);
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      }
    }
    handle.dispose();
  });

  testWidgets('lässt sich nichts laden, steht es da und „Noch mal versuchen“ hilft', (tester) async {
    final shaky = _Shaky();
    addTearDown(shaky.close);
    final kept = db;
    db = shaky;
    addTearDown(() => db = kept);
    await show(tester, weather: PlacedWeather(kassel));
    expect(find.byType(LoadFailed), findsOneWidget);
    expect(find.text('Heute Abend'), findsNothing);
    shaky.broken = false;
    await tester.tap(find.text('Noch mal versuchen'));
    await settle(tester);
    expect(find.byType(LoadFailed), findsNothing);
    expect(find.text('Heute Abend'), findsOneWidget);
  });

  testWidgets('aus: ein Satz und der Schalter, danach ist alles da', (tester) async {
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(skyOn: Value(false))));
    await show(tester, weather: PlacedWeather(kassel));
    expect(find.text(skyOff), findsOneWidget);
    expect(find.text('Heute Abend'), findsNothing);
    await takePicture(tester, 'aus');
    await tester.tap(find.byType(Switch));
    await settle(tester);
    expect(find.text('Heute Abend'), findsOneWidget);
    expect((await tester.runAsync(db.prefs))!.skyOn, isTrue);
  });

  group('Zeile auf „Heute“', () {
    final row = find.text('Der Mond steht heute dicht bei Jupiter.');
    // abends geht „Wie war dein Tag?“ vor
    setUp(() => clock = berlin('2027-05-12', 15));

    Future<void> today(WidgetTester tester, Weather weather) async {
      phone(tester, height: 780);
      addTearDown((Keystore()..plugIn()).unplug);
      db.day = '2027-05-12';
      final notifier = FakeNotifier(), calendars = FakeCalendars();
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(onboarded: Value(true), notifyAsked: Value(true)));
        await db.setGoal(1, '2027-05-12');
      });
      await tester.pumpWidget(
        RepaintBoundary(
          key: pictureFrame,
          child: MaterialApp(
            theme: buildTheme(Brightness.light),
            home: Shell(
              db: db,
              notifier: notifier,
              calendars: calendars,
              unlocker: FakeUnlocker(),
              replanner: Replanner(
                db,
                notifier,
                calendars,
                waker: FakeWaker(),
                vision: FakeVision(),
                dir: Directory.systemTemp,
              ),
              weather: weather,
              now: () => clock,
            ),
          ),
        ),
      );
      await settled(tester, db);
      // so lange ist eine neue Frage gegen Doppeltipps gesperrt
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 450)));
      await tester.pump(const Duration(milliseconds: 450));
    }

    testWidgets('„Ansehen“ öffnet die Seite, „Nein danke“ gilt für den Tag', (tester) async {
      await today(tester, PlacedWeather(kassel));
      expect(row, findsOneWidget);
      await takePicture(tester, 'heute-zeile');
      await tester.tap(find.text('Ansehen'));
      await settle(tester);
      expect(find.byType(SkyScreen), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await settle(tester);
      await tester.tap(find.text('Nein danke'));
      await settle(tester);
      expect(row, findsNothing);
      final gone = await tester.runAsync(() => db.select(db.hintsDismissed).get());
      expect([for (final hint in gone!) (hint.day, hint.what)], [('2027-05-12', 'sky-row')]);
    });

    testWidgets('kommt und geht mit den Wolken, morgens fehlt sie', (tester) async {
      final weather = _Clouded(kassel, 95, clock);
      await today(tester, weather);
      expect(row, findsNothing);
      weather.turn(20);
      await settle(tester);
      expect(row, findsOneWidget);
      weather.turn(95);
      await settle(tester);
      expect(row, findsNothing);
    });

    testWidgets('Wolken, die beim Laden dazukommen, gehen nicht verloren', (tester) async {
      await today(tester, _Overtaken(kassel, clock));
      expect(row, findsNothing);
    });

    testWidgets('nicht am Vormittag, nicht wenn der Bereich aus ist, nicht nach „Heute geht nichts“', (tester) async {
      clock = berlin('2027-05-12', 9);
      await today(tester, PlacedWeather(kassel));
      expect(row, findsNothing);
      clock = berlin('2027-05-12', 15);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(skyOn: Value(false))));
      await settle(tester);
      expect(row, findsNothing);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(skyOn: Value(true))));
      await settle(tester);
      expect(row, findsOneWidget);
      await tester.runAsync(() => db.addTokenEvent(TokenKind.quiet, forDay: '2027-05-12', onDay: '2027-05-12'));
      await settle(tester);
      expect(row, findsNothing);
    });
  });
}
