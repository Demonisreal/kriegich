import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/calendar/calendar.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/health.dart';
import 'package:schritt/data/trips.dart';
import 'package:schritt/features/health/checkup_row.dart';
import 'package:schritt/features/history/prep_screen.dart';
import 'package:schritt/features/shell/shell.dart';
import 'package:schritt/features/today/agenda.dart';
import 'package:schritt/features/today/today.dart' show daysBefore;
import 'package:schritt/features/trips/trips_screen.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/src/rust/api/tag.dart';
import 'package:schritt/src/rust/api/tasks.dart';
import 'package:schritt/src/rust/api/therapy.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';

void main() {
  group('zusammenführen', () {
    DateTime at(int hour, [int min = 0, int day = 9]) => DateTime(2026, 12, day, hour, min);
    DayEvent event(String title, DateTime start, DateTime end) => DayEvent(start: start, end: end, title: title);
    Own own(OwnKind kind, String title, DateTime at) => (kind: kind, id: title, at: at, title: title);
    List<String> lines(List<DayEvent> events, List<Own> own) => [
      for (final i in agendaOf(events, own, from: at(4), to: at(4, 0, 10))) [?i.when, i.title].join(' '),
    ];

    test('steht er auch im Kalender, kommt er einmal, mit dem Ende von dort', () {
      final berg = own(OwnKind.appt, 'Dr. Berg', at(10));
      final items = agendaOf(
        [event(' dr. berg psychiater', at(10), at(12)), event('Sport', at(10), at(11))],
        [berg],
        from: at(4),
        to: at(4, 0, 10),
      );
      expect([for (final i in items) (i.title, i.own, i.end)], [('Dr. Berg', berg, at(12)), ('Sport', null, at(11))]);
      // andere Uhrzeit: beide stehen da, dann sieht man, dass etwas nicht stimmt
      expect(lines([event('Dr. Berg', at(11), at(12))], [berg]), ['10:00 Dr. Berg', '11:00 Dr. Berg']);
    });

    test('ein Weg zum selben Ziel fällt weg, zwei eigene Termine bleiben zwei', () {
      expect(
        lines([], [
          own(OwnKind.appt, 'Therapie', at(10)),
          own(OwnKind.appt, 'Therapie Gruppe', at(10)),
          own(OwnKind.trip, 'Therapie', at(10)),
          own(OwnKind.trip, 'Bahnhof', at(15)),
        ]),
        ['10:00 Therapie', '10:00 Therapie Gruppe', '15:00 Bahnhof'],
      );
    });

    test('ein Wortteil reicht nicht, ein leerer Titel auch nicht', () {
      for (final (mine, other, one) in [
        ('OP', 'Shopping', false),
        ('Therapie', 'Physiotherapie', false),
        ('Dr. Berg', '', false),
        ('Dr. Berg', ' – ', false),
        ('', 'Sport', false),
        ('OP', 'Op: Knie', true),
        ('Dr. Berg', 'Termin (Dr. Berg)', true),
        ('Hausarzt Dr. Weiß', 'dr. weiß', true),
        ('Berg Tour', 'Tour am Berg', false),
      ]) {
        final got = lines([event(other, at(10), at(11))], [own(OwnKind.appt, mine, at(10))]);
        expect(got.length, one ? 1 : 2, reason: '$mine / $other');
      }
    });

    test('über Mitternacht zählt am zweiten Tag das Ende, mitten in einer Reise der ganze Tag', () {
      expect(
        lines([
          event('Feier', at(22, 0, 8), at(6)),
          event('Messe', at(9, 0, 8), at(18, 0, 10)),
          event('Nachtzug', at(23), at(7, 0, 10)),
        ], []),
        ['Messe', 'bis 06:00 Feier', '23:00 Nachtzug'],
      );
    });

    test('ein eigener Termin verschwindet eine Stunde nach Beginn, ein vergangener Weg öffnet nichts mehr', () {
      final [appt, trip] = agendaOf(
        [],
        [own(OwnKind.appt, 'Dr. Berg', at(10)), own(OwnKind.trip, 'Bahnhof', at(12))],
        from: at(4),
        to: at(4, 0, 10),
      );
      expect((appt.over(at(10, 59)), appt.over(at(11))), (false, true));
      expect((appt.opens(at(20)), trip.opens(at(11)), trip.opens(at(12))), (true, true, false));
    });
  });

  group('auf Heute', () {
    late AppDb db;
    late FakeCalendars cal;
    late String day;
    late DateTime clock;

    setUpAll(() async {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      tzdata.initializeTimeZones();
      await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
      await loadFonts(always: true);
    });

    DateTime at(int hour, [int min = 0]) {
      final d = DateTime.parse(day);
      return DateTime(d.year, d.month, d.day, hour, min);
    }

    setUp(() async {
      db = await bareDb();
      day = todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);
      clock = at(7);
      cal = FakeCalendars()..allowed = false;
      rootBundle.clear();
    });
    tearDown(() => db.close());

    Future<void> settle(WidgetTester tester) => settled(tester, db);

    Future<void> seed(WidgetTester tester, [Future<void> Function()? more]) => tester.runAsync(() async {
      await db.savePrefs(
        const SettingsCompanion(
          onboarded: Value(true),
          notifyAsked: Value(true),
          apptsOn: Value(true),
          tripsOn: Value(true),
          healthOn: Value(true),
        ),
      );
      await db.setGoal(1, day);
      await db.saveTask(
        TasksCompanion(title: const Value('Lüften'), repeatKind: const Value(RepeatKind.daily), startDay: Value(day)),
        const [],
      );
      await more?.call();
    });

    Future<void> show(WidgetTester tester, {Brightness brightness = Brightness.light, double scale = 1}) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 3;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(
        RepaintBoundary(
          key: pictureFrame,
          child: MaterialApp(
            theme: buildTheme(brightness),
            home: Shell(
              db: db,
              notifier: FakeNotifier(),
              calendars: cal,
              unlocker: FakeUnlocker(),
              replanner: Replanner(
                db,
                FakeNotifier(),
                cal,
                waker: FakeWaker(),
                vision: FakeVision(),
                dir: Directory.systemTemp,
              ),
              now: () => clock,
            ),
          ),
        ),
      );
      await settle(tester);
      await settle(tester);
    }

    Future<String> appt(String title, DateTime at) =>
        db.saveAppointment(title: title, at: at, kind: ApptKind.psychiatry);

    Future<void> trip(String title, DateTime at, {String? to}) => db.saveTrip(
      TripsCompanion(
        title: Value(title),
        at: Value(at),
        appointmentId: Value(to),
        wayMin: const Value(25),
        readyMin: const Value(30),
        breakfastMin: const Value(0),
        bufferMin: const Value(10),
        items: const Value('[]'),
      ),
    );

    Finder line(String text) => find.descendant(of: find.byType(Agenda), matching: find.bySemanticsLabel(text));

    testWidgets('eigene Termine stehen ohne Kalender-Recht da und öffnen sich', (tester) async {
      final semantics = tester.ensureSemantics();
      await seed(tester, () async {
        final berg = await appt('Dr. Berg', at(10));
        await trip('Dr. Berg', at(10), to: berg);
        await trip('Bahnhof', at(15));
      });
      await show(tester);
      for (final text in ['10:00 Dr. Berg', '15:00 Bahnhof']) {
        expect(line(text), findsOneWidget, reason: text);
        expect(tester.getSize(line(text)).height, greaterThanOrEqualTo(48), reason: text);
      }
      expect(find.textContaining('Heikle'), findsNothing);
      await takePicture(tester, 'termine-eigene');

      for (final (text, page) in [('10:00 Dr. Berg', PrepScreen), ('15:00 Bahnhof', TripsScreen)]) {
        await tester.tap(line(text));
        await settle(tester);
        expect(find.byType(page), findsOneWidget);
        await tester.pageBack();
        await settle(tester);
      }
      semantics.dispose();
    });

    testWidgets('Bereich aus oder Termin gelöscht: die Zeile geht', (tester) async {
      final semantics = tester.ensureSemantics();
      late String berg;
      await seed(tester, () async {
        berg = await appt('Dr. Berg', at(10));
        await trip('Bahnhof', at(15));
      });
      await show(tester);
      expect(line('10:00 Dr. Berg'), findsOneWidget);
      await tester.runAsync(() => db.deleteAppointment(berg));
      await settle(tester);
      expect(line('10:00 Dr. Berg'), findsNothing);
      expect(line('15:00 Bahnhof'), findsOneWidget);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(tripsOn: Value(false))));
      await settle(tester);
      expect(find.byType(Agenda), findsNothing);
      semantics.dispose();
    });

    testWidgets('„+2 weitere“ zeigt alle, auch vergangene, und öffnet einen eigenen', (tester) async {
      final semantics = tester.ensureSemantics();
      cal
        ..allowed = true
        ..cals.add(const Cal(id: 'g', name: 'Kalender', account: '', writable: true, local: false))
        ..stored.addAll([
          for (final (title, hour) in [('Müllabfuhr', 6), ('dr. berg', 10), ('Einkaufen', 11), ('Sport', 18)])
            CalEvent(id: title, calendarId: 'g', title: title, start: at(hour), end: at(hour, 45)),
        ]);
      await seed(tester, () async {
        await db.savePrefs(const SettingsCompanion(calendarOn: Value(true), readCalendarIds: Value('["g"]')));
        await appt('Dr. Berg', at(10));
        await appt('Therapie', at(14));
        await trip('Bahnhof', at(20));
      });
      await show(tester);
      expect(line('10:00 Dr. Berg'), findsOneWidget);
      expect(line('06:00 Müllabfuhr'), findsNothing);
      // für ihn gibt es die Vorbereitung schon
      expect(find.textContaining('Fragen aufschreiben?'), findsNothing);
      await takePicture(tester, 'termine-weitere');
      await tester.tap(find.bySemanticsLabel('2 weitere Termine, alle ansehen'));
      await settle(tester);
      expect(find.bySemanticsLabel('06:00 Müllabfuhr, vorbei'), findsOneWidget);
      expect(find.bySemanticsLabel('20:00 Bahnhof'), findsOneWidget);
      await takePicture(tester, 'termine-blatt');
      await tester.tap(find.bySemanticsLabel('14:00 Therapie').last);
      await settle(tester);
      expect(find.byType(PrepScreen), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('lange Titel bei 200 % Schrift und dunkel laufen nicht über', (tester) async {
      await seed(tester, () async {
        await appt('Dr. Berg, Praxis am Marktplatz, zweiter Stock links neben der Apotheke', at(10));
        for (var hour = 12; hour < 16; hour++) {
          await appt('Therapie', at(hour));
        }
      });
      await show(tester, brightness: Brightness.dark, scale: 2);
      expect(tester.takeException(), isNull);
      await takePicture(tester, 'termine-gross-dunkel');
      final more = find.text('+2 weitere');
      await Scrollable.ensureVisible(tester.element(more), alignment: 0.5);
      await settle(tester);
      await tester.tap(more);
      await settle(tester);
      expect(tester.takeException(), isNull);
      await takePicture(tester, 'termine-blatt-gross-dunkel');
    });

    testWidgets('sind die Wege unlesbar, stehen die Termine trotzdem da', (tester) async {
      final semantics = tester.ensureSemantics();
      await seed(tester, () async {
        await appt('Dr. Berg', at(10));
        await db.customStatement('ALTER TABLE trips RENAME TO kaputt');
      });
      await show(tester);
      expect(line('10:00 Dr. Berg'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('eine Vorsorge ist kein Termin: am Tag selbst fragt ihre Zeile, „Später“ gilt', (tester) async {
      late String id;
      await seed(tester, () async {
        await db.addCheckup(CheckupsCompanion(title: const Value('Heikle Untersuchung'), nextDay: Value(day)));
        id = (await db.liveCheckups()).singleWhere((c) => c.nextDay == day).id;
      });
      await show(tester);
      expect(find.byType(Agenda), findsNothing);
      expect(find.byType(CheckupRow), findsOneWidget);
      expect(find.textContaining('Heikle'), findsNothing);
      await tester.runAsync(
        () => (db.update(
          db.checkups,
        )..where((c) => c.id.equals(id))).write(CheckupsCompanion(quietUntil: Value(daysBefore(day, -30)))),
      );
      await tester.pumpWidget(const SizedBox());
      await show(tester);
      expect(find.byType(CheckupRow), findsNothing);
      expect(find.byType(Agenda), findsNothing);
    });
  });
}
