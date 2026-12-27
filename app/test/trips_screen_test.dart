import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/calendar/calendar.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/journeys.dart';
import 'package:schritt/data/trips.dart';
import 'package:schritt/features/tasks/count_stepper.dart';
import 'package:schritt/features/shell/section_card.dart' show LoadFailed;
import 'package:schritt/features/today/track.dart' show CheckRing;
import 'package:schritt/features/trips/trip_row.dart';
import 'package:schritt/features/trips/trips_screen.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/src/rust/api/therapy.dart' show ApptKind;
import 'package:schritt/src/rust/api/weather.dart' show DayWeather;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';
import 'pictures.dart';

class _DeafCalendars extends FakeCalendars {
  @override
  Future<List<CalEvent>> events(DateTime from, DateTime to, List<String> ids) => throw StateError('Kalender weg');
}

void main() {
  late AppDb db;
  late FakeNotifier notifier;
  late FakeCalendars cal;
  late DateTime now;
  DayWeather? weather;
  late FakeWaker waker;
  var toWake = 0;

  final ten = DateTime(2026, 12, 23, 10);

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });
  setUp(() async {
    rootBundle.clear();
    db = await bareDb();
    // die Zeiten unten meinen die Zone des Rechners
    final zone = ten.timeZoneOffset == Duration.zero ? 'UTC' : 'Europe/Berlin';
    await db.savePrefs(SettingsCompanion(tripsOn: const Value(true), timeZone: Value(zone)));
    notifier = FakeNotifier();
    cal = FakeCalendars();
    now = DateTime(2026, 12, 22, 12);
    weather = null;
    waker = FakeWaker();
    toWake = 0;
  });
  tearDown(() => db.close());

  Future<Trip> dentist({
    String title = 'Zahnarztpraxis',
    DateTime? at,
    int breakfast = 20,
    List<PackItem> items = const [(name: 'Krankenkassenkarte', done: false), (name: 'Handy', done: true)],
  }) async {
    await db.saveTrip(
      TripsCompanion(
        title: Value(title),
        at: Value(at ?? ten),
        appointmentId: const Value(null),
        wayMin: const Value(25),
        readyMin: const Value(45),
        breakfastMin: Value(breakfast),
        bufferMin: const Value(10),
        items: Value(packJson(items)),
      ),
    );
    return (await db.lastTrips()).first;
  }

  Future<void> show(
    WidgetTester tester, {
    Widget? home,
    double scale = 1,
    Brightness look = Brightness.light,
    Size size = const Size(360, 2400),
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
          home:
              home ??
              TripsScreen(
                db: db,
                calendars: cal,
                notifier: notifier,
                waker: waker,
                onWake: () => toWake++,
                dayWeather: (_) => weather,
                now: () => now,
              ),
        ),
      ),
    );
    await settled(tester, db);
  }

  // Zeit für die Sperre gegen den Doppeltipp
  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(finder);
    await settled(tester, db);
    await tester.pump(const Duration(milliseconds: 500));
  }

  final add = find.text('Weg planen').first;
  final save = find.widgetWithText(FilledButton, 'Speichern');
  Future<List<Trip>> trips(WidgetTester tester) async => (await tester.runAsync(() => db.tripsAfter(now)))!;
  Finder stepper(String label) => find.byWidgetPredicate((w) => w is CountStepper && w.label == label);
  int minutes(WidgetTester tester, String label) => tester.widget<CountStepper>(stepper(label)).count! * 5;
  Finder ring(String label) => find.byWidgetPredicate((w) => w is CheckRing && w.label.startsWith(label));

  Future<void> blockWrites(WidgetTester tester, String on) => tester.runAsync(
    () => db.customStatement("CREATE TRIGGER voll BEFORE $on ON trips BEGIN SELECT RAISE(ABORT, 'voll'); END"),
  );
  Future<void> unblock(WidgetTester tester) => tester.runAsync(() => db.customStatement('DROP TRIGGER voll'));

  group('Seite', () {
    testWidgets('leer: ein Satz und ein Knopf, kein Hinweis auf Rechte', (tester) async {
      notifier.allowed = false;
      await show(tester);
      expect(find.text('Nichts geplant'), findsOneWidget);
      expect(find.textContaining('Kriegich rechnet zurück'), findsOneWidget);
      expect(add, findsOneWidget);
      expect(find.textContaining('Benachrichtigungen sind aus'), findsNothing);
    });

    testWidgets('eine Karte mit Zeiten, Wecker und Liste', (tester) async {
      await tester.runAsync(dentist);
      await show(tester);
      expect(find.text('Morgen los um 09:25'), findsOneWidget);
      expect(find.text('Morgen, 10:00'), findsOneWidget);
      for (final word in [
        '08:20',
        'Aufstehen',
        '09:05',
        'Frühstück',
        '09:25',
        'Los',
        'Bis dahin klingelt kein Wecker.',
      ]) {
        expect(find.text(word), findsOneWidget, reason: word);
      }
      await tap(tester, find.text('Wecker ansehen'));
      expect(toWake, 1);
    });

    testWidgets('ausgelassen per Notabschaltung verspricht die Karte den Wecker nicht mehr', (tester) async {
      await tester.runAsync(() async {
        await dentist();
        await db
            .into(db.wakeTargets)
            .insert(WakeTargetsCompanion.insert(id: 't', name: 'Zahnbürste', threshold: 0.5, updatedAt: ten));
        await db.setWakeOn(true);
        await db.saveAlarm(const AlarmsCompanion(timeMin: Value(8 * 60), weekdays: Value(127), targetId: Value('t')));
      });
      await show(tester);
      expect(find.text('Dein Wecker klingelt um 08:00. Passt.'), findsOneWidget);
      final id = (await tester.runAsync(db.liveAlarms))!.single.id;
      waker.gone.add((alarmId: id, atMs: DateTime(2026, 12, 23, 8).millisecondsSinceEpoch));
      await show(tester);
      expect(find.textContaining('Passt.'), findsNothing);
      expect(find.text('Bis dahin klingelt kein Wecker.'), findsOneWidget);
      // ein zweiter zur selben Minute war vorher verdeckt
      await tester.runAsync(
        () => db.saveAlarm(const AlarmsCompanion(timeMin: Value(8 * 60), weekdays: Value(127), targetId: Value('t'))),
      );
      await show(tester);
      expect(find.text('Dein Wecker klingelt um 08:00. Passt.'), findsOneWidget);
    });

    testWidgets('die Karte sagt, wann sich die App meldet, und wenn die Ruhezeit etwas schluckt', (tester) async {
      await tester.runAsync(dentist);
      await show(tester);
      expect(
        find.text('Kriegich meldet sich heute um 19:30 zum Einpacken und morgen um 09:05 vor dem Losgehen.'),
        findsOneWidget,
      );
      await tester.runAsync(
        () => db.savePrefs(const SettingsCompanion(quietFromMin: Value(18 * 60), quietToMin: Value(7 * 60))),
      );
      await show(tester, scale: 2, size: const Size(360, 4000));
      expect(
        find.text(
          'Kriegich meldet sich morgen um 09:05 vor dem Losgehen. '
          'Zum Einpacken kommt nichts, um 19:30 ist Ruhezeit.',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await takePicture(tester, 'losgehen-meldung-gross');
      now = DateTime(2026, 12, 23, 9, 6);
      await show(tester);
      expect(find.textContaining('Kriegich meldet sich'), findsNothing);
      notifier.allowed = false;
      now = DateTime(2026, 12, 22, 12);
      await show(tester);
      expect(find.textContaining('Kriegich meldet sich'), findsNothing);
    });

    testWidgets('die Karte nennt dieselben Zeiten, die der Planer stellt', (tester) async {
      DateTime eve(int hour, [int min = 0]) => DateTime(2026, 12, 22, hour, min);
      final leave = DateTime(2026, 12, 23, 9, 5);
      await tester.runAsync(() async {
        await dentist();
        await db.savePrefs(const SettingsCompanion(calendarOn: Value(true), readCalendarIds: Value('["g"]')));
      });
      cal.cals.add(const Cal(id: 'g', name: 'Google', account: '', writable: true, local: false));
      Future<void> agree(DateTime? end, List<DateTime> at, String text) async {
        cal.stored.clear();
        if (end != null) {
          cal.stored.add(CalEvent(id: 'k', calendarId: 'g', title: 'Chor', start: eve(19), end: end));
        }
        notifier.notices.clear();
        // eine offene Seite läse beim Planen mit und hielte die Datenbank in der Testuhr fest
        await tester.pumpWidget(const SizedBox());
        await settled(tester, db);
        await tester.runAsync(Replanner(db, notifier, cal, now: () => now).replan);
        expect([for (final n in notifier.notices) n.at], at);
        await show(tester);
        expect(find.text(text), findsOneWidget);
      }

      const only = 'Kriegich meldet sich morgen um 09:05 vor dem Losgehen.';
      await agree(eve(20, 30), [
        eve(20, 30),
        leave,
      ], 'Kriegich meldet sich heute um 20:30 zum Einpacken und morgen um 09:05 vor dem Losgehen.');
      await agree(eve(22, 30), [leave], '$only Zum Einpacken kommt nichts, um 22:30 ist Ruhezeit.');
      await agree(DateTime(2026, 12, 23, 1), [
        leave,
      ], '$only Zum Einpacken kommt nichts, bis Mitternacht läuft ein Termin.');
      await tester.runAsync(() => db.addTokenEvent(TokenKind.quiet, forDay: '2026-12-22', onDay: '2026-12-22'));
      await agree(null, [leave], '$only Zum Einpacken kommt nichts, an dem Abend sind Erinnerungen aus.');
    });

    testWidgets('ist der Kalender nicht lesbar, verspricht die Karte keine Zeit', (tester) async {
      await tester.runAsync(() async {
        await dentist();
        await db.savePrefs(const SettingsCompanion(calendarOn: Value(true), readCalendarIds: Value('["g"]')));
      });
      cal = _DeafCalendars();
      await show(tester);
      expect(find.text('Zahnarztpraxis'), findsOneWidget);
      expect(find.textContaining('Kriegich meldet sich'), findsNothing);
    });

    testWidgets('mit der Zeit verschwindet, was vorbei ist, ohne Neustart', (tester) async {
      await tester.runAsync(dentist);
      now = DateTime(2026, 12, 23, 8, 19);
      await show(tester);
      expect(find.text('Aufstehen'), findsOneWidget);
      now = DateTime(2026, 12, 23, 8, 20);
      await tester.pump(const Duration(minutes: 1));
      expect(find.text('Aufstehen'), findsNothing);
      expect(find.text('Jetzt ist Zeit zum Fertigmachen. Das Nötigste reicht.'), findsOneWidget);
      expect(find.text('Wecker ansehen'), findsNothing);
      now = DateTime(2026, 12, 23, 9, 26);
      await tester.pump(const Duration(minutes: 1));
      expect(find.text('Losgehen bis 09:35 reicht noch. Dafür ist der Puffer da.'), findsOneWidget);
      expect(find.text('Heute um 10:00'), findsOneWidget);
      expect(find.textContaining('09:25'), findsNothing);
      now = ten;
      await tester.pump(const Duration(minutes: 1));
      expect(find.text('Zahnarztpraxis'), findsNothing);
      expect(find.text('Nichts geplant'), findsOneWidget);
    });

    testWidgets('Einpacken, Rückgängig und zurücknehmen', (tester) async {
      await tester.runAsync(dentist);
      await show(tester);
      await tap(tester, ring('Krankenkassenkarte'));
      expect(find.text('Eingepackt: Krankenkassenkarte'), findsOneWidget);
      expect(packList((await trips(tester)).single.items).every((i) => i.done), isTrue);
      await tap(tester, find.text('Rückgängig'));
      expect(packList((await trips(tester)).single.items).first.done, isFalse);
      await tap(tester, ring('Handy'));
      expect(packList((await trips(tester)).single.items).last.done, isFalse);
    });

    testWidgets('Doppeltipp auf eine Sache packt sie einmal ein', (tester) async {
      await tester.runAsync(dentist);
      await show(tester);
      await tester.tap(ring('Krankenkassenkarte'));
      await tester.pump();
      await tester.tap(ring('Krankenkassenkarte'));
      await settled(tester, db);
      expect(packList((await trips(tester)).single.items).first.done, isTrue);
    });

    testWidgets('Fällt aus trifft beim Doppeltipp nur den einen, Rückgängig holt ihn zurück', (tester) async {
      await tester.runAsync(() async {
        // gleich hohe Karten, die zweite rückt genau unter den Finger
        await dentist(items: const []);
        await dentist(title: 'Sport', at: DateTime(2026, 12, 24, 10), items: const []);
      });
      await show(tester);
      final drop = find.text('Fällt aus').first;
      final where = tester.getCenter(drop);
      await tester.tapAt(where);
      for (var i = 0; i < 8 && find.text('Zahnarztpraxis').evaluate().isNotEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
      await tester.tapAt(where);
      await settled(tester, db);
      expect([for (final t in await trips(tester)) t.title], ['Sport']);
      expect(find.text('Fällt aus: Zahnarztpraxis'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      expect(await trips(tester), hasLength(2));
    });

    testWidgets('scheitert das Speichern, sagt es die Seite und nichts ändert sich', (tester) async {
      await tester.runAsync(dentist);
      await show(tester);
      await blockWrites(tester, 'UPDATE');
      await tap(tester, ring('Krankenkassenkarte'));
      expect(find.text(notSaved), findsOneWidget);
      await tap(tester, find.text('Fällt aus'));
      expect(find.text(notSaved), findsOneWidget);
      expect(find.text('Zahnarztpraxis'), findsOneWidget);
      await unblock(tester);
      await tap(tester, find.text('Fällt aus'));
      expect(await trips(tester), isEmpty);
    });

    testWidgets('scheitert „Rückgängig“, steht es wieder da', (tester) async {
      await tester.runAsync(dentist);
      await show(tester);
      await tap(tester, find.text('Fällt aus'));
      await blockWrites(tester, 'UPDATE');
      await tap(tester, find.text('Rückgängig'));
      expect(find.text(notSaved), findsOneWidget);
      expect(await trips(tester), isEmpty);
      await unblock(tester);
      await tap(tester, find.text('Rückgängig'));
      expect(await trips(tester), hasLength(1));
    });

    testWidgets('ohne Recht ein ruhiger Hinweis mit dem Weg zu Android', (tester) async {
      await tester.runAsync(dentist);
      notifier.allowed = false;
      await show(tester);
      expect(find.text('Benachrichtigungen sind aus. Vor dem Losgehen kommt dann keine Meldung.'), findsOneWidget);
      expect(find.text('In Android öffnen'), findsOneWidget);
    });

    testWidgets('lässt sich nichts laden, steht das da und der nächste Versuch klappt', (tester) async {
      await tester.runAsync(() => db.customStatement('ALTER TABLE trips RENAME TO weg'));
      await show(tester);
      expect(find.byType(LoadFailed), findsOneWidget);
      expect(find.text('Weg planen'), findsNothing);
      await tester.runAsync(() => db.customStatement('ALTER TABLE weg RENAME TO trips'));
      await tap(tester, find.descendant(of: find.byType(LoadFailed), matching: find.bySubtype<ButtonStyleButton>()));
      expect(find.byType(LoadFailed), findsNothing);
      expect(add, findsOneWidget);
    });

    testWidgets('Doppeltipp auf „Weg planen“ öffnet ein Blatt', (tester) async {
      await show(tester);
      await tester.tap(add);
      await tester.tap(add, warnIfMissed: false);
      await settled(tester, db);
      expect(find.byType(BottomSheet), findsOneWidget);
    });

    testWidgets('ausgeschaltet steht nur der Schalter da, Geplantes bleibt', (tester) async {
      await tester.runAsync(() async {
        await dentist();
        await db.savePrefs(const SettingsCompanion(tripsOn: Value(false)));
      });
      await show(tester);
      expect(find.text('Aus'), findsOneWidget);
      expect(find.text('Weg planen'), findsNothing);
      expect(find.text('Zahnarztpraxis'), findsNothing);
      await tap(tester, find.byType(Switch));
      expect(find.text('Zahnarztpraxis'), findsOneWidget);
    });
  });

  group('Planen', () {
    testWidgets('von Hand: Name reicht, die Zeiten stehen schon da', (tester) async {
      await show(tester);
      await tap(tester, add);
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
      await tap(tester, find.text('Friseur'));
      expect(find.text('Aufstehen\u00a008:15 · Frühstück\u00a009:00 · Los\u00a009:20'), findsOneWidget);
      expect(find.text('Nur geschätzt. Stell ein, wie lange du wirklich brauchst.'), findsOneWidget);
      expect({
        for (final name in ['Weg', 'Fertigmachen', 'Frühstück', 'Puffer'])
          tester.getCenter(find.byTooltip('$name länger')).dx,
      }, hasLength(1));
      await tap(tester, find.byTooltip('Weg länger'));
      expect(find.text('Aufstehen\u00a008:10 · Frühstück\u00a008:55 · Los\u00a009:15'), findsOneWidget);
      expect(find.textContaining('Nur geschätzt'), findsNothing);
      await tap(tester, find.text('Etwas mitnehmen'));
      await tap(tester, find.text('Schlüssel'));
      await tester.enterText(find.byType(TextField).last, 'Bild von der Frisur');
      await tap(tester, save);
      expect(find.text('Geplant: Friseur'), findsOneWidget);
      final trip = (await trips(tester)).single;
      expect((trip.title, trip.at, trip.wayMin), ('Friseur', ten, 35));
      expect([for (final i in packList(trip.items)) i.name], ['Schlüssel', 'Bild von der Frisur']);
      await tap(tester, find.text('Rückgängig'));
      expect(await trips(tester), isEmpty);
    });

    testWidgets('Termin übernehmen, ohne Titel und Zeit zu tippen', (tester) async {
      late String id;
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(apptsOn: Value(true)));
        id = await db.saveAppointment(title: 'Blutabnahme', at: ten, kind: ApptKind.other);
      });
      await show(tester);
      await tap(tester, add);
      expect(find.text('Wie lange?'), findsNothing);
      await tap(tester, find.text('Nehmen'));
      expect(find.byType(TextField), findsNothing);
      expect(find.textContaining('Kommt aus „Termine“'), findsOneWidget);
      await tap(tester, save);
      expect((await trips(tester)).single.appointmentId, id);
      await tap(tester, add);
      expect(find.text('Nehmen'), findsNothing);
    });

    testWidgets('aus dem Kalender steht dabei, dass eine Änderung nicht mitkommt', (tester) async {
      cal
        ..cals.add(const Cal(id: 'g', name: 'Google', account: '', writable: true, local: false))
        ..stored.add(
          CalEvent(id: 'k', calendarId: 'g', title: 'Friseur', start: ten, end: ten.add(const Duration(hours: 1))),
        );
      await tester.runAsync(
        () => db.savePrefs(const SettingsCompanion(calendarOn: Value(true), readCalendarIds: Value('["g"]'))),
      );
      await show(tester);
      await tap(tester, add);
      await tap(tester, find.text('Nehmen'));
      expect(find.text('Änderst du den Termin im Kalender, ändere ihn auch hier.'), findsOneWidget);
      await tap(tester, find.text('Doch etwas anderes'));
      expect(find.text('Nehmen'), findsOneWidget);
      await tap(tester, find.text('Etwas anderes'));
      expect(find.text('Wann musst du dort sein?'), findsOneWidget);
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
    });

    testWidgets('nach „Doch etwas anderes“ trifft ein schneller zweiter Tipp nichts', (tester) async {
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(apptsOn: Value(true)));
        await db.saveAppointment(title: 'Blutabnahme', at: ten, kind: ApptKind.other);
      });
      await show(tester);
      await tap(tester, add);
      await tap(tester, find.text('Nehmen'));
      await tester.tap(find.text('Doch etwas anderes'));
      await tester.pump();
      await tester.tap(find.text('Nehmen'));
      await tester.pump();
      expect(find.text('Wie lange?'), findsNothing);
      await tap(tester, find.text('Nehmen'));
      expect(find.text('Wie lange?'), findsOneWidget);
    });

    testWidgets('dasselbe Ziel bringt Minuten und Liste mit', (tester) async {
      await tester.runAsync(dentist);
      now = DateTime(2026, 12, 26, 12);
      await show(tester);
      await tap(tester, add);
      await tester.enterText(find.byType(TextField).first, 'zahnarztpraxis');
      await settled(tester, db);
      expect(find.text('Wie beim letzten Mal.'), findsOneWidget);
      expect(minutes(tester, 'Weg'), 25);
      expect(find.text('Krankenkassenkarte'), findsOneWidget);
      await tap(tester, find.byTooltip('Handy wegnehmen'));
      await tap(tester, save);
      expect(packList((await trips(tester)).single.items), [(name: 'Krankenkassenkarte', done: false)]);
    });

    testWidgets('Regen: der Schirm steht vorn und wird nicht von selbst eingetragen', (tester) async {
      weather = const DayWeather(max: 6, min: 2, rain: true);
      await show(tester);
      await tap(tester, add);
      expect(find.text('Für den Tag ist Regen angesagt.'), findsOneWidget);
      await tap(tester, find.text('Etwas mitnehmen'));
      expect(
        tester.getTopLeft(find.text('Regenschirm')).dy,
        lessThanOrEqualTo(tester.getTopLeft(find.text('Schlüssel')).dy),
      );
      expect(find.byTooltip('Regenschirm wegnehmen'), findsNothing);
      await tap(tester, find.text('Regenschirm'));
      expect(find.byTooltip('Regenschirm wegnehmen'), findsOneWidget);
      expect(find.text('Für den Tag ist Regen angesagt.'), findsNothing);
    });

    testWidgets('ohne Wetter oder mit unbekanntem Regen kein Wort dazu', (tester) async {
      weather = const DayWeather(max: 6);
      await show(tester);
      await tap(tester, add);
      expect(find.textContaining('Regen angesagt'), findsNothing);
    });

    testWidgets('knapp geplant: kein Vorwurf, nur was noch geht', (tester) async {
      await tester.runAsync(dentist);
      now = DateTime(2026, 12, 23, 9, 40);
      await show(tester);
      await tap(tester, find.text('Ändern'));
      expect(find.textContaining('gegen 10:05'), findsWidgets);
      expect(tester.widget<FilledButton>(save).onPressed, isNotNull);
    });

    testWidgets('eine vergangene Uhrzeit lässt sich nicht speichern und sagt, warum', (tester) async {
      await show(tester);
      await tap(tester, add);
      await tap(tester, find.text('Amt'));
      await tap(tester, find.text('Heute, Di'));
      expect(find.text('Diese Uhrzeit ist schon vorbei. Wähl oben eine andere.'), findsOneWidget);
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
      await tap(tester, find.text('Morgen, Mi'));
      expect(tester.widget<FilledButton>(save).onPressed, isNotNull);
    });

    testWidgets('Speichern scheitert: die Eingabe bleibt, der nächste Tipp klappt, doppelt wird nichts', (
      tester,
    ) async {
      await show(tester);
      await tap(tester, add);
      await tap(tester, find.text('Amt'));
      await blockWrites(tester, 'INSERT');
      await tap(tester, save);
      expect(find.text(notSaved), findsOneWidget);
      expect(find.widgetWithText(TextField, 'Amt'), findsOneWidget);
      await unblock(tester);
      await tester.tap(save);
      await tester.tap(save, warnIfMissed: false);
      await settled(tester, db);
      expect(await trips(tester), hasLength(1));
    });

    testWidgets('Zurück mit Eingaben fragt nach', (tester) async {
      await show(tester);
      await tap(tester, add);
      await tap(tester, find.text('Amt'));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Änderungen verwerfen?'), findsOneWidget);
      await tap(tester, find.text('Verwerfen'));
      expect(find.text('Speichern'), findsNothing);
      expect(await trips(tester), isEmpty);
    });

    testWidgets('Karten öffnen ohne Ziel, sonst ein Satz', (tester) async {
      final opened = <String>[];
      var works = true;
      const channel = MethodChannel('plugins.flutter.io/url_launcher');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        ..setMockMethodCallHandler(channel, (call) async {
          opened.add((call.arguments as Map)['url'] as String);
          return works;
        });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await show(tester);
      await tap(tester, add);
      await tap(tester, find.text('Amt'));
      await tap(tester, find.text('In Karten nachsehen'));
      expect(opened, ['geo:0,0']);
      expect(find.text('Ich finde keine Karten-App.'), findsNothing);
      works = false;
      await tap(tester, find.text('In Karten nachsehen'));
      expect(find.text('Ich finde keine Karten-App.'), findsOneWidget);
    });

    testWidgets('Ändern behält, was schon eingepackt ist', (tester) async {
      await tester.runAsync(dentist);
      await show(tester);
      await tap(tester, find.text('Ändern'));
      await tap(tester, find.byTooltip('Puffer länger'));
      await tap(tester, save);
      expect(find.text('Geändert: Zahnarztpraxis'), findsOneWidget);
      final trip = (await trips(tester)).single;
      expect(trip.bufferMin, 15);
      expect(packList(trip.items).last, (name: 'Handy', done: true));
      await tap(tester, find.text('Rückgängig'));
      expect((await trips(tester)).single.bufferMin, 10);
    });
  });

  group('Abfahrt einer Reise', () {
    Future<void> away(WidgetTester tester) => tester.runAsync(
      () => db.addJourney(
        const JourneysCompanion(
          place: Value('Hamburg'),
          startDay: Value('2026-12-23'),
          endDay: Value('2026-12-27'),
          leaveMin: Value(600),
        ),
      ),
    );

    testWidgets('die Karte sagt, wo die Packliste steht; „Abfahrt entfernen“ lässt die Reise stehen', (tester) async {
      await away(tester);
      await show(tester);
      expect(find.text('Hamburg'), findsOneWidget);
      expect(find.text('Die Packliste steht unter „Wegfahren“.'), findsOneWidget);
      await takePicture(tester, 'reise-karte');
      expect(find.text('Fällt aus'), findsNothing);
      await tap(tester, find.text('Abfahrt entfernen'));
      expect(find.text('Abfahrt entfernt: Hamburg'), findsOneWidget);
      expect(find.text('Hamburg'), findsNothing);
      expect((await tester.runAsync(db.liveJourneys))!.single.leaveMin, isNull);
      await tap(tester, find.text('Rückgängig'));
      expect((await tester.runAsync(db.liveJourneys))!.single.leaveMin, 600);
      expect(find.text('Hamburg'), findsOneWidget);
    });

    testWidgets('Ändern stellt nur die Vorbereitung, Ziel und Uhrzeit kommen aus „Wegfahren“', (tester) async {
      await away(tester);
      await show(tester);
      await tap(tester, find.text('Ändern'));
      expect(find.textContaining('Kommt aus „Wegfahren“.'), findsOneWidget);
      expect(stepper('Weg'), findsNothing);
      expect(stepper('Puffer'), findsNothing);
      expect(find.text('Was muss mit?'), findsNothing);
      await takePicture(tester, 'reise-weg-blatt');
      await tap(tester, find.byTooltip('Fertigmachen länger'));
      await tap(tester, save);
      final trip = (await trips(tester)).single;
      expect((trip.title, trip.at, trip.readyMin, trip.wayMin), ('Hamburg', ten, 50, 0));
      expect(await tester.runAsync(db.liveWays), isEmpty);
    });
  });

  group('Zeile auf Heute', () {
    Future<void> row(WidgetTester tester, {VoidCallback? open, VoidCallback? close}) async {
      final (all, prefs) = (await tester.runAsync(() async => (await db.tripsAfter(now), await db.prefs())))!;
      await show(
        tester,
        home: Scaffold(
          body: SafeArea(
            child: TripRow(
              trips: all,
              prefs: prefs,
              now: () => now,
              onOpen: open ?? () {},
              onDismiss: (_) => close?.call(),
            ),
          ),
        ),
      );
    }

    testWidgets('kommt um 18:00, wechselt den Satz und geht beim Losgehen', (tester) async {
      await tester.runAsync(dentist);
      now = DateTime(2026, 12, 22, 17, 59);
      var opened = 0, closed = 0;
      await row(tester, open: () => opened++, close: () => closed++);
      expect(find.byType(Text), findsNothing);
      now = DateTime(2026, 12, 22, 18);
      await tester.pump(const Duration(minutes: 1));
      expect(find.text('Morgen, 10:00 Zahnarztpraxis: Los um 09:25.'), findsOneWidget);
      await tester.tap(find.text('Ansehen'));
      await tester.tap(find.text('Schließen'));
      expect((opened, closed), (1, 1));
      now = DateTime(2026, 12, 23, 9);
      await tester.pump(const Duration(minutes: 1));
      expect(find.text('Los um 09:25: Zahnarztpraxis'), findsOneWidget);
      now = DateTime(2026, 12, 23, 9, 25);
      await tester.pump(const Duration(minutes: 1));
      expect(find.byType(Text), findsNothing);
    });

    testWidgets('zwei Wege, eine Zeile; aus heißt keine', (tester) async {
      await tester.runAsync(() async {
        await dentist();
        await dentist(title: 'Sport', at: DateTime(2026, 12, 23, 18));
      });
      now = DateTime(2026, 12, 22, 20);
      await row(tester);
      expect(find.text('Ansehen'), findsOneWidget);
      expect(find.textContaining('Zahnarztpraxis'), findsOneWidget);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(tripsOn: Value(false))));
      await row(tester);
      expect(find.byType(Text), findsNothing);
    });
  });

  const long = 'Gemeinschaftspraxis für Zahnheilkunde und Kieferorthopädie';
  final states = <String, Future<void> Function(WidgetTester tester)?>{
    'leer': null,
    'abend': (tester) async {
      await tester.runAsync(() async {
        await dentist();
        await dentist(title: long, at: DateTime(2026, 12, 25, 16), breakfast: 0, items: const []);
      });
      now = DateTime(2026, 12, 22, 19);
    },
    'morgens': (tester) async {
      await tester.runAsync(dentist);
      now = DateTime(2026, 12, 23, 9, 10);
    },
    'spaet': (tester) async {
      await tester.runAsync(dentist);
      now = DateTime(2026, 12, 23, 9, 41);
      notifier.allowed = false;
    },
    'auswahl': (tester) async {
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(apptsOn: Value(true)));
        await db.saveAppointment(title: 'Therapie', at: ten, kind: ApptKind.therapy);
        await db.saveAppointment(title: long, at: DateTime(2026, 12, 28, 8, 30), kind: ApptKind.other);
      });
    },
    'eigenes': (_) async => weather = const DayWeather(max: 4, min: 1, rain: true),
  };

  for (final MapEntry(key: name, value: before) in states.entries) {
    for (final (kind, look, scale) in [
      ('hell', Brightness.light, 1.0),
      ('dunkel', Brightness.dark, 1.0),
      ('200', Brightness.light, 2.0),
    ]) {
      testWidgets('Bild $name, $kind', (tester) async {
        final semantics = tester.ensureSemantics();
        await before?.call(tester);
        final sheet = name == 'auswahl' || name == 'eigenes';
        await show(
          tester,
          look: look,
          scale: scale,
          size: Size(360, (scale == 2 ? 2200 : 1300) + (name == 'eigenes' ? 900 : 0)),
        );
        if (sheet) await tap(tester, add);
        if (name == 'eigenes') {
          await tap(tester, find.text('Bahnhof'));
          await tap(tester, find.text('Etwas mitnehmen'));
          await tap(tester, find.text('Fahrkarte'));
        }
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        if (pictures == null && !sheet) await expectLater(tester, meetsGuideline(textContrastGuideline));
        await takePicture(tester, '${name}_$kind');
        semantics.dispose();
      });
    }
  }
}
