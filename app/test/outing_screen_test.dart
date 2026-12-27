import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/ideas.dart';
import 'package:schritt/data/outing_tables.dart';
import 'package:schritt/data/outings.dart';
import 'package:schritt/data/trips.dart';
import 'package:schritt/features/ideas/ideas.dart';
import 'package:schritt/features/ideas/ideas_screen.dart';
import 'package:schritt/features/outing/outing.dart';
import 'package:schritt/features/outing/outing_ask.dart';
import 'package:schritt/features/outing/outing_day_screen.dart';
import 'package:schritt/features/outing/outing_desk.dart';
import 'package:schritt/features/outing/outing_page_screen.dart';
import 'package:schritt/features/outing/outing_parts.dart';
import 'package:schritt/features/outing/outing_screen.dart';
import 'package:schritt/features/outing/spot_sheet.dart';
import 'package:schritt/features/settings/area_row.dart';
import 'package:schritt/features/settings/weather_settings.dart' show SourceLink;
import 'package:schritt/features/shell/section_card.dart' show LoadFailed;
import 'package:schritt/features/shell/suggestions.dart' show PickChip;
import 'package:schritt/features/today/today.dart' show Today;
import 'package:schritt/features/today/track.dart' show CheckRing;
import 'package:schritt/features/trips/jam_lines.dart' show WordButton, mapsRoute;
import 'package:schritt/features/trips/trips_screen.dart';
import 'package:schritt/src/rust/api/outing.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/weather/weather.dart';

import 'fakes.dart';
import 'pictures.dart';

const Place _hannover = (name: 'Hannover', region: 'Niedersachsen', country: 'Deutschland', lat: 52.4, lon: 9.7);
const Place _kassel = (name: 'Kassel', region: 'Hessen', country: 'Deutschland', lat: 51.3, lon: 9.5);

class _Skies extends PlacedWeather {
  _Skies([super.at]);

  final days = <String, DayAhead>{};

  @override
  DayAhead? dayAhead(String day) => days[day];

  void turn() => notifyListeners();
}

DayAhead _sky({double max = 11, bool? rain = false, int? code, double? gusts, String? dark}) =>
    (max: max, rain: rain, code: code, gusts: gusts, setS: dark == null ? null : _at(dark));

int _at(String time) => DateTime.parse(time).millisecondsSinceEpoch ~/ 1000;

// sucht die kleine Fassung erst, wenn der Test es will
class _Slow implements OutingSpots {
  _Slow(this.real, this.wait);

  final OutingSpots real;
  final Future<void> wait;

  @override
  Future<OutingPick?> small({required List<SpotNote> notes, required OutingAsk ask}) async {
    await wait;
    return real.small(notes: notes, ask: ask);
  }

  @override
  Future<OutingFound> find({required List<SpotNote> notes, required OutingAsk ask}) =>
      real.find(notes: notes, ask: ask);

  @override
  OutingSpot? spot({required String id}) => real.spot(id: id);

  @override
  List<OpenSpan>? openOn({required String id, required String day}) => real.openOn(id: id, day: day);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late AppDb db;
  late DateTime now;
  late _Skies weather;
  OutingSpots? spots;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    spots = await OutingSpots.read(file: File('../crates/domain/fixtures/outing/ziele.txt').readAsBytesSync());
    await loadFonts(always: true);
  });
  setUp(() async {
    rootBundle.clear();
    db = await bareDb();
    now = DateTime(2026, 12, 25, 18);
    final zone = now.timeZoneOffset == Duration.zero ? 'UTC' : 'Europe/Berlin';
    await db.savePrefs(
      SettingsCompanion(outingsOn: const Value(true), tripsOn: const Value(true), timeZone: Value(zone)),
    );
    weather = _Skies(_kassel)
      ..days.addAll({
        '2026-12-25': _sky(max: 9),
        '2026-12-26': _sky(dark: '2026-12-26 16:19'),
        '2026-12-27': _sky(max: 10, rain: true),
        '2026-12-28': _sky(max: 6),
        '2026-12-29': _sky(max: 5),
        '2026-12-30': _sky(max: 2, rain: true, code: 73),
        '2026-12-31': _sky(max: 4, code: 3, gusts: 80),
      });
  });
  tearDown(() => db.close());

  Future<void> show(
    WidgetTester tester,
    Widget home, {
    double scale = 1,
    Brightness look = Brightness.light,
    Size size = const Size(360, 3600),
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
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
          home: home,
        ),
      ),
    );
    await settled(tester, db);
  }

  OutingScreen page({Future<OutingSpots?> Function()? read}) => OutingScreen(
    db: db,
    calendars: FakeCalendars(),
    weather: weather,
    spots: read ?? () async => spots,
    now: () => now,
  );

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    // die Sperre gegen den Doppeltipp läuft nach echter Zeit
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 420)));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(finder);
    await settled(tester, db);
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<T> run<T>(WidgetTester tester, Future<T> Function() ask) async => (await tester.runAsync(ask)) as T;

  Finder word(String text) => find.byWidgetPredicate((w) => w is WordButton && w.word == text);
  Finder chip(String text) => find.byWidgetPredicate((w) => w is PickChip && w.text == text);
  Finder day(String date) => find.byKey(ValueKey(date));
  bool picked(WidgetTester tester, Finder at) => tester.widget<PickChip>(at).selected;
  final plan = find.text('Diesen Tag planen');
  final asPlanned = find.widgetWithText(FilledButton, 'So planen');
  Future<List<OutingRow>> live(WidgetTester tester) => run(tester, db.liveOutings);
  Future<List<Trip>> ways(WidgetTester tester) => run(tester, () => db.tripsAfter(DateTime(2026, 12, 1)));

  // die Karten in ihrer Reihenfolge
  List<String> goals(WidgetTester tester) => [
    for (final w in tester.widgetList<WordButton>(word('Mehr dazu'))) w.spoken!.substring('Mehr dazu: '.length),
  ];
  Future<void> planGoal(WidgetTester tester, String name) => tap(
    tester,
    find.descendant(
      of: find.byKey(ValueKey(spots!.spot(id: name)!.id)),
      matching: plan,
    ),
  );

  Future<void> planned(
    WidgetTester tester, {
    String id = 'a',
    String on = '2026-12-26',
    String title = 'Burg Hanstein',
    String? spot = 'Q3',
    List<PackItem> items = const [(name: 'Handy', done: true), (name: 'Schlüssel', done: false)],
  }) => run(
    tester,
    () => db.planOuting(
      OutingsCompanion(
        id: Value(id),
        day: Value(on),
        spot: Value(spot),
        title: Value(title),
        kind: const Value('castle'),
        lat: Value(spot == null ? null : 51.34),
        lon: Value(spot == null ? null : 9.93),
        stayMin: const Value(90),
        driveOwn: const Value(false),
      ),
      trip: TripsCompanion(
        title: Value(title),
        at: Value(DateTime.parse('$on 11:00')),
        wayMin: const Value(50),
        readyMin: const Value(45),
        breakfastMin: const Value(20),
        bufferMin: const Value(10),
        items: Value(packJson(items)),
      ),
    ),
  );

  Future<void> weary(WidgetTester tester) async {
    await run(
      tester,
      () => db
          .into(db.moods)
          .insert(MoodsCompanion.insert(id: 'm', day: '2026-12-26', drive: const Value(1), updatedAt: now)),
    );
    (db as DatedDb).day = '2026-12-26';
  }

  Future<void> saved(WidgetTester tester, String id) =>
      run(tester, () => db.markSpot((spot: id, title: spots!.spot(id: id)!.name), SpotMark.saved));

  Future<void> remember(WidgetTester tester, String title, int minutes) => run(
    tester,
    () => db.saveTrip(
      TripsCompanion(
        title: Value(title),
        at: Value(DateTime(2026, 12, 19, 11)),
        wayMin: Value(minutes),
        readyMin: const Value(45),
        breakfastMin: const Value(20),
        bufferMin: const Value(10),
        items: const Value('[]'),
      ),
    ),
  );

  Future<void> block(WidgetTester tester, String table) => run(
    tester,
    () => db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON $table BEGIN SELECT RAISE(ABORT, 'voll'); END"),
  );

  test('die mitgelieferte Zieldatei lässt sich lesen und hat Ziele um Kassel und Hannover', () async {
    final real = (await loadSpots())!;
    expect(await loadSpots(), same(real));
    expect(real.skipped(), 0);
    for (final (lat, lon) in [(51.3, 9.5), (52.4, 9.7)]) {
      final found = await real.find(
        notes: const [],
        ask: OutingAsk(
          lat: lat,
          lon: lon,
          day: '2026-12-26',
          nowMs: now.millisecondsSinceEpoch,
          timeZone: 'Europe/Berlin',
          beforeDrive: 75,
          energy: 2,
          cost: 2,
          wish: SpotWish.any,
          inRain: false,
        ),
      );
      expect(found.picks.length, greaterThan(20));
    }
  });

  test('Wetter in Worten, die Schwellen kommen aus Rust', () {
    expect(skyLine(_sky()), 'trocken, 11°');
    expect(skyLine(_sky(max: 9.6, rain: true)), 'Regen, 10°');
    expect(skyLine(_sky(max: 1, rain: true, code: 73)), 'Schnee, 1°');
    expect(skyLine(_sky(max: 4, gusts: 80)), 'Sturm, 4°');
    expect(skyLine(_sky(max: 24, rain: true, code: 95)), 'Gewitter, 24°');
    expect(skyLine(_sky(max: 0, rain: true, code: 66)), 'Glätte, 0°');
    expect(skyLine(_sky(rain: null)), '11°');
    expect(skyLine(null), isNull);
  });

  test('Dauer, Datum, Länge', () {
    String plain(String s) => s.replaceAll('\u00a0', ' ');
    expect(plain(spanText(50)), '50 Minuten');
    expect(plain(spanText(80)), '1 Stunde 20 Minuten');
    expect(plain(spanText(120)), '2 Stunden');
    expect(plain(shortDate('2027-01-03')), 'So 03.01.');
    expect(
      [
        for (final km in [0.4, 6.2]) plain(kmText(km)),
      ],
      ['1 km', '6 km'],
    );
  });

  test('Packliste: Neues kommt dazu, Gestrichenes bleibt weg, Haken und Eigenes bleiben', () {
    const had = [(name: 'Handy', done: true), (name: 'Kamera', done: false)];
    expect(repack(had, ['Handy', 'Brote'], ['Handy', 'Brote', 'Ausweis']), [
      (name: 'Handy', done: true),
      (name: 'Ausweis', done: false),
      (name: 'Kamera', done: false),
    ]);
  });

  test('Google Maps bekommt bei einem Ziel den genauen Punkt', () {
    expect(mapsRoute(null, spot: (lat: 51.34, lon: 9.93)).queryParameters['destination'], '51.34,9.93');
  });

  group('Seite', () {
    testWidgets('aus: nur der Schalter, eingeschaltet kommen die Ziele', (tester) async {
      await run(tester, () => db.savePrefs(const SettingsCompanion(outingsOn: Value(false))));
      await show(tester, page());
      expect(find.byType(AreaRow), findsOneWidget);
      expect(find.text('Aus'), findsOneWidget);
      expect(plan, findsNothing);
      await tap(tester, find.byType(Switch));
      expect(find.byType(AreaRow), findsNothing);
      expect(plan, findsNWidgets(3));
    });

    testWidgets('ohne Ort fragt sie danach, mit Ort geht es weiter', (tester) async {
      weather = _Skies();
      await show(tester, page());
      expect(find.text('Von wo aus?'), findsOneWidget);
      expect(find.text('Ein ungefährer Ort reicht.'), findsOneWidget);
      expect(plan, findsNothing);
      await weather.setPlace(_kassel);
      await settled(tester, db);
      expect(find.text('Von wo aus?'), findsNothing);
      expect(plan, findsNWidgets(3));
    });

    testWidgets('der beste Tag ist vorgewählt, drei Ziele, ein schwarzer Knopf, Quelle direkt darunter', (
      tester,
    ) async {
      await show(tester, page());
      expect(find.text(noOuting), findsOneWidget);
      expect(picked(tester, day('2026-12-26')), isTrue);
      expect(find.textContaining('trocken, 11°'), findsOneWidget);
      expect(goals(tester), hasLength(3));
      expect(goals(tester).first, 'Karlsaue');
      expect(find.widgetWithText(FilledButton, 'Diesen Tag planen'), findsOneWidget);
      final sources = [for (final s in tester.widgetList<SourceLink>(find.byType(SourceLink))) '${s.url}'];
      expect(sources, [
        'https://www.openstreetmap.org/copyright',
        'https://opendatacommons.org/licenses/odbl/',
        'https://creativecommons.org/licenses/by/4.0/',
      ]);
      final marks = await run(tester, () => db.select(db.outingMarks).get());
      expect({for (final m in marks) m.title}, goals(tester).toSet());
      expect(marks.map((m) => m.shownOn).toSet(), {'2026-12-25'});
    });

    testWidgets('„Andere Ziele“ zeigt neue, „Merken“ lässt die Karten stehen', (tester) async {
      await show(tester, page());
      final first = goals(tester);
      await tap(tester, word('Merken').first);
      expect(goals(tester), first);
      expect(word('Gemerkt'), findsOneWidget);
      expect(find.text('Gemerkte Ziele'), findsOneWidget);
      await tap(tester, find.text('Andere Ziele'));
      expect(goals(tester).toSet().intersection(first.toSet()), isEmpty);
    });

    testWidgets('„Nicht mehr zeigen“ rückt nach und lässt sich zurücknehmen', (tester) async {
      await show(tester, page());
      final before = goals(tester);
      await tap(tester, word('Nicht mehr zeigen').first);
      expect(goals(tester), hasLength(3));
      expect(goals(tester), isNot(contains(before.first)));
      await tap(tester, find.text('Rückgängig'));
      expect(goals(tester), before);
      expect(await run(tester, () => db.spotMarks(SpotMark.hidden)), isEmpty);
    });

    testWidgets('Kraft, Fahrt und Lust ändern die Auswahl', (tester) async {
      await show(tester, page());
      await tap(tester, word('Ändern'));
      await tap(tester, chip('See'));
      expect(find.text('Dafür finde ich in der Nähe nichts.'), findsOneWidget);
      expect(find.text('Edersee'), findsNothing);
      await tap(tester, find.text('Weiter weg suchen'));
      expect(goals(tester), contains('Edersee'));
    });

    testWidgets('Regen ohne etwas drinnen: „Trotzdem zeigen“ zeigt die Ziele draußen', (tester) async {
      weather.days['2026-12-28'] = _sky(max: 6, rain: true);
      await show(tester, page());
      await tap(tester, day('2026-12-28'));
      await tap(tester, word('Ändern'));
      await tap(tester, chip('Aussicht'));
      expect(find.text('Bei Regen finde ich in der Nähe nichts Passendes.'), findsOneWidget);
      expect(find.text('Anderer Tag'), findsOneWidget);
      await tap(tester, find.text('Trotzdem zeigen'));
      expect(goals(tester), ['Bilsteinturm']);
    });

    testWidgets('Sturm sagt, warum draußen nichts kommt', (tester) async {
      await show(tester, page());
      await tap(tester, day('2026-12-31'));
      expect(find.textContaining('ist Sturm angesagt'), findsOneWidget);
      expect(find.text('Das Wetter kann sich bis dahin noch ändern.'), findsOneWidget);
    });

    testWidgets('ohne Wetter gehen die Vorschläge weiter', (tester) async {
      weather.days.clear();
      await show(tester, page());
      expect(find.text(noSky), findsOneWidget);
      expect(plan, findsNWidgets(3));
    });

    testWidgets('kaputte Zieldatei: ein Satz, eigene Ziele gehen', (tester) async {
      for (final read in [() async => null, () async => throw StateError('kaputt')]) {
        await show(tester, page(read: read));
        expect(find.text('Die Ziele lassen sich gerade nicht lesen. Eigene Ziele gehen.'), findsOneWidget);
      }
      await tap(tester, find.text('Eigenes Ziel'));
      await tap(tester, chip('Therme'));
      await tap(tester, find.widgetWithText(FilledButton, 'Diesen Tag planen'));
      expect(find.text('Samstag, Therme'), findsOneWidget);
      expect(find.textContaining('nur geschätzt'), findsOneWidget);
      await tap(tester, asPlanned);
      expect((await live(tester)).single.title, 'Therme');
      expect((await ways(tester)).single.title, 'Therme');
    });

    testWidgets('lädt sie nicht, steht „Noch mal versuchen“ da', (tester) async {
      await run(tester, () => db.customStatement('ALTER TABLE outings RENAME TO weg'));
      await show(tester, page());
      expect(find.byType(LoadFailed), findsOneWidget);
      await run(tester, () => db.customStatement('ALTER TABLE weg RENAME TO outings'));
      await tap(tester, find.text('Noch mal versuchen'));
      expect(plan, findsNWidgets(3));
    });

    testWidgets('beim Lesen steht ein Satz da, und Schließen vorher stört nicht', (tester) async {
      final reading = Completer<OutingSpots?>();
      await show(tester, page(read: () => reading.future));
      expect(plan, findsNothing);
      await tester.pumpWidget(const SizedBox());
      reading.complete(spots);
      await settled(tester, db);
      expect(tester.takeException(), isNull);
    });

    testWidgets('gemerkte Ziele lassen sich planen und vergessen, frühere stehen darunter', (tester) async {
      await planned(tester, on: '2026-12-20');
      await run(tester, () => db.markSpot((spot: 'Q4', title: 'Tierpark Sababurg'), SpotMark.saved));
      await show(tester, page());
      await tap(tester, find.text('Frühere Ausflüge'));
      expect(find.textContaining('20.12.2026, Burg Hanstein'), findsOneWidget);
      await tap(tester, find.text('Gemerkte Ziele'));
      await tap(tester, word('Planen für Samstag'));
      expect(find.text('Samstag, Tierpark Sababurg'), findsOneWidget);
      await tester.pageBack();
      await settled(tester, db);
      await tap(tester, word('Nicht mehr merken'));
      expect(find.text('Gemerkte Ziele'), findsNothing);
    });

    testWidgets('„Mehr dazu“ sagt nur, was belegt ist', (tester) async {
      await show(
        tester,
        Builder(
          builder: (context) => Scaffold(
            body: Column(
              children: [
                for (final id in ['Q4', 'Q6', 'Q7', 'Q2'])
                  TextButton(
                    onPressed: () => showSpotSheet(context, spots!, spots!.spot(id: id)!, '2026-12-26'),
                    child: Text(id),
                  ),
              ],
            ),
          ),
        ),
      );
      Future<void> seen(String id, List<String> there, [List<String> not = const []]) async {
        await tap(tester, find.text(id));
        for (final text in there) {
          expect(find.textContaining(text), findsOneWidget, reason: '$id: $text');
        }
        for (final text in not) {
          expect(find.textContaining(text), findsNothing, reason: '$id: $text');
        }
        await tester.tapAt(const Offset(180, 20));
        await tester.pumpAndSettle();
      }

      await seen(
        'Q4',
        [
          'Laut OpenStreetMap samstags von 9 bis 16 Uhr offen.',
          'Kostet Eintritt, der Preis steht nicht da.',
          'Tiergartenrunde',
          'Höhenmeter und Sperrungen stehen nicht da.',
        ],
        ['Zur Webseite', 'Wikipedia'],
      );
      await seen('Q6', ['Laut OpenStreetMap an dem Tag zu.', 'Eintritt: steht nicht da.'], ['Höhenmeter']);
      await seen('Q7', ['Die Zeiten sind verzwickt.']);
      await seen('Q2', ['Öffnungszeiten stehen nicht da.', 'Eintritt frei.', 'Bilder und Text bei Wikipedia']);
    });
  });

  group('Der fertige Tag', () {
    testWidgets('„So planen“ ohne eine einzige Änderung, Doppeltipp plant nur einmal', (tester) async {
      await show(tester, page());
      await planGoal(tester, 'Q3');
      expect(find.text('Samstag, Burg Hanstein'), findsOneWidget);
      expect(find.textContaining('trocken, 11°, dunkel ab 16:19'), findsOneWidget);
      for (final time in ['08:55', '09:40', '10:00', '11:00', '13:15', '14:05']) {
        expect(find.text(time), findsOneWidget, reason: time);
      }
      expect(find.textContaining('grob aus der Luftlinie geschätzt'), findsOneWidget);
      expect(find.text('Kleine Fassung'), findsOneWidget);
      await tester.ensureVisible(asPlanned);
      await tester.tap(asPlanned);
      await tester.tap(asPlanned, warnIfMissed: false);
      await settled(tester, db);
      final outing = (await live(tester)).single;
      expect((outing.day, outing.driveOwn, outing.smallSpot), ('2026-12-26', false, 'Q2'));
      expect((await ways(tester)).single.id, outing.tripId);
      expect(asPlanned, findsNothing);
      expect(word('Absagen'), findsOneWidget);

      await tester.pageBack();
      await settled(tester, db);
      expect(find.textContaining('Sa\u00a026.12., Burg Hanstein'), findsOneWidget);
      expect(find.text('Noch einen Tag planen'), findsOneWidget);
    });

    testWidgets('„Rückgängig“ nach dem Planen nimmt alles zurück und schließt die Seite', (tester) async {
      await show(tester, page());
      await planGoal(tester, 'Q3');
      await tap(tester, asPlanned);
      await tap(tester, find.text('Rückgängig'));
      expect(await live(tester), isEmpty);
      expect(await ways(tester), isEmpty);
      expect(find.byType(OutingDayScreen), findsNothing);
    });

    testWidgets('Fahrt, Essen und Geld lassen sich ändern', (tester) async {
      await show(tester, page());
      await planGoal(tester, 'Q3');
      await tap(tester, find.text('5 mehr'));
      expect(find.textContaining('geschätzt'), findsNothing);
      expect(find.text('09:55'), findsOneWidget);
      await tap(tester, find.text('Eigene Minuten'));
      await tester.enterText(find.byType(TextField), 'viel');
      await tap(tester, find.text('Übernehmen'));
      expect(find.textContaining('Das lese ich nicht als Zahl'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '40');
      await tap(tester, find.text('Übernehmen'));
      expect(find.text('10:10'), findsOneWidget);

      expect(find.text('Brote'), findsOneWidget);
      await tap(tester, chip('Dort etwas holen'));
      expect(find.text('Brote'), findsNothing);
      expect(find.textContaining('für die Fahrt und Essen'), findsOneWidget);
      await tap(tester, chip('10\u00a0€'));
      expect(find.textContaining('für die Fahrt, Essen und Eintritt'), findsOneWidget);
      await tap(tester, asPlanned);
      final outing = (await live(tester)).single;
      expect((outing.driveOwn, outing.food, outing.entryCents), (true, OutingFood.there, 1000));
      expect((await ways(tester)).single.wayMin, 40);
    });

    testWidgets('Zurück mit Änderungen fragt nach, ohne nicht', (tester) async {
      await show(tester, page());
      await planGoal(tester, 'Q3');
      await tester.pageBack();
      await settled(tester, db);
      expect(find.byType(OutingDayScreen), findsNothing);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 600)));
      await planGoal(tester, 'Q3');
      await tap(tester, find.text('5 mehr'));
      await tester.pageBack();
      await settled(tester, db);
      expect(find.text('Änderungen verwerfen?'), findsOneWidget);
      await tap(tester, find.text('Verwerfen'));
      expect(find.byType(OutingDayScreen), findsNothing);
      expect(await live(tester), isEmpty);
    });

    testWidgets('scheitert das Speichern, bleibt die Eingabe stehen', (tester) async {
      await show(tester, page());
      await planGoal(tester, 'Q3');
      await tap(tester, find.text('5 mehr'));
      await block(tester, 'outings');
      await tap(tester, asPlanned);
      expect(find.text(notSaved), findsOneWidget);
      expect(find.text('09:55'), findsOneWidget);
      await run(tester, () => db.customStatement('DROP TRIGGER voll'));
      await tap(tester, asPlanned);
      expect(await live(tester), hasLength(1));
    });

    testWidgets('kleine Fassung ändert denselben Weg, Abgehaktes bleibt, „Rückgängig“ holt die große', (tester) async {
      await planned(tester);
      final before = (await ways(tester)).single;
      await show(tester, page());
      await tap(tester, find.text('Ansehen'));
      await tap(tester, find.text('Kleine Fassung nehmen'));
      final after = (await ways(tester)).single;
      expect((after.id, after.title), (before.id, 'Karlsaue'));
      expect(packList(after.items).where((i) => i.done).map((i) => i.name), ['Handy']);
      expect((await live(tester)).single.size, OutingSize.small);
      expect(find.text('Samstag, Karlsaue'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      expect((await ways(tester)).single.title, 'Burg Hanstein');
      expect(find.text('Samstag, Burg Hanstein'), findsOneWidget);
    });

    testWidgets('nichts in der Nähe: eine Runde ab der Haustür, ohne Weg', (tester) async {
      await planned(tester);
      await weather.setPlace((name: 'List', region: '', country: 'Deutschland', lat: 55.0, lon: 8.4));
      await show(tester, page());
      await tap(tester, find.text('Ansehen'));
      expect(find.textContaining('Eine Runde ab der Haustür'), findsOneWidget);
      await tap(tester, find.text('Kleine Fassung nehmen'));
      expect(await ways(tester), isEmpty);
      expect((await live(tester)).single.title, doorRound);
      expect(find.text('Samstag, $doorRound'), findsOneWidget);
    });

    testWidgets('„Absagen“ ohne Rückfrage, das Ziel ist gemerkt, „Rückgängig“ geht auch danach', (tester) async {
      await planned(tester);
      await show(tester, page());
      await tap(tester, find.text('Ansehen'));
      await tap(tester, word('Absagen'));
      expect(find.byType(OutingDayScreen), findsNothing);
      expect(find.text(canceledText), findsOneWidget);
      expect(await ways(tester), isEmpty);
      expect((await run(tester, () => db.spotMarks(SpotMark.saved))).single.title, 'Burg Hanstein');
      await tap(tester, find.text('Rückgängig'));
      expect(await live(tester), hasLength(1));
      expect(await ways(tester), hasLength(1));
      expect(await run(tester, () => db.spotMarks(SpotMark.saved)), isEmpty);
    });

    testWidgets('„Anderer Tag“ nimmt den Weg mit', (tester) async {
      await planned(tester);
      final before = (await ways(tester)).single;
      await show(tester, page());
      await tap(tester, find.text('Ansehen'));
      await tap(tester, word('Anderer Tag'));
      await tap(tester, day('2026-12-28'));
      await settled(tester, db);
      final after = (await ways(tester)).single;
      expect((after.id, after.at), (before.id, DateTime(2026, 12, 28, 11)));
      expect((await live(tester)).single.day, '2026-12-28');
      expect(find.text('Montag, Burg Hanstein'), findsOneWidget);
    });

    testWidgets('einpacken hakt im selben Weg ab, den „Losgehen“ zeigt', (tester) async {
      await planned(tester);
      await show(tester, page());
      await tap(tester, find.text('Ansehen'));
      await tap(tester, find.byWidgetPredicate((w) => w is CheckRing && w.label == 'Schlüssel einpacken'));
      expect(packList((await ways(tester)).single.items).every((i) => i.done), isTrue);
    });

    testWidgets('ist „Losgehen“ aus, sagt die Seite es und bietet das Einschalten an', (tester) async {
      await planned(tester);
      await run(tester, () => db.savePrefs(const SettingsCompanion(tripsOn: Value(false))));
      await show(tester, page());
      await tap(tester, find.text('Ansehen'));
      expect(find.text('Losgehen ist aus, darum meldet sich nichts.'), findsOneWidget);
      await tap(tester, word('Einschalten'));
      expect((await run(tester, db.prefs)).tripsOn, isTrue);
      expect(find.text('Losgehen ist aus, darum meldet sich nichts.'), findsNothing);
    });
  });

  group('Der Tag muss passen', () {
    testWidgets('eine alte Karte rechnet beim Tippen ab jetzt', (tester) async {
      now = DateTime(2026, 12, 26, 8);
      await show(tester, page());
      now = DateTime(2026, 12, 26, 10, 50);
      await planGoal(tester, 'Q3');
      expect(find.text('Samstag, Burg Hanstein'), findsOneWidget);
      expect(find.text('11:45'), findsOneWidget);
      expect(find.text('12:45'), findsOneWidget);
    });

    testWidgets('passt es heute nicht mehr, steht der nächste passende Tag da', (tester) async {
      now = DateTime(2026, 12, 26, 8);
      await show(tester, page());
      now = DateTime(2026, 12, 26, 14, 30);
      await planGoal(tester, 'Q3');
      expect(find.text('Heute reicht die Zeit nicht'), findsOneWidget);
      // Sonntag regnet es
      expect(find.textContaining('Der nächste passende Tag ist Montag, 28.\u00a0Dezember.'), findsOneWidget);
      await tap(tester, find.text('Zurück'));
      expect(find.byType(OutingDayScreen), findsNothing);
      await planGoal(tester, 'Q3');
      await tap(tester, find.text('Montag nehmen'));
      expect(find.text('Montag, Burg Hanstein'), findsOneWidget);
    });

    testWidgets('die kleine Fassung rechnet ab jetzt', (tester) async {
      now = DateTime(2026, 12, 26, 9);
      await planned(tester);
      await weary(tester);
      await show(tester, page());
      now = DateTime(2026, 12, 26, 13, 20);
      await tap(tester, find.text('Kleine Fassung nehmen'));
      expect((await ways(tester)).single.at, DateTime(2026, 12, 26, 14, 30));
    });

    testWidgets('passt die kleine Fassung heute nicht mehr, sagt sie es', (tester) async {
      now = DateTime(2026, 12, 26, 9);
      await planned(tester);
      await weary(tester);
      await show(tester, page());
      now = DateTime(2026, 12, 26, 13, 55);
      await tap(tester, find.text('Kleine Fassung nehmen'));
      expect(find.text('Heute reicht die Zeit nicht'), findsOneWidget);
      expect((await live(tester)).single.title, 'Burg Hanstein');
      await tap(tester, find.text('Montag nehmen'));
      final small = (await live(tester)).single;
      expect((small.title, small.day, small.size), ('Karlsaue', '2026-12-28', OutingSize.small));
      expect((await ways(tester)).single.at, DateTime(2026, 12, 28, 14));
    });

    testWidgets('eine offene Seite plant keine Abfahrt, die schon vorbei ist', (tester) async {
      now = DateTime(2026, 12, 26, 8);
      await show(tester, page());
      await planGoal(tester, 'Q3');
      now = DateTime(2026, 12, 26, 10, 30);
      weather.turn();
      await settled(tester, db);
      expect(find.text('Los wäre um 10:00 gewesen. Wähl oben eine andere Uhrzeit.'), findsOneWidget);
      expect(tester.widget<FilledButton>(asPlanned).onPressed, isNull);
    });

    testWidgets('bei Sturm nichts draußen, auch keine Runde ab der Haustür', (tester) async {
      now = DateTime(2026, 12, 26, 9);
      weather.days['2026-12-26'] = _sky(gusts: 90, dark: '2026-12-26 16:19');
      await planned(tester);
      await weary(tester);
      await weather.setPlace((name: 'List', region: '', country: 'Deutschland', lat: 55.0, lon: 8.4));
      await show(tester, page());
      expect(find.text('Heute besser zu Hause.'), findsOneWidget);
      expect(find.textContaining('Runde ab der Haustür'), findsNothing);
      expect(find.text('Kleine Fassung nehmen'), findsNothing);
      await tap(tester, find.text('Ansehen'));
      expect(find.text('Heute besser zu Hause.'), findsOneWidget);
      expect(find.textContaining('Runde ab der Haustür'), findsNothing);
    });

    testWidgets('bei Sturm ohne Ziel drinnen sagt die Suche es auch', (tester) async {
      weather.days['2026-12-26'] = _sky(code: 95);
      await weather.setPlace((name: 'List', region: '', country: 'Deutschland', lat: 55.0, lon: 8.4));
      await show(tester, page());
      await tap(tester, day('2026-12-26'));
      expect(find.text('An dem Tag besser zu Hause.'), findsOneWidget);
      expect(find.text('Weiter weg suchen'), findsNothing);
      expect(find.text('Anderer Tag'), findsOneWidget);
    });

    testWidgets('bei Glätte gibt es weder „Trotzdem zeigen“ noch die Runde', (tester) async {
      weather.days['2026-12-26'] = _sky(max: 0, rain: true, code: 66);
      await planned(tester);
      await weather.setPlace((name: 'List', region: '', country: 'Deutschland', lat: 55.0, lon: 8.4));
      await show(tester, page());
      await tap(tester, find.text('Noch einen Tag planen'));
      await tap(tester, day('2026-12-26'));
      expect(find.textContaining('Für den Tag ist Glätte angesagt.'), findsOneWidget);
      expect(find.text('An dem Tag besser zu Hause.'), findsOneWidget);
      expect(find.text('Trotzdem zeigen'), findsNothing);
      await tap(tester, find.text('Ansehen'));
      expect(find.textContaining('Runde ab der Haustür'), findsNothing);
    });

    testWidgets('ein gemerktes Ziel draußen geht bei Sturm nicht', (tester) async {
      await saved(tester, 'Q3');
      await show(tester, page());
      await tap(tester, day('2026-12-31'));
      await tap(tester, find.text('Gemerkte Ziele'));
      await tap(tester, word('Planen für Donnerstag'));
      expect(find.text('Am Donnerstag besser drinnen'), findsOneWidget);
      expect(find.text('Trotzdem planen'), findsNothing);
      await tap(tester, find.text('Freitag nehmen'));
      expect(find.text('Freitag, Burg Hanstein'), findsOneWidget);
    });

    testWidgets('gemerkte Minuten und Öffnungszeit gelten zusammen', (tester) async {
      await weather.setPlace(_hannover);
      await remember(tester, 'Heimatmuseum', 10);
      await saved(tester, 'Q15');
      await show(tester, page());
      await tap(tester, day('2026-12-27'));
      await tap(tester, find.text('Gemerkte Ziele'));
      await tap(tester, word('Planen für Sonntag'));
      await tap(tester, asPlanned);
      final trip = (await ways(tester)).firstWhere((t) => t.at.year == 2026 && t.at.day == 27);
      expect((trip.at, trip.wayMin), (DateTime(2026, 12, 27, 14), 10));
      expect((await live(tester)).single.driveOwn, isTrue);
    });

    testWidgets('auch eine Karte nimmt gemerkte Minuten, ohne dass dort je ein Ausflug war', (tester) async {
      await remember(tester, 'Karlsaue', 25);
      await show(tester, page());
      final card = find.byKey(const ValueKey('Q2'));
      expect(find.descendant(of: card, matching: find.textContaining('Etwa 25\u00a0Minuten Fahrt.')), findsOneWidget);
    });

    testWidgets('ein gemerktes Ziel vor verschlossener Tür: nächster offener Tag, trotzdem geht', (tester) async {
      await weather.setPlace(_hannover);
      await saved(tester, 'Q15');
      await show(tester, page());
      await tap(tester, day('2026-12-28'));
      await tap(tester, find.text('Gemerkte Ziele'));
      await tap(tester, word('Planen für Montag'));
      expect(find.text('An dem Tag zu'), findsOneWidget);
      expect(find.textContaining('Sonntag, 3.\u00a0Januar.'), findsOneWidget);
      await tap(tester, find.text('Trotzdem planen'));
      expect(find.text('Montag, Heimatmuseum'), findsOneWidget);
      await tester.pageBack();
      await settled(tester, db);
      await tap(tester, word('Planen für Montag'));
      await tap(tester, find.text('Sonntag nehmen'));
      expect(find.text('Sonntag, Heimatmuseum'), findsOneWidget);
      expect(find.text('14:00'), findsOneWidget);
    });

    testWidgets('„Anderer Tag“ schiebt nicht vor eine verschlossene Tür', (tester) async {
      await weather.setPlace(_hannover);
      await planned(tester, on: '2026-12-27', title: 'Heimatmuseum', spot: 'Q15');
      await show(tester, page());
      await tap(tester, find.text('Ansehen'));
      await tap(tester, word('Anderer Tag'));
      await tap(tester, day('2026-12-28'));
      await settled(tester, db);
      expect(find.text('An dem Tag zu'), findsOneWidget);
      await tap(tester, find.widgetWithText(TextButton, 'Zurück'));
      expect((await live(tester)).single.day, '2026-12-27');
      await tap(tester, word('Anderer Tag'));
      await tap(tester, day('2026-12-28'));
      await settled(tester, db);
      await tap(tester, find.text('Trotzdem planen'));
      expect((await live(tester)).single.day, '2026-12-28');
    });

    testWidgets('„Anderer Tag“ sieht auch bei der kleinen Fassung nach', (tester) async {
      await planned(tester, title: 'Aquarium', spot: 'Q8');
      await run(tester, () => db.update(db.outings).write(const OutingsCompanion(size: Value(OutingSize.small))));
      await show(tester, page());
      await tap(tester, find.text('Ansehen'));
      await tap(tester, word('Anderer Tag'));
      await tap(tester, day('2026-12-28'));
      await settled(tester, db);
      expect(find.text('An dem Tag zu'), findsOneWidget);
      expect((await live(tester)).single.day, '2026-12-26');
    });

    testWidgets('eine selbst gewählte Uhrzeit rückt in die Öffnungszeit', (tester) async {
      await weather.setPlace(_hannover);
      await planned(tester, title: 'Heimatmuseum', spot: 'Q15');
      await run(tester, () => db.update(db.trips).write(TripsCompanion(at: Value(DateTime(2026, 12, 26, 12)))));
      await show(tester, page());
      await tap(tester, find.text('Ansehen'));
      await tap(tester, word('Anderer Tag'));
      await tap(tester, day('2026-12-27'));
      expect((await ways(tester)).single.at, DateTime(2026, 12, 27, 14));
    });

    testWidgets('eine selbst gewählte Uhrzeit bleibt nur, wenn das Ziel da offen hat', (tester) async {
      final file = File('../crates/domain/fixtures/outing/ziele.txt').readAsStringSync();
      final more = await run(
        tester,
        () => OutingSpots.read(
          file: utf8.encode(
            '${file.trimRight()}\nQ20\tMuseum am Fluss\tmuseum\t51.31\t9.48\t1\tMuseum in Hessen\t\t'
            '0101-1231:6:0700-1800;0101-1231:7:1000-1300\t\t\t\tDE\n',
          ),
        ),
      );
      // 11:30 geht mit 90 Minuten gerade noch
      for (final (own, there) in [((15, 0), (11, 0)), ((8, 0), (11, 0)), ((11, 30), (11, 30))]) {
        await planned(tester, title: 'Museum am Fluss', spot: 'Q20');
        await run(
          tester,
          () => db.update(db.trips).write(TripsCompanion(at: Value(DateTime(2026, 12, 26, own.$1, own.$2)))),
        );
        await show(tester, page(read: () async => more));
        await tap(tester, find.text('Ansehen'));
        await tap(tester, word('Anderer Tag'));
        await tap(tester, day('2026-12-27'));
        expect((await ways(tester)).single.at, DateTime(2026, 12, 27, there.$1, there.$2), reason: '$own');
        await run(tester, () => db.delete(db.outings).go());
        await run(tester, () => db.delete(db.trips).go());
      }
    });

    testWidgets('außerhalb der Saison heißt es nicht „Samstags zu“', (tester) async {
      await saved(tester, 'Q6');
      await show(tester, page());
      await tap(tester, day('2026-12-26'));
      await tap(tester, find.text('Gemerkte Ziele'));
      await tap(tester, word('Planen für Samstag'));
      expect(find.text('An dem Tag zu'), findsOneWidget);
      expect(find.textContaining('(Bad Wildungen)“ an dem Tag zu.'), findsOneWidget);
    });

    testWidgets('bei Sturm mit gewählter Lust heißt es nicht „besser zu Hause“', (tester) async {
      weather.days['2026-12-26'] = _sky(gusts: 90);
      await show(tester, page());
      await tap(tester, day('2026-12-26'));
      expect(plan, findsWidgets);
      await tap(tester, find.text('Ändern'));
      await tap(tester, chip('See'));
      expect(find.text('Dafür finde ich in der Nähe nichts.'), findsOneWidget);
      expect(find.textContaining('besser zu Hause'), findsNothing);
      await tap(tester, find.text('Alles zeigen'));
      expect(plan, findsWidgets);
    });

    testWidgets('spät am Abend gibt es für heute kein eigenes Ziel mehr', (tester) async {
      now = DateTime(2026, 12, 26, 22, 50);
      await show(tester, page());
      await tap(tester, day('2026-12-26'));
      await tap(tester, find.text('Eigenes Ziel'));
      await tap(tester, chip('Therme'));
      await tap(tester, find.widgetWithText(FilledButton, 'Diesen Tag planen'));
      expect(find.text('Heute reicht die Zeit nicht'), findsOneWidget);
      expect(find.text('Trotzdem planen'), findsNothing);
      await tap(tester, find.text('Sonntag nehmen'));
      expect(find.text('Sonntag, Therme'), findsOneWidget);
    });

    testWidgets('ohne Öffnungszeiten steht das auf dem fertigen Tag, mit Link', (tester) async {
      await planned(tester);
      await planned(tester, id: 'b', on: '2026-12-28', title: 'Karlsaue', spot: 'Q2');
      await show(tester, page());
      await tap(tester, find.text('Ansehen').first);
      expect(find.text('Öffnungszeiten stehen nicht da. Schau vorher kurz nach.'), findsOneWidget);
      expect(word('Zur Webseite'), findsOneWidget);
      await tester.pageBack();
      await settled(tester, db);
      await tap(tester, find.text('Ansehen').last);
      expect(find.text('Montag, Karlsaue'), findsOneWidget);
      expect(find.textContaining('Öffnungszeiten'), findsNothing);
    });

    testWidgets('die kleine Fassung steht erst da, wenn sie gesucht ist, und nicht nach einem Fehler', (tester) async {
      await planned(tester);
      for (final fails in [false, true]) {
        final wait = Completer<void>();
        final slow = _Slow(spots!, wait.future);
        await show(
          tester,
          OutingDayScreen(
            db: db,
            calendars: FakeCalendars(),
            weather: weather,
            id: 'a',
            spots: () async => slow,
            now: () => now,
          ),
        );
        expect(find.text('Samstag, Burg Hanstein'), findsOneWidget);
        expect(find.byType(SmallVersion), findsNothing);
        fails ? wait.completeError(StateError('kaputt')) : wait.complete();
        await settled(tester, db);
        expect(find.byType(SmallVersion), fails ? findsNothing : findsOneWidget);
      }
    });
  });

  group('Dunkel', () {
    OutingRow row({String? spot}) => OutingRow(
      id: 'a',
      day: '2026-12-26',
      spot: spot,
      title: 'Familie besuchen',
      country: 'DE',
      indoors: false,
      size: OutingSize.big,
      stayMin: 90,
      food: OutingFood.home,
      driveOwn: false,
      words: '',
      updatedAt: now,
    );
    Trip trip(int hour) => Trip(
      id: 't',
      title: 'Familie besuchen',
      at: DateTime(2026, 12, 26, hour),
      wayMin: 10,
      readyMin: 45,
      breakfastMin: 0,
      bufferMin: 10,
      items: '[]',
      updatedAt: now,
    );
    int stays(OutingRow o, int hour) =>
        (planOf(o, trip(hour), 'Europe/Berlin', setS: _at('2026-12-26 16:19')).backMs -
            trip(hour).at.millisecondsSinceEpoch) ~/
        60000;

    test('ein eigenes Ziel hängt nicht am Tageslicht', () {
      expect(stays(row(), 17), 90);
      expect(stays(row(), 15), 90);
    });

    test('ein Ziel aus der Datei endet vor der Dunkelheit, aber nie nach null Minuten', () {
      expect(stays(row(spot: 'Q3'), 15), 49);
      expect(stays(row(spot: 'Q3'), 17), 90);
    });

    testWidgets('wer erst im Dunkeln ankommt, liest es', (tester) async {
      await planned(tester);
      await run(tester, () => db.update(db.trips).write(TripsCompanion(at: Value(DateTime(2026, 12, 26, 17)))));
      await show(tester, page());
      await tap(tester, find.text('Ansehen'));
      expect(find.text('Dann ist es schon dunkel.'), findsOneWidget);
      expect(find.text('Zurück geht es, bevor es dunkel wird.'), findsNothing);
    });
  });

  group('Zwei am Tag', () {
    testWidgets('beide bleiben, ein Satz sagt es', (tester) async {
      await planned(tester);
      await show(tester, page());
      await tap(tester, find.text('Noch einen Tag planen'));
      await tap(tester, day('2026-12-26'));
      await planGoal(tester, 'Q2');
      expect(find.text('An dem Tag steht auch „Burg Hanstein“.'), findsOneWidget);
      await tap(tester, asPlanned);
      expect({for (final o in await live(tester)) o.title}, {'Burg Hanstein', 'Karlsaue'});
      expect(await ways(tester), hasLength(2));
    });

    testWidgets('was heute schon war, bleibt stehen und lässt sich nicht mehr verschieben', (tester) async {
      now = DateTime(2026, 12, 26, 13);
      await planned(tester);
      await show(tester, page());
      await tap(tester, find.text('Ansehen'));
      expect(word('Anderer Tag'), findsOneWidget);
      now = DateTime(2026, 12, 26, 15);
      weather.turn();
      await settled(tester, db);
      for (final gone in ['Ändern', 'Anderer Tag', 'Absagen']) {
        expect(word(gone), findsNothing, reason: gone);
      }
      await run(
        tester,
        () => db.planOuting(
          const OutingsCompanion(
            id: Value('b'),
            day: Value('2026-12-26'),
            title: Value('Therme'),
            stayMin: Value(90),
            driveOwn: Value(false),
          ),
        ),
      );
      expect({for (final o in await live(tester)) o.title}, {'Burg Hanstein', 'Therme'});
    });
  });

  group('Eigenes Ziel im Ausland', () {
    testWidgets('außerhalb der zehn Länder steht der Ausweis auf der Liste', (tester) async {
      final draft = await run(tester, () async {
        final stand = await loadOutings(db, FakeCalendars(), now);
        return OutingDesk(db: db, stand: stand, weather: weather, spots: spots, now: now).own((
          title: 'Altstadt',
          place: (name: 'Bozen', region: 'Südtirol', country: 'Italien', lat: 46.5, lon: 11.4),
          indoors: false,
        ), '2026-12-26');
      });
      expect(packList(draft.trip!.items).map((i) => i.name), contains('Ausweis'));
      await show(
        tester,
        OutingDayScreen(
          db: db,
          calendars: FakeCalendars(),
          weather: weather,
          draft: draft,
          spots: () async => spots,
          now: () => now,
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('Samstag, Altstadt'), findsOneWidget);
    });
  });

  group('Am Tag selbst', () {
    setUp(() => now = DateTime(2026, 12, 26, 9));

    testWidgets('wenig Kraft: die kleine Fassung steht oben, die große darunter', (tester) async {
      await planned(tester);
      await weary(tester);
      await show(tester, page());
      expect(find.text('Heute, Burg Hanstein'), findsOneWidget);
      expect(find.textContaining('Heute reicht auch die kleine Fassung.'), findsOneWidget);
      expect(
        tester.getTopLeft(find.byType(SmallVersion)).dy,
        lessThan(tester.getTopLeft(find.text('Burg Hanstein').last).dy),
      );
      await tap(tester, find.text('Kleine Fassung nehmen'));
      expect((await live(tester)).single.size, OutingSize.small);
    });

    testWidgets('nach der Rückkehr steht er unter den früheren, die Kachel ist wieder ruhig', (tester) async {
      await planned(tester);
      expect(await run(tester, () => outingStatus(db, now)), (text: 'Heute, Burg Hanstein', due: true));
      now = DateTime(2026, 12, 26, 15);
      expect(await run(tester, () => outingStatus(db, now)), (text: noOuting, due: false));
      await show(tester, page());
      expect(find.text('Frühere Ausflüge'), findsOneWidget);
      expect(find.text('Ansehen'), findsNothing);
    });

    testWidgets('die Karte fragt erst, wenn der Ausflug nicht mehr als geplant dasteht', (tester) async {
      await planned(tester);
      await run(tester, () => db.update(db.trips).write(TripsCompanion(at: Value(DateTime(2026, 12, 26, 14, 45)))));
      for (final (minute, asks) in [(35, false), (45, true)]) {
        now = DateTime(2026, 12, 26, 16, minute);
        await show(tester, page());
        expect(find.byType(OutingAskCard), asks ? findsOneWidget : findsNothing, reason: '16:$minute');
        expect(find.text('Ansehen'), asks ? findsNothing : findsOneWidget, reason: '16:$minute');
      }
    });

    testWidgets('nach der Rückkehr fragt oben die Karte, „Schließen“ beendet es, die Seite geht weiter', (
      tester,
    ) async {
      await planned(tester);
      await show(tester, page());
      expect(find.byType(OutingAskCard), findsNothing);
      now = DateTime(2026, 12, 26, 15);
      await show(tester, page());
      expect(find.byType(OutingAskCard), findsOneWidget);
      await tap(tester, word('Schließen'));
      expect(find.byType(OutingAskCard), findsNothing);
      await tap(tester, find.text('Rückgängig'));
      expect(find.byType(OutingAskCard), findsOneWidget);

      await tap(tester, find.text('Frühere Ausflüge'));
      await tap(tester, word('Sa\u00a026.12.2026, Burg Hanstein'));
      expect(find.byType(OutingPageScreen), findsOneWidget);
      await tap(tester, find.text('Fertig'));
      await tester.pageBack();
      await settled(tester, db);
      // mit Seite ist die Frage beantwortet
      expect(find.byType(OutingAskCard), findsNothing);
      await tap(tester, word('Sa\u00a026.12.2026, Burg Hanstein'));
      expect(find.text('Fertig'), findsNothing);
    });
  });

  group('Kachel', () {
    testWidgets('nach Mitternacht gilt der Ausflug bis zur Rückkehr', (tester) async {
      await planned(tester, title: 'Therme', spot: null);
      await run(tester, () => db.update(db.trips).write(TripsCompanion(at: Value(DateTime(2026, 12, 26, 22)))));
      now = DateTime(2026, 12, 27, 0, 5);
      expect(await run(tester, () => outingStatus(db, now)), (text: 'Sa\u00a026.12., Therme', due: true));
    });

    testWidgets('Stand für aus, nichts und geplant', (tester) async {
      expect(await run(tester, () => outingStatus(db, now)), (text: noOuting, due: false));
      await planned(tester);
      expect(await run(tester, () => outingStatus(db, now)), (text: 'Sa\u00a026.12., Burg Hanstein', due: false));
      await run(tester, () => db.savePrefs(const SettingsCompanion(outingsOn: Value(false))));
      expect(await run(tester, () => outingStatus(db, now)), (text: 'Aus', due: false));
    });
  });

  group('Von anderen Seiten', () {
    TripsScreen trips() => TripsScreen(
      db: db,
      calendars: FakeCalendars(),
      notifier: FakeNotifier(),
      onWake: () {},
      weather: weather,
      now: () => now,
    );

    testWidgets('„Losgehen“: die Karte führt zum Ausflug, „Fällt aus“ sagt ihn ab', (tester) async {
      await planned(tester);
      await show(tester, trips());
      expect(find.text('Gehört zu deinem Ausflug.'), findsOneWidget);
      await tap(tester, word('Zum Ausflug'));
      expect(find.text('Samstag, Burg Hanstein'), findsOneWidget);
      await tester.pageBack();
      await settled(tester, db);
      await tap(tester, word('Fällt aus'));
      expect(await live(tester), isEmpty);
      await tap(tester, find.text('Rückgängig'));
      expect(await live(tester), hasLength(1));
    });

    testWidgets('„Losgehen“: ist Ausflug aus, bleibt der Weg ein gewöhnlicher Weg', (tester) async {
      await planned(tester);
      await run(tester, () => db.savePrefs(const SettingsCompanion(outingsOn: Value(false))));
      await show(tester, trips());
      expect(find.text('Burg Hanstein'), findsOneWidget);
      expect(find.text('Gehört zu deinem Ausflug.'), findsNothing);
    });

    testWidgets('„Ideen für heute“: nur Orte mit passender Art bieten den ganzen Tag an', (tester) async {
      await run(tester, () async {
        await db.savePrefs(const SettingsCompanion(ideasOn: Value(true)));
        for (final title in ['Park', 'Café']) {
          await db.saveIdea(ideaRow(ideaTemplates.firstWhere((d) => d.title == title)));
        }
        await db
            .into(db.moods)
            .insert(MoodsCompanion.insert(id: 'm', day: await db.today(), drive: const Value(5), updatedAt: now));
      });
      Widget ideas({FakeCalendars? calendars}) =>
          IdeasScreen(db: db, live: ValueNotifier<Today?>(null), weather: weather, calendars: calendars);
      await show(tester, ideas(calendars: FakeCalendars()));
      expect(find.text('Café'), findsOneWidget);
      expect(find.text('Park'), findsOneWidget);
      expect(find.text('Ganzen Tag planen'), findsOneWidget);
      await tap(tester, find.text('Ganzen Tag planen'));
      expect(tester.widget<OutingScreen>(find.byType(OutingScreen)).wish, SpotWish.garden);
      await show(tester, ideas());
      expect(find.text('Ganzen Tag planen'), findsNothing);
    });
  });

  group('Bilder', () {
    for (final (look, scale, size) in [
      (Brightness.light, 1.0, const Size(360, 2500)),
      (Brightness.dark, 1.0, const Size(360, 2500)),
      (Brightness.light, 2.0, const Size(360, 5400)),
    ]) {
      final name = '${look.name}-$scale';
      testWidgets('Seite, Tag und geplant in $name, auch mit langen Namen', (tester) async {
        final semantics = tester.ensureSemantics();
        now = DateTime(2026, 7, 10, 18);
        weather.days.addAll({
          '2026-07-11': _sky(max: 24, dark: '2026-07-11 21:35'),
          '2026-07-12': _sky(max: 21, rain: true),
          '2026-07-13': _sky(max: 27, rain: true, code: 95),
          '2026-07-14': _sky(max: 19),
        });
        await run(tester, () => db.markSpot((spot: 'Q6', title: spots!.spot(id: 'Q6')!.name), SpotMark.saved));
        await show(tester, page(), look: look, scale: scale, size: size);
        expect(tester.takeException(), isNull);
        await takePicture(tester, 'ausflug-$name');
        await tap(tester, word('Ändern'));
        await tap(tester, chip('Burg oder Schloss'));
        await tap(tester, chip('bis etwa 90\u00a0Minuten'));
        expect(find.text('Schloss Friedrichstein (Bad Wildungen)'), findsWidgets);
        await takePicture(tester, 'ausflug-wahl-$name');
        await planGoal(tester, 'Q6');
        expect(tester.takeException(), isNull);
        await takePicture(tester, 'ausflug-tag-$name');
        await tap(tester, asPlanned);
        await takePicture(tester, 'ausflug-geplant-$name');
        await tester.pageBack();
        await settled(tester, db);
        expect(tester.takeException(), isNull);
        await takePicture(tester, 'ausflug-danach-$name');
        now = DateTime(2026, 7, 11, 20);
        await show(tester, page(), look: look, scale: scale, size: size);
        await tap(tester, find.text('Frühere Ausflüge'));
        expect(tester.takeException(), isNull);
        await takePicture(tester, 'ausflug-gewesen-$name');
        semantics.dispose();
      });
    }

    for (final (look, scale) in [(Brightness.light, 1.0), (Brightness.dark, 1.0), (Brightness.light, 2.0)]) {
      final name = '${look.name}-$scale';
      testWidgets('Rückfrage, Satz bei Sturm und zweiter Ausflug in $name', (tester) async {
        final size = Size(360, scale == 1 ? 1600 : 3600);
        now = DateTime(2026, 7, 11, 9);
        weather.days['2026-07-13'] = _sky(max: 27, code: 95);
        await planned(tester, on: '2026-07-13', title: 'Schloss Friedrichstein (Bad Wildungen)', spot: 'Q6');
        await planned(tester, id: 'b', on: '2026-07-13');
        await show(tester, page(), look: look, scale: scale, size: size);
        await tap(tester, find.text('Ansehen').last);
        expect(tester.takeException(), isNull);
        await takePicture(tester, 'ausflug-zwei-$name');
        await tester.pageBack();
        await settled(tester, db);
        await tap(tester, find.text('Ansehen').first);
        await tap(tester, word('Anderer Tag'));
        await tap(tester, day('2026-07-14'));
        await settled(tester, db);
        expect(find.text('An dem Tag zu'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await takePicture(tester, 'ausflug-frage-$name');
      });
    }

    testWidgets('TalkBack: jeder Knopf nennt sein Ziel, das Symbol der Art ist stumm', (tester) async {
      final semantics = tester.ensureSemantics();
      await show(tester, page());
      for (final name in goals(tester)) {
        expect(find.bySemanticsLabel('Diesen Tag planen: $name'), findsOneWidget);
        expect(find.bySemanticsLabel('Mehr dazu: $name'), findsOneWidget);
      }
      expect(find.bySemanticsLabel('Samstag, 26. Dez., trocken, 11 Grad'), findsOneWidget);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      semantics.dispose();
    });
  });
}
