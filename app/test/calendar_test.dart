import 'package:device_calendar_plus/device_calendar_plus.dart' show Attendee, AttendeeRole, AttendeeStatus;
import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/calendar/calendar.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/history/prep_screen.dart';
import 'package:schritt/features/settings/calendar_screen.dart';
import 'package:schritt/features/shell/shell.dart';
import 'package:schritt/features/tasks/editor_screen.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/src/rust/api/calendar.dart';
import 'package:schritt/src/rust/api/motivation.dart';
import 'package:schritt/src/rust/api/remind.dart';
import 'package:schritt/src/rust/api/tag.dart';
import 'package:schritt/src/rust/api/tasks.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';

const google = Cal(id: 'g', name: 'Mika (Google)', account: 'mika@example.com', writable: true, local: false);

void main() {
  late AppDb db;
  late FakeNotifier notifier;
  late FakeCalendars cal;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });

  setUp(() async {
    db = await bareDb();
    notifier = FakeNotifier();
    cal = FakeCalendars()..cals.add(google);
    rootBundle.clear();
  });
  tearDown(() => db.close());

  String today() => todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);

  DateTime at(String day, int hour, [int min = 0]) {
    final d = DateTime.parse(day);
    return DateTime(d.year, d.month, d.day, hour, min);
  }

  CalEvent event(
    String id,
    String title,
    DateTime start,
    DateTime end, {
    bool allDay = false,
    bool free = false,
    bool canceled = false,
  }) => CalEvent(
    id: id,
    calendarId: 'g',
    title: title,
    start: start,
    end: end,
    allDay: allDay,
    free: free,
    canceled: canceled,
  );

  Future<void> calendarOn({String? target = 'g'}) => db.savePrefs(
    SettingsCompanion(
      calendarOn: const Value(true),
      readCalendarIds: const Value('["g"]'),
      targetCalendarId: Value(target),
    ),
  );

  Future<String> task(
    String title, {
    RepeatKind kind = RepeatKind.daily,
    int? time = 10 * 60,
    bool sync = true,
    int everyN = 0,
    int perWeek = 0,
    String? start,
  }) async => db.saveTask(
    TasksCompanion(
      title: Value(title),
      repeatKind: Value(kind),
      everyN: Value(everyN),
      perWeek: Value(perWeek),
      startDay: Value(start ?? await db.today()),
      timeMin: Value(time),
      calendarSync: Value(sync),
    ),
    [],
  );

  group('lesen', () {
    test('eigene, ganztägige und abgesagte Termine fehlen, freie zählen nicht als belegt', () async {
      final day = await db.today();
      final mine = await task('Wäsche waschen');
      await db.saveLink(mine, day, 'g', 'own', at(day, 10), at(day, 10, 30), 10 * 60);
      cal.stored.addAll([
        event('psy', 'Dr. Berg Psychiater', at(day, 15), at(day, 16)),
        event('frei', 'Kaffee', at(day, 12), at(day, 13), free: true),
        event('ganz', 'Urlaub', at(day, 0), at(nextDay(day), 0), allDay: true),
        event('weg', 'Abgesagt', at(day, 17), at(day, 18), canceled: true),
        event('own', 'Wäsche waschen', at(day, 10), at(day, 10, 30)),
        CalEvent(id: 'fremd', calendarId: 'x', title: 'Anderer Kalender', start: at(day, 9), end: at(day, 10)),
      ]);

      expect(
        [
          for (final e in await todayEvents(cal, db, ['g'])) e.title,
        ],
        ['Kaffee', 'Dr. Berg Psychiater'],
      );
      expect(await busy(cal, db, ['g'], at(day, 4), at(nextDay(day), 4)), [(at(day, 15), at(day, 16))]);

      cal.allowed = false;
      expect(await todayEvents(cal, db, ['g']), isEmpty);
    });

    test('eine Einladung, die Mika abgelehnt hat, fehlt und zählt nicht als belegt', () async {
      final day = await db.today();
      Attendee guest(String mail, AttendeeStatus status) =>
          Attendee(emailAddress: mail, role: AttendeeRole.required, status: status);
      cal
        ..invite('nein', 'Teamrunde', at(day, 9), at(day, 10), [
          guest('chef@example.com', AttendeeStatus.accepted),
          guest(' Mika@Example.COM ', AttendeeStatus.declined),
        ])
        ..invite('ja', 'Therapie', at(day, 11), at(day, 12), [guest('mika@example.com', AttendeeStatus.accepted)])
        ..invite('jana', 'Kaffee', at(day, 13), at(day, 14), [guest('jana@example.com', AttendeeStatus.declined)])
        ..invite('ohne', 'Zahnarzt', at(day, 15), at(day, 16), null);

      expect(
        [
          for (final e in await todayEvents(cal, db, ['g'])) e.title,
        ],
        ['Therapie', 'Kaffee', 'Zahnarzt'],
      );
      expect(await busy(cal, db, ['g'], at(day, 4), at(nextDay(day), 4)), [
        (at(day, 11), at(day, 12)),
        (at(day, 13), at(day, 14)),
        (at(day, 15), at(day, 16)),
      ]);
    });

    test('lokaler Kalender ohne Adresse: eine Absage ohne E-Mail blendet nichts aus', () async {
      final day = await db.today();
      cal.cals
        ..clear()
        ..add(const Cal(id: 'g', name: 'Privat', account: '', writable: true, local: true));
      cal.invite('leer', 'Therapie', at(day, 11), at(day, 12), [
        const Attendee(emailAddress: '', role: AttendeeRole.required, status: AttendeeStatus.declined),
      ]);

      expect(
        [
          for (final e in await todayEvents(cal, db, ['g'])) e.title,
        ],
        ['Therapie'],
      );
    });

    test('der Planer legt keinen Aufgaben-Ping in einen Termin', () async {
      // Mittwoch, 09:30 in Berlin; der Termin 10:00 bis 11:00
      final now = DateTime.utc(2026, 12, 9, 8, 30);
      await db.setGoal(1, '2026-12-01');
      await db.saveTask(
        const TasksCompanion(
          title: Value('Lüften'),
          repeatKind: Value(RepeatKind.daily),
          startDay: Value('2026-12-01'),
          reminderLevel: Value(Reminder.gentle),
          timeMin: Value(10 * 60),
        ),
        [],
      );
      await calendarOn();
      cal.stored.add(event('t', 'Therapie', DateTime.utc(2026, 12, 9, 9), DateTime.utc(2026, 12, 9, 10)));

      await Replanner(db, notifier, cal, now: () => now).replan();
      final wednesday = notifier.scheduled.where(
        (p) => p.kind == PingKind.task && DateTime.fromMillisecondsSinceEpoch(p.atMs.toInt(), isUtc: true).day == 9,
      );
      expect([for (final p in wednesday) p.atMs.toInt()], [DateTime.utc(2026, 12, 9, 10).millisecondsSinceEpoch]);
    });
  });

  test('Ziel nur für heute gilt heute, morgen wieder das reguläre', () async {
    final day = await db.today();
    await db.setGoal(3, day);
    for (final title in ['Lüften', 'Abwasch', 'Post']) {
      await task(title, sync: false);
    }
    await db.setGoalDay(day, 1);
    expect(await db.goalOn(day), 1);
    expect(await db.goalOn(nextDay(day)), 3);
    final s = await standing(input: (await motivationInput(db, day))!);
    expect(s.goalToday, 1);
    expect(fullDayHint(minutes: 300, goalToday: s.goalToday), isFalse);

    // ein zweiter Tipp überschreibt, Rückgängig gibt das reguläre Ziel zurück
    await db.setGoalDay(day, 2);
    expect(await db.goalOn(day), 2);
    await db.clearGoalDay(day);
    expect(await db.goalOn(day), 3);
    await db.setGoalDay(day, 1);
    expect(await db.goalOn(day), 1);
  });

  group('syncTasks', () {
    test('Erledigen ändert den Titel, ein von Hand gelöschter Termin kommt nicht wieder', () async {
      final day = await db.today();
      await calendarOn();
      final id = await task('Wäsche waschen');

      await syncTasks(db, cal);
      expect(cal.stored, hasLength(14));
      final first = cal.stored.singleWhere((e) => e.start.isAtSameMomentAs(at(day, 10)));
      expect(first.end, at(day, 10, 30));
      expect(first.title, 'Wäsche waschen');

      // ohne Änderung wird nichts geschrieben
      final writes = cal.writes;
      await syncTasks(db, cal);
      expect(cal.writes, writes);

      await db.complete(id, day, 'Europe/Berlin');
      await syncTasks(db, cal);
      expect(cal.writes, writes + 1);
      expect(cal.stored.singleWhere((e) => e.id == first.id).title, 'Wäsche waschen (erledigt)');

      cal.stored.removeWhere((e) => e.id == first.id);
      await syncTasks(db, cal);
      await syncTasks(db, cal);
      expect(cal.stored, hasLength(13));
      expect(cal.stored.where((e) => e.start.isAtSameMomentAs(at(day, 10))), isEmpty);
    });

    test('einmalig und alle N Tage nur am nächsten Fälligkeitstag, Löschen räumt die künftigen ab', () async {
      final day = await db.today();
      await calendarOn();
      await task('Arzt anrufen', kind: RepeatKind.once);
      final plants = await task('Pflanzen gießen', kind: RepeatKind.everyNDays, everyN: 3);
      await task('ohne Uhrzeit', time: null);
      await task('ohne Schalter', sync: false);

      await syncTasks(db, cal);
      expect({for (final e in cal.stored) e.title}, {'Arzt anrufen', 'Pflanzen gießen'});
      expect(cal.stored, hasLength(2));

      await db.complete(plants, day, 'Europe/Berlin');
      await syncTasks(db, cal);
      final watering = cal.stored.where((e) => e.title.startsWith('Pflanzen')).toList()
        ..sort((a, b) => a.start.compareTo(b.start));
      expect([for (final e in watering) e.title], ['Pflanzen gießen (erledigt)', 'Pflanzen gießen']);
      expect(watering.last.start, at(nextDay(nextDay(nextDay(day))), 10));

      await db.deleteTask(plants);
      await syncTasks(db, cal);
      expect([for (final e in cal.stored) e.title], ['Arzt anrufen']);
    });

    test('ohne Zielkalender oder mit Kalender aus wird nichts geschrieben', () async {
      await task('Wäsche waschen');
      await syncTasks(db, cal);
      expect(cal.writes, 0);

      await calendarOn(target: null);
      await syncTasks(db, cal);
      expect(cal.writes, 0);
    });

    String dayBefore(String day) =>
        DateTime.parse('${day}T00:00:00Z').subtract(const Duration(days: 1)).toIso8601String().substring(0, 10);

    test('überfällig einmalig: der Termin von gestern wandert auf heute, ein gelöschter bleibt weg', () async {
      final day = await db.today();
      final yesterday = dayBefore(day);
      await calendarOn();
      final call = await task('Arzt anrufen', kind: RepeatKind.once, start: yesterday);
      cal.stored.add(event('alt', 'Arzt anrufen', at(yesterday, 10), at(yesterday, 10, 30)));
      await db.saveLink(call, yesterday, 'g', 'alt', at(yesterday, 10), at(yesterday, 10, 30), 10 * 60);
      final post = await task('Brief einwerfen', kind: RepeatKind.once, start: yesterday);
      await db.saveLink(post, yesterday, 'g', 'weg', at(yesterday, 10), at(yesterday, 10, 30), 10 * 60);
      await db.markGone((await db.lastLinkBefore(post, day))!);

      await syncTasks(db, cal);
      expect([for (final e in cal.stored) (e.id, e.start)], [('alt', at(day, 10))]);
      final links = await db.linksFrom(day);
      expect({for (final l in links) (l.taskId, l.gone)}, {(call, false), (post, true)});
      expect(await db.lastLinkBefore(call, day), isNull);
    });

    test('pro Woche steht nur am nächsten offenen Tag drin', () async {
      await calendarOn();
      await task('Joggen', kind: RepeatKind.perWeek, perWeek: 3);
      await syncTasks(db, cal);
      expect(cal.stored, hasLength(1));
    });

    test('Titel und Uhrzeit ändern den Termin, ein fremder Termin im Zielkalender bleibt', () async {
      final day = await db.today();
      await calendarOn();
      cal.stored.add(event('fremd', 'Zahnarzt', at(day, 10), at(day, 11)));
      final id = await task('Wäsche waschen', kind: RepeatKind.once);
      await syncTasks(db, cal);
      final created = cal.writes;

      await db.saveTask(
        TasksCompanion(id: Value(id), title: const Value('Wäsche aufhängen'), timeMin: const Value(11 * 60)),
        [],
      );
      await syncTasks(db, cal);
      expect((cal.updates, cal.writes), (1, created + 1));
      final mine = cal.stored.singleWhere((e) => e.id != 'fremd');
      expect((mine.title, mine.start), ('Wäsche aufhängen', at(day, 11)));

      await db.deleteTask(id);
      await syncTasks(db, cal);
      expect([for (final e in cal.stored) e.id], ['fremd']);
    });

    test('anderer Zielkalender zieht die Termine um', () async {
      await calendarOn();
      cal.cals.add(const Cal(id: 'b', name: 'Arbeit', account: 'mika@example.com', writable: true, local: false));
      await task('Wäsche waschen');
      await syncTasks(db, cal);
      await db.savePrefs(const SettingsCompanion(targetCalendarId: Value('b')));
      await syncTasks(db, cal);
      expect({for (final e in cal.stored) e.calendarId}, {'b'});
      expect(cal.stored, hasLength(14));
      expect({for (final l in await db.linksFrom(await db.today())) l.calendarId}, {'b'});
    });

    test('Kalender aus entfernt die eigenen Termine, ohne Erlaubnis bleibt alles', () async {
      await calendarOn();
      await task('Wäsche waschen');
      await syncTasks(db, cal);
      await db.savePrefs(const SettingsCompanion(calendarOn: Value(false)));

      cal.allowed = false;
      await syncTasks(db, cal);
      expect(cal.stored, hasLength(14));

      cal.allowed = true;
      await syncTasks(db, cal);
      expect(cal.stored, isEmpty);
      expect(await db.linksFrom(await db.today()), isEmpty);
    });

    test('verschoben ist nicht gelöscht und behält beim neuen Titel die Zeit, ein kaputter hält nichts auf', () async {
      final day = await db.today();
      await calendarOn();
      final id = await task('Wäsche waschen');
      await syncTasks(db, cal);
      final today = cal.stored.indexWhere((e) => e.start.isAtSameMomentAs(at(day, 10)));
      final moved = cal.stored[today];
      cal.stored[today] = event(
        moved.id,
        moved.title,
        at(day, 10).add(const Duration(days: 40)),
        at(day, 11).add(const Duration(days: 40)),
      );
      cal.broken.add(cal.stored.last.id);

      await db.saveTask(TasksCompanion(id: Value(id), title: const Value('Wäsche aufhängen')), []);
      await syncTasks(db, cal);
      expect(cal.stored.where((e) => e.title == 'Wäsche aufhängen'), hasLength(13));
      expect((await db.linksFrom(day)).where((l) => l.gone), hasLength(1));
      final kept = cal.stored.singleWhere((e) => e.id == moved.id);
      expect((kept.title, kept.start), ('Wäsche aufhängen', at(day, 10).add(const Duration(days: 40))));
    });

    // wie Mika einen Termin im Kalender zieht
    void drag(CalEvent e, DateTime start) =>
        cal.stored[cal.stored.indexOf(e)] = event(e.id, e.title, start, start.add(e.end.difference(e.start)));

    test('von Hand verschoben: der Abgleich lässt die Zeit, Erledigen ändert nur den Titel', () async {
      final day = await db.today();
      await calendarOn();
      final id = await task('Arzt anrufen', kind: RepeatKind.once);
      await syncTasks(db, cal);
      drag(cal.stored.single, at(day, 15));
      final writes = cal.writes;

      await syncTasks(db, cal);
      expect((cal.stored.single.start, cal.writes), (at(day, 15), writes));

      await db.complete(id, day, 'Europe/Berlin');
      await syncTasks(db, cal);
      await syncTasks(db, cal);
      final call = cal.stored.single;
      expect((call.title, call.start, call.end), ('Arzt anrufen (erledigt)', at(day, 15), at(day, 15, 30)));
      expect(cal.writes, writes + 1);
    });

    test('von Hand verschoben, dann Uhrzeit in Kriegich geändert: die neue Zeit wird geschrieben', () async {
      final day = await db.today();
      await calendarOn();
      final id = await task('Arzt anrufen', kind: RepeatKind.once);
      await syncTasks(db, cal);
      drag(cal.stored.single, at(day, 15));
      await syncTasks(db, cal);

      await db.saveTask(TasksCompanion(id: Value(id), timeMin: const Value(11 * 60)), []);
      await syncTasks(db, cal);
      expect(cal.stored.single.start, at(day, 11));

      // danach gilt wieder: von Hand gezogen bleibt liegen
      drag(cal.stored.single, at(day, 16));
      await syncTasks(db, cal);
      expect(cal.stored.single.start, at(day, 16));
    });

    test('von Hand verschoben und überfällig: der Link wandert, es bleibt genau ein Termin', () async {
      final day = await db.today();
      final yesterday = dayBefore(day);
      await calendarOn();
      final call = await task('Arzt anrufen', kind: RepeatKind.once, start: yesterday);
      cal.stored.add(event('alt', 'Arzt anrufen', at(yesterday, 18), at(yesterday, 18, 30)));
      await db.saveLink(call, yesterday, 'g', 'alt', at(yesterday, 10), at(yesterday, 10, 30), 10 * 60);

      await syncTasks(db, cal);
      await syncTasks(db, cal);
      expect([for (final e in cal.stored) (e.id, e.start)], [('alt', at(yesterday, 18))]);
      expect([for (final l in await db.linksFrom(day)) (l.taskId, l.localDay, l.moved)], [(call, day, true)]);
    });

    test('steht der Termin schon auf der neuen Zeit, fehlte nur markWritten: nicht verschoben', () async {
      final day = await db.today();
      final yesterday = dayBefore(day);
      await calendarOn();
      final call = await task('Arzt anrufen', kind: RepeatKind.once, start: yesterday);
      // update auf heute ging noch durch, dann war die App weg
      cal.stored.add(event('alt', 'Arzt anrufen', at(day, 10), at(day, 10, 30)));
      await db.saveLink(call, yesterday, 'g', 'alt', at(yesterday, 10), at(yesterday, 10, 30), 10 * 60);

      await syncTasks(db, cal);
      expect(cal.writes, 0);
      final link = (await db.linksFrom(day)).single;
      expect((link.moved, link.wroteStartMs), (false, at(day, 10).millisecondsSinceEpoch));
    });
  });

  group('Oberfläche', () {
    Future<void> settle(WidgetTester tester) async {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pumpAndSettle();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pumpAndSettle();
      // so lange ist eine neue Frage gegen Doppeltipps gesperrt
      await tester.pump(const Duration(milliseconds: 420));
    }

    // hoch wie ein Handy, sonst liegt in Editor und Einstellungen alles außerhalb des Bildes
    void tall(WidgetTester tester) {
      tester.view.physicalSize = const Size(1080, 3000);
      tester.view.devicePixelRatio = 2.7;
      addTearDown(tester.view.reset);
    }

    Widget app(Widget home) => MaterialApp(
      theme: buildTheme(Brightness.light),
      locale: const Locale('de'),
      supportedLocales: const [Locale('de')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: home,
    );

    Future<void> showToday(WidgetTester tester, {int goal = 1}) async {
      final day = today();
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(onboarded: Value(true)));
        await db.setGoal(goal, day);
        // das Ziel des Tages ist höchstens so groß wie das, was ansteht
        for (final title in ['Lüften', 'Abwasch', 'Post'].take(goal)) {
          await task(title, time: null, sync: false);
        }
      });
      await tester.pumpWidget(
        app(
          Shell(
            db: db,
            notifier: notifier,
            calendars: cal,
            unlocker: FakeUnlocker(),
            replanner: Replanner(db, notifier, cal),
            // vor allen Terminen, sonst hinge der Test an der echten Uhrzeit
            now: () => at(day, 7),
          ),
        ),
      );
      await settle(tester);
    }

    testWidgets('Terminzeile zeigt drei Termine und den Rest, Stichwort legt die Aufgabe an und verschwindet', (
      tester,
    ) async {
      tall(tester);
      final day = today();
      await tester.runAsync(calendarOn);
      cal.stored.addAll([
        event('a', 'Dr. Berg Psychiater', at(day, 15), at(day, 16)),
        event('b', 'Einkaufen', at(day, 16, 30), at(day, 17)),
        event('c', 'Sport', at(day, 18), at(day, 19)),
        event('d', 'Telefonat', at(day, 20), at(day, 20, 30)),
      ]);
      await showToday(tester);

      expect(find.bySemanticsLabel('Termine heute'), findsOneWidget);
      for (final line in ['15:00 Dr. Berg Psychiater', '16:30 Einkaufen', '18:00 Sport']) {
        expect(find.bySemanticsLabel(line), findsOneWidget, reason: line);
      }
      expect(find.text('+1 weiterer'), findsOneWidget);
      await tester.tap(find.text('Als Aufgabe anlegen'));
      await settle(tester);

      final made = (await tester.runAsync(db.liveTasks))!
          .singleWhere((t) => t.title == 'Fragen für Dr. Berg Psychiater aufschreiben');
      expect((made.area, made.repeatKind), (Area.kontakt, RepeatKind.once));
      expect(find.text('Fragen aufschreiben?'), findsNothing);
      expect(find.text('Angelegt: Fragen für Dr. Berg Psychiater aufschreiben'), findsOneWidget);
    });

    testWidgets('mit Bereich Termine: „Vorbereiten“ legt einen Termin an, gelöscht kommt der Vorschlag wieder', (
      tester,
    ) async {
      final day = today();
      await tester.runAsync(() async {
        await calendarOn();
        await db.savePrefs(const SettingsCompanion(apptsOn: Value(true)));
      });
      cal.stored.add(event('a', 'Dr. Berg Psychiater', at(day, 15), at(day, 16)));
      await showToday(tester);
      expect(find.text('Als Aufgabe anlegen'), findsNothing);

      await tester.tap(find.text('Vorbereiten'));
      await settle(tester);
      expect(find.byType(PrepScreen), findsOneWidget);
      final appt = (await tester.runAsync(db.liveAppointments))!.single;
      expect((appt.title, appt.at), ('Dr. Berg Psychiater', at(day, 15)));
      expect((await tester.runAsync(db.liveTasks))!.where((t) => t.title.startsWith('Fragen')), isEmpty);

      await tester.tap(find.byType(BackButton));
      await settle(tester);
      expect(find.text('Fragen aufschreiben?'), findsNothing);

      await tester.runAsync(() => db.deleteAppointment(appt.id));
      await settle(tester);
      expect(find.text('Fragen aufschreiben?'), findsOneWidget);
    });

    testWidgets('Kalender aus: keine Terminzeile', (tester) async {
      final day = today();
      cal.stored.add(event('a', 'Dr. Berg Psychiater', at(day, 15), at(day, 16)));
      await showToday(tester);
      expect(find.bySemanticsLabel(RegExp('^Termine heute')), findsNothing);
      expect(find.text('Fragen aufschreiben?'), findsNothing);
    });

    testWidgets('Voller Tag: Tipp setzt das Ziel nur für heute auf 1', (tester) async {
      final day = today();
      await tester.runAsync(calendarOn);
      cal.stored.addAll([
        event('a', 'Arbeit', at(day, 8), at(day, 12)),
        event('b', 'Einkaufen', at(day, 11), at(day, 13)),
      ]);
      await showToday(tester, goal: 3);

      expect(find.textContaining('Ziel 0/3', findRichText: true), findsOneWidget);
      await tester.tap(find.text('Ziel heute auf 1'));
      await settle(tester);

      expect((await tester.runAsync(() => db.goalOn(day)))!, 1);
      expect((await tester.runAsync(() => db.goalOn(nextDay(day))))!, 3);
      expect(find.textContaining('Ziel 0/1', findRichText: true), findsOneWidget);
      expect(find.text('Voller Tag. Heute reicht eine Sache?'), findsNothing);
    });

    testWidgets('Editor: der Schalter setzt calendarSync, ohne Uhrzeit ist er nicht da', (tester) async {
      tall(tester);
      await tester.runAsync(calendarOn);
      final id = (await tester.runAsync(() => task('Wäsche waschen', sync: false)))!;
      final prefs = (await tester.runAsync(db.prefs))!;
      final saved = (await tester.runAsync(() => db.task(id)))!;
      await tester.pumpWidget(
        app(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => EditorScreen(db: db, prefs: prefs, task: saved),
                ),
              ),
              child: const Text('öffnen'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('öffnen'));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Im Kalender eintragen'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Im Kalender eintragen'));
      await tester.pump();
      await tester.ensureVisible(find.text('Ohne Uhrzeit'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ohne Uhrzeit'));
      await tester.pump();
      expect(find.text('Im Kalender eintragen'), findsNothing);
      await tester.tap(find.text('Uhrzeit wählen'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(find.text('Im Kalender eintragen'), findsOneWidget);

      await tester.tap(find.text('Speichern'));
      await settle(tester);
      expect((await tester.runAsync(() => db.task(id)))!.calendarSync, isTrue);
    });

    testWidgets('Einstellungen: Einschalten fragt nach dem Zugriff, verweigert bleibt ein ruhiger Hinweis', (
      tester,
    ) async {
      tall(tester);
      cal.allowed = false;
      await tester.pumpWidget(app(CalendarScreen(db: db, calendars: cal)));
      await settle(tester);
      expect(cal.asked, 0);

      await tester.scrollUntilVisible(
        find.text('Kalender in Kriegich'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.text('Kalender in Kriegich'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Kalender in Kriegich'));
      await settle(tester);
      expect(cal.asked, 1);
      expect((await tester.runAsync(db.prefs))!.calendarOn, isTrue);
      await tester.scrollUntilVisible(
        find.textContaining('darf deinen Kalender nicht lesen'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('In Android öffnen'), findsWidgets);
      expect(find.text('Termine lesen aus'), findsNothing);
    });

    testWidgets('Einstellungen: Kalender zum Lesen und „lokal: Kriegich“ als Ziel', (tester) async {
      tall(tester);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(calendarOn: Value(true))));
      await tester.pumpWidget(app(CalendarScreen(db: db, calendars: cal)));
      await settle(tester);

      await tester.scrollUntilVisible(find.text('Termine lesen aus'), 200, scrollable: find.byType(Scrollable).first);
      await tester.ensureVisible(find.text('Mika (Google)').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mika (Google)').first);
      await settle(tester);
      expect(readIds((await tester.runAsync(db.prefs))!), ['g']);

      await tester.scrollUntilVisible(find.text('lokal: Kriegich'), 200, scrollable: find.byType(Scrollable).first);
      await tester.tap(find.text('lokal: Kriegich'));
      await settle(tester);
      expect((await tester.runAsync(db.prefs))!.targetCalendarId, 'lokal-1');
      expect(cal.cals.where((c) => c.isSchritt), hasLength(1));
      // der eigene Kalender steht nicht zusätzlich in der Leseliste
      expect(find.text(localName), findsNothing);
    });

    testWidgets('bei 200 % Schrift laufen Terminzeile, Vorschläge und Einstellungen ohne Überlauf', (tester) async {
      tall(tester);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final day = today();
      await tester.runAsync(calendarOn);
      cal.stored.addAll([
        event(
          'a',
          'Dr. Berg Psychiater, Praxis am Marktplatz, zweiter Stock links neben der Apotheke',
          at(day, 9),
          at(day, 12),
        ),
        event('b', 'Therapie', at(day, 12), at(day, 14)),
      ]);
      await showToday(tester, goal: 3);
      expect(find.text('09:00 Fragen aufschreiben?'), findsOneWidget);
      // nicht getippt: die Snackbar liefe mit der breiten Testschrift über
      await tester.runAsync(() async {
        for (final e in cal.stored) {
          await db.dismissHint(day, 'ask:Fragen für ${e.title} aufschreiben');
        }
      });
      await settle(tester);
      expect(find.text('Voller Tag. Heute reicht eine Sache?'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(app(CalendarScreen(db: db, calendars: cal)));
      await settle(tester);
      await tester.scrollUntilVisible(
        find.textContaining('Mit Komma trennen'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      // ein Hinweis im Knoten des Felds ginge auf Android verloren
      expect(tester.getSemantics(find.textContaining('Mit Komma trennen')).flagsCollection.isTextField, isFalse);
      expect(tester.getSemantics(find.byType(TextField)).label, 'Stichwörter für Arzttermine');
      expect(tester.takeException(), isNull);
    });
  });
}
