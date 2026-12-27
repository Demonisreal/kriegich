import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/journeys.dart';
import 'package:schritt/data/outing_tables.dart';
import 'package:schritt/data/outings.dart';
import 'package:schritt/data/trips.dart';
import 'package:schritt/features/wake/extra.dart' show movedExtras;
import 'package:schritt/src/rust/frb_generated.dart';

import 'fakes.dart';

const _castle = (spot: 'Q3', title: 'Burg Hanstein');

void main() {
  late AppDb db;
  final eleven = DateTime(2026, 12, 26, 11);

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async => db = await bareDb());
  tearDown(() => db.close());

  OutingsCompanion plan(
    String id, {
    String day = '2026-12-26',
    String? spot = 'Q3',
    String title = 'Burg Hanstein',
    bool driveOwn = false,
    OutingSize size = OutingSize.big,
  }) => OutingsCompanion(
    id: Value(id),
    day: Value(day),
    spot: Value(spot),
    title: Value(title),
    lat: Value(spot == null ? null : 51.3395),
    lon: Value(spot == null ? null : 9.9404),
    size: Value(size),
    stayMin: const Value(90),
    driveOwn: Value(driveOwn),
  );

  TripsCompanion way({
    String title = 'Burg Hanstein',
    int minutes = 50,
    DateTime? at,
    List<PackItem> items = const [(name: 'Handy', done: false)],
  }) => TripsCompanion(
    title: Value(title),
    at: Value(at ?? eleven),
    wayMin: Value(minutes),
    readyMin: const Value(45),
    breakfastMin: const Value(20),
    bufferMin: const Value(10),
    items: Value(packJson(items)),
  );

  Future<List<Trip>> trips() async => [
    for (final t in await db.select(db.trips).get())
      if (t.deletedAt == null) t,
  ];
  Future<OutingMarkRow?> mark(String spot) =>
      (db.select(db.outingMarks)..where((m) => m.spot.equals(spot))).getSingleOrNull();
  Future<int?> remembered(String title) async =>
      (await db.liveWays()).where((w) => sameWay(w.name, title)).firstOrNull?.minutes;

  group('Planen', () {
    test('legt den Weg in „Losgehen“ mit an, „Rückgängig“ nimmt beides zurück', () async {
      final undo = await db.planOuting(plan('a'), trip: way());
      final trip = (await trips()).single;
      expect((trip.title, trip.wayMin, trip.at), ('Burg Hanstein', 50, eleven));
      expect((await db.outing('a'))!.tripId, trip.id);
      final to = wayPlace((await db.liveWays()).single)!;
      expect((to.name, to.lat, to.lon), ('Burg Hanstein', 51.3, 9.9));

      await undo();
      expect(await trips(), isEmpty);
      expect(await db.liveOutings(), isEmpty);
      expect(await db.liveWays(), isEmpty);
    });

    test('ein zweiter Ausflug am selben Tag lässt den ersten stehen', () async {
      await db.planOuting(plan('a'), trip: way());
      final undo = await db.planOuting(
        plan('b', spot: 'Q2', title: 'Karlsaue'),
        trip: way(title: 'Karlsaue'),
      );
      expect([for (final o in await db.liveOutings()) o.title], ['Burg Hanstein', 'Karlsaue']);
      expect({for (final t in await trips()) t.title}, {'Burg Hanstein', 'Karlsaue'});
      await undo();
      expect([for (final o in await db.liveOutings()) o.title], ['Burg Hanstein']);
      expect([for (final t in await trips()) t.title], ['Burg Hanstein']);
    });

    test('kleine Fassung: derselbe Weg mit neuem Ziel, Abgehaktes bleibt, der Extra-Wecker zieht nach', () async {
      await db.planOuting(plan('a'), trip: way());
      final before = (await trips()).single;
      await db.packItem(before.id, 'Handy', done: true);
      await db
          .into(db.wakeTargets)
          .insert(WakeTargetsCompanion.insert(id: 't', name: 'Waschbecken', threshold: 0.7, updatedAt: eleven));
      final alarmId = await db.saveAlarm(
        AlarmsCompanion(
          timeMin: const Value(8 * 60 + 55),
          weekdays: const Value(32),
          targetId: const Value('t'),
          tripId: Value(before.id),
          tripStart: Value(eleven.subtract(const Duration(minutes: 125))),
          onlyDay: const Value('2026-12-26'),
        ),
      );
      final undo = await db.planOuting(
        plan('a', spot: 'Q2', title: 'Karlsaue', size: OutingSize.small),
        trip: way(
          title: 'Karlsaue',
          minutes: 10,
          at: DateTime(2026, 12, 26, 14),
          items: const [(name: 'Handy', done: true), (name: 'Schlüssel', done: false)],
        ),
      );
      final after = (await trips()).single;
      expect((after.id, after.title, after.wayMin), (before.id, 'Karlsaue', 10));
      expect(packList(after.items).first, (name: 'Handy', done: true));
      final alarm = await (db.select(db.alarms)..where((a) => a.id.equals(alarmId))).getSingle();
      expect(alarm.tripId, after.id);
      final moved = movedExtras([alarm], [after], 'Europe/Berlin', DateTime(2026, 12, 25, 12));
      expect(moved[alarmId]?.trip?.id, after.id);

      await undo();
      final back = (await trips()).single;
      expect((back.id, back.title, back.wayMin), (before.id, 'Burg Hanstein', 50));
      expect((await db.outing('a'))!.size, OutingSize.big);
    });

    test('die Runde ab der Haustür braucht keinen Weg', () async {
      await db.planOuting(plan('a'), trip: way());
      final undo = await db.planOuting(plan('a', spot: null, title: 'Runde ab der Haustür', size: OutingSize.small));
      expect(await trips(), isEmpty);
      expect((await db.outing('a'))!.tripId, isNull);
      await undo();
      expect([for (final t in await trips()) t.title], ['Burg Hanstein']);
      expect((await db.outing('a'))!.tripId, (await trips()).single.id);
    });

    test('scheitert ein Teil, bleibt alles, wie es war', () async {
      await db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON outings BEGIN SELECT RAISE(ABORT, 'voll'); END");
      await expectLater(db.planOuting(plan('a'), trip: way()), throwsA(anything));
      expect(await trips(), isEmpty);
      expect(await db.liveWays(), isEmpty);
    });

    test('ein eigenes Ziel merkt sich den gesuchten Ort, nicht seinen Titel', () async {
      const town = (name: 'Hannover', region: 'Niedersachsen', country: 'Deutschland', lat: 52.4, lon: 9.7);
      await db.planOuting(
        plan('a', spot: null, title: 'Zu Besuch'),
        trip: way(title: 'Zu Besuch'),
        to: town,
      );
      expect(wayPlace((await db.liveWays()).single), town);
      await db.planOuting(
        plan('a', spot: null, title: 'Zu Besuch'),
        trip: way(title: 'Zu Besuch'),
      );
      expect(wayPlace((await db.liveWays()).single), town);
    });
  });

  group('Fahrminuten', () {
    test('eine Schätzung überschreibt keine gemerkten Minuten, eine Angabe schon', () async {
      await db.saveTrip(way(minutes: 40, at: DateTime(2026, 12, 20, 11)));
      await db.planOuting(plan('a'), trip: way());
      expect(await remembered('Burg Hanstein'), 40);
      expect((await trips()).last.wayMin, 50);
      await db.planOuting(plan('a', driveOwn: true), trip: way(minutes: 45));
      expect(await remembered('Burg Hanstein'), 45);
    });

    test('nur geschätzte Minuten gelten beim nächsten Mal nicht als bekannt', () async {
      await db.planOuting(plan('a'), trip: way());
      expect(await db.knownDrives(), isEmpty);
      final note = (await db.spotNotes('2026-12-25')).single;
      expect((note.spot, note.ownDrive), ('Q3', null));
      await db.planOuting(plan('a', driveOwn: true), trip: way(minutes: 45));
      expect(await db.knownDrives(), {'burg hanstein': 45});
      expect((await db.spotNotes('2026-12-25')).single.ownDrive, 45);
    });

    test('wer dort war, hat die Zeit gemessen', () async {
      await db.planOuting(plan('a'), trip: way());
      await db.update(db.outings).write(OutingsCompanion(wentAt: Value(eleven)));
      expect(await db.knownDrives(), {'burg hanstein': 50});
    });

    test('„Losgehen“ ändert Tag und Minuten auch am Ausflug, ohne neue Minuten bleibt es eine Schätzung', () async {
      await db.planOuting(plan('a'), trip: way());
      final trip = (await trips()).single;
      await db.saveTrip(way(at: DateTime(2026, 12, 27, 11)).copyWith(id: Value(trip.id)));
      var outing = (await db.outing('a'))!;
      expect((outing.day, outing.driveOwn), ('2026-12-27', false));
      expect(await db.knownDrives(), isEmpty);
      final undo = await db.saveTrip(way(minutes: 35, at: DateTime(2026, 12, 27, 11)).copyWith(id: Value(trip.id)));
      outing = (await db.outing('a'))!;
      expect(outing.driveOwn, isTrue);
      expect(await remembered('Burg Hanstein'), 35);
      await undo();
      expect((await db.outing('a'))!.driveOwn, isFalse);
    });
  });

  group('„Losgehen“ bleibt, wie es war', () {
    test('die Vorbelegung für andere Wege kommt nie von einem Ausflug', () async {
      await db.saveTrip(way(title: 'Arbeit', minutes: 15, at: DateTime(2026, 12, 21, 8)));
      final undo = await db.planOuting(plan('a'), trip: way().copyWith(breakfastMin: const Value(0)));
      expect([for (final t in await db.lastTrips()) t.title], ['Arbeit']);
      await undo();
      expect([for (final t in await db.lastTrips()) t.title], ['Arbeit']);
    });

    test('die gemerkte Liste eines Wegs bleibt', () async {
      await db.saveTrip(
        way(title: 'Familie besuchen', at: DateTime(2026, 12, 20, 11), items: const [(name: 'Kuchen', done: false)]),
      );
      await db.planOuting(
        plan('a', spot: null, title: 'Familie besuchen'),
        trip: way(title: 'Familie besuchen'),
      );
      expect(wayItems((await db.liveWays()).single), ['Kuchen']);
    });

    test('ein umbenannter Weg lässt die Burg die Burg sein', () async {
      const town = (name: 'Hannover', region: 'Niedersachsen', country: 'Deutschland', lat: 52.4, lon: 9.7);
      await db.saveTrip(
        way(title: 'Praxis', minutes: 15, at: DateTime(2026, 12, 20, 11)),
        drive: (roads: const ['A7'], to: town),
      );
      await db.planOuting(plan('a'), trip: way());
      final trip = (await trips()).last;
      await db.saveTrip(way(title: 'Praxis', at: DateTime(2026, 12, 27, 11)).copyWith(id: Value(trip.id)));
      final outing = (await db.outing('a'))!;
      expect((outing.title, outing.day), ('Burg Hanstein', '2026-12-27'));
      // die 50 Minuten waren nur geschätzt
      expect(await db.knownDrives(), {'praxis': 15});

      await db.planOuting(
        plan('a', day: '2026-12-27'),
        trip: way(title: 'Praxis', at: DateTime(2026, 12, 27, 12)),
      );
      final office = (await db.liveWays()).firstWhere((w) => w.name == 'Praxis');
      expect((wayPlace(office), office.minutes), (town, 15));
      expect(wayRoads(office), ['A7']);
      await db.cancelTrip(trip.id);
      expect((await mark('Q3'))!.title, 'Burg Hanstein');
    });
  });

  group('Absagen', () {
    Future<void> canceled() async {
      expect(await trips(), isEmpty);
      expect(await db.liveOutings(), isEmpty);
      final row = await db.select(db.outings).getSingle();
      expect((row.canceledAt != null, row.deletedAt), (true, null));
      expect((await mark('Q3'))!.mark, SpotMark.saved);
    }

    Future<void> back() async {
      expect(await trips(), hasLength(1));
      expect(await db.liveOutings(), hasLength(1));
      final row = (await mark('Q3'))!;
      expect(row.deletedAt, isNotNull);
      expect(await db.spotMarks(SpotMark.saved), isEmpty);
    }

    setUp(() => db.planOuting(plan('a'), trip: way()));

    test('hier: der Weg fällt mit aus, das Ziel ist gemerkt, „Rückgängig“ holt beides', () async {
      final undo = await db.cancelOuting('a');
      await canceled();
      await undo();
      await back();
    });

    test('in „Losgehen“: „Fällt aus“ sagt auch den Ausflug ab', () async {
      final undo = await db.cancelTrip((await trips()).single.id);
      await canceled();
      await undo();
      await back();
    });

    test('war das Ziel schon gemerkt, bleibt es das auch nach „Rückgängig“', () async {
      await db.markSpot(_castle, SpotMark.saved);
      final undo = await db.cancelOuting('a');
      await undo();
      expect((await db.spotMarks(SpotMark.saved)).single.spot, 'Q3');
    });

    test('ein Weg ohne Ausflug fällt aus wie immer', () async {
      await db.saveTrip(way(title: 'Praxis', at: DateTime(2026, 12, 28, 10)));
      final trip = (await trips()).firstWhere((t) => t.title == 'Praxis');
      await db.cancelTrip(trip.id);
      expect(await db.liveOutings(), hasLength(1));
      expect(await trips(), hasLength(1));
    });
  });

  group('Marken', () {
    test('aufgehoben heißt: die Marke bleibt stehen, die Zeile zählt nicht mehr', () async {
      final undo = await db.markSpot(_castle, SpotMark.hidden);
      expect((await db.spotNotes('2026-12-25')).single.hidden, isTrue);
      await undo();
      final row = (await mark('Q3'))!;
      expect((row.mark, row.deletedAt != null), (SpotMark.hidden, true));
      final note = (await db.spotNotes('2026-12-25')).single;
      expect((note.hidden, note.saved), (false, false));
      await db.markSpot(_castle, SpotMark.saved);
      expect((await db.spotMarks(SpotMark.saved)).single.title, 'Burg Hanstein');
    });

    test('dieselbe Marke noch mal schreibt nichts', () async {
      await db.markSpot(_castle, SpotMark.saved);
      final before = await mark('Q3');
      await db.markSpot(_castle, SpotMark.saved);
      expect(await mark('Q3'), before);
    });

    test('gezeigt gilt ab dem ersten Tag, beim Planen wieder leer', () async {
      await db.markShown([_castle], '2026-12-25');
      final first = await mark('Q3');
      expect((first!.shownOn, first.mark), ('2026-12-25', null));
      await db.markShown([_castle], '2026-12-26');
      expect(await mark('Q3'), first);
      await db.markSpot(_castle, SpotMark.saved);
      expect((await mark('Q3'))!.shownOn, '2026-12-25');
      await db.planOuting(plan('a'), trip: way());
      expect((await mark('Q3'))!.shownOn, isNull);
      expect((await mark('Q3'))!.mark, SpotMark.saved);
    });

    test('besucht ist, was vorbei und nicht abgesagt ist', () async {
      await db.planOuting(plan('a'), trip: way());
      Future<String?> visited(String today) async =>
          (await db.spotNotes(today)).map((n) => n.visited).nonNulls.firstOrNull;
      expect(await visited('2026-12-26'), isNull);
      expect(await visited('2026-12-27'), '2026-12-26');
      await db.cancelOuting('a');
      expect(await visited('2026-12-27'), isNull);
    });
  });
}
