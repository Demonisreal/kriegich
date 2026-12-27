import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/calendar/calendar.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/trips.dart';
import 'package:schritt/features/trips/trip_pings.dart';
import 'package:schritt/features/trips/trip_sheet.dart' show loadTripChoices;
import 'package:schritt/features/trips/trips.dart';
import 'package:schritt/features/wake/labels.dart' show slotsOf;
import 'package:schritt/notify/notifier.dart' show Notice;
import 'package:schritt/src/rust/api/tasks.dart' show RepeatKind;
import 'package:schritt/src/rust/api/therapy.dart' show ApptKind;
import 'package:schritt/src/rust/frb_generated.dart';

import 'fakes.dart';

// die Zeiten unten meinen die Zone des Rechners
final zone = DateTime(2026, 12, 23).timeZoneOffset == Duration.zero ? 'UTC' : 'Europe/Berlin';

void main() {
  late AppDb db;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await bareDb();
    await db.savePrefs(SettingsCompanion(timeZone: Value(zone), tripsOn: const Value(true)));
  });
  tearDown(() => db.close());

  // Mittwoch, 23. Dezember
  final ten = DateTime(2026, 12, 23, 10);
  final eve = DateTime(2026, 12, 22, 12);

  TripsCompanion way(
    String title,
    DateTime at, {
    String? id,
    String? appointment,
    int minutes = 25,
    int ready = 45,
    int breakfast = 20,
    int buffer = 10,
    List<String> items = const [],
  }) => TripsCompanion(
    id: id == null ? const Value.absent() : Value(id),
    title: Value(title),
    at: Value(at),
    appointmentId: Value(appointment),
    wayMin: Value(minutes),
    readyMin: Value(ready),
    breakfastMin: Value(breakfast),
    bufferMin: Value(buffer),
    items: Value(packJson([for (final name in items) (name: name, done: false)])),
  );

  Future<Trip> plan(TripsCompanion trip) async {
    await db.saveTrip(trip);
    return (await db.lastTrips()).first;
  }

  group('Speichern', () {
    test('merkt sich Minuten und Liste je Ziel, Groß und Klein ist egal', () async {
      await db.saveTrip(way('Arztpraxis', ten, minutes: 35, items: ['Schlüssel', 'Ausweis']));
      final got = prefill('arztpraxis ', ten, await db.liveWays(), await db.lastTrips(), zone);
      expect((got.way, got.known), (35, true));
      expect(got.items, ['Schlüssel', 'Ausweis']);
      await db.saveTrip(way('ARZTPRAXIS', ten.add(const Duration(days: 7)), minutes: 40));
      final row = (await db.liveWays()).single;
      expect((row.name, row.minutes), ('Arztpraxis', 40));
      expect(wayItems(row), isEmpty);
    });

    test('Autobahn und Ort bleiben beim Speichern und beim Rückgängig stehen', () async {
      const place = '{"name":"Testdorf","region":null,"country":"Deutschland","lat":50.5,"lon":8.3}';
      final trip = await plan(way('Amt', ten));
      var row = (await db.liveWays()).single;
      expect((row.roads, row.place), ('[]', null));
      await db.update(db.ways).write(const WaysCompanion(roads: Value('["A7"]'), place: Value(place)));
      final undo = await db.saveTrip(way('Amt', ten, id: trip.id, minutes: 60));
      row = (await db.liveWays()).single;
      expect((row.minutes, row.roads, row.place), (60, '["A7"]', place));
      await undo();
      row = (await db.liveWays()).single;
      expect((row.minutes, row.roads, row.place), (25, '["A7"]', place));
    });

    test('Rückgängig nimmt den neuen Weg samt gemerktem Ziel zurück', () async {
      final undo = await db.saveTrip(way('Amt', ten));
      await undo();
      expect(await db.tripsAfter(eve), isEmpty);
      expect(await db.liveWays(), isEmpty);
    });

    test('Rückgängig nach dem Ändern stellt Weg und Ziel wieder her', () async {
      final trip = await plan(way('Amt', ten, items: ['Ausweis']));
      final undo = await db.saveTrip(way('Amt', ten, id: trip.id, minutes: 60));
      expect((await db.tripsAfter(eve)).single.wayMin, 60);
      expect((await db.liveWays()).single.minutes, 60);
      await undo();
      final old = (await db.tripsAfter(eve)).single;
      expect((old.id, old.wayMin, packList(old.items).single.name), (trip.id, 25, 'Ausweis'));
      expect((await db.liveWays()).single.minutes, 25);
    });

    test('Speichern und Rückgängig gehen ganz oder gar nicht', () async {
      Future<void> block(String table, String on) =>
          db.customStatement("CREATE TRIGGER voll BEFORE $on ON $table BEGIN SELECT RAISE(ABORT, 'voll'); END");
      await block('trips', 'INSERT');
      await expectLater(db.saveTrip(way('Amt', ten)), throwsA(anything));
      expect(await db.liveWays(), isEmpty);
      await db.customStatement('DROP TRIGGER voll');

      final undo = await db.saveTrip(way('Amt', ten));
      await block('ways', 'UPDATE');
      await expectLater(undo(), throwsA(anything));
      expect(await db.tripsAfter(eve), hasLength(1));
      expect(await db.liveWays(), hasLength(1));
      await db.customStatement('DROP TRIGGER voll');
      await undo();
      expect(await db.tripsAfter(eve), isEmpty);
      expect(await db.liveWays(), isEmpty);
    });

    test('ein Termin gibt Titel und Zeit vor, gelöscht fehlt auch der Weg', () async {
      final id = await db.saveAppointment(title: 'Zahnarztpraxis', at: ten, kind: ApptKind.other);
      await db.saveTrip(way('Zahnarztpraxis', ten, appointment: id));
      final later = DateTime(2026, 12, 23, 11, 30);
      await db.saveAppointment(id: id, title: 'Blutabnahme', at: later, kind: ApptKind.other);
      final moved = (await db.tripsAfter(eve)).single;
      expect((moved.title, moved.at), ('Blutabnahme', later));
      await db.deleteAppointment(id);
      expect(await db.tripsAfter(eve), isEmpty);
      await db.deleteAppointment(id, deleted: false);
      expect(await db.tripsAfter(eve), hasLength(1));
    });

    test('je Termin höchstens ein Weg', () async {
      final id = await db.saveAppointment(title: 'Therapie', at: ten, kind: ApptKind.therapy);
      await db.saveTrip(way('Therapie', ten, appointment: id));
      final undo = await db.saveTrip(way('Therapie', ten, appointment: id, minutes: 50));
      expect((await db.tripsAfter(eve)).single.wayMin, 50);
      await undo();
      expect((await db.tripsAfter(eve)).single.wayMin, 25);
    });

    test('Vorbei fehlt, der Rest nach Zeit', () async {
      await db.saveTrip(way('Sport', ten.add(const Duration(hours: 6))));
      await db.saveTrip(way('Amt', ten));
      expect([for (final t in await db.tripsAfter(eve)) t.title], ['Amt', 'Sport']);
      expect([for (final t in await db.tripsAfter(ten)) t.title], ['Sport']);
    });

    test('Einpacken ändert nur die eine Sache', () async {
      final trip = await plan(way('Amt', ten, items: ['Ausweis', 'Handy']));
      await db.packItem(trip.id, 'Handy', done: true);
      expect(packList((await db.tripsAfter(eve)).single.items), [
        (name: 'Ausweis', done: false),
        (name: 'Handy', done: true),
      ]);
    });

    test('ein neuer Weg plant die Meldungen neu', () async {
      final heard = db.changes.first;
      await db.saveTrip(way('Amt', ten));
      await heard.timeout(const Duration(seconds: 5));
    });
  });

  group('Vorschlag', () {
    test('ohne alles: 30, 45, 20 und 10 Minuten', () {
      final got = prefill('Amt', ten, const [], const [], zone);
      expect((got.way, got.ready, got.breakfast, got.buffer, got.known), (30, 45, 20, 10, false));
    });

    test('nachmittags kein Frühstück, am nächsten Morgen wieder das von neulich', () async {
      await db.saveTrip(way('Amt', ten, breakfast: 35));
      await db.saveTrip(way('Sport', DateTime(2026, 12, 23, 16), breakfast: 0, ready: 15));
      final last = await db.lastTrips();
      expect(prefill('Friseur', DateTime(2026, 12, 24, 16), const [], last, zone).breakfast, 0);
      final morning = prefill('Friseur', DateTime(2026, 12, 24, 9), const [], last, zone);
      expect((morning.breakfast, morning.ready), (35, 15));
    });
  });

  group('Was jetzt noch geht', () {
    late Trip trip;
    late TripTimes times;
    setUp(() async {
      trip = await plan(way('Zahnarztpraxis', ten));
      times = tripTimes(tripFact(trip), zone);
    });

    String? said(int hour, int min) => tripNow(tripFact(trip), times, DateTime(2026, 12, 23, hour, min));
    List<String> ahead(int hour, int min) => [
      for (final (:at, :what) in stepsAhead(times, DateTime(2026, 12, 23, hour, min))) '$what ${clockOf(at)}',
    ];

    test('vorher steht der ganze Weg da und sonst nichts', () {
      expect(ahead(8, 19), ['Aufstehen 08:20', 'Frühstück 09:05', 'Los 09:25']);
      expect(said(8, 19), isNull);
    });

    test('danach nur, was noch kommt und was jetzt geht', () {
      expect(ahead(8, 20), ['Frühstück 09:05', 'Los 09:25']);
      expect(said(8, 20), 'Jetzt ist Zeit zum Fertigmachen. Das Nötigste reicht.');
      expect(said(9, 5), 'Jetzt ist Zeit fürs Frühstück. Etwas auf die Hand geht auch.');
      expect(ahead(9, 25), isEmpty);
      expect(said(9, 25), 'Losgehen bis 09:35 reicht noch. Dafür ist der Puffer da.');
    });

    test('ist auch der Puffer weg, eine runde Ankunft und ein Anruf', () {
      const call = 'Wenn du magst, sag kurz Bescheid.';
      expect(said(9, 35), 'Losgehen bis 09:35 reicht noch. Dafür ist der Puffer da.');
      expect(said(9, 36), 'Noch zu Hause? Gehst du jetzt los, bist du gegen 10:05 da. $call');
      expect(said(9, 40), 'Noch zu Hause? Gehst du jetzt los, bist du gegen 10:05 da. $call');
    });

    test('ohne Puffer ist Losgehen zur genauen Zeit noch pünktlich', () async {
      final fact = tripFact(await plan(way('Amt', ten, buffer: 0)));
      final t = tripTimes(fact, zone);
      expect(tripNow(fact, t, DateTime(2026, 12, 23, 9, 35, 40)), 'Jetzt ist Zeit zum Losgehen.');
      expect(tripNow(fact, t, DateTime(2026, 12, 23, 9, 36)), startsWith('Noch zu Hause?'));
    });

    test('kein Satz macht Vorwürfe', () {
      for (var min = 0; min < 24 * 60; min++) {
        final text = said(min ~/ 60, min % 60) ?? '';
        expect(
          RegExp('schon|zu spät|gewesen|verpasst|beeil|schnell|!', caseSensitive: false).hasMatch(text),
          isFalse,
          reason: text,
        );
      }
    });

    test('nachmittags heißt der erste Schritt Fertigmachen', () async {
      final late = await plan(way('Sport', DateTime(2026, 12, 23, 16), minutes: 30, ready: 20, breakfast: 0));
      final t = tripTimes(tripFact(late), zone);
      expect([for (final s in stepsAhead(t, ten)) '${s.what} ${clockOf(s.at)}'], ['Fertigmachen 15:00', 'Los 15:20']);
      expect(ringText(tripFact(late), t, const [], zone, ten), isNull);
    });
  });

  group('Wecker ansehen', () {
    AlarmRow alarm(int min) => AlarmRow(
      id: 'w',
      timeMin: min,
      weekdays: 127,
      targetId: '',
      on: true,
      escapeMin: 5,
      count: 1,
      gapMin: 5,
      shuffle: false,
      updatedAt: eve,
    );

    test('davor, danach, keiner', () async {
      final fact = tripFact(await plan(way('Zahnarztpraxis', ten)));
      final times = tripTimes(fact, zone);
      Future<String?> text(List<AlarmRow> alarms) async =>
          ringText(fact, times, await slotsOf(alarms, zone, eve), zone, eve);
      expect(await text([alarm(8 * 60)]), 'Dein Wecker klingelt um 08:00. Passt.');
      expect(await text([alarm(8 * 60 + 45)]), 'Dein Wecker klingelt erst um 08:45.');
      expect(await text([]), 'Bis dahin klingelt kein Wecker.');
      expect(ringText(fact, times, const [], zone, times.start), isNull);
      expect(ringText(fact, times, const [], zone, eve.subtract(const Duration(days: 10))), isNull);
    });
  });

  group('Zeile und Stand', () {
    test('ab 18:00 am Vorabend bis zum Losgehen', () async {
      final trip = await plan(way('Zahnarztpraxis', ten));
      final prefs = await db.prefs();
      String? row(DateTime now) => switch (tripDue([trip], prefs, now)) {
        null => null,
        final due => tripRowText(trip, due, now),
      };
      expect(row(DateTime(2026, 12, 22, 17, 59)), isNull);
      expect(row(DateTime(2026, 12, 22, 18)), 'Morgen, 10:00 Zahnarztpraxis: Los um 09:25.');
      expect(row(DateTime(2026, 12, 23, 9, 24)), 'Los um 09:25: Zahnarztpraxis');
      expect(row(DateTime(2026, 12, 23, 9, 25)), isNull);
      // bei der Abfahrt einer Reise stünde sonst zweimal dieselbe Uhrzeit da
      final away = await plan(way('Hamburg', ten, minutes: 0, buffer: 0));
      final six = DateTime(2026, 12, 22, 18);
      expect(tripRowText(away, tripDue([away], prefs, six)!, six), 'Morgen los um 10:00: Hamburg');
    });

    test('Kachel: nichts, morgen, heute, unterwegs und aus', () async {
      Future<({String text, bool due})> tile(DateTime now) => tripStatus(db, '2026-12-22', now: now);
      expect(await tile(eve), (text: 'Nichts geplant', due: false));
      await db.saveTrip(way('Zahnarztpraxis', ten));
      expect(await tile(eve), (text: 'Morgen los um 09:25', due: false));
      expect(await tile(DateTime(2026, 12, 22, 19)), (text: 'Morgen los um 09:25', due: true));
      expect(await tile(DateTime(2026, 12, 23, 9)), (text: 'Heute los um 09:25', due: true));
      expect(await tile(DateTime(2026, 12, 23, 9, 30)), (text: 'Heute um 10:00', due: false));
      expect(await tile(ten), (text: 'Nichts geplant', due: false));
      await db.savePrefs(const SettingsCompanion(tripsOn: Value(false)));
      expect(await tile(eve), (text: 'Aus', due: false));
    });

    test('geschlossen hebt die Kachel den Weg nicht mehr hervor, den nächsten schon', () async {
      final first = await plan(way('Zahnarztpraxis', ten));
      final morning = DateTime(2026, 12, 23, 9);
      await db.dismissHint('2026-12-23', 'trip-row:${first.id}');
      expect(await tripStatus(db, '2026-12-23', now: morning), (text: 'Heute los um 09:25', due: false));
      await db.saveTrip(way('Sport', DateTime(2026, 12, 23, 18)));
      expect((await tripStatus(db, '2026-12-23', now: morning)).due, isTrue);
    });

    test('nachts gilt der Kalendertag, 02:40 ist morgen', () {
      final now = DateTime(2026, 12, 22, 20);
      expect(dayWord(DateTime(2026, 12, 23, 2, 40), now), 'Morgen');
      expect(dayWord(DateTime(2026, 12, 25, 10), now), 'Freitag, 25. Dez.');
    });
  });

  group('Meldungen', () {
    // Tag 355 ab dem 1. Januar 2026
    const tuesday = 355000, wednesday = 356000;
    bool loud(String day) => false;

    Future<List<Notice>> pings(
      DateTime now, {
      List<(DateTime, DateTime)> busy = const [],
      bool Function(String day)? silent,
    }) async => tripPings(await db.tripsAfter(now), await db.prefs(), now, busy: busy, silent: silent ?? loud);

    List<(int, String)> times(List<Notice> all) => [for (final p in all) (p.id, '${p.at.day}. ${clockOf(p.at)}')];

    test('19:30 am Vorabend und 20 Minuten vor dem Losgehen', () async {
      final trip = await plan(way('Zahnarztpraxis', ten, items: ['Ausweis']));
      final [pack, leave] = await pings(eve);
      expect((pack.id, pack.at), (tuesday + 870, DateTime(2026, 12, 22, 19, 30)));
      expect((pack.title, pack.body), ('Morgen hast du etwas vor.', 'Schau, was mitmuss.'));
      expect((leave.id, leave.at), (wednesday + 871, DateTime(2026, 12, 23, 9, 5)));
      expect((leave.title, leave.body), ('In 20 Minuten geht es los.', 'Schau kurz, ob du alles hast.'));
      for (final p in [pack, leave]) {
        expect(p.channel, (id: 'trips', name: 'Losgehen'));
        expect(p.payload, 'trip:${trip.id}');
        expect('${p.title} ${p.body}', isNot(anyOf(contains('Zahnarzt'), contains('Ausweis'))));
      }
    });

    test('zwei Wege: eine Meldung am Vorabend, zwei vor dem Losgehen', () async {
      await db.saveTrip(way('Sport', DateTime(2026, 12, 23, 16), minutes: 30, breakfast: 0));
      await db.saveTrip(way('Amt', ten));
      expect(times(await pings(eve)), [
        (tuesday + 870, '22. 19:30'),
        (wednesday + 871, '23. 09:05'),
        (wednesday + 872, '23. 15:00'),
      ]);
    });

    test('was beim Anlegen vorbei ist, entfällt', () async {
      await db.saveTrip(way('Amt', ten));
      expect(times(await pings(DateTime(2026, 12, 22, 19, 30))), [(wednesday + 871, '23. 09:05')]);
      expect(await pings(DateTime(2026, 12, 23, 9, 5)), isEmpty);
    });

    test('der Vorabend rückt aus Terminen und entfällt in Ruhezeit und an stummen Tagen', () async {
      await db.saveTrip(way('Amt', ten));
      DateTime at(int hour, int min) => DateTime(2026, 12, 22, hour, min);
      final two = [(at(20, 0), at(21, 15)), (at(19, 0), at(20, 0))];
      expect(times(await pings(eve, busy: two)).first, (tuesday + 870, '22. 21:15'));
      expect(times(await pings(eve, busy: [(at(19, 0), at(22, 30))])), [(wednesday + 871, '23. 09:05')]);
      expect(times(await pings(eve, silent: (day) => day == '2026-12-22')), [(wednesday + 871, '23. 09:05')]);
      await db.savePrefs(const SettingsCompanion(quietFromMin: Value(0), quietToMin: Value(0)));
      // ohne Ruhezeit soll sie auch nicht nach Mitternacht kommen
      expect(times(await pings(eve, busy: [(at(19, 0), DateTime(2026, 12, 23, 1))])), [(wednesday + 871, '23. 09:05')]);
    });

    test('vor dem Losgehen auch in der Ruhezeit, an stummen Tagen und ohne Erinnerungen', () async {
      await db.savePrefs(const SettingsCompanion(remindersOn: Value(false)));
      await db.saveTrip(way('Bahnhof', DateTime(2026, 12, 23, 6), breakfast: 0));
      expect(times(await pings(eve, silent: (_) => true)), [(wednesday + 871, '23. 05:05')]);
    });

    test('vor 04:00 zählt die Nummer zum Vortag', () async {
      await db.saveTrip(way('Bahnhof', DateTime(2026, 12, 23, 3, 30), breakfast: 0));
      expect(times(await pings(eve)), [(tuesday + 870, '22. 19:30'), (tuesday + 871, '23. 02:35')]);
    });

    test('Zeitumstellung am 29. März', () async {
      await db.saveTrip(way('Bahnhof', DateTime(2026, 3, 29, 4, 30), minutes: 60, breakfast: 0, buffer: 30));
      final [pack, leave] = await pings(DateTime(2026, 3, 27, 12));
      expect(pack.at, DateTime(2026, 3, 28, 19, 30));
      // los um 03:00 Sommerzeit, 20 Minuten davor ist noch Winterzeit
      expect(leave.at, DateTime(2026, 3, 29, 1, 40));
    }, skip: zone == 'UTC');

    test('höchstens neun am Tag, ausgeschaltet keine', () async {
      for (var hour = 8; hour < 20; hour++) {
        await db.saveTrip(way('Weg $hour', DateTime(2026, 12, 23, hour), breakfast: 0));
      }
      final all = await pings(eve);
      expect([for (final p in all) p.id], [tuesday + 870, for (var i = 0; i < 9; i++) wednesday + 871 + i]);
      await db.savePrefs(const SettingsCompanion(tripsOn: Value(false)));
      expect(await pings(eve), isEmpty);
    });
  });

  group('Termine zum Übernehmen', () {
    late FakeCalendars cal;

    CalEvent event(String id, String title, DateTime start, {bool allDay = false, bool canceled = false}) => CalEvent(
      id: id,
      calendarId: 'g',
      title: title,
      start: start,
      end: start.add(const Duration(hours: 1)),
      allDay: allDay,
      canceled: canceled,
    );

    setUp(() async {
      cal = FakeCalendars()
        ..cals.add(const Cal(id: 'g', name: 'Google', account: 'a@example.com', writable: true, local: false));
      await db.savePrefs(
        const SettingsCompanion(calendarOn: Value(true), readCalendarIds: Value('["g"]'), apptsOn: Value(true)),
      );
    });

    Future<List<String>> offered() async => [
      for (final s in (await loadTripChoices(db, cal, eve)).spots)
        '${s.title} ${s.at.day}. ${clockOf(s.at)}${s.appointmentId == null ? '' : ' Termin'}',
    ];

    test('upcomingEvents: der Reihe nach, ohne laufende, ganztägige, abgesagte und eigene', () async {
      cal.stored.addAll([
        event('b', 'Friseur', ten),
        event('a', 'Amt', eve.add(const Duration(hours: 1))),
        event('l', 'Läuft', eve.subtract(const Duration(minutes: 30))),
        event('g', 'Urlaub', ten, allDay: true),
        event('c', 'Abgesagt', ten, canceled: true),
        event('s', 'Eigene Aufgabe', ten),
        event('e', 'Am Ende', eve.add(const Duration(days: 3))),
      ]);
      final task = await db.saveTask(
        const TasksCompanion(
          title: Value('Post'),
          area: Value(Area.haushalt),
          startDay: Value('2026-12-01'),
          repeatKind: Value(RepeatKind.daily),
        ),
        [],
      );
      await db.saveLink(task, '2026-12-23', 'g', 's', ten, ten, 600);
      final got = await upcomingEvents(cal, db, ['g'], eve, eve.add(const Duration(days: 3)));
      expect([for (final e in got) e.title], ['Amt', 'Friseur']);
      cal.allowed = false;
      expect(await upcomingEvents(cal, db, ['g'], eve, eve.add(const Duration(days: 3))), isEmpty);
    });

    test('Termine und Kalender zusammen, doppelte einmal, geplante nicht mehr', () async {
      final id = await db.saveAppointment(title: 'Zahnarztpraxis', at: ten, kind: ApptKind.other);
      await db.saveAppointment(title: 'Weit weg', at: eve.add(const Duration(days: 12)), kind: ApptKind.other);
      cal.stored.addAll([
        event('z', 'zahnarztpraxis', ten),
        event('f', 'Friseur', DateTime(2026, 12, 24, 15)),
        event('o', ' ', DateTime(2026, 12, 25, 15)),
      ]);
      expect(await offered(), ['Zahnarztpraxis 23. 10:00 Termin', 'Friseur 24. 15:00', 'Termin 25. 15:00']);
      await db.saveTrip(way('Zahnarztpraxis', ten, appointment: id));
      await db.saveTrip(way('Friseur', DateTime(2026, 12, 24, 15)));
      expect(await offered(), ['Termin 25. 15:00']);
    });

    test('Bereiche aus oder kein Recht: der Teil fehlt', () async {
      await db.saveAppointment(title: 'Zahnarztpraxis', at: ten, kind: ApptKind.other);
      cal.stored.add(event('f', 'Friseur', ten));
      cal.allowed = false;
      expect(await offered(), ['Zahnarztpraxis 23. 10:00 Termin']);
      cal.allowed = true;
      await db.savePrefs(const SettingsCompanion(apptsOn: Value(false)));
      expect(await offered(), ['Friseur 23. 10:00']);
      await db.savePrefs(const SettingsCompanion(calendarOn: Value(false)));
      expect(await offered(), isEmpty);
    });
  });
}
