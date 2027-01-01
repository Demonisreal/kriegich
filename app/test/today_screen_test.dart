import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter/services.dart' show MethodChannel, rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/calendar/calendar.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/car.dart';
import 'package:schritt/data/gifts.dart';
import 'package:schritt/data/health.dart';
import 'package:schritt/data/journeys.dart';
import 'package:schritt/data/money.dart';
import 'package:schritt/data/outings.dart';
import 'package:schritt/data/plan_apply.dart';
import 'package:schritt/data/month.dart';
import 'package:schritt/data/plants.dart';
import 'package:schritt/data/signs.dart';
import 'package:schritt/data/trips.dart';
import 'package:schritt/features/cabinet/cabinet.dart' show cabinetOver;
import 'package:schritt/features/cabinet/cabinet_screen.dart';
import 'package:schritt/features/car/car_screen.dart';
import 'package:schritt/features/car/due.dart' show carPayload;
import 'package:schritt/features/gifts/gift_row.dart';
import 'package:schritt/features/gifts/gifts_screen.dart';
import 'package:schritt/features/health/checkup_row.dart';
import 'package:schritt/features/health/health_screen.dart';
import 'package:schritt/features/help/help_screen.dart';
import 'package:schritt/features/household/rooms.dart' show addChore;
import 'package:schritt/features/journey/journey_screen.dart';
import 'package:schritt/features/month/month_row.dart';
import 'package:schritt/features/outing/outing_ask.dart';
import 'package:schritt/features/outing/outing_page_screen.dart';
import 'package:schritt/features/month/month_screen.dart';
import 'package:schritt/features/plants/plant_row.dart';
import 'package:schritt/features/plants/plants_screen.dart';
import 'package:schritt/features/shell/shell.dart';
import 'package:schritt/features/signs/my_plan_screen.dart' show MyPlanScreen;
import 'package:schritt/features/signs/signs.dart' show myPlan;
import 'package:schritt/features/signs/notice_row.dart';
import 'package:schritt/features/signs/small_view.dart' show SmallDay;
import 'package:schritt/features/money/deadline.dart';
import 'package:schritt/features/money/money_screen.dart';
import 'package:schritt/features/start/locked_out_screen.dart' show CantOpenScreen, slowAfter;
import 'package:schritt/features/tasks/all_tasks_screen.dart';
import 'package:schritt/features/tasks/editor_screen.dart';
import 'package:schritt/features/therapy/questionnaire_screen.dart';
import 'package:schritt/features/therapy/questionnaires.dart';
import 'package:schritt/features/today/agenda.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/features/today/today_screen.dart';
import 'package:schritt/features/today/token_sheet.dart';
import 'package:schritt/features/today/track.dart';
import 'package:schritt/features/trips/trip_pings.dart' show tripPayload;
import 'package:schritt/features/trips/trip_row.dart';
import 'package:schritt/features/trips/trips.dart' show tripRowKey;
import 'package:schritt/features/trips/trips_screen.dart';
import 'package:schritt/features/week_plan/week_plan.dart' show weekAskText;
import 'package:schritt/features/week_plan/week_plan_screen.dart';
import 'package:schritt/features/history/history_screen.dart';
import 'package:schritt/features/history/labels.dart' show apptGone, weekRowText;
import 'package:schritt/features/history/prep_screen.dart';
import 'package:schritt/features/history/review_screen.dart';
import 'package:schritt/features/history/sleep_diary.dart' show nightQuestion;
import 'package:schritt/notify/notifier.dart' show eveningPayload, prepPayload;
import 'package:schritt/notify/planner.dart';
import 'package:schritt/src/rust/api/motivation.dart';
import 'package:schritt/src/rust/api/money.dart' show MoneyFlow, NoticeUnit;
import 'package:schritt/src/rust/api/plants.dart' show PlantAct;
import 'package:schritt/src/rust/api/signs.dart' show SignKind;
import 'package:schritt/src/rust/api/tag.dart';
import 'package:schritt/src/rust/api/tasks.dart';
import 'package:schritt/src/rust/api/therapy.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/watch/watch.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';

void main() {
  late DatedDb db;
  late FakeNotifier notifier;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });

  setUp(() async {
    db = await bareDb();
    notifier = FakeNotifier();
    // der Cache hält die Vorlagen-Future aus dem vorigen Test, deren Zone läuft nicht mehr
    rootBundle.clear();
  });
  tearDown(() => db.close());

  Future<void> settle(WidgetTester tester) async {
    await settled(tester, db);
    // so lange ist eine neue Frage gegen Doppeltipps gesperrt
    await tester.pump(const Duration(milliseconds: 420));
  }

  // ohne die Uhr der Oberfläche vorzustellen, die Sperre nach einem Tipp läuft noch
  Future<void> quickly(WidgetTester tester, bool Function() there) async {
    for (var i = 0; i < 200 && !there(); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump();
    }
    expect(there(), isTrue);
  }

  // unter Last dauern Datenbank, Kalender und Rust länger als ein settle()
  Future<void> until(WidgetTester tester, bool Function() there) async {
    for (var i = 0; i < 100 && !there(); i++) {
      await settle(tester);
    }
  }

  // ohne eigene Uhr 07:00, sonst stünde abends „Wie war dein Tag?“ mit einem zweiten „Nein danke“ da
  DateTime morning() => berlin(todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240), 7);

  Future<List<Bogen>> forms() => loadQuestionnaires(dir: Directory('test/assets/questionnaires'));

  Future<void> show(
    WidgetTester tester, {
    FakeCalendars? calendars,
    DateTime Function()? now,
    String? launch,
    LoadBoegen? boegen,
    Watch? watch,
    // „Später“ meldet sich über dem Navigator, dort sieht _Snacks nichts
    bool counted = true,
  }) async {
    final shell = Shell(
      db: db,
      notifier: notifier,
      calendars: calendars ?? FakeCalendars(),
      unlocker: FakeUnlocker(),
      replanner: Replanner(
        db,
        notifier,
        FakeCalendars(),
        waker: FakeWaker(),
        vision: FakeVision(),
        dir: Directory.systemTemp,
      ),
      now: now ?? morning,
      launchPayload: launch,
      watch: watch,
      boegen: boegen ?? forms,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: counted ? _Snacks(child: shell) : shell,
      ),
    );
    await settle(tester);
  }

  Future<void> openSettings(WidgetTester tester) async {
    await until(tester, () => find.text('Mehr').evaluate().isNotEmpty);
    await tester.tap(find.text('Mehr'));
    await settle(tester);
    await tester.scrollUntilVisible(find.text('Einstellungen'), 200, scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(find.text('Einstellungen'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Einstellungen'));
    await settle(tester);
  }

  testWidgets('erster Start zeigt die Vorlagen-Auswahl', (tester) async {
    await show(tester);
    expect(find.text('Fang klein an.'), findsOneWidget);
    expect(find.text('Ohne Vorlage starten'), findsOneWidget);
  });

  testWidgets('scheitert schon das erste Laden, kommt der Notbildschirm; später bleibt der Tag stehen', (tester) async {
    Future<void> add(String title) => tester.runAsync(
      () => db.saveTask(
        TasksCompanion(
          title: Value(title),
          startDay: const Value('2026-01-01'),
          repeatKind: const Value(RepeatKind.daily),
        ),
        [],
      ),
    );
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(questionnairesOn: Value(true))));
    await add('Müll');
    var broken = true;
    await show(tester, boegen: () async => broken ? throw StateError('Captopril') : const []);
    expect(find.text('Kriegich lässt sich gerade nicht öffnen.'), findsOneWidget);
    expect(find.text('Fehler: StateError'), findsOneWidget);
    expect(find.textContaining('Captopril'), findsNothing);

    broken = false;
    await add('Post');
    await settle(tester);
    expect(find.text('Kriegich lässt sich gerade nicht öffnen.'), findsNothing);
    expect(find.text('Post'), findsWidgets);

    broken = true;
    await add('Bad');
    await settle(tester);
    expect(find.text('Post'), findsWidgets);
    expect(find.text('Bad'), findsNothing);
  });

  testWidgets('hängt das erste Laden, kommt nach 10 Sekunden ein Bildschirm und dann doch der Tag', (tester) async {
    await tester.runAsync(
      () => db.savePrefs(const SettingsCompanion(questionnairesOn: Value(true), onboarded: Value(true))),
    );
    final hangs = Completer<List<Bogen>>();
    await show(tester, boegen: () => hangs.future);
    expect(find.text('Das Öffnen dauert gerade länger.'), findsNothing);
    await tester.pump(slowAfter);
    expect(find.text('Das Öffnen dauert gerade länger.'), findsOneWidget);

    hangs.complete(const []);
    await settle(tester);
    expect(find.text('Das Öffnen dauert gerade länger.'), findsNothing);
    expect(find.byType(CantOpenScreen), findsNothing);
    expect(
      tester
          .widget<Scaffold>(find.descendant(of: find.byType(TodayScreen), matching: find.byType(Scaffold)).first)
          .body,
      isNotNull,
    );
  });

  testWidgets('Vorlage im Onboarding ist ein einziger TalkBack-Stopp', (tester) async {
    final semantics = tester.ensureSemantics();
    await show(tester);
    final stops = find.semantics.byLabel(RegExp('Etwas essen')).evaluate();
    expect(stops, hasLength(1));
    expect(stops.single, isSemantics(hasCheckedState: true, isChecked: false, hasTapAction: true));

    tester.semantics.tap(find.semantics.byLabel(RegExp('Etwas essen')));
    await tester.pump();
    expect(find.semantics.byLabel(RegExp('Etwas essen')).evaluate().single, isSemantics(isChecked: true));
    semantics.dispose();
  });

  testWidgets('Abhaken zeigt Rückgängig, Rückgängig holt die Aufgabe zurück', (tester) async {
    final semantics = tester.ensureSemantics();
    final day = todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);
    await tester.runAsync(() async {
      await db.savePrefs(const SettingsCompanion(onboarded: Value(true)));
      await db.saveTask(
        TasksCompanion(title: const Value('Lüften'), repeatKind: const Value(RepeatKind.daily), startDay: Value(day)),
        [],
      );
    });
    await show(tester);

    expect(find.bySemanticsLabel(RegExp(r'^Als Nächstes:')), findsOneWidget);
    expect(find.textContaining('Ziel 0/1', findRichText: true), findsOneWidget);

    // Zeile und Player tragen denselben Haken, die Zeile kommt zuerst
    await tester.tap(find.bySemanticsLabel('Lüften abhaken').first);
    await tester.pump(const Duration(milliseconds: 300));
    await settle(tester);

    expect(find.text('Für heute geschafft.'), findsOneWidget);
    expect(find.textContaining('Ziel 1/1', findRichText: true), findsOneWidget);
    expect(find.text('Erledigt: Lüften'), findsOneWidget);

    await tester.tap(find.text('Rückgängig'));
    await settle(tester);

    expect(find.bySemanticsLabel(RegExp(r'^Als Nächstes:')), findsOneWidget);
    expect(find.textContaining('Ziel 0/1', findRichText: true), findsOneWidget);
    semantics.dispose();
  });

  // since: so viele Tage vor heute angefangen und jeden davon geschafft
  Future<String> seed(WidgetTester tester, {bool streak = true, int since = 0}) async {
    final day = todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);
    final start = DateTime.parse('${day}T00:00:00Z').subtract(Duration(days: since)).toIso8601String().substring(0, 10);
    await tester.runAsync(() async {
      await db.savePrefs(SettingsCompanion(onboarded: const Value(true), showStreak: Value(streak)));
      await db.setGoal(1, start);
      final id = await db.saveTask(
        TasksCompanion(title: const Value('Lüften'), repeatKind: const Value(RepeatKind.daily), startDay: Value(start)),
        [],
      );
      for (var d = start; d != day; d = nextDay(d)) {
        await db.complete(id, d, 'Europe/Berlin');
      }
    });
    return day;
  }

  testWidgets('Kopf zeigt gesamt, Streak und Tokens', (tester) async {
    await seed(tester, since: 1);
    await show(tester);
    expect(find.text('1 Tag gesamt'), findsOneWidget);
    expect(find.text('·\u00a01\u00a0in\u00a0Folge'), findsOneWidget);
    expect(find.text('0 Tokens'), findsOneWidget);
  });

  testWidgets('Ziel und Tokens lassen sich auch knapp neben der Zeile treffen', (tester) async {
    await seed(tester, since: 1);
    await show(tester);

    final goal = tester.getRect(find.textContaining('Ziel '));
    expect(goal.height, lessThan(24));
    await tester.tapAt(Offset(goal.center.dx, goal.top - 10));
    await settle(tester);
    expect(find.text('Ein Tag zählt als geschafft ab'), findsOneWidget);

    await tester.tapAt(const Offset(10, 10));
    await settle(tester);
    final tokens = tester.getRect(find.text('0 Tokens'));
    await tester.tapAt(Offset(tokens.center.dx, tokens.bottom + 12));
    await settle(tester);
    expect(find.text('Automatisch einsetzen'), findsOneWidget);
  });

  testWidgets('Haken, Ziel und Tokens sind für TalkBack tippbare Knöpfe', (tester) async {
    final semantics = tester.ensureSemantics();
    await seed(tester, since: 1);
    await show(tester);

    final button = isSemantics(isButton: true, hasTapAction: true);
    // Zeile und Player
    final rings = find.bySemanticsLabel('Lüften abhaken');
    expect(rings, findsNWidgets(2));
    expect(tester.getSemantics(rings.at(0)), button);
    expect(tester.getSemantics(rings.at(1)), button);
    expect(tester.getSemantics(find.bySemanticsLabel(RegExp(r'^Tagesziel'))), button);

    final tokens = tester.getSemantics(find.bySemanticsLabel(RegExp(r'^Tokens:')));
    expect(tokens, button);
    tester.semantics.tap(find.semantics.byLabel(RegExp(r'^Tokens:')));
    await settle(tester);
    expect(find.text('Automatisch einsetzen'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('tägliche Aufgabe auf „Pro Woche“ umgestellt ist 1× pro Woche fällig', (tester) async {
    await seed(tester);
    await show(tester);

    // Zeile und Player tragen den Titel, die Zeile kommt zuerst
    await tester.tap(find.text('Lüften').first);
    await settle(tester);
    await tester.ensureVisible(find.text('Pro Woche'));
    await tester.tap(find.text('Pro Woche'));
    await tester.pump();
    expect(find.text('1× pro Woche'), findsOneWidget);
    await tester.tap(find.text('Speichern'));
    await settle(tester);

    final task = (await tester.runAsync(db.liveTasks))!.single;
    expect((task.repeatKind, task.perWeek), (RepeatKind.perWeek, 1));
  });

  testWidgets('Kopf läuft bei 200 % Schrift auf Handybreite nicht über', (tester) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.75;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await seed(tester, since: 40);
    await show(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('5 Tokens'), findsOneWidget);
  });

  testWidgets('Streak fehlt, wenn er aus ist oder bei 0 steht', (tester) async {
    await seed(tester, streak: false, since: 1);
    await show(tester);
    expect(find.text('1 Tag gesamt'), findsOneWidget);

    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(showStreak: Value(true))));
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(db.close);
    db = (await tester.runAsync(bareDb))!;
    await seed(tester);
    await show(tester);
    expect(find.text('0 Tage gesamt'), findsOneWidget);
    expect(find.textContaining('in Folge'), findsNothing);
  });

  testWidgets('Darstellung wird gespeichert', (tester) async {
    await seed(tester);
    await show(tester);
    expect((await tester.runAsync(db.prefs))!.themeMode, Look.system);

    await openSettings(tester);
    await tester.tap(find.text('Aussehen'));
    await settle(tester);
    await tester.tap(find.text('Dunkel'));
    await settle(tester);
    expect((await tester.runAsync(db.prefs))!.themeMode, Look.dark);
  });

  testWidgets('Player geht Teilschritt für Teilschritt weiter', (tester) async {
    final semantics = tester.ensureSemantics();
    final day = todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);
    await tester.runAsync(() async {
      await db.savePrefs(const SettingsCompanion(onboarded: Value(true)));
      await db.saveTask(
        TasksCompanion(
          title: const Value('Wäsche waschen'),
          area: const Value(Area.haushalt),
          repeatKind: const Value(RepeatKind.daily),
          startDay: Value(day),
        ),
        [StepDraft('Sortieren'), StepDraft('Maschine an')],
      );
    });
    await show(tester);

    expect(find.text('Sortieren'), findsOneWidget);
    // die Zeile der nächsten Aufgabe zeigt den Stand der Teilschritte
    expect(find.text('Haushalt · 0 von 2 Schritten'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('Teilschritt Sortieren abhaken'));
    await settle(tester);
    expect(find.text('Maschine an'), findsOneWidget);
    expect(find.text('Sortieren'), findsNothing);
    expect(find.text('Haushalt · 1 von 2 Schritten'), findsOneWidget);

    // so lange ist der Haken nach einem Tipp gesperrt
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 350)));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.bySemanticsLabel('Teilschritt Maschine an abhaken'));
    await settle(tester);
    expect(find.text('Für heute geschafft.'), findsOneWidget);
    expect(find.text('Erledigt: Wäsche waschen'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('TOKENS öffnet das Sheet, ohne Token wird heute Pause', (tester) async {
    final semantics = tester.ensureSemantics();
    await seed(tester);
    await show(tester);

    await tester.tap(find.bySemanticsLabel(RegExp(r'^Tokens: 0')));
    await settle(tester);
    expect(find.text('Tokens'), findsOneWidget);
    expect(find.text('Automatisch einsetzen'), findsOneWidget);

    await tester.tap(find.text('Heute geht nichts'));
    await settle(tester);
    expect(find.textContaining('Dann machst du heute Pause.'), findsOneWidget);

    await tester.tap(find.text('Pause machen'));
    await until(tester, () => find.text('Heute ist Pause.').evaluate().isNotEmpty);
    expect(find.text('Heute ist Pause.'), findsOneWidget);
    // im Sheet steht statt des Knopfs, dass heute nichts mehr klingelt
    expect(find.text('Heute ist Pause. Für heute kommen keine Erinnerungen an Aufgaben mehr.'), findsOneWidget);
    final events = (await tester.runAsync(db.liveTokenEvents))!;
    expect(events.single.kind, TokenKind.pause);
    semantics.dispose();
  });

  // ab start jeden Tag geschafft, nur gestern nicht; die Automatik ist aus
  Future<String> missedYesterday(WidgetTester tester, {required int done}) async {
    final day = todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);
    String back(int n) =>
        DateTime.parse('${day}T00:00:00Z').subtract(Duration(days: n)).toIso8601String().substring(0, 10);
    final start = back(done + 1);
    await tester.runAsync(() async {
      await db.savePrefs(const SettingsCompanion(onboarded: Value(true)));
      await db.setGoal(1, start);
      await db.setAuto(false, start);
      final id = await db.saveTask(
        TasksCompanion(title: const Value('Lüften'), repeatKind: const Value(RepeatKind.daily), startDay: Value(start)),
        [],
      );
      for (var d = start; d != back(1); d = nextDay(d)) {
        await db.complete(id, d, 'Europe/Berlin');
      }
    });
    return back(1);
  }

  testWidgets('Retten kostet das Token, danach ist der Tag weg', (tester) async {
    final semantics = tester.ensureSemantics();
    final missed = await missedYesterday(tester, done: 7);
    await show(tester);
    expect(find.text('1 Token'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel(RegExp(r'^Tokens: 1')));
    await settle(tester);
    expect(find.text(dateLabel(missed)), findsOneWidget);

    await tester.tap(find.text('Retten'));
    await settle(tester);
    expect(find.text(dateLabel(missed)), findsNothing);
    expect(find.text('0 Tokens'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('ohne Token gibt es keinen Knopf Retten', (tester) async {
    final semantics = tester.ensureSemantics();
    final missed = await missedYesterday(tester, done: 3);
    await show(tester);

    await tester.tap(find.bySemanticsLabel(RegExp(r'^Tokens: 0')));
    await settle(tester);
    expect(find.text(dateLabel(missed)), findsOneWidget);
    expect(find.text('bis ${weekdayOf(nextDay(nextDay(missed)))}'), findsOneWidget);
    expect(find.text('Retten'), findsNothing);
    expect(find.text('Mit dem nächsten Token kannst du ihn retten.'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('Heute geht nichts: Token, freie Pause oder ehrlicher Text', (tester) async {
    final day = await seed(tester);
    final prefs = (await tester.runAsync(db.prefs))!;
    Today holding(int tokens, bool pauseFree, {bool quiet = false, bool reminders = true}) => Today(
      day: day,
      prefs: prefs.copyWith(remindersOn: reminders),
      nightDue: false,
      goal: 1,
      open: const [],
      done: const [],
      meds: const [],
      hasTasks: true,
      chore: null,
      roomNames: const {},
      standing: Standing(
        streak: 3,
        total: 9,
        tokens: tokens,
        points: 4,
        pointsPerToken: 10,
        stockMax: 5,
        nextToken: NextToken.points,
        goalToday: 1,
        doneToday: 0,
        today: DayStatus.open,
        rescuable: const [],
        pauseFree: pauseFree,
        pauseFreeTomorrow: pauseFree,
        restToday: false,
        quietToday: quiet,
      ),
      tomorrowOff: false,
      autoOn: true,
      withReminder: true,
      titles: const {},
      dismissed: const {},
      checkDue: false,
      checkDone: false,
      appointmentTitles: const {},
      seenMilestones: const {},
      weekRowDue: false,
      questionnairePicks: const [],
      sessionsDue: const [],
    );

    for (final (today, says, button) in [
      (holding(1, true), 'Das kostet ein Token, dein Streak hält.', 'Ruhetag nehmen'),
      (holding(0, true), 'Dein Streak bleibt stehen, wo er ist.', 'Pause machen'),
      (holding(0, false, quiet: true), 'Für heute kommen keine Erinnerungen an Aufgaben mehr.', 'Verstanden'),
      (holding(0, false, reminders: false), 'GESAMT bleibt: Was du geschafft hast, geht nicht verloren.', 'Verstanden'),
      (holding(0, false, quiet: true, reminders: false), 'GESAMT bleibt', 'Verstanden'),
      (holding(0, false), 'GESAMT bleibt: Was du geschafft hast, geht nicht verloren.', 'Erinnerungen für heute aus'),
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: Scaffold(
            body: TokenSheet(
              today: ValueNotifier(today),
              actions: (day) => tokenActions(db, day),
              askToday: true,
              key: UniqueKey(),
            ),
          ),
        ),
      );
      expect(find.textContaining(says), findsOneWidget);
      expect(find.text(button), findsOneWidget);
      if (!today.prefs.remindersOn) expect(find.textContaining('Erinnerungen'), findsNothing);
    }

    await tester.tap(find.text('Erinnerungen für heute aus'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    final events = (await tester.runAsync(db.liveTokenEvents))!;
    expect(events.where((e) => e.kind == TokenKind.quiet && e.forDay == day), hasLength(1));
  });

  Future<void> twoTasks(WidgetTester tester) async {
    final day = todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);
    await tester.runAsync(() async {
      await db.savePrefs(const SettingsCompanion(onboarded: Value(true)));
      for (final title in ['Lüften', 'Zähne putzen']) {
        await db.saveTask(
          TasksCompanion(title: Value(title), repeatKind: const Value(RepeatKind.daily), startDay: Value(day)),
          [],
        );
      }
    });
  }

  testWidgets('mit TalkBack bleibt Rückgängig stehen, ohne verschwindet es nach 4 s', (tester) async {
    await twoTasks(tester);
    await show(tester);

    Future<void> checkAndWait(String title) async {
      await tester.tap(find.bySemanticsLabel('$title abhaken').first);
      await settle(tester);
      expect(find.text('Erledigt: $title'), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      // die Sperre gegen Doppeltipps misst echte Zeit
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 360)));
    }

    final semantics = tester.ensureSemantics();
    await checkAndWait('Lüften');
    expect(find.text('Erledigt: Lüften'), findsNothing);

    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      accessibleNavigation: true,
    );
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pump();
    await checkAndWait('Zähne putzen');
    expect(find.text('Erledigt: Zähne putzen'), findsOneWidget);
    expect(find.text('Rückgängig'), findsOneWidget);
    // ohne Rückgängig zu tippen, muss sie sich auch so schließen lassen
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(find.text('Erledigt: Zähne putzen'), findsNothing);
    semantics.dispose();
  });

  testWidgets('abgehakte Zeile rutscht ans Ende und behält ihr Element', (tester) async {
    final semantics = tester.ensureSemantics();
    await twoTasks(tester);
    await show(tester);

    final ring = find.descendant(of: find.byType(TrackRow).first, matching: find.byType(AnimatedContainer));
    final before = tester.state(ring);
    final element = tester.element(find.widgetWithText(TrackRow, 'Lüften'));
    expect(
      tester.getTopLeft(find.text('Lüften').first).dy,
      lessThan(tester.getTopLeft(find.text('Zähne putzen').first).dy),
    );

    await tester.tap(find.bySemanticsLabel('Lüften abhaken').first);
    await settle(tester);

    expect(tester.element(find.widgetWithText(TrackRow, 'Lüften')), same(element));
    final moved = find.descendant(
      of: find.widgetWithText(TrackRow, 'Lüften'),
      matching: find.byType(AnimatedContainer),
    );
    expect(tester.state(moved), same(before));
    expect(
      tester.getTopLeft(find.widgetWithText(TrackRow, 'Lüften')).dy,
      greaterThan(tester.getTopLeft(find.widgetWithText(TrackRow, 'Zähne putzen')).dy),
    );
    semantics.dispose();
  });

  testWidgets('Zurück aus dem Editor fragt nur nach, wenn etwas geändert ist', (tester) async {
    await twoTasks(tester);
    await show(tester);

    await tester.tap(find.text('Aufgabe'));
    await settle(tester);
    await tester.pageBack();
    await settle(tester);
    expect(find.text('Änderungen verwerfen?'), findsNothing);
    expect(find.text('Neue Aufgabe'), findsNothing);

    await tester.tap(find.text('Aufgabe'));
    await settle(tester);
    await tester.enterText(find.byType(TextField).first, 'Blumen gießen');
    await tester.pump();
    await tester.pageBack();
    await settle(tester);
    expect(find.text('Änderungen verwerfen?'), findsOneWidget);

    await tester.tap(find.text('Weiter bearbeiten'));
    await settle(tester);
    expect(find.text('Neue Aufgabe'), findsOneWidget);
    expect(find.text('Blumen gießen'), findsOneWidget);

    await tester.pageBack();
    await settle(tester);
    await tester.tap(find.text('Verwerfen'));
    await settle(tester);
    expect(find.text('Neue Aufgabe'), findsNothing);
    expect((await tester.runAsync(db.liveTasks))!, hasLength(2));
  });

  testWidgets('Speichern ohne Namen sagt, was fehlt, statt grau zu bleiben', (tester) async {
    await twoTasks(tester);
    await show(tester);
    await tester.tap(find.text('Aufgabe'));
    await settle(tester);

    final save = find.widgetWithText(FilledButton, 'Speichern');
    expect(tester.widget<FilledButton>(save).onPressed, isNotNull);
    await tester.tap(save);
    await tester.pump();
    expect(find.text('Gib der Aufgabe noch einen Namen.'), findsOneWidget);
    expect(find.text('Neue Aufgabe'), findsOneWidget);

    await tester.enterText(find.byType(TextField).first, 'Blumen gießen');
    await tester.pump();
    expect(find.text('Gib der Aufgabe noch einen Namen.'), findsNothing);
    await tester.tap(save);
    await settle(tester);
    expect(find.text('Änderungen verwerfen?'), findsNothing);
    expect(find.text('Neue Aufgabe'), findsNothing);
    expect((await tester.runAsync(db.liveTasks))!.map((t) => t.title), contains('Blumen gießen'));
  });

  testWidgets('Editor-Felder tragen ein Label, Teilschritte mit Position', (tester) async {
    // hoch genug, dass die Liste auch die Teilschritte schon baut
    tester.view.physicalSize = const Size(800 * 3, 1600 * 3);
    addTearDown(tester.view.reset);
    final semantics = tester.ensureSemantics();
    final day = todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);
    await tester.runAsync(() async {
      await db.savePrefs(const SettingsCompanion(onboarded: Value(true)));
      await db.saveTask(
        TasksCompanion(title: const Value('Wäsche'), repeatKind: const Value(RepeatKind.daily), startDay: Value(day)),
        [StepDraft('Sortieren'), StepDraft('Maschine an')],
      );
    });
    await show(tester);
    await tester.tap(find.text('Wäsche').first);
    await settle(tester);

    for (final label in ['Titel', 'Teilschritt 2 von 2', 'Neuer Teilschritt']) {
      final node = find.semantics.byLabel(RegExp('^$label')).evaluate().single;
      expect(node, isSemantics(isTextField: true), reason: label);
    }
    semantics.dispose();
  });

  testWidgets('der TalkBack-Rahmen von Ziel und Tokens ist 48 hoch', (tester) async {
    final semantics = tester.ensureSemantics();
    await seed(tester, since: 1);
    await show(tester);
    for (final label in [RegExp(r'^Tagesziel'), RegExp(r'^Tokens:')]) {
      expect(tester.getSemantics(find.bySemanticsLabel(label)).rect.height, greaterThanOrEqualTo(48));
    }
    semantics.dispose();
  });

  testWidgets('alle 7 Tage: die Zeile sagt, wann zuletzt, „Alle“ sagt, wann wieder', (tester) async {
    final day = todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);
    String ago(int n) =>
        DateTime.parse('${day}T00:00:00Z').subtract(Duration(days: n)).toIso8601String().substring(0, 10);
    await tester.runAsync(() async {
      await db.savePrefs(const SettingsCompanion(onboarded: Value(true)));
      for (final (title, last) in [('Bad putzen', 7), ('Fenster', 8), ('Staubsaugen', 2)]) {
        final id = await db.saveTask(
          TasksCompanion(
            title: Value(title),
            area: const Value(Area.haushalt),
            repeatKind: const Value(RepeatKind.everyNDays),
            everyN: const Value(7),
            startDay: Value(ago(20)),
          ),
          [],
        );
        await db.complete(id, ago(last), 'Europe/Berlin');
      }
    });
    await show(tester);

    expect(find.widgetWithText(TrackRow, 'Haushalt · alle 7 Tage · zuletzt vor 7 Tagen'), findsOneWidget);
    // eine längere Zahl verriete nach einer Pause deren Länge
    expect(find.widgetWithText(TrackRow, 'Haushalt · alle 7 Tage'), findsOneWidget);
    expect(find.text('Staubsaugen'), findsNothing);

    await tester.tap(find.text('Aufgaben'));
    await settle(tester);
    Finder row(String meta) =>
        find.descendant(of: find.byType(AllTasksScreen), matching: find.widgetWithText(TrackRow, meta));
    expect(row('Haushalt · alle 7 Tage · zuletzt vor 7 Tagen'), findsOneWidget);
    expect(row('Haushalt · alle 7 Tage'), findsOneWidget);
    expect(row('Haushalt · alle 7 Tage · in 5 Tagen'), findsOneWidget);
  });

  testWidgets('Editor: alle … Tage mit Stepper ab 2, auch bei 200 % Schrift', (tester) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.75;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final semantics = tester.ensureSemantics();
    await twoTasks(tester);
    await show(tester);

    await tester.tap(find.text('Aufgabe'));
    await settle(tester);
    await tester.enterText(find.byType(TextField).first, 'Bad putzen');
    // bei 200 % liegt die Wahl unterhalb, die ListView baut sie erst beim Scrollen
    await tester.scrollUntilVisible(
      find.text('Alle … Tage'),
      200,
      scrollable: find.descendant(of: find.byType(EditorScreen), matching: find.byType(Scrollable)).first,
    );
    await tester.ensureVisible(find.text('Alle … Tage'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Alle … Tage'));
    await tester.pump();
    expect(find.text('alle 7 Tage'), findsOneWidget);
    expect(tester.getSize(find.byTooltip('Ein Tag mehr')), const Size(48, 48));

    await tester.tap(find.byTooltip('Ein Tag mehr'));
    await tester.pump();
    final stepper = find.semantics.byLabel('Wie oft');
    expect(
      stepper.evaluate().single,
      isSemantics(
        value: 'alle 8 Tage',
        increasedValue: 'alle 9 Tage',
        decreasedValue: 'alle 7 Tage',
        hasIncreaseAction: true,
        hasDecreaseAction: true,
      ),
    );
    tester.semantics.decrease(stepper);
    await tester.pump();
    expect(find.text('alle 7 Tage'), findsOneWidget);

    for (var i = 0; i < 5; i++) {
      await tester.tap(find.byTooltip('Ein Tag weniger'));
      await tester.pump();
    }
    expect(find.text('alle 2 Tage'), findsOneWidget);
    expect(stepper.evaluate().single, isSemantics(hasIncreaseAction: true, hasDecreaseAction: false));
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Speichern'));
    await settle(tester);
    final task = (await tester.runAsync(db.liveTasks))!.firstWhere((t) => t.title == 'Bad putzen');
    expect((task.repeatKind, task.everyN), (RepeatKind.everyNDays, 2));
    semantics.dispose();
  });

  group('Termine und Vorschläge', () {
    late FakeCalendars cal;
    late String day;
    late DateTime clock;

    DateTime at(int hour, [int min = 0]) {
      final d = DateTime.parse(day);
      return DateTime(d.year, d.month, d.day, hour, min);
    }

    // der Kalender wird erst nach dem ersten Laden gelesen, Rust rechnet dabei im Thread-Pool
    Future<void> open(WidgetTester tester) async {
      await show(tester, calendars: cal, now: () => clock);
      await settle(tester);
    }

    // goal 3 mit drei Aufgaben: erst dann steht bei vollem Kalender „Voller Tag“
    Future<void> showDay(WidgetTester tester, List<(String, int, int)> events, {int goal = 1}) async {
      day = todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);
      cal = FakeCalendars()
        ..cals.add(
          const Cal(id: 'g', name: 'Mika (Google)', account: 'mika@example.com', writable: true, local: false),
        );
      for (final (i, (title, from, to)) in events.indexed) {
        cal.stored.add(CalEvent(id: '$i', calendarId: 'g', title: title, start: at(from), end: at(to)));
      }
      await tester.runAsync(() async {
        await db.savePrefs(
          const SettingsCompanion(onboarded: Value(true), calendarOn: Value(true), readCalendarIds: Value('["g"]')),
        );
        await db.setGoal(goal, day);
        for (final title in ['Lüften', 'Abwasch', 'Post'].take(goal)) {
          await db.saveTask(
            TasksCompanion(title: Value(title), repeatKind: const Value(RepeatKind.daily), startDay: Value(day)),
            [],
          );
        }
      });
      await open(tester);
    }

    // jede Zeile ein eigener Stopp, in dieser Reihenfolge
    Finder agenda([String? lines]) => find.byWidgetPredicate(
      (w) =>
          w is Agenda &&
          (lines == null || Agenda.shown(w.items).map((i) => '${i.when} ${i.title}').join(', ') == lines),
    );

    testWidgets('vergangene Termine fehlen, sind alle vorbei, fehlt die Zeile', (tester) async {
      final semantics = tester.ensureSemantics();
      day = todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);
      clock = at(14);
      await showDay(tester, [('Arbeit', 8, 12), ('Einkaufen', 13, 14), ('Sport', 18, 19)]);
      expect(agenda('18:00 Sport'), findsOneWidget);

      clock = at(19, 30);
      await tester.pumpWidget(const SizedBox());
      await open(tester);
      expect(agenda(), findsNothing);
      semantics.dispose();
    });

    testWidgets('ohne Neustart: Fragen ab Terminbeginn weg, Termine nach ihrem Ende weg', (tester) async {
      final semantics = tester.ensureSemantics();
      day = todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);
      clock = at(9);
      await showDay(tester, [('Dr. Berg Psychiater', 10, 11), ('Sport', 12, 13)]);
      expect(agenda('10:00 Dr. Berg Psychiater, 12:00 Sport'), findsOneWidget);
      expect(find.text('Fragen aufschreiben?'), findsOneWidget);

      clock = at(10);
      await tester.pump(const Duration(hours: 1));
      expect(find.text('Fragen aufschreiben?'), findsNothing);
      expect(agenda('10:00 Dr. Berg Psychiater, 12:00 Sport'), findsOneWidget);

      clock = at(11);
      await tester.pump(const Duration(hours: 1));
      expect(agenda('12:00 Sport'), findsOneWidget);

      clock = at(13);
      await tester.pump(const Duration(hours: 2));
      expect(agenda(), findsNothing);
      semantics.dispose();
    });

    testWidgets('nach der Rückkehr aus dem Hintergrund stimmt die Terminzeile wieder', (tester) async {
      final semantics = tester.ensureSemantics();
      day = todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);
      clock = at(9);
      await showDay(tester, [('Dr. Berg Psychiater', 10, 11), ('Sport', 12, 13)]);

      for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      // im Hintergrund zeichnet Flutter nicht, die Zeile kommt erst mit der Rückkehr dran
      clock = at(11, 30);
      await tester.pump(const Duration(hours: 3));

      for (final state in [AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      final ask = find.text('Fragen aufschreiben?');
      await until(tester, () => ask.evaluate().isEmpty);
      expect(ask, findsNothing);
      expect(agenda('12:00 Sport'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('„Nein danke“ hält über einen Neustart und gilt nur für den App-Tag', (tester) async {
      day = todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);
      clock = at(7);
      final full = find.text('Voller Tag. Heute reicht eine Sache?');
      final ask = find.text('Fragen aufschreiben?');
      await showDay(tester, [('Arbeit', 8, 12), ('Zahnarzt', 11, 13)], goal: 3);
      await until(tester, () => ask.evaluate().isNotEmpty);
      expect(full, findsNothing);

      await tester.tap(find.text('Nein danke'));
      await until(tester, () => full.evaluate().isNotEmpty);
      expect(ask, findsNothing);
      // so lange sperrt „Heute“ nach dem Umräumen
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Nein danke'));
      await until(tester, () => full.evaluate().isEmpty);
      expect(full, findsNothing);
      expect(ask, findsNothing);
      expect((await tester.runAsync(() => db.dismissedHints(day)))!, {
        'fullDay',
        'ask:Fragen für Zahnarzt aufschreiben',
      });
      // nichts davon hat gehandelt
      expect((await tester.runAsync(() => db.goalOn(day)))!, 3);
      expect((await tester.runAsync(db.liveTasks))!, hasLength(3));

      await tester.pumpWidget(const SizedBox());
      await open(tester);
      // erst mit den Terminen könnten die Vorschläge wiederkommen
      await until(tester, () => find.textContaining('Zahnarzt').evaluate().isNotEmpty);
      await settle(tester);
      expect(find.textContaining('Zahnarzt'), findsWidgets);
      expect(full, findsNothing);
      expect(ask, findsNothing);

      // so sieht der nächste App-Tag aus: die Absagen gehören zu gestern
      final yesterday = DateTime.parse('${day}T00:00:00Z').subtract(const Duration(days: 1));
      await tester.runAsync(
        () => db.customStatement('UPDATE hints_dismissed SET day = ?', [yesterday.toIso8601String().substring(0, 10)]),
      );
      await tester.pumpWidget(const SizedBox());
      await open(tester);
      await until(tester, () => ask.evaluate().isNotEmpty);
      await tester.tap(find.text('Nein danke'));
      await until(tester, () => full.evaluate().isNotEmpty);
    });

    testWidgets('ohne Antwort hat jede Frage ihre Zeit: Termin, voller Tag, Abend', (tester) async {
      day = todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);
      clock = at(8);
      await tester.runAsync(
        () =>
            db.savePrefs(const SettingsCompanion(moodOn: Value(true), sleepOn: Value(true), sleepDiaryOn: Value(true))),
      );
      await showDay(tester, [('Arbeit', 8, 12), ('Zahnarzt', 11, 13)], goal: 3);
      final ask = find.text('Fragen aufschreiben?');
      final night = find.text('Wie war die Nacht?');
      final full = find.text('Voller Tag. Heute reicht eine Sache?');
      final evening = find.text('Wie war dein Tag?');
      for (final (hour, wanted) in [
        (8, [ask]),
        // die Nacht fragt bis zwölf Uhr in Berlin, die Termine gelten in der Zone des Geräts
        (11, [night, full]),
        (13, [full]),
        (19, [evening]),
      ]) {
        clock = at(hour);
        await tester.pumpWidget(const SizedBox());
        await open(tester);
        await until(tester, () => wanted.any((f) => f.evaluate().isNotEmpty));
        expect(wanted.where((f) => f.evaluate().isNotEmpty), hasLength(1), reason: '$hour Uhr');
        expect(find.text('Nein danke'), findsOneWidget, reason: '$hour Uhr');
      }
    });

    testWidgets('ein Termin am Nachmittag lässt morgens der Nacht den Vortritt', (tester) async {
      day = todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);
      clock = at(8);
      await tester.runAsync(
        () => db.savePrefs(const SettingsCompanion(sleepOn: Value(true), sleepDiaryOn: Value(true))),
      );
      await showDay(tester, [('Zahnarzt', 17, 18)]);
      for (final (hour, wanted) in [(8, 'Wie war die Nacht?'), (13, 'Fragen aufschreiben?')]) {
        clock = at(hour);
        await tester.pumpWidget(const SizedBox());
        await open(tester);
        await until(tester, () => find.text(wanted).evaluate().isNotEmpty);
        expect(find.text('Nein danke'), findsOneWidget, reason: '$hour Uhr');
      }
    });

    testWidgets('„Nein danke“ lässt sich rückgängig machen', (tester) async {
      day = todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);
      clock = at(7);
      await showDay(tester, [('Arbeit', 8, 12), ('Zahnarzt', 11, 13)], goal: 3);
      final ask = find.text('Fragen aufschreiben?');
      await until(tester, () => ask.evaluate().isNotEmpty);
      await tester.tap(find.text('Nein danke'));
      await until(tester, () => ask.evaluate().isEmpty);
      expect(ask, findsNothing);
      expect(find.text('Für heute ausgeblendet.'), findsOneWidget);

      await tester.tap(find.text('Rückgängig'));
      await until(tester, () => ask.evaluate().isNotEmpty);
      expect(ask, findsOneWidget);
      expect((await tester.runAsync(() => db.dismissedHints(day)))!, isEmpty);
    });

    test('ein neues „Nein danke“ räumt die früherer Tage weg', () async {
      await db.dismissHint('2026-12-06', 'ask:Fragen für Zahnarzt aufschreiben');
      await db.dismissHint('2026-12-07', 'fullDay');
      await db.dismissHint('2026-12-08', 'fullDay');
      await db.dismissHint('2026-12-08', 'ask:Fragen für Therapie aufschreiben');
      expect(
        [for (final h in await db.select(db.hintsDismissed).get()) (h.day, h.what)],
        [('2026-12-08', 'fullDay'), ('2026-12-08', 'ask:Fragen für Therapie aufschreiben')],
      );
    });

    testWidgets('„Vorbereiten“ legt den Termin mit der Art aus dem Titel an', (tester) async {
      day = todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);
      clock = at(7);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(apptsOn: Value(true))));
      await showDay(tester, [('Therapie Frau Kranz', 9, 10)]);
      await tester.tap(find.text('Vorbereiten'));
      await settle(tester);
      expect(find.byType(PrepScreen), findsOneWidget);
      expect((await tester.runAsync(db.liveAppointments))!.single.kind, ApptKind.therapy);
    });

    testWidgets('zwei schnelle Tipps legen eine Aufgabe an und zeigen eine Snackbar', (tester) async {
      day = todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);
      clock = at(7);
      await showDay(tester, [('Arbeit', 8, 12), ('Zahnarzt', 11, 13)], goal: 3);

      await tester.tap(find.text('Als Aufgabe anlegen'));
      await tester.tap(find.text('Als Aufgabe anlegen'));
      await until(tester, () => find.text('Ziel heute auf 1').evaluate().isNotEmpty);
      expect(
        (await tester.runAsync(db.liveTasks))!.where((t) => t.title == 'Fragen für Zahnarzt aufschreiben'),
        hasLength(1),
      );

      await tester.tap(find.text('Ziel heute auf 1'));
      await tester.tap(find.text('Ziel heute auf 1'));
      await settle(tester);
      expect(tester.state<_SnacksState>(find.byType(_Snacks)).shown, [
        'Angelegt: Fragen für Zahnarzt aufschreiben',
        'Für heute reicht eine Sache.',
      ]);
    });

    testWidgets('Fragen zu einem Termin hinter den drei sichtbaren nennen die Uhrzeit, TalkBack den Satz', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      day = todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);
      clock = at(7);
      await showDay(tester, [('Arbeit', 8, 9), ('Einkaufen', 9, 10), ('Sport', 10, 11), ('Zahnarzt', 15, 16)]);
      expect(agenda('08:00 Arbeit, 09:00 Einkaufen, 10:00 Sport'), findsOneWidget);
      expect(find.bySemanticsLabel('1 weiterer Termin, alle ansehen'), findsOneWidget);
      expect(find.text('15:00 Fragen aufschreiben?'), findsOneWidget);
      expect(find.bySemanticsLabel('Als Aufgabe anlegen, 15:00 Fragen aufschreiben?'), findsOneWidget);
      expect(find.bySemanticsLabel('Nein danke, 15:00 Fragen aufschreiben?'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('Vorschläge bei 200 % Schrift: kein Überlauf, Knöpfe 48 hoch', (tester) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 2.75;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      day = todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);
      clock = at(7);
      await showDay(tester, [
        ('Dr. Berg Psychiater, Praxis am Marktplatz, zweiter Stock links neben der Apotheke', 9, 12),
        ('Therapie', 12, 14),
      ], goal: 3);
      expect(tester.takeException(), isNull);
      void high(String action) {
        for (final label in [action, 'Nein danke']) {
          expect(tester.getSize(find.widgetWithText(TextButton, label)).height, greaterThanOrEqualTo(48));
        }
      }

      // eine nach der anderen, der frühere Termin zuerst
      await until(tester, () => find.text('09:00 Fragen aufschreiben?').evaluate().isNotEmpty);
      expect(find.textContaining('12:00 Fragen'), findsNothing);
      high('Als Aufgabe anlegen');
      // nicht getippt: die Snackbar liefe mit der breiten Testschrift über
      await tester.runAsync(() async {
        for (final e in cal.stored) {
          await db.dismissHint(day, 'ask:Fragen für ${e.title} aufschreiben');
        }
      });
      await until(tester, () => find.text('Voller Tag. Heute reicht eine Sache?').evaluate().isNotEmpty);
      high('Ziel heute auf 1');
      expect(tester.takeException(), isNull);
    });
  });

  group('Wie war dein Tag?', () {
    late String day;

    DateTime at(int hour, [int min = 0]) => berlin(day, hour, min);

    Future<void> evening(WidgetTester tester, int hour, [int min = 0]) async {
      day = await seed(tester, since: 1);
      await show(tester, now: () => at(hour, min));
    }

    final row = find.text('Wie war dein Tag?');
    // Titel des Sheets
    final sheet = find.text('Alles ist freiwillig.');

    testWidgets('erst ab 18:00, und nie als Sheet von selbst', (tester) async {
      await evening(tester, 17, 59);
      expect(row, findsNothing);

      await tester.pumpWidget(const SizedBox());
      await show(tester, now: () => at(18, 5));
      expect(row, findsOneWidget);
      expect(find.text('Eintragen'), findsOneWidget);
      expect(sheet, findsNothing);
    });

    testWidgets('„Hilfe“ steht mit und ohne Vorschlag an derselben Stelle', (tester) async {
      await evening(tester, 17);
      final help = find.widgetWithText(OutlinedButton, 'Hilfe');
      final before = tester.getRect(help);
      expect(row, findsNothing);

      await tester.pumpWidget(const SizedBox());
      await show(tester, now: () => at(19));
      expect(tester.getRect(help), before);
      expect(tester.getTopLeft(row).dy, greaterThan(before.bottom));
    });

    testWidgets('ein Tipp auf „schwer“ und „Fertig“: Zeile weg, auch beim nächsten Öffnen', (tester) async {
      await evening(tester, 21, 30);
      await tester.tap(find.text('Eintragen'));
      await settle(tester);
      expect(sheet, findsOneWidget);

      await tester.tap(find.text('schwer'));
      await tester.pump();
      await tester.tap(find.text('Fertig'));
      await settle(tester);
      expect(find.text('Eingetragen.'), findsOneWidget);
      await until(tester, () => row.evaluate().isEmpty);
      expect(row, findsNothing);

      final (mood, slept) = (await tester.runAsync(() => db.dayLog(day)))!;
      expect((mood!.mood, mood.drive, mood.word), (2, null, null));
      expect(slept, isNull);

      await tester.pumpWidget(const SizedBox());
      await show(tester, now: () => at(21, 31));
      expect(row, findsNothing);
    });

    testWidgets('Rückgängig nach dem Eintrag holt die Zeile zurück', (tester) async {
      await evening(tester, 21);
      await tester.tap(find.text('Eintragen'));
      await settle(tester);
      await tester.tap(find.text('gut').first);
      await tester.tap(find.text('Fertig'));
      await settle(tester);
      expect(row, findsNothing);

      await tester.tap(find.text('Rückgängig'));
      await settle(tester);
      expect(row, findsOneWidget);
      expect((await tester.runAsync(() => db.checkDone(day)))!, isFalse);
    });

    testWidgets('steht nach dem Token-Sheet da, über die Pille und über den Abendhinweis', (tester) async {
      await evening(tester, 20);
      await tester.tap(find.text('0 Tokens'));
      await settle(tester);
      expect(find.text('Automatisch einsetzen'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await settle(tester);
      expect(row, findsOneWidget);

      notifier.tapped.add(eveningPayload);
      await settle(tester);
      expect(find.text('Heute geht nichts'), findsWidgets);
      expect(sheet, findsNothing);
      await tester.tapAt(const Offset(10, 10));
      await settle(tester);
      expect(row, findsOneWidget);
      expect(sheet, findsNothing);
    });

    testWidgets('„Nein danke“ blendet sie für den Tag aus', (tester) async {
      await evening(tester, 21);
      await tester.tap(find.text('Nein danke'));
      await until(tester, () => row.evaluate().isEmpty);
      expect((await tester.runAsync(() => db.dismissedHints(day)))!, {'check-row'});
    });

    testWidgets('fehlt mit Stimmung und Schlaf aus, mit einem von beiden steht sie da', (tester) async {
      day = await seed(tester, since: 1);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(moodOn: Value(false))));
      await show(tester, now: () => at(21));
      expect(row, findsOneWidget);

      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(sleepOn: Value(false))));
      await tester.pumpWidget(const SizedBox());
      await show(tester, now: () => at(21));
      expect(row, findsNothing);
    });

    testWidgets('„Verlauf“ öffnet den Verlauf, ein Eintrag dort gilt nach der Rückkehr', (tester) async {
      await evening(tester, 21);
      await tester.tap(find.text('Mehr'));
      await settle(tester);
      await tester.scrollUntilVisible(find.text('Verlauf'), 200, scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Verlauf'));
      await settle(tester);
      expect(find.byType(HistoryScreen), findsOneWidget);

      await tester.tap(find.text('Heute eintragen'));
      await settle(tester);
      await tester.tap(find.text('geht so'));
      await tester.tap(find.text('Fertig'));
      await settle(tester);
      expect(find.text('Heute ändern'), findsOneWidget);

      await tester.pageBack();
      await settle(tester);
      await tester.tap(find.text('Heute'));
      await settle(tester);
      await settle(tester);
      expect(row, findsNothing);
    });
  });

  group('Ein Fragebogen ist dran.', () {
    final row = find.text('Ein Fragebogen ist dran.');

    Future<String> picked(WidgetTester tester) async {
      final day = await seed(tester, since: 1);
      await tester.runAsync(
        () => db.savePrefs(
          const SettingsCompanion(questionnairesOn: Value(true), questionnaires: Value('["who5","phq9","gad7"]')),
        ),
      );
      return day;
    }

    // die Bögen lädt loadToday mit, das dauert je nach Rechner unterschiedlich lang
    Future<void> open(WidgetTester tester, {DateTime Function()? now, LoadBoegen? boegen}) async {
      await tester.pumpWidget(const SizedBox());
      await show(tester, now: now, boegen: boegen);
      for (var i = 0; i < 50 && find.text('Heute').evaluate().isEmpty; i++) {
        await settle(tester);
      }
    }

    Future<void> gone(WidgetTester tester, Finder finder) async {
      for (var i = 0; i < 50 && finder.evaluate().isNotEmpty; i++) {
        await settle(tester);
      }
      expect(finder, findsNothing);
    }

    Future<void> back(WidgetTester tester, Finder finder) async {
      for (var i = 0; i < 50 && finder.evaluate().isEmpty; i++) {
        await settle(tester);
      }
      expect(finder, findsOneWidget);
    }

    Future<void> fill(String id, String day) => db
        .into(db.questionnaireAnswers)
        .insert(
          QuestionnaireAnswersCompanion.insert(
            id: newId(),
            bogenId: id,
            version: 1,
            day: day,
            at: DateTime.now(),
            answers: '{}',
            complete: true,
            updatedAt: DateTime.now(),
          ),
        );

    testWidgets('Tag 1 WHO-5, Tag 2 PHQ-9, Tag 3 GAD-7, danach erst wieder nach 14 Tagen', (tester) async {
      final day = await picked(tester);
      Future<void> opens(Map<String, int> before, String? title) async {
        await tester.runAsync(() async {
          await db.delete(db.questionnaireAnswers).go();
          for (final MapEntry(key: id, value: back) in before.entries) {
            await fill(id, daysBefore(day, back));
          }
        });
        await open(tester);
        expect(row, title == null ? findsNothing : findsOneWidget);
        if (title == null) return;
        await tester.tap(find.text('Ausfüllen'));
        await back(tester, find.descendant(of: find.byType(QuestionnaireScreen), matching: find.text(title)));
        await tester.tap(find.byType(CloseButton));
        await settle(tester);
      }

      await opens({}, 'Wohlbefinden');
      await opens({'who5': 0}, null);
      await opens({'who5': 1}, 'Depression');
      await opens({'who5': 2, 'phq9': 1}, 'Angst');
      await opens({'who5': 13, 'phq9': 12, 'gad7': 11}, null);
      await opens({'who5': 14, 'phq9': 13, 'gad7': 12}, 'Wohlbefinden');
    });

    testWidgets('„Nein danke“ gilt für den Tag, Rückgängig holt die Zeile zurück', (tester) async {
      await picked(tester);
      await open(tester);
      await tester.tap(find.text('Nein danke'));
      await gone(tester, row);
      await tester.tap(find.text('Rückgängig'));
      await back(tester, row);
    });

    testWidgets('wartet, solange „Wie war dein Tag?“ dasteht', (tester) async {
      final day = await picked(tester);
      await open(tester, now: () => berlin(day, 19));
      expect(find.text('Wie war dein Tag?'), findsOneWidget);
      expect(row, findsNothing);
      await tester.tap(find.text('Nein danke').first);
      await gone(tester, find.text('Wie war dein Tag?'));
      // sonntags steht um 19 Uhr auch der Wochenrückblick da
      if (find.text(weekRowText).evaluate().isNotEmpty) {
        expect(row, findsNothing);
        await tester.tap(find.text('Nein danke'));
        await gone(tester, find.text(weekRowText));
      }
      await back(tester, row);
    });

    testWidgets('lässt sich der Bogen einmal nicht laden, geht der nächste Tipp wieder', (tester) async {
      await picked(tester);
      var broken = false;
      await open(tester, boegen: () => broken ? Future.value(const []) : forms());
      broken = true;
      await tester.tap(find.text('Ausfüllen'));
      await back(tester, find.text(notSaved));
      broken = false;
      await tester.tap(find.text('Ausfüllen'));
      await back(tester, find.byType(QuestionnaireScreen));
    });

    testWidgets('fehlt mit Fragebögen aus', (tester) async {
      await picked(tester);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(questionnairesOn: Value(false))));
      await open(tester);
      expect(row, findsNothing);
    });
  });

  group('Termin-Erinnerung', () {
    Future<String> appt(WidgetTester tester) async {
      await seed(tester);
      return (await tester.runAsync(
        () => db.saveAppointment(
          kind: ApptKind.psychiatry,
          title: 'Dr. Berg',
          at: DateTime.now().add(const Duration(days: 1)),
        ),
      ))!;
    }

    testWidgets('Kaltstart über die Erinnerung öffnet die Vorbereitung', (tester) async {
      final id = await appt(tester);
      await show(tester, launch: '$prepPayload$id');
      expect(find.byType(PrepScreen), findsOneWidget);
      expect(find.text('Dr. Berg'), findsOneWidget);
    });

    testWidgets('Tipp bei laufender App öffnet die Vorbereitung', (tester) async {
      final id = await appt(tester);
      await show(tester);
      expect(find.byType(PrepScreen), findsNothing);
      notifier.tapped.add('$prepPayload$id@1797000000000');
      await settle(tester);
      expect(find.byType(PrepScreen), findsOneWidget);
    });

    testWidgets('gelöschter Termin: keine Vorbereitung, dafür ein ruhiger Satz', (tester) async {
      final id = await appt(tester);
      await tester.runAsync(() => db.deleteAppointment(id));
      await show(tester, launch: '$prepPayload$id');
      expect(find.byType(PrepScreen), findsNothing);
      expect(tester.state<_SnacksState>(find.byType(_Snacks)).shown, contains(apptGone));

      notifier.tapped.add('$prepPayload$id');
      await settle(tester);
      expect(find.byType(PrepScreen), findsNothing);
      expect(tester.state<_SnacksState>(find.byType(_Snacks)).shown.where((t) => t == apptGone), hasLength(2));
    });
  });

  group('Losgehen und Fristen', () {
    Future<String> trip(WidgetTester tester, {int daysAhead = 1}) async => (await tester.runAsync(() async {
      await db.savePrefs(const SettingsCompanion(tripsOn: Value(true)));
      final day = await db.today();
      await db.saveTrip(
        TripsCompanion(
          title: const Value('Bahnhof'),
          at: Value(DateTime.parse('${daysBefore(day, -daysAhead)}T10:00')),
          wayMin: const Value(30),
          readyMin: const Value(45),
          breakfastMin: const Value(0),
          bufferMin: const Value(5),
          items: const Value('[]'),
        ),
      );
      return (await db.lastTrips()).first.id;
    }))!;

    // so viele Tage bis zum letzten Tag zum Kündigen
    Future<String> contract(WidgetTester tester, int left, {String title = 'Handyvertrag'}) async =>
        (await tester.runAsync(() async {
          await db.savePrefs(const SettingsCompanion(moneyOn: Value(true)));
          final day = await db.today();
          return db.saveMoneyItem(
            MoneyItemsCompanion(
              title: Value(title),
              cents: const Value(2000),
              flow: const Value(MoneyFlow.cost),
              anchorDay: Value(day),
              termEnd: Value(daysBefore(day, -left - 28)),
              noticeCount: const Value(4),
              noticeUnit: const Value(NoticeUnit.weeks),
              renewMonths: const Value(12),
            ),
          );
        }))!;

    DateTime evening() => berlin(todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240), 19);

    for (final (left, name) in [(5, 'nahe Frist, dann der Abend'), (14, 'der Abend, dann die späte Frist')]) {
      testWidgets('ein Doppeltipp trifft die nachrückende Frage nicht: $name', (tester) async {
        await seed(tester);
        await contract(tester, left);
        await show(tester, now: evening);
        final (check, deadline) = (find.text('Wie war dein Tag?'), find.byType(DeadlineRow));
        final (first, second) = left == 5 ? (deadline, check) : (check, deadline);
        await tester.pump(const Duration(milliseconds: 420));
        await tester.tap(find.text('Nein danke'));
        for (var i = 0; i < 100 && second.evaluate().isEmpty; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
          await tester.pump();
        }
        expect(first, findsNothing);
        expect(second, findsOneWidget);
        await tester.tap(find.text('Nein danke'));
        await settle(tester);
        expect(second, findsOneWidget);
      });
    }

    testWidgets('die Zeile zum Losgehen steht neben der Frage, „Schließen“ gilt für heute', (tester) async {
      await seed(tester);
      final id = await trip(tester);
      await contract(tester, 5);
      await show(tester, now: evening);
      final row = find.text('Morgen, 10:00 Bahnhof: Los um 09:25.');
      expect(row, findsOneWidget);
      expect(find.byType(DeadlineRow), findsOneWidget);
      // eine Frage zur selben Zeit, die Frist geht vor
      expect(find.text('Wie war dein Tag?'), findsNothing);
      expect(tester.getTopLeft(row).dy, lessThan(tester.getTopLeft(find.byType(DeadlineRow)).dy));

      await tester.tap(find.text('Schließen'));
      await settle(tester);
      expect(row, findsNothing);
      expect((await tester.runAsync(() async => db.dismissedHints(await db.today())))!, contains(tripRowKey(id)));
      final snacks = tester.state<_SnacksState>(find.byType(_Snacks)).shown;
      expect(snacks, contains('Für heute ausgeblendet.'));

      await tester.tap(find.text('Rückgängig'));
      await settle(tester);
      expect(row, findsOneWidget);

      // nach 04:00 liegt die Antwort einen App-Tag zurück
      await tester.tap(find.text('Schließen'));
      await settle(tester);
      expect(row, findsNothing);
      await tester.runAsync(() async {
        final day = daysBefore(await db.today(), 1);
        await db.update(db.hintsDismissed).write(HintsDismissedCompanion(day: Value(day)));
      });
      await settle(tester);
      expect(row, findsOneWidget);
    });

    testWidgets('Doppeltipp legt eine Aufgabe an, trifft den nächsten Vertrag nicht und öffnet nichts', (tester) async {
      await seed(tester);
      await contract(tester, 5);
      await contract(tester, 6, title: 'Zeitung');
      await show(tester, now: evening);
      Future<List<String>> planned() async => [
        for (final t in (await tester.runAsync(db.liveTasks))!)
          if (t.title.endsWith('kündigen')) t.title,
      ];
      final add = find.text('Als Aufgabe anlegen');
      await tester.tap(add);
      await tester.tap(add);
      await quickly(tester, () => find.textContaining('Zeitung:').evaluate().isNotEmpty);
      await tester.tap(add, warnIfMissed: false);
      await tester.tap(find.text('Lüften').first);
      await settle(tester);
      expect(await planned(), ['Handyvertrag kündigen']);
      expect(find.byType(EditorScreen), findsNothing);
      await tester.pump(const Duration(milliseconds: 420));
      await tester.tap(add);
      await settle(tester);
      expect(await planned(), unorderedEquals(['Handyvertrag kündigen', 'Zeitung kündigen']));
    });

    testWidgets('ohne Weg und Frist bleibt der Platz leer', (tester) async {
      await seed(tester);
      await trip(tester, daysAhead: 3);
      await show(tester, now: evening);
      expect(tester.getSize(find.byType(TripRow)).height, 0);
      expect(find.byType(DeadlineRow), findsNothing);
    });

    testWidgets('eine Frist erst in drei Wochen verdeckt keine Frage von heute', (tester) async {
      await seed(tester);
      await contract(tester, 21);
      await show(tester, now: evening);
      expect(find.text('Wie war dein Tag?'), findsOneWidget);
      expect(find.byType(DeadlineRow), findsNothing);
      await tester.tap(find.text('Nein danke'));
      await settle(tester);
      expect(find.byType(DeadlineRow), findsOneWidget);
    });

    testWidgets('nach „Heute geht nichts“ nur eine Frist bis drei Tage, das Losgehen bleibt', (tester) async {
      await seed(tester);
      await trip(tester);
      final id = await contract(tester, 4);
      await tester.runAsync(() async {
        final day = await db.today();
        await db.addTokenEvent(TokenKind.quiet, forDay: day, onDay: day);
      });
      await show(tester, now: evening);
      expect(find.textContaining('Bahnhof'), findsOneWidget);
      expect(find.byType(DeadlineRow), findsNothing);
      await tester.runAsync(() => db.deleteMoneyItem(id));
      await settle(tester);
      await contract(tester, 3);
      await settle(tester);
      expect(find.byType(DeadlineRow), findsOneWidget);
    });

    for (final (table, tripThere, deadlineThere) in [('trips', false, true), ('money_items', true, false)]) {
      testWidgets('scheitert $table, stehen der Tag und die andere Zeile trotzdem da', (tester) async {
        await seed(tester);
        await trip(tester);
        await contract(tester, 5);
        await tester.runAsync(() => db.customStatement('ALTER TABLE $table RENAME TO fort'));
        await show(tester, now: evening);
        expect(find.textContaining('Bahnhof'), tripThere ? findsOneWidget : findsNothing);
        expect(find.byType(DeadlineRow), deadlineThere ? findsOneWidget : findsNothing);
        expect(find.text('Wie war dein Tag?'), deadlineThere ? findsNothing : findsOneWidget);
        expect(find.text('Lüften'), findsWidgets);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('ein Tipp auf die Meldung öffnet die Seite, kalt und bei offener App', (tester) async {
      await seed(tester);
      final id = await trip(tester);
      await contract(tester, 14);
      await show(tester, launch: '$tripPayload$id');
      expect(find.byType(TripsScreen), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await settle(tester);
      notifier.tapped.add(deadlinePayload);
      await settle(tester);
      expect(find.byType(MoneyScreen), findsOneWidget);
    });
  });

  group('TÜV', () {
    // die Plakette gilt bis zum Ende dieses Monats, also höchstens noch 30 Tage
    Future<void> plaque(WidgetTester tester, {int ahead = 0}) => tester.runAsync(() async {
      final day = DateTime.parse(await db.today());
      final month = DateTime(day.year, day.month + ahead).toIso8601String().substring(0, 7);
      await db.savePrefs(const SettingsCompanion(carOn: Value(true)));
      await db.changeCar(CarsCompanion(inspection: Value(month)));
    });
    Future<void> rest(WidgetTester tester) => tester.pump(const Duration(milliseconds: 420));

    testWidgets('ein Tipp legt die Aufgabe mit Schritten an, Rückgängig holt die Zeile zurück', (tester) async {
      await seed(tester);
      await plaque(tester);
      await show(tester);
      final row = find.textContaining('Der TÜV gilt bis Ende');
      expect(row, findsOneWidget);
      await rest(tester);
      await tester.tap(find.text('Als Aufgabe anlegen'));
      await settle(tester);
      expect(row, findsNothing);
      expect(find.text(inspectionTask), findsWidgets);
      await tester.tap(find.text('Rückgängig'));
      await settle(tester);
      expect(row, findsOneWidget);
    });

    testWidgets('„Später“ gibt Ruhe, nach dem Ablauf bleibt der Ton ruhig', (tester) async {
      await seed(tester);
      await plaque(tester, ahead: -1);
      await show(tester);
      final row = find.textContaining('Ein Termin geht jederzeit.');
      expect(row, findsOneWidget);
      await rest(tester);
      await tester.tap(find.text('Später'));
      await settle(tester);
      expect(row, findsNothing);
      expect(find.text('Eine Woche Ruhe damit.'), findsOneWidget);
    });

    testWidgets('ein Tipp auf die Meldung öffnet „Auto“', (tester) async {
      await seed(tester);
      await plaque(tester);
      await show(tester, launch: carPayload);
      expect(find.byType(CarScreen), findsOneWidget);
    });

    testWidgets('scheitert das Auto, steht der Tag trotzdem da', (tester) async {
      await seed(tester);
      await plaque(tester);
      await tester.runAsync(() => db.customStatement('ALTER TABLE cars RENAME TO fort'));
      await show(tester);
      expect(find.textContaining('TÜV'), findsNothing);
      expect(find.text('Lüften'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });

  group('Geschenke', () {
    final row = find.byType(GiftRow);

    // Geburtstag in so vielen Tagen
    Future<String> mama(WidgetTester tester, {int left = 5}) async => (await tester.runAsync(() async {
      await db.savePrefs(const SettingsCompanion(giftsOn: Value(true)));
      final feast = DateTime.parse(daysBefore(await db.today(), -left));
      return db.saveGiftPerson(
        GiftPeopleCompanion(name: const Value('Mama'), birthMonth: Value(feast.month), birthDay: Value(feast.day)),
      );
    }))!;

    // so lange nimmt die Zeile nach dem Erscheinen keinen Tipp an
    Future<void> rest(WidgetTester tester) => tester.pump(const Duration(milliseconds: 420));

    testWidgets('der Hinweis steht da, „Nein danke“ gilt bis nach dem Tag, Rückgängig holt ihn zurück', (tester) async {
      final day = await seed(tester);
      await mama(tester);
      await show(tester);
      final feast = daysBefore(day, -5);
      expect(find.text('Mama hat am ${dayAndMonth(feast)} Geburtstag. Magst du etwas überlegen?'), findsOneWidget);
      await rest(tester);
      await tester.tap(find.text('Nein danke'));
      await settle(tester);
      expect(row, findsNothing);
      expect((await tester.runAsync(db.liveGiftPeople))!.single.quietUntil, feast);
      final snacks = tester.state<_SnacksState>(find.byType(_Snacks)).shown;
      expect(snacks, contains('Bis nach dem ${dayAndMonth(feast)} kommt dazu nichts mehr.'));
      await tester.tap(find.text('Rückgängig'));
      await settle(tester);
      expect(row, findsOneWidget);
    });

    testWidgets('„Ansehen“ öffnet die Seite', (tester) async {
      await seed(tester);
      await mama(tester);
      await show(tester);
      await rest(tester);
      await tester.tap(find.text('Ansehen'));
      await settle(tester);
      expect(find.byType(GiftsScreen), findsOneWidget);
    });

    testWidgets('nie neben einer anderen Frage: erst der Abend, dann die späte Frist, dann das Geschenk', (
      tester,
    ) async {
      final day = await seed(tester);
      await mama(tester);
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(moneyOn: Value(true)));
        await db.saveMoneyItem(
          MoneyItemsCompanion(
            title: const Value('Handyvertrag'),
            cents: const Value(2000),
            flow: const Value(MoneyFlow.cost),
            anchorDay: Value(day),
            termEnd: Value(daysBefore(day, -49)),
            noticeCount: const Value(4),
            noticeUnit: const Value(NoticeUnit.weeks),
            renewMonths: const Value(12),
          ),
        );
      });
      await show(tester, now: () => berlin(day, 19));
      final check = find.text('Wie war dein Tag?');
      final deadline = find.byType(DeadlineRow);
      for (final (asking, waiting) in [
        (check, [deadline, row]),
        (deadline, [check, row]),
        (row, [check, deadline]),
      ]) {
        expect(asking, findsOneWidget);
        for (final other in waiting) {
          expect(other, findsNothing);
        }
        await rest(tester);
        await tester.tap(find.text('Nein danke'));
        await settle(tester);
      }
      expect(row, findsNothing);
    });

    testWidgets('nicht nach „Heute geht nichts“ und nicht, wenn der Bereich aus ist', (tester) async {
      final day = await seed(tester);
      await mama(tester);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(giftsOn: Value(false))));
      await show(tester);
      expect(row, findsNothing);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(giftsOn: Value(true))));
      await settle(tester);
      expect(row, findsOneWidget);
      await tester.runAsync(() => db.addTokenEvent(TokenKind.quiet, forDay: day, onDay: day));
      await settle(tester);
      expect(row, findsNothing);
    });

    testWidgets('scheitern die Geschenke, stehen der Tag und die Frist trotzdem da', (tester) async {
      final day = await seed(tester);
      await mama(tester);
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(moneyOn: Value(true)));
        await db.saveMoneyItem(
          MoneyItemsCompanion(
            title: const Value('Handyvertrag'),
            cents: const Value(2000),
            flow: const Value(MoneyFlow.cost),
            anchorDay: Value(day),
            termEnd: Value(daysBefore(day, -33)),
            noticeCount: const Value(4),
            noticeUnit: const Value(NoticeUnit.weeks),
            renewMonths: const Value(12),
          ),
        );
        await db.customStatement('ALTER TABLE gift_people RENAME TO fort');
      });
      await show(tester);
      expect(find.byType(DeadlineRow), findsOneWidget);
      expect(find.text('Lüften'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });

  group('Vorsorge und Pflanzen', () {
    final checkup = find.byType(CheckupRow);
    final plant = find.byType(PlantRow);

    Future<void> dues(WidgetTester tester, String day) => tester.runAsync(() async {
      await db.savePrefs(const SettingsCompanion(healthOn: Value(true), plantsOn: Value(true)));
      await db.addCheckup(CheckupsCompanion(title: const Value('Befund Musterfrau'), nextDay: Value(day)));
      // nie gegossen, eine alte Spur ließe den Wiedereinstieg fragen
      await db.addPlant(PlantsCompanion(name: const Value('Monstera'), addedDay: Value(daysBefore(day, 60))));
    });

    Future<String> journey(String place, String start) async {
      final had = {for (final j in await db.liveJourneys()) j.id};
      await db.addJourney(
        JourneysCompanion(place: Value(place), startDay: Value(start), endDay: Value(daysBefore(start, -20))),
      );
      return (await db.liveJourneys()).firstWhere((j) => !had.contains(j.id)).id;
    }

    // ohne Zählung fragt jede Reise danach
    Future<void> uncounted(String day) async {
      await db.setMedsOn(true, day);
      await db.saveMed(
        MedsCompanion(name: const Value('Testmittel'), perIntake: const Value(1), startDay: Value(day)),
        const [480],
      );
    }

    Future<void> tap(WidgetTester tester, String word) async {
      await tester.pump(const Duration(milliseconds: 420));
      await tester.ensureVisible(find.text(word));
      await tester.tap(find.text(word));
      await settle(tester);
    }

    testWidgets('Reise, Geschenk, Vorsorge, Heft und Pflanze zugleich: immer nur eine, der Reihe nach', (tester) async {
      // im nächsten Monat, nur in dessen erster Woche gibt es die Zeile zum Heft
      final last = lastDayOf(await seed(tester));
      final day = db.day = daysBefore(last, -3);
      await dues(tester, day);
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(giftsOn: Value(true), journeyOn: Value(true), monthOn: Value(true)));
        await db.addMonthPhoto(last, 'photos/month/a.jpg');
        await journey('Bremen', day);
        final feast = DateTime.parse(daysBefore(day, -5));
        await db.saveGiftPerson(
          GiftPeopleCompanion(name: const Value('Mama'), birthMonth: Value(feast.month), birthDay: Value(feast.day)),
        );
      });
      await show(tester, counted: false, now: () => berlin(day, 9));
      final trip = find.text('Heute geht es nach Bremen.');
      final (gift, month) = (find.byType(GiftRow), find.byType(MonthRow));
      final all = [trip, gift, checkup, month, plant];
      for (final (asking, away) in [
        (trip, 'Nein danke'),
        (gift, 'Nein danke'),
        (checkup, 'Später'),
        (month, 'Nein danke'),
        (plant, 'Nein danke'),
      ]) {
        expect([for (final row in all) row.evaluate().length], [for (final row in all) row == asking ? 1 : 0]);
        await tap(tester, away);
        // im Februar ist die Meldung eine Zeile höher und läge über dem nächsten Knopf
        tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger).first).removeCurrentSnackBar();
        await tester.pump();
      }
      for (final row in all) {
        expect(row, findsNothing);
      }
    });

    testWidgets('nach „Später“ trifft ein schneller zweiter Tipp nichts anderes', (tester) async {
      final day = await seed(tester);
      await dues(tester, day);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(plantsOn: Value(false))));
      await show(tester, counted: false);
      final task = (await tester.runAsync(db.liveTasks))!.first.title;
      await tester.pump(const Duration(milliseconds: 420));
      await tester.tap(find.text('Später'));
      await quickly(tester, () => checkup.evaluate().isEmpty);
      await tester.ensureVisible(find.text(task).first);
      await tester.tap(find.text(task).first);
      await settle(tester);
      expect(find.byType(EditorScreen), findsNothing);
      await tester.pump(const Duration(milliseconds: 420));
      await tester.tap(find.text(task).first);
      await settle(tester);
      expect(find.byType(EditorScreen), findsOneWidget);
    });

    testWidgets('Abend, Woche, Zeichen und Geschenk zugleich: immer nur eine, in dieser Reihenfolge', (tester) async {
      final day = await seed(tester, since: 10);
      await tester.runAsync(() async {
        await db.savePrefs(
          const SettingsCompanion(
            weekReviewOn: Value(false),
            weekPlanOn: Value(true),
            householdOn: Value(true),
            signsOn: Value(true),
            giftsOn: Value(true),
          ),
        );
        await lowDrive(db, day);
        final feast = DateTime.parse(daysBefore(day, -5));
        await db.saveGiftPerson(
          GiftPeopleCompanion(name: const Value('Mama'), birthMonth: Value(feast.month), birthDay: Value(feast.day)),
        );
      });
      await show(tester, now: () => berlin('2026-12-13', 19), counted: false);
      final all = [find.text('Wie war dein Tag?'), find.text(weekAskText), find.byType(SignsRow), find.byType(GiftRow)];
      for (final asking in all) {
        expect([for (final row in all) row.evaluate().length], [for (final row in all) row == asking ? 1 : 0]);
        await tap(tester, 'Nein danke');
      }
      for (final row in all) {
        expect(row, findsNothing);
      }
    });

    testWidgets('das Heft öffnet sich, danach ist die Zeile weg; am ruhigen Tag fehlt sie', (tester) async {
      final last = lastDayOf(await seed(tester));
      final day = db.day = daysBefore(last, -3);
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(monthOn: Value(true)));
        await db.addMonthPhoto(last, 'photos/month/a.jpg');
      });
      await show(tester, counted: false, now: () => berlin(day, 9));
      final row = find.byType(MonthRow);
      expect(row, findsOneWidget);
      await tester.runAsync(() => db.addTokenEvent(TokenKind.quiet, forDay: day, onDay: day));
      await settle(tester);
      expect(row, findsNothing);
      await tester.runAsync(() => db.delete(db.tokenEvents).go());
      await settle(tester);
      await tap(tester, 'Ansehen');
      expect(find.byType(MonthScreen), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await settle(tester);
      expect(row, findsNothing);
    });

    testWidgets('gestern war ein Ausflug: genau eine Frage, nicht am ruhigen Tag und nicht in der kleineren Ansicht', (
      tester,
    ) async {
      final day = await seed(tester);
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(outingsOn: Value(true)));
        for (final (id, title) in [('a', 'Burg Hanstein'), ('b', 'Karlsaue')]) {
          await db.planOuting(
            OutingsCompanion(
              id: Value(id),
              day: Value(daysBefore(day, 1)),
              title: Value(title),
              stayMin: const Value(90),
              driveOwn: const Value(false),
            ),
          );
        }
      });
      await show(tester, counted: false);
      final row = find.byType(OutingPhotosRow);
      expect(row, findsOneWidget);
      expect(find.text('Gestern: Burg Hanstein. Magst du Fotos dazulegen?'), findsOneWidget);
      await tester.runAsync(() => db.addTokenEvent(TokenKind.quiet, forDay: day, onDay: day));
      await settle(tester);
      expect(row, findsNothing);
      await tester.runAsync(() => db.delete(db.tokenEvents).go());
      await tester.runAsync(() => db.startSmallView(day, 3));
      await settle(tester);
      expect(row, findsNothing);
      await tester.runAsync(() => db.delete(db.smallViews).go());
      await settle(tester);
      expect(row, findsOneWidget);
      await tester.pump(const Duration(milliseconds: 420));
      await tap(tester, 'Nein');
      expect(row, findsNothing);
      await tap(tester, 'Rückgängig');
      expect(row, findsOneWidget);
      await tester.pump(const Duration(milliseconds: 420));
      await tap(tester, 'Fotos dazu');
      expect(find.byType(OutingPageScreen), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await settle(tester);
      expect(row, findsNothing);
    });

    testWidgets('Reise am ruhigen Tag: in fünf Tagen keine Zeile, am Tag davor schon', (tester) async {
      final day = await seed(tester);
      final id = await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(journeyOn: Value(true)));
        await uncounted(day);
        return journey('Bremen', daysBefore(day, -5));
      });
      await show(tester, counted: false);
      final count = find.text('Zähl kurz deine Tabletten für Bremen.');
      expect(count, findsOneWidget);
      await tester.runAsync(() => db.addTokenEvent(TokenKind.quiet, forDay: day, onDay: day));
      await settle(tester);
      expect(count, findsNothing);
      await tester.runAsync(() => db.changeJourney(id!, JourneysCompanion(startDay: Value(daysBefore(day, -1)))));
      await settle(tester);
      expect(count, findsOneWidget);
    });

    testWidgets('fehlen Tabletten, kommt die Reise am ruhigen Tag schon vier Tage vorher', (tester) async {
      final day = await seed(tester);
      final id = await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(journeyOn: Value(true)));
        await db.setMedsOn(true, day);
        final med = MedsCompanion(
          name: const Value('Testmittel'),
          perIntake: const Value(1),
          startDay: Value(daysBefore(day, 1)),
        );
        await db.saveMed(med, const [480], count: 1);
        await db.addTokenEvent(TokenKind.quiet, forDay: day, onDay: day);
        return journey('Bremen', daysBefore(day, -5));
      });
      // gezählt wird zur echten Uhrzeit, nach 07:00 läge das sonst in der Zukunft
      await show(tester, counted: false, now: DateTime.now);
      final short = find.text('Für Bremen fehlen Tabletten.');
      expect(short, findsNothing);
      await tester.runAsync(() => db.changeJourney(id!, JourneysCompanion(startDay: Value(daysBefore(day, -4)))));
      await settle(tester);
      expect(short, findsOneWidget);
    });

    testWidgets('von zwei Reisen steht die frühere da und öffnet sich; weggetippt kommt die andere', (tester) async {
      final day = await seed(tester);
      final early = await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(journeyOn: Value(true)));
        await uncounted(day);
        await journey('Hamburg', daysBefore(day, -8));
        return journey('Bremen', daysBefore(day, -4));
      });
      await show(tester, counted: false);
      final bremen = find.text('Zähl kurz deine Tabletten für Bremen.');
      final hamburg = find.text('Zähl kurz deine Tabletten für Hamburg.');
      expect((bremen.evaluate().length, hamburg.evaluate().length), (1, 0));
      await tap(tester, 'Ansehen');
      expect(tester.widget<JourneyScreen>(find.byType(JourneyScreen)).id, early);
      await tester.tap(find.byType(BackButton));
      await settle(tester);
      await tap(tester, 'Nein danke');
      expect((bremen.evaluate().length, hamburg.evaluate().length), (0, 1));
    });

    testWidgets('sind Reisen und Heft unlesbar, steht der Tag trotzdem da', (tester) async {
      await seed(tester);
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(journeyOn: Value(true), monthOn: Value(true)));
        await db.customStatement('ALTER TABLE journeys RENAME TO fort');
        await db.customStatement('ALTER TABLE month_skips RENAME TO fort_skips');
      });
      await show(tester, counted: false);
      expect(find.text('Lüften'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('die Vorsorge nennt keinen eigenen Titel; „Später“ lässt sich zurücknehmen', (tester) async {
      final day = await seed(tester);
      await dues(tester, day);
      await show(tester, counted: false);
      expect(find.text('In der Gesundheitsakte steht etwas an.'), findsOneWidget);
      expect(find.textContaining('Musterfrau'), findsNothing);
      await tap(tester, 'Später');
      expect(checkup, findsNothing);
      await tap(tester, 'Rückgängig');
      expect(checkup, findsOneWidget);
      await tap(tester, 'Ansehen');
      expect(find.byType(HealthScreen), findsOneWidget);
    });

    testWidgets('die Hausapotheke fragt ohne Namen, „Später“ und „Ansehen“ machen sie ruhig', (tester) async {
      await seed(tester);
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(cabinetOn: Value(true)));
        await db.customStatement(
          'INSERT INTO cabinet_items (id, kind, name, expires, updated_at) '
          "VALUES ('alt', 'remedy', 'Quastelin', '2020-11', '2020-01-01T00:00:00.000Z')",
        );
      });
      await show(tester, counted: false);
      final row = find.text(cabinetOver);
      expect(row, findsOneWidget);
      expect(find.textContaining('Quastelin'), findsNothing);
      await tap(tester, 'Später');
      expect(row, findsNothing);
      expect(find.textContaining('Ruhig bis'), findsOneWidget);
      await tap(tester, 'Rückgängig');
      expect(row, findsOneWidget);
      await tap(tester, 'Ansehen');
      expect(find.byType(CabinetScreen), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await settle(tester);
      expect(row, findsNothing);
    });

    testWidgets('die Pflanze öffnet ihre Seite und von dort die Hilfe, gegossen ist die Zeile weg', (tester) async {
      final day = await seed(tester);
      await dues(tester, day);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(healthOn: Value(false))));
      await show(tester, counted: false);
      expect(find.text('Fühl mal bei der Monstera, ob die Erde trocken ist.'), findsOneWidget);
      await tap(tester, 'Ansehen');
      tester.widget<PlantsScreen>(find.byType(PlantsScreen)).onHelp();
      await settle(tester);
      expect(find.byType(HelpScreen), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await settle(tester);
      await tester.tap(find.byType(BackButton));
      await settle(tester);
      expect(plant, findsOneWidget);
      await tester.runAsync(() async {
        await db.markPlants([(await db.livePlants()).single.id], day, PlantAct.watered);
      });
      await settle(tester);
      expect(plant, findsNothing);
    });

    testWidgets('nicht nach „Heute geht nichts“ und nicht, wenn die Bereiche aus sind', (tester) async {
      final day = await seed(tester);
      await dues(tester, day);
      await show(tester, counted: false);
      expect(checkup, findsOneWidget);
      await tester.runAsync(
        () => db.savePrefs(const SettingsCompanion(healthOn: Value(false), plantsOn: Value(false))),
      );
      await settle(tester);
      expect((checkup.evaluate().length, plant.evaluate().length), (0, 0));
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(healthOn: Value(true), plantsOn: Value(true))));
      await settle(tester);
      expect(checkup, findsOneWidget);
      await tester.runAsync(() => db.addTokenEvent(TokenKind.quiet, forDay: day, onDay: day));
      await settle(tester);
      expect((checkup.evaluate().length, plant.evaluate().length), (0, 0));
    });

    testWidgets('sind Akte und Pflanzen unlesbar, steht der Tag trotzdem da', (tester) async {
      final day = await seed(tester);
      await dues(tester, day);
      await tester.runAsync(() async {
        await db.customStatement('ALTER TABLE checkups RENAME TO fort');
        await db.customStatement('ALTER TABLE plant_log RENAME TO fort_log');
      });
      await show(tester, counted: false);
      expect(find.text('Lüften'), findsWidgets);
      expect((checkup.evaluate().length, plant.evaluate().length), (0, 0));
      expect(tester.takeException(), isNull);
    });
  });

  group('Meilenstein', () {
    final thirty = find.text('30 Tage geschafft.');

    testWidgets('erscheint einmal, mit Belohnung', (tester) async {
      await seed(tester, since: 30);
      await tester.runAsync(() => db.saveReward(30, 'Kino'));
      await show(tester);
      expect(thirty, findsOneWidget);
      expect(find.text('Deine Belohnung: Kino'), findsOneWidget);
      await tester.tap(find.text('Schön'));
      await settle(tester);
      expect(thirty, findsNothing);

      await tester.pumpWidget(const SizedBox());
      await show(tester);
      expect(thirty, findsNothing);
    });

    testWidgets('mehrere auf einmal: nur der höchste, alle gelten als gesehen', (tester) async {
      await seed(tester, since: 100);
      await show(tester);
      expect(find.text('100 Tage geschafft.'), findsOneWidget);
      expect(thirty, findsNothing);
      expect(find.textContaining('Deine Belohnung'), findsNothing);
      final rows = (await tester.runAsync(db.milestoneRows))!;
      expect(
        [
          for (final t in [30, 100]) rows[t]?.seenAt != null,
        ],
        [true, true],
      );
      expect(rows[365], isNull);
    });

    testWidgets('nicht über dem Token-Sheet vom Abendhinweis, danach schon', (tester) async {
      await seed(tester, since: 30);
      await show(tester, launch: eveningPayload);
      expect(find.text('Heute geht nichts'), findsWidgets);
      expect(thirty, findsNothing);
      await tester.tapAt(const Offset(10, 10));
      await settle(tester);
      await settle(tester);
      expect(thirty, findsOneWidget);
    });

    testWidgets('nicht über der Vorbereitung aus der Termin-Erinnerung', (tester) async {
      await seed(tester, since: 30);
      final id = (await tester.runAsync(
        () => db.saveAppointment(
          kind: ApptKind.psychiatry,
          title: 'Dr. Berg',
          at: DateTime.now().add(const Duration(days: 1)),
        ),
      ))!;
      await show(tester, launch: '$prepPayload$id');
      expect(find.byType(PrepScreen), findsOneWidget);
      expect(thirty, findsNothing);
      await tester.tap(find.byType(BackButton));
      await settle(tester);
      expect(thirty, findsOneWidget);
    });

    testWidgets('erst der Meilenstein, danach die Frage nach Erinnerungen, nie beide übereinander', (tester) async {
      await seed(tester, since: 30);
      await tester.runAsync(
        () => db.update(db.tasks).write(const TasksCompanion(reminderLevel: Value(Reminder.normal))),
      );
      notifier.allowed = false;
      await show(tester);
      await settle(tester);
      expect(thirty, findsOneWidget);
      expect(find.text('Erinnerungen'), findsNothing);
      await tester.tap(find.text('Schön'));
      await settle(tester);
      await settle(tester);
      expect(thirty, findsNothing);
      expect(find.text('Erinnerungen'), findsOneWidget);
    });

    testWidgets('nach Testdaten aus den Einstellungen kommt er erst nach der Rückkehr', (tester) async {
      notifier.allowed = false;
      await show(tester);
      await tester.tap(find.text('Ohne Vorlage starten'));
      await settle(tester);
      await openSettings(tester);
      await tester.scrollUntilVisible(
        find.text('Testdaten für 90 Tage'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Testdaten für 90 Tage'));
      for (var i = 0; i < 100 && find.text('Angelegt: Testdaten für 90 Tage').evaluate().isEmpty; i++) {
        await settle(tester);
      }
      expect(find.text('Angelegt: Testdaten für 90 Tage'), findsOneWidget);
      expect(thirty, findsNothing);
      expect(find.text('Erinnerungen'), findsNothing);

      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(thirty, findsNothing);
      await tester.tap(find.text('Heute'));
      // 90 Tage zu laden dauert je nach Rechner unterschiedlich lang
      for (var i = 0; i < 50 && thirty.evaluate().isEmpty; i++) {
        await settle(tester);
      }
      expect(thirty, findsOneWidget);
      expect(find.text('Erinnerungen'), findsNothing);
      await tester.tap(find.text('Schön'));
      for (var i = 0; i < 50 && find.text('Erinnerungen').evaluate().isEmpty; i++) {
        await settle(tester);
      }
      expect(find.text('Erinnerungen'), findsOneWidget);
    });

    testWidgets('nicht über dem Token-Sheet über die Pille, auch wenn Heute darunter neu lädt', (tester) async {
      final semantics = tester.ensureSemantics();
      await missedYesterday(tester, done: 29);
      await show(tester);
      expect(thirty, findsNothing);
      await tester.tap(find.bySemanticsLabel(RegExp(r'^Tokens: [1-9]')));
      await settle(tester);

      // die Rettung hebt GESAMT auf 30
      await tester.tap(find.text('Retten'));
      await settle(tester);
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await settle(tester);
      await settle(tester);
      expect(find.text('Tokens'), findsOneWidget);
      expect(thirty, findsNothing);

      await tester.tapAt(const Offset(10, 10));
      await settle(tester);
      await settle(tester);
      expect(thirty, findsOneWidget);
      semantics.dispose();
    });
  });

  group('Wie war die Nacht?', () {
    final row = find.text(nightQuestion);

    Future<String> diary(WidgetTester tester) async {
      final day = await seed(tester, since: 1);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(sleepDiaryOn: Value(true))));
      return day;
    }

    testWidgets('07:30 da, ab 12:00 von selbst weg, ohne Schlaf oder Schalter gar nicht', (tester) async {
      final day = await diary(tester);
      await show(tester, now: () => berlin(day, 7, 30));
      expect(row, findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await show(tester, now: () => berlin(day, 12));
      expect(row, findsNothing);

      for (final off in const [
        SettingsCompanion(sleepOn: Value(false)),
        SettingsCompanion(sleepOn: Value(true), sleepDiaryOn: Value(false)),
      ]) {
        await tester.runAsync(() => db.savePrefs(off));
        await tester.pumpWidget(const SizedBox());
        await show(tester, now: () => berlin(day, 7, 30));
        expect(row, findsNothing);
      }
    });

    testWidgets('„Eintragen“ öffnet das Schlaftagebuch, „Nein danke“ blendet für heute aus', (tester) async {
      final day = await diary(tester);
      await show(tester, now: () => berlin(day, 7, 30));
      await tester.tap(find.text('Eintragen'));
      await settle(tester);
      expect(find.text('Nötig sind nur die zwei Uhrzeiten.'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await settle(tester);
      expect(row, findsOneWidget);
      await tester.tap(find.text('Nein danke'));
      await settle(tester);
      expect(row, findsNothing);
      await tester.pumpWidget(const SizedBox());
      await show(tester, now: () => berlin(day, 7, 30));
      expect(row, findsNothing);
    });

    testWidgets('kam die Nacht von der Uhr, steht sie in der Frage und füllt das Tagebuch', (tester) async {
      final day = await diary(tester);
      const storage = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
      final messenger = tester.binding.defaultBinaryMessenger..setMockMethodCallHandler(storage, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
      final watch = Watch(db, FakeHealth()..sleeps = [watchNight(day)]);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(watchOn: Value(true))));
      await show(tester, now: () => berlin(day, 7, 30), watch: watch);
      await settle(tester);
      expect(find.text('$nightQuestion 7 h 13 von der Uhr.'), findsOneWidget);
      expect(find.text('Eintragen'), findsNothing);
      await tester.tap(find.text('Ansehen'));
      await settle(tester);
      expect(find.text(watchClock(day).$2), findsOneWidget);
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      expect(find.textContaining(nightQuestion), findsNothing);
    });

    group('Angebot der Uhr', () {
      final offer = find.text('Soll dein Schlaf von der Uhr kommen?');
      late Map<String, String> kept;

      setUp(() {
        kept = {};
        const storage = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
        final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(storage, (call) async {
          final entry = call.arguments as Map;
          if (call.method == 'write') kept[entry['key'] as String] = entry['value'] as String;
          return call.method == 'read' ? kept[entry['key']] : null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
      });

      Future<void> start(
        WidgetTester tester,
        String day,
        FakeHealth health, {
        int hour = 7,
        bool offered = true,
      }) async {
        await tester.pumpWidget(const SizedBox());
        await show(tester, now: () => berlin(day, hour, 30), watch: Watch(db, health));
        await settle(tester);
        await until(tester, () => offered ? offer.evaluate().isNotEmpty : hour > 11 || row.evaluate().isNotEmpty);
      }

      testWidgets('steht statt der Nachtfrage da und verbindet mit einem Tipp', (tester) async {
        final semantics = tester.ensureSemantics();
        final day = await diary(tester);
        final health = FakeHealth()
          ..now = HealthState.denied
          ..grants = true
          ..sleeps = [watchNight(day)];
        await start(tester, day, health);
        expect(offer, findsOneWidget);
        expect(row, findsNothing);
        expect([...health.calls, ...health.asked], isEmpty);
        for (final word in ['Verbinden', 'Nein danke']) {
          final tap = find.ancestor(of: find.text(word), matching: find.bySubtype<TextButton>());
          expect(tester.getSize(tap).height, greaterThanOrEqualTo(48));
          expect(find.descendant(of: tap, matching: find.byType(Icon)), findsOneWidget);
          expect(find.bySemanticsLabel('$word, Soll dein Schlaf von der Uhr kommen?'), findsOneWidget);
        }

        await tester.tap(find.text('Verbinden'));
        await until(tester, () => find.text('$nightQuestion 7 h 13 von der Uhr.').evaluate().isNotEmpty);
        expect(offer, findsNothing);
        expect(find.text('$nightQuestion 7 h 13 von der Uhr.'), findsOneWidget);
        expect(health.calls, ['ask']);
        expect((await tester.runAsync(db.prefs))!.watchOn, isTrue);
        semantics.dispose();
      });

      testWidgets('läuft bei 200 % nicht über', (tester) async {
        final day = await diary(tester);
        // die Testschrift ist breiter als Figtree, auf Handyhöhe läge die Zeile unter dem Rand
        tester.view.physicalSize = const Size(411 * 3, 1600 * 3);
        tester.view.devicePixelRatio = 3;
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await start(tester, day, FakeHealth());
        expect(offer, findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets('„Nein danke“ gilt für immer, Rückgängig holt es zurück', (tester) async {
        final day = await diary(tester);
        final health = FakeHealth();
        await start(tester, day, health);
        await tester.tap(find.text('Nein danke'));
        await settle(tester);
        expect(offer, findsNothing);
        expect(row, findsOneWidget);
        await tester.tap(find.text('Rückgängig'));
        await until(tester, () => offer.evaluate().isNotEmpty);
        expect(offer, findsOneWidget);
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(find.text('Nein danke'));
        await settle(tester);
        await start(tester, day, health, offered: false);
        expect(offer, findsNothing);
        expect(row, findsOneWidget);
        expect((await tester.runAsync(db.prefs))!.watchOn, isFalse);
      });

      testWidgets('Doppeltipp auf „Nein danke“ lässt die Nachtfrage stehen', (tester) async {
        final day = await diary(tester);
        await start(tester, day, FakeHealth());
        for (var i = 0; i < 2; i++) {
          await tester.tap(find.text('Nein danke'));
          await tester.pump(const Duration(milliseconds: 100));
        }
        await settle(tester);
        expect(row, findsOneWidget);
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(find.text('Nein danke'));
        await until(tester, () => row.evaluate().isEmpty);
      });

      testWidgets('nicht ohne Health Connect, nicht mittags und nicht, wenn der Schalter schon mal an war', (
        tester,
      ) async {
        final day = await diary(tester);
        for (final state in [HealthState.missing, HealthState.outdated]) {
          await start(tester, day, FakeHealth()..now = state, offered: false);
          expect(offer, findsNothing);
          expect(row, findsOneWidget);
        }
        await start(tester, day, FakeHealth(), hour: 12, offered: false);
        expect(offer, findsNothing);
        final watch = Watch(db, FakeHealth());
        await tester.runAsync(() => watch.setOn(true));
        await tester.runAsync(() => watch.setOn(false));
        await start(tester, day, FakeHealth(), offered: false);
        expect(offer, findsNothing);
        expect(row, findsOneWidget);
      });

      testWidgets('kommt danach kein Schlaf an, steht da, wo es weitergeht', (tester) async {
        final day = await diary(tester);
        await start(tester, day, FakeHealth()..now = HealthState.denied);
        await tester.tap(find.text('Verbinden'));
        await until(tester, () => find.byType(SnackBar).evaluate().isNotEmpty);
        expect(find.text('Noch kein Schlaf da. Was fehlt, steht unter „Eintragen“.'), findsOneWidget);
        await tester.tap(find.text('Eintragen'));
        await until(tester, () => find.text('Erlauben').evaluate().isNotEmpty);
        expect(find.text('Kriegich darf deinen Schlaf noch nicht lesen.'), findsOneWidget);
        expect(find.text('Erlauben'), findsOneWidget);
      });
    });

    testWidgets('mit einer Nacht aus dem Tagebuch weg, mit Schlaf aus dem Abend-Check da', (tester) async {
      final day = await diary(tester);
      await tester.runAsync(() => db.saveDayLog(day, const DayLogDraft(sleepMin: 420)));
      await show(tester, now: () => berlin(day, 7, 30));
      expect(row, findsOneWidget);
      await tester.runAsync(
        () => db.saveSleepDiary(
          day,
          SleepTimes(
            bedAtMs: berlin(day, 0).millisecondsSinceEpoch,
            upAtMs: berlin(day, 7).millisecondsSinceEpoch,
            minutes: 420,
          ),
        ),
      );
      await tester.pumpWidget(const SizedBox());
      await show(tester, now: () => berlin(day, 7, 30));
      expect(row, findsNothing);
      // die Frage am Abend bleibt trotzdem
      await tester.pumpWidget(const SizedBox());
      await show(tester, now: () => berlin(day, 21));
      expect(find.text('Wie war dein Tag?'), findsOneWidget);
    });

    testWidgets('„Ein Fragebogen ist dran.“ wartet, solange die Nacht offen ist', (tester) async {
      final day = await diary(tester);
      await tester.runAsync(
        () => db.savePrefs(const SettingsCompanion(questionnairesOn: Value(true), questionnaires: Value('["who5"]'))),
      );
      await show(tester, now: () => berlin(day, 7, 30));
      // mit Bögen dauert das Laden je nach Rechner unterschiedlich lang
      Future<void> appears(Finder finder) async {
        for (var i = 0; i < 50 && finder.evaluate().isEmpty; i++) {
          await settle(tester);
        }
      }

      final form = find.text('Ein Fragebogen ist dran.');
      await appears(row);
      expect(row, findsOneWidget);
      expect(form, findsNothing);
      await tester.tap(find.text('Nein danke'));
      await appears(form);
      expect(form, findsOneWidget);
    });
  });

  group('Woche planen', () {
    Future<void> sunday(WidgetTester tester) => show(tester, now: () => berlin('2026-12-13', 19));

    Future<void> weekly(WidgetTester tester, {required bool review}) async {
      final day = await seed(tester);
      await tester.runAsync(() async {
        await db.savePrefs(
          SettingsCompanion(
            moodOn: const Value(false),
            sleepOn: const Value(false),
            weekReviewOn: Value(review),
            weekPlanOn: const Value(true),
            householdOn: const Value(true),
          ),
        );
        await db.saveDayLog(day, const DayLogDraft(mood: 3));
      });
    }

    testWidgets('ohne Rückblick fragt der Sonntag nach dem Plan, „Ansehen“ öffnet ihn', (tester) async {
      await weekly(tester, review: false);
      await sunday(tester);
      expect(find.text(weekAskText), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 420));
      await tester.tap(find.text('Ansehen'));
      await until(tester, () => find.byType(WeekPlanScreen).evaluate().isNotEmpty);
      expect(find.byType(WeekPlanScreen), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await settle(tester);
      expect(find.text(weekAskText), findsNothing);
    });

    testWidgets('mit Rückblick steht nur der, und von dort geht es zum Plan', (tester) async {
      await weekly(tester, review: true);
      await sunday(tester);
      expect(find.text(weekAskText), findsNothing);
      expect(find.text(weekRowText), findsOneWidget);
      await tester.tap(find.text('Ansehen'));
      await settle(tester);
      final plan = find.text('Nächste Woche planen');
      await until(tester, () => plan.evaluate().isNotEmpty);
      await tester.ensureVisible(plan);
      await tester.tap(plan);
      await until(tester, () => find.byType(WeekPlanScreen).evaluate().isNotEmpty);
      expect(find.byType(WeekPlanScreen), findsOneWidget);
    });
  });

  group('Mein Plan', () {
    Future<String> low(WidgetTester tester) async {
      final day = await seed(tester, since: 10);
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(signsOn: Value(true)));
        await lowDrive(db, day);
      });
      return day;
    }

    testWidgets('die Zeile steht da, „Mein Plan“ öffnet ihn, von dort geht es zur Hilfe', (tester) async {
      await low(tester);
      await show(tester);
      expect(find.byType(SignsRow), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 420));
      await tester.tap(find.text(myPlan));
      await settle(tester);
      expect(find.byType(MyPlanScreen), findsOneWidget);
      await tester.ensureVisible(find.text('Hilfe').last);
      await tester.tap(find.text('Hilfe').last);
      await settle(tester);
      expect(find.byType(HelpScreen), findsOneWidget);
    });

    testWidgets('fehlt mit ausgeschaltetem Bereich', (tester) async {
      await low(tester);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(signsOn: Value(false))));
      await show(tester);
      expect(find.byType(SignsRow), findsNothing);
    });

    testWidgets('kleinere Ansicht: „Rezept holen“ bleibt, aufklappen und beenden gehen, keine Haushaltssache', (
      tester,
    ) async {
      final day = await seed(tester);
      final order = (await tester.runAsync(() async {
        await db.savePrefs(
          const SettingsCompanion(signsOn: Value(true), weekPlanOn: Value(true), householdOn: Value(true)),
        );
        await db.setMedsOn(true, day);
        await db.saveMed(
          MedsCompanion(name: const Value('Beispiel'), perIntake: const Value(1), startDay: Value(day)),
          [540],
        );
        final title = orderTitle((await db.liveMeds()).single);
        await db.saveTask(
          TasksCompanion(title: Value(title), repeatKind: const Value(RepeatKind.daily), startDay: Value(day)),
          const [],
        );
        final sink = await addChore(db, await db.addRoom('Bad'), (title: 'Waschbecken putzen', every: 7, minutes: 5));
        await db.applyPlan(items: [(day: day, taskId: sink)]);
        await db.startSmallView(day, 3);
        return title;
      }))!;
      await show(tester, counted: false);
      expect(find.byType(SmallDay), findsOneWidget);
      expect(find.text(order), findsOneWidget);
      for (final gone in ['Lüften', 'Waschbecken putzen', 'Nur eine Sache', 'Heute ist nichts fällig']) {
        expect(find.text(gone), findsNothing, reason: gone);
      }
      await tester.ensureVisible(find.text('Doch etwas machen'));
      await tester.tap(find.text('Doch etwas machen'));
      await settle(tester);
      expect(find.byType(SmallDay), findsOneWidget);
      expect(find.text('Lüften'), findsWidgets);
      expect(find.text('Waschbecken putzen'), findsNothing);
      await tester.ensureVisible(find.text('Beenden'));
      await tester.tap(find.text('Beenden'));
      await settle(tester);
      expect(find.byType(SmallDay), findsNothing);
      expect(find.text('Lüften'), findsWidgets);
    });

    testWidgets('kleinere Ansicht nach erreichtem Ziel: weggeräumt, „Doch etwas machen“ holt die Aufgaben', (
      tester,
    ) async {
      final day = await seed(tester);
      await tester.runAsync(() async {
        final post = await db.saveTask(
          TasksCompanion(
            title: const Value('Briefkasten leeren'),
            repeatKind: const Value(RepeatKind.daily),
            startDay: Value(day),
          ),
          const [],
        );
        await db.complete(post, day, 'Europe/Berlin');
        await db.startSmallView(day, 3);
      });
      await show(tester, counted: false);
      expect(find.text('Lüften'), findsNothing);
      await tester.ensureVisible(find.text('Doch etwas machen'));
      await tester.tap(find.text('Doch etwas machen'));
      await settle(tester);
      expect(find.text('Lüften'), findsWidgets);
      expect(find.text('Briefkasten leeren'), findsWidgets);
      await tester.scrollUntilVisible(find.text('Wieder einklappen'), 200, scrollable: find.byType(Scrollable).first);
      await tester.ensureVisible(find.text('Wieder einklappen'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Wieder einklappen'));
      await settle(tester);
      expect(find.text('Lüften'), findsNothing);
    });
  });

  group('Wochenrückblick-Zeile', () {
    final row = find.text(weekRowText);

    // ein Sonntag; Wochentag und Uhrzeit nimmt Rust von hier, die Woche von heute
    DateTime sunday(int hour) => berlin('2026-12-13', hour);

    Future<String> sundayEvening(WidgetTester tester, int hour, {bool on = true, bool entry = true}) async {
      final day = await seed(tester);
      await tester.runAsync(() async {
        await db.savePrefs(
          SettingsCompanion(moodOn: const Value(false), sleepOn: const Value(false), weekReviewOn: Value(on)),
        );
        if (entry) await db.saveDayLog(day, const DayLogDraft(mood: 3));
      });
      await show(tester, now: () => sunday(hour));
      return day;
    }

    testWidgets('Sonntag ab 18:00, „Ansehen“ öffnet diese Woche und blendet die Zeile aus', (tester) async {
      final day = await sundayEvening(tester, 18);
      expect(row, findsOneWidget);
      await tester.tap(find.text('Ansehen'));
      await settle(tester);
      await settle(tester);
      expect(find.byType(ReviewScreen), findsOneWidget);
      expect(find.text('Diese Woche'), findsOneWidget);
      expect((await tester.runAsync(() => db.dismissedHints(day)))!, {'week-row'});
      await tester.tap(find.byType(BackButton));
      await settle(tester);
      expect(row, findsNothing);
    });

    testWidgets('„Nein danke“ blendet sie aus', (tester) async {
      await sundayEvening(tester, 20);
      await tester.tap(find.bySemanticsLabel('Nein danke, $weekRowText'));
      await until(tester, () => row.evaluate().isEmpty);
      expect(row, findsNothing);
    });

    testWidgets('fehlt in einer Woche ohne jeden Eintrag', (tester) async {
      await sundayEvening(tester, 19, entry: false);
      expect(row, findsNothing);
    });

    testWidgets('fehlt vor 18:00 und mit Wochenrückblick aus', (tester) async {
      await sundayEvening(tester, 17);
      expect(row, findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(weekReviewOn: Value(false))));
      await show(tester, now: () => sunday(19));
      expect(row, findsNothing);
    });
  });
}

// vier Tage wenig Antrieb, ein Zeichen reicht
Future<void> lowDrive(AppDb db, String day) async {
  await db.savePrefs(const SettingsCompanion(signsNeed: Value(1)));
  await db.saveSign(kind: SignKind.driveLow, bound: 2, days: 4, today: daysBefore(day, 60));
  for (var back = 1; back <= 4; back++) {
    await db.saveDayLog(daysBefore(day, back), const DayLogDraft(drive: 1));
  }
}

// zählt auch die Snackbar, die eine zweite noch vor dem nächsten Frame verdrängt
class _Snacks extends ScaffoldMessenger {
  const _Snacks({required super.child});

  @override
  ScaffoldMessengerState createState() => _SnacksState();
}

class _SnacksState extends ScaffoldMessengerState {
  final shown = <String>[];

  @override
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason> showSnackBar(
    SnackBar snackBar, {
    AnimationStyle? snackBarAnimationStyle,
  }) {
    shown.add((snackBar.content as Text).data!);
    return super.showSnackBar(snackBar, snackBarAnimationStyle: snackBarAnimationStyle);
  }
}
