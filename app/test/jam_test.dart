import 'dart:async';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/journeys.dart';
import 'package:schritt/data/trips.dart';
import 'package:schritt/features/trips/jam_lines.dart';
import 'package:schritt/features/trips/road_sheet.dart';
import 'package:schritt/features/trips/trip_pings.dart';
import 'package:schritt/features/trips/trip_sheet.dart';
import 'package:schritt/features/trips/trips.dart';
import 'package:schritt/features/trips/trips_screen.dart';
import 'package:schritt/jam/jam.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/weather/weather.dart';

import 'fakes.dart';
import 'pictures.dart';

const Place kassel = (name: 'Kassel', region: 'Hessen', country: 'Deutschland', lat: 51.3, lon: 9.5);
const Place wuerzburg = (name: 'Würzburg', region: 'Bayern', country: 'Deutschland', lat: 49.8, lon: 9.9);

final zone = DateTime(2026, 12, 23).timeZoneOffset == Duration.zero ? 'UTC' : 'Europe/Berlin';
final ten = DateTime(2026, 12, 23, 10);

void main() {
  late AppDb db;
  late DateTime now;
  late FakeJams service;
  late PlacedWeather weather;
  late Jams jams;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });
  setUp(() async {
    rootBundle.clear();
    db = await bareDb();
    await db.savePrefs(SettingsCompanion(tripsOn: const Value(true), timeZone: Value(zone)));
    now = DateTime(2026, 12, 23, 8, 10);
    service = FakeJams();
    weather = PlacedWeather(kassel);
    jams = Jams(service, weather);
  });
  tearDown(() => db.close());

  // aufstehen 08:20, los 09:25
  Future<Trip> trip({
    String title = 'Zahnarztpraxis',
    DateTime? at,
    List<String> roads = const ['A7'],
    Place? to = wuerzburg,
  }) async {
    await db.saveTrip(
      TripsCompanion(
        title: Value(title),
        at: Value(at ?? ten),
        appointmentId: const Value(null),
        wayMin: const Value(25),
        readyMin: const Value(45),
        breakfastMin: const Value(20),
        bufferMin: const Value(10),
        items: const Value('[]'),
      ),
      drive: (roads: roads, to: to),
    );
    return (await db.lastTrips()).first;
  }

  JamStand stand({
    int minutes = 0,
    int? shift,
    List<String> roads = const [],
    List<String> shut = const [],
    List<String> vague = const [],
    List<String> unsure = const [],
    DateTime? seen,
    DateTime? tried,
    DateTime? until,
    bool never = false,
  }) {
    final at = seen ?? DateTime(2026, 12, 23, 8, 10);
    return (
      shift: shift ?? minutes,
      until: until ?? (never ? DateTime.fromMillisecondsSinceEpoch(0) : at.add(const Duration(minutes: 45))),
      minutes: minutes,
      roads: roads,
      shut: shut,
      vague: vague,
      unsure: unsure,
      seen: never ? null : at,
      tried: tried ?? (never ? null : at),
    );
  }

  group('Speichern', () {
    test('Autobahnen und Ort merkt sich der Weg, Rückgängig nimmt sie zurück', () async {
      await trip();
      final way = (await db.liveWays()).single;
      expect(wayRoads(way), ['A7']);
      expect(wayPlace(way), wuerzburg);
      final hint = prefill('zahnarztpraxis', ten, [way], const [], zone);
      expect((hint.roads.single, hint.to), ('A7', wuerzburg));

      final undo = await db.saveTrip(
        (await db.lastTrips()).single.toCompanion(false),
        drive: (roads: const <String>[], to: null),
      );
      expect(wayRoads((await db.liveWays()).single), isEmpty);
      expect(wayPlace((await db.liveWays()).single), isNull);
      await undo();
      expect(wayRoads((await db.liveWays()).single), ['A7']);
      expect(wayPlace((await db.liveWays()).single), wuerzburg);
    });

    test('ohne drive bleibt stehen, was da war', () async {
      final saved = await trip();
      await db.saveTrip(saved.toCompanion(false));
      expect(wayRoads((await db.liveWays()).single), ['A7']);
    });
  });

  group('Losgeh-Zeit', () {
    test('rückt vor, solange der Stand gilt', () async {
      final own = await trip();
      final all = {own.id: stand(minutes: 15)};
      expect(jamMin(own, all, now), 15);
      expect(jamMin(own, all, DateTime(2026, 12, 23, 8, 55)), 0);
      expect(jamMin(own, const {}, now), 0);
      expect((await tripStatus(db, '2026-12-23', now: now, jams: all)).text, contains('09:10'));
      expect((await tripStatus(db, '2026-12-23', now: now)).text, contains('09:25'));
    });

    test('Frühstück und Losgehen rücken vor, Aufstehen erst, wenn es nicht mehr reicht', () async {
      final own = tripTimes(tripFact(await trip()), zone);
      List<String> steps(int min) => [for (final s in stepsAhead(earlier(own, min), now)) '${s.what} ${clockOf(s.at)}'];
      expect(steps(0), ['Aufstehen 08:20', 'Frühstück 09:05', 'Los 09:25']);
      expect(steps(15), ['Aufstehen 08:20', 'Frühstück 08:50', 'Los 09:10']);
      expect(steps(50), ['Aufstehen 08:20', 'Los 08:35']);
      expect(steps(70), ['Aufstehen 08:15', 'Los 08:15']);
      expect(earlier(own, 15).pack, own.pack);
    });

    test('nach der neuen Zeit heißt es bis zum alten Losgehen „jetzt los“', () async {
      final own = await trip();
      final prefs = await db.prefs();
      final all = {own.id: stand(minutes: 15, until: ten)};
      String? row(int hour, int min) {
        final at = DateTime(2026, 12, 23, hour, min);
        final due = tripDue([own], prefs, at);
        return due == null ? null : tripRowText(own, due, at, jam: jamMin(own, all, at));
      }

      expect(row(9, 9), 'Los um 09:10: Zahnarztpraxis');
      expect(row(9, 10), 'Am besten jetzt los: Zahnarztpraxis');
      expect(row(9, 24), 'Am besten jetzt los: Zahnarztpraxis');
      expect(row(9, 25), isNull);
      expect(tripLine([own], prefs, DateTime(2026, 12, 23, 9, 20), jams: all), 'Am besten jetzt los');
      final fact = tripFact(own);
      final times = earlier(tripTimes(fact, zone), 15);
      expect(
        tripNow(fact, times, DateTime(2026, 12, 23, 9, 12), jam: 15),
        startsWith('Losgehen bis 09:20 reicht noch.'),
      );
      expect(tripNow(fact, times, DateTime(2026, 12, 23, 9, 30), jam: 15), contains('gegen 10:10 da'));
    });

    test('nur die Meldung zum Losgehen gibt Dart ab', () async {
      final a59 = await trip(at: DateTime(2026, 12, 24, 10));
      final bus = await trip(title: 'Sport', at: DateTime(2026, 12, 24, 18), roads: const [], to: null);
      final pings = tripPings([a59, bus], await db.prefs(), now, jams: {a59.id}, silent: (_) => false);
      final all = tripPings([a59, bus], await db.prefs(), now, silent: (_) => false);
      expect(all.length - pings.length, 1);
      expect(
        [
          for (final p in pings)
            if (p.title.startsWith('In 20')) p.payload,
        ],
        ['trip:${bus.id}'],
      );
      // die Nummer bleibt, sonst stünde beim Wechsel eine alte Meldung doppelt da
      expect(pings.last.id, all.last.id);
    });
  });

  group('Planer', () {
    late FakeNotifier notifier;
    late Replanner replanner;

    setUp(() {
      notifier = FakeNotifier();
      replanner = Replanner(db, notifier, FakeCalendars(), jams: jams, now: () => now);
    });
    tearDown(() => replanner.dispose());

    Iterable<String> leaves() => notifier.notices.map((n) => n.title).where((t) => t.startsWith('In 20'));

    test('gibt Wege mit Autobahn ab und stellt deren Meldung nicht selbst', () async {
      final own = await trip();
      await trip(title: 'Sport', at: DateTime(2026, 12, 23, 18), roads: const [], to: null);
      await replanner.replan();
      final way = service.given.single;
      expect((way.id, way.at, way.leave), (own.id, ten, DateTime(2026, 12, 23, 9, 25)));
      expect((way.roads.single, way.from, way.to), ('A7', (51.3, 9.5), (49.8, 9.9)));
      expect(leaves(), hasLength(1));
    });

    test('übergibt auch, wenn sich an den Meldungen nichts ändert', () async {
      final own = await trip();
      await replanner.replan();
      final runs = notifier.runs;
      await (db.update(
        db.ways,
      )..where((w) => w.id.equals(own.wayId!))).write(const WaysCompanion(roads: Value('["A3"]')));
      await replanner.replan();
      expect(notifier.runs, runs);
      expect(service.given.single.roads, ['A3']);
    });

    test('meldet geänderte Wege, gleiche nicht', () async {
      final own = await trip();
      final heard = <Set<String>>[];
      final sub = jams.changes.listen(heard.add);
      addTearDown(sub.cancel);
      Future<List<Set<String>>> after(WaysCompanion? way, {TripsCompanion? time}) async {
        heard.clear();
        if (way != null) await (db.update(db.ways)..where((w) => w.id.equals(own.wayId!))).write(way);
        if (time != null) await (db.update(db.trips)..where((t) => t.id.equals(own.id))).write(time);
        await replanner.replan();
        await pumpEventQueue();
        return [...heard];
      }

      final mine = [
        {own.id},
      ];
      expect(await after(null), mine);
      expect(await after(null), isEmpty);
      expect(await after(const WaysCompanion(roads: Value('["A3"]'))), mine);
      expect(await after(const WaysCompanion(place: Value(null))), mine);
      expect(await after(null, time: TripsCompanion(at: Value(DateTime(2026, 12, 23, 11)))), mine);
      expect(await after(const WaysCompanion(roads: Value('[]'))), mine);
    });

    test('nimmt Kotlin nichts an, kommt die Meldung wie bisher', () async {
      await trip();
      service.broken = true;
      await replanner.replan();
      expect(leaves(), hasLength(1));
    });

    test('scheitert erst die zweite Übergabe, stellt Dart die Meldung nach', () async {
      final own = await trip();
      var gives = 0;
      service.failGive = () => ++gives == 2;
      await replanner.replan();
      expect((gives, notifier.runs), (2, 1));
      expect(leaves(), hasLength(1));
      // beim nächsten Planen nimmt Kotlin sie wieder, und wer zusieht, lädt neu
      final heard = <Set<String>>[];
      final sub = jams.changes.listen(heard.add);
      addTearDown(sub.cancel);
      await replanner.replan();
      await pumpEventQueue();
      expect(leaves(), isEmpty);
      expect(heard, [
        {own.id},
      ]);
    });

    test('scheitert die zweite Übergabe immer, plant Dart nicht im Kreis', () async {
      await trip();
      var gives = 0;
      service.failGive = () => (++gives).isEven;
      notifier.failNotice = (n) => !n.title.startsWith('In 20');
      for (final runs in [1, 2]) {
        await replanner.replan();
        expect((gives, notifier.runs), (runs * 2, runs));
        expect(leaves(), hasLength(1));
      }
    });

    test('Bereich aus oder Weg gelöscht: Kotlin bekommt eine leere Liste', () async {
      final own = await trip();
      await replanner.replan();
      expect(service.given, hasLength(1));
      await db.cancelTrip(own.id);
      await replanner.replan();
      expect(service.given, isEmpty);
      await trip();
      await replanner.replan();
      expect(service.given, hasLength(1));
      await db.savePrefs(const SettingsCompanion(tripsOn: Value(false)));
      await replanner.replan();
      expect(service.given, isEmpty);
    });

    test('ein neuer Startort plant neu', () async {
      await trip();
      replanner.start();
      await replanner.replan();
      await weather.setPlace(wuerzburg);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(service.given.single.from, (49.8, 9.9));
    });
  });

  group('Sätze', () {
    final own = (start: DateTime(2026, 12, 23, 8, 20), leave: DateTime(2026, 12, 23, 9, 25));
    late TripTimes times;

    setUp(() async => times = tripTimes(tripFact(await trip()), zone));

    List<String> lines(JamStand? at, {List<String> roads = const ['A7'], bool placed = true, bool looking = false}) =>
        jamLines(roads, at, times, now, placed: placed, looking: looking);

    test('Zeiten wie gedacht', () => expect((times.start, times.leave), (own.start, own.leave)));

    test('je Stand', () {
      expect(lines(null), isEmpty);
      expect(lines(stand(never: true)), isEmpty);
      expect(lines(stand()), ['Kein Stau gemeldet, nachgesehen um 08:10.']);
      expect(lines(stand(minutes: 15, roads: ['A7'])), ['Stau auf der A7: etwa 15 Minuten mehr.']);
      expect(lines(stand(minutes: 15, roads: ['A7', 'A3', 'A1'])), [
        'Stau auf der A7, A3 und A1: etwa 15 Minuten mehr.',
      ]);
      expect(lines(stand(shut: ['A7'])), ['A7 ist gesperrt.', 'Schau in Google Maps nach.']);
      expect(lines(stand(shut: ['A7', 'A3'])), ['A7 und A3 sind gesperrt.', 'Schau in Google Maps nach.']);
      expect(lines(stand(minutes: 120, shift: 0, roads: ['A7'])), [
        'Auf der A7 ist sehr langer Stau.',
        'Schau in Google Maps nach.',
      ]);
      expect(lines(stand(minutes: 20, roads: ['A7'], shut: ['A3'])), [
        'A3 ist gesperrt.',
        'Stau auf der A7: etwa 20 Minuten mehr.',
        'Schau in Google Maps nach.',
      ]);
      expect(lines(stand(unsure: ['A7'])), [
        'Auf der A7 ist etwas gemeldet. Ob es auf deinem Weg liegt, ist nicht klar.',
      ]);
      expect(lines(stand(vague: ['A7'])), ['Auf der A7 ist etwas gemeldet, aber nicht, wie lange es dauert.']);
      expect(lines(stand(minutes: 15), looking: true), ['Ich schaue nach …']);
      expect(lines(stand(), placed: false).last, jamNoPlace);
    });

    test('kleiner Stau, und Stau weg bei vorgerückter Zeit', () {
      const kept = 'Die frühere Zeit bleibt stehen.';
      expect(lines(stand(roads: ['A7'])), ['Kein größerer Stau gemeldet, nachgesehen um 08:10.']);
      expect(lines(stand(shift: 15, until: ten)), [
        'Kein Stau gemeldet, nachgesehen um 08:10.',
        'Der Stau ist weg. $kept',
      ]);
      expect(lines(stand(shift: 15, until: ten, roads: ['A7'])), [
        'Kein größerer Stau gemeldet, nachgesehen um 08:10.',
        kept,
      ]);
      expect(lines(stand(shift: 15, until: ten, unsure: ['A7'])), hasLength(1));
    });

    test('ohne Netz und mit altem Stand', () {
      expect(lines(stand(never: true, tried: now)), ['Gerade kein Netz.']);
      expect(lines(stand(minutes: 15, roads: ['A7'], seen: DateTime(2026, 12, 23, 8), tried: now)), [
        'Stau auf der A7: etwa 15 Minuten mehr.',
        'Gerade kein Netz.',
        'Zuletzt nachgesehen um 08:00.',
      ]);
      now = DateTime(2026, 12, 23, 9);
      expect(lines(stand(minutes: 15, roads: ['A7'])), ['Zuletzt nachgesehen um 08:10.']);
      // nach der Meldung zum Losgehen gilt die Zeit bis zum Termin, der Satz über den Stau nicht
      expect(lines(stand(minutes: 15, roads: ['A7'], until: ten)), ['Zuletzt nachgesehen um 08:10.']);
    });

    test('vorher steht da, ab wann nachgesehen wird', () {
      now = DateTime(2026, 12, 22, 12);
      expect(lines(null, roads: ['A7', 'A3']), ['Kriegich schaut morgen ab 08:25, ob auf der A7 und A3 Stau ist.']);
    });

    test('Google Maps bekommt nur den ungefähren Ort', () {
      expect(mapsRoute(wuerzburg).queryParameters, {
        'api': '1',
        'destination': 'Würzburg, Bayern',
        'travelmode': 'driving',
      });
      expect(mapsRoute(wuerzburg).toString(), startsWith('https://www.google.com/maps/dir/?'));
      expect(mapsRoute(null).queryParameters.containsKey('destination'), isFalse);
    });

    test('jede Autobahn passt zu dem, was JamFetch.kt annimmt', () {
      expect(autobahns.every(RegExp(r'^A\d{1,3}a?$').hasMatch), isTrue);
      expect(autobahns.toSet(), hasLength(autobahns.length));
    });
  });

  group('Kanal', () {
    const channel = MethodChannel('schritt/jam');
    final calls = <MethodCall>[];

    setUp(() {
      calls.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method != 'state') return null;
        return [
          {
            'id': 'w',
            'shift': 15,
            'untilMs': 2000,
            'minutes': 15,
            'roads': ['A7'],
            'shut': <String>[],
            'vague': <String>[],
            'unsure': <String>[],
            'seenMs': 1000,
            'triedMs': 0,
          },
        ];
      });
    });
    tearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null),
    );

    test('Namen und Zahlen wie in JamBridge.kt', () async {
      final plugin = PluginJams();
      await plugin.give([
        (id: 'w', leave: ten, at: ten, roads: const ['A7'], from: (51.3, 9.5), to: null),
      ]);
      final ms = ten.millisecondsSinceEpoch;
      expect(calls.single.arguments, [
        {
          'id': 'w',
          'leaveMs': ms,
          'atMs': ms,
          'roads': ['A7'],
          'from': [51.3, 9.5],
          'to': null,
        },
      ]);
      final got = (await plugin.state())['w']!;
      expect((got.shift, got.minutes, got.roads.single), (15, 15, 'A7'));
      expect((got.until.millisecondsSinceEpoch, got.seen!.millisecondsSinceEpoch, got.tried), (2000, 1000, null));
      await plugin.look(['w']);
      expect(calls.last.arguments, ['w']);
    });
  });

  Future<void> show(
    WidgetTester tester, {
    double scale = 1,
    Brightness look = Brightness.light,
    Size size = const Size(412, 2400),
    bool withJams = true,
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // hört sonst außerhalb der Testuhr zu, dann hängt settled an der offenen Transaktion
    jams = Jams(service, weather);
    await tester.pumpWidget(
      RepaintBoundary(
        key: pictureFrame,
        child: MaterialApp(
          key: UniqueKey(),
          debugShowCheckedModeBanner: false,
          theme: buildTheme(look),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: scale == 1 ? null : AndroidScaler(scale)),
            child: child!,
          ),
          home: TripsScreen(
            db: db,
            calendars: FakeCalendars(),
            notifier: FakeNotifier(),
            waker: FakeWaker(),
            onWake: () {},
            jams: withJams ? jams : null,
            now: () => now,
          ),
        ),
      ),
    );
    await settled(tester, db);
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(finder);
    await settled(tester, db);
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<Trip> planned(WidgetTester tester, {Place? to = wuerzburg}) async =>
      (await tester.runAsync(() => trip(to: to)))!;

  group('Karte', () {
    testWidgets('sieht beim Öffnen nach, zeigt den Stau und rückt die Zeiten vor', (tester) async {
      final own = await planned(tester);
      service
        ..stands = {own.id: stand(never: true)}
        ..hold = Completer()
        ..found = () => service.stands = {
          own.id: stand(minutes: 15, roads: ['A7']),
        };
      await show(tester);
      expect(service.looked, [
        [own.id],
      ]);
      expect(find.text('Ich schaue nach …'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('09:25'), findsOneWidget);
      service.hold!.complete();
      await settled(tester, db);
      expect(find.text('Stau auf der A7: etwa 15 Minuten mehr.'), findsOneWidget);
      expect(find.text('Daten: Autobahn GmbH'), findsOneWidget);
      expect(find.text('09:10'), findsOneWidget);
      expect(find.text('Heute los um 09:10'), findsOneWidget);
      // der Wecker rechnet ohne Stau
      expect(find.text('08:20'), findsOneWidget);
      expect(find.text('Bis dahin klingelt kein Wecker.'), findsOneWidget);
    });

    testWidgets('von selbst höchstens alle zehn Minuten, auf den Knopf immer', (tester) async {
      final own = await planned(tester);
      service.stands = {own.id: stand(seen: DateTime(2026, 12, 23, 8, 5))};
      await show(tester);
      expect(service.looked, isEmpty);
      await tap(tester, find.text('Jetzt nachsehen'));
      expect(service.looked, hasLength(1));
      now = DateTime(2026, 12, 23, 8, 16);
      service.changed.add(null);
      await settled(tester, db);
      expect(service.looked, hasLength(2));
      service.changed.add(null);
      await settled(tester, db);
      expect(service.looked, hasLength(2));
    });

    testWidgets('ein geänderter Weg wird gleich wieder nachgesehen', (tester) async {
      final own = await planned(tester);
      service.stands = {own.id: stand(never: true)};
      await show(tester);
      expect(service.looked, hasLength(1));
      service.changed.add(null);
      await settled(tester, db);
      expect(service.looked, hasLength(1));
      // hängt der alte Abruf noch, zählt er für den neuen Weg nicht
      service.hold = Completer();
      await tester.tap(find.text('Jetzt nachsehen'));
      await settled(tester, db);
      expect(service.looked, hasLength(2));
      final ways = (await tester.runAsync(db.liveWays))!;
      await tester.runAsync(() => jams.give([own], ways, zone));
      await settled(tester, db);
      expect(service.looked, hasLength(3));
      service.hold!.complete();
      await settled(tester, db);
    });

    testWidgets('antwortet der Kanal nicht, bleibt die Karte brauchbar', (tester) async {
      await planned(tester);
      service.broken = true;
      await show(tester);
      expect(find.text('09:25'), findsOneWidget);
      await tap(tester, find.text('Jetzt nachsehen'));
      expect(find.text('Nachsehen ging gerade nicht.'), findsOneWidget);
      expect(find.text('Ich schaue nach …'), findsNothing);
    });

    testWidgets('am Vortag nur ein Satz, keine Knöpfe und keine Abfrage', (tester) async {
      final own = await planned(tester);
      now = DateTime(2026, 12, 22, 12);
      service.stands = {own.id: stand(never: true)};
      await show(tester);
      expect(find.text('Kriegich schaut morgen ab 08:25, ob auf der A7 Stau ist.'), findsOneWidget);
      expect(find.text('Jetzt nachsehen'), findsNothing);
      expect(service.looked, isEmpty);
    });

    testWidgets('ohne Autobahn ist alles wie bisher', (tester) async {
      await tester.runAsync(() => trip(roads: const [], to: null));
      await show(tester);
      expect(find.byType(JamBlock), findsNothing);
      expect(service.looked, isEmpty);
    });

    testWidgets('Google Maps bekommt den Ort und nicht den Titel', (tester) async {
      final opened = <String>[];
      var works = true;
      const launcher = MethodChannel('plugins.flutter.io/url_launcher');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        ..setMockMethodCallHandler(launcher, (call) async {
          opened.add((call.arguments as Map)['url'] as String);
          return works;
        });
      addTearDown(() => messenger.setMockMethodCallHandler(launcher, null));
      final own = await planned(tester);
      service.stands = {own.id: stand()};
      await show(tester);
      await tap(tester, find.text('In Google Maps ansehen'));
      expect(Uri.parse(opened.single).queryParameters['destination'], 'Würzburg, Bayern');
      expect(opened.single, isNot(contains('Zahnarzt')));
      works = false;
      await tap(tester, find.text('In Google Maps ansehen'));
      expect(find.textContaining('Google Maps geht gerade nicht auf.'), findsOneWidget);
    });
  });

  group('Blatt', () {
    testWidgets('Autobahn und Ort wählen, speichern, zurücknehmen', (tester) async {
      now = DateTime(2026, 12, 22, 12);
      (weather.service as FakeWeather).places = const [wuerzburg];
      await show(tester);
      await tap(tester, find.text('Weg planen').first);
      await tap(tester, find.text('Amt'));
      expect(find.text('Fährst du über die Autobahn?'), findsOneWidget);
      expect(find.text('Wohin ungefähr?'), findsNothing);
      await tap(tester, find.text('Autobahn dazu'));
      await tester.enterText(find.byType(TextField).last, '7');
      await tester.pump();
      expect(find.text('A7'), findsOneWidget);
      expect(find.text('A62'), findsNothing);
      await tap(tester, find.text('A7'));
      expect(find.text('Los geht es in Kassel, wie beim Wetterfoto.'), findsOneWidget);
      await tap(tester, find.text('Ort suchen'));
      expect(
        find.textContaining('Google Maps bekommt den Ort erst, wenn du auf „In Google Maps ansehen“ tippst.'),
        findsOneWidget,
      );
      await tester.enterText(find.byType(TextField).last, 'Würzburg');
      await tester.pump();
      await tap(tester, find.text('Suchen'));
      await tap(tester, find.text('Bayern, Deutschland'));
      expect(find.text('Würzburg, Bayern'), findsOneWidget);
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      final way = (await tester.runAsync(db.liveWays))!.single;
      expect((wayRoads(way).single, wayPlace(way)), ('A7', wuerzburg));
    });

    testWidgets('ein umbenannter Termin behält Autobahn und Ort', (tester) async {
      final own = await planned(tester);
      await tester.runAsync(
        () => (db.update(
          db.trips,
        )..where((t) => t.id.equals(own.id))).write(const TripsCompanion(title: Value('Zahnärztin'))),
      );
      await show(tester);
      await tap(tester, find.text('Ändern'));
      expect(find.text('A7'), findsOneWidget);
      expect(find.text('Würzburg, Bayern'), findsOneWidget);
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      final way = (await tester.runAsync(db.liveWays))!.singleWhere((w) => w.name == 'Zahnärztin');
      expect((wayRoads(way).single, wayPlace(way)), ('A7', wuerzburg));
    });

    testWidgets('ein anderes bekanntes Ziel bringt seine eigenen Autobahnen mit', (tester) async {
      await tester.runAsync(() => trip(title: 'Amt', at: DateTime(2026, 12, 24, 10), roads: const ['A3']));
      await planned(tester);
      await show(tester);
      await tap(tester, find.text('Ändern').first);
      expect(find.text('A7'), findsOneWidget);
      await tap(tester, find.descendant(of: find.byType(TripSheet), matching: find.text('Amt')));
      expect(find.text('A3'), findsOneWidget);
      expect(find.text('A7'), findsNothing);
    });

    testWidgets('zuletzt benutzte zuerst, eine fehlende Nummer sagt es', (tester) async {
      await planned(tester);
      await show(tester);
      await tap(tester, find.text('Weg planen').first);
      await tap(tester, find.text('Amt'));
      await tap(tester, find.text('Autobahn dazu'));
      expect(find.text('Zuletzt'), findsOneWidget);
      expect(tester.getTopLeft(find.text('A7')).dy, lessThan(tester.getTopLeft(find.text('A1')).dy));
      await tester.enterText(find.byType(TextField).last, '999');
      await tester.pump();
      expect(find.text('Eine A999 gibt es nicht.'), findsOneWidget);
    });

    testWidgets('höchstens fünf, wegnehmen geht', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(() => trip(roads: const ['A1', 'A2', 'A3', 'A4', 'A5']));
      await show(tester);
      await tap(tester, find.text('Ändern'));
      expect(find.text('Autobahn dazu'), findsNothing);
      await tap(tester, find.bySemanticsLabel('A3 wegnehmen'));
      expect(find.text('Autobahn dazu'), findsOneWidget);
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      expect(wayRoads((await tester.runAsync(db.liveWays))!.single), ['A1', 'A2', 'A4', 'A5']);
      semantics.dispose();
    });

    testWidgets('ohne Startort fragt das Blatt danach', (tester) async {
      await weather.setPlace(null);
      await planned(tester);
      await show(tester);
      await tap(tester, find.text('Ändern'));
      expect(find.text('Und wo startest du? Der Ort gilt auch fürs Wetterfoto.'), findsOneWidget);
      expect(find.text('Startort suchen'), findsOneWidget);
      await tap(tester, find.text('Startort suchen'));
      expect(find.text('Wo startest du?'), findsOneWidget);
    });

    testWidgets('ohne Stauwarnung keine Frage', (tester) async {
      await planned(tester);
      await show(tester, withJams: false);
      await tap(tester, find.text('Ändern'));
      expect(find.text('Fährst du über die Autobahn?'), findsNothing);
    });
  });

  for (final width in [320.0, 412.0]) {
    for (final (kind, look, scale) in [
      ('hell', Brightness.light, 1.0),
      ('dunkel', Brightness.dark, 1.0),
      ('200', Brightness.light, 2.0),
    ]) {
      testWidgets('Bild Stau, ${width.toInt()}, $kind', (tester) async {
        final semantics = tester.ensureSemantics();
        final own = await planned(tester);
        service.stands = {
          own.id: stand(minutes: 15, roads: ['A7'], unsure: ['A3']),
        };
        Future<void> check(String name) async {
          expect(tester.takeException(), isNull);
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          await expectLater(tester, meetsGuideline(textContrastGuideline));
          await takePicture(tester, 'stau-$name-${width.toInt()}-$kind');
        }

        await show(tester, look: look, scale: scale, size: Size(width, scale == 2 ? 3600 : 2000));
        for (final label in [
          'Jetzt nach Stau sehen: Zahnarztpraxis',
          'In Google Maps ansehen: Zahnarztpraxis',
          'Ändern: Zahnarztpraxis',
        ]) {
          expect(find.bySemanticsLabel(label), findsOneWidget, reason: label);
        }
        await check('karte');
        await tap(tester, find.text('Ändern'));
        expect(find.bySemanticsLabel('A7 wegnehmen'), findsOneWidget);
        await tester.ensureVisible(find.text('Anderer Ort'));
        await tester.pump();
        await check('blatt');
        await tap(tester, find.text('Autobahn dazu'));
        expect(find.bySemanticsLabel('A3 dazu'), findsOneWidget);
        await check('auswahl');
        semantics.dispose();
      });
    }
  }
}
