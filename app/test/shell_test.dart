import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/ask_texts.dart' show AskPage;
import 'package:schritt/data/db.dart';
import 'package:schritt/data/gifts.dart';
import 'package:schritt/data/health.dart';
import 'package:schritt/data/journeys.dart';
import 'package:schritt/data/money.dart';
import 'package:schritt/data/plants.dart';
import 'package:schritt/data/trips.dart';
import 'package:schritt/data/walks.dart';
import 'package:schritt/data/wardrobe.dart';
import 'package:schritt/features/cabinet/cabinet_screen.dart';
import 'package:schritt/features/account/server_scope.dart';
import 'package:schritt/features/ask/ask_labels.dart';
import 'package:schritt/features/ask/ask_screen.dart';
import 'package:schritt/features/bath/bath_screen.dart';
import 'package:schritt/features/energy/energy_screen.dart';
import 'package:schritt/features/fridge/fridge_screen.dart';
import 'package:schritt/features/health/health_screen.dart';
import 'package:schritt/features/help/help_screen.dart';
import 'package:schritt/features/history/activities_screen.dart';
import 'package:schritt/features/history/appointments_screen.dart';
import 'package:schritt/features/history/evening_check.dart';
import 'package:schritt/features/history/history_screen.dart';
import 'package:schritt/features/makeover/makeover_screen.dart';
import 'package:schritt/features/map/ways.dart';
import 'package:schritt/features/meds/meds_screen.dart';
import 'package:schritt/features/car/car_screen.dart';
import 'package:schritt/features/food/food_screen.dart';
import 'package:schritt/features/food/shopping_screen.dart';
import 'package:schritt/features/gifts/gifts_screen.dart';
import 'package:schritt/features/hut/hut.dart' show bareHut, hutHeading;
import 'package:schritt/features/hut/hut_screen.dart';
import 'package:schritt/features/ideas/ideas_screen.dart';
import 'package:schritt/features/journey/journeys_screen.dart';
import 'package:schritt/features/learn/learn_screen.dart';
import 'package:schritt/features/money/money_screen.dart';
import 'package:schritt/features/savings/savings_screen.dart';
import 'package:schritt/features/month/month_screen.dart';
import 'package:schritt/features/more/more_screen.dart';
import 'package:schritt/features/more/tile.dart';
import 'package:schritt/features/pair/pair_scope.dart';
import 'package:schritt/features/pair/pair_screen.dart';
import 'package:schritt/features/plants/plants_screen.dart';
import 'package:schritt/features/settings/area_row.dart';
import 'package:schritt/features/settings/areas_screen.dart';
import 'package:schritt/features/settings/settings_screen.dart';
import 'package:schritt/features/shell/section_bar.dart';
import 'package:schritt/features/shell/shell.dart';
import 'package:schritt/features/signs/my_plan_screen.dart';
import 'package:schritt/features/sky/sky.dart' show skyAsk, skyShort;
import 'package:schritt/features/sky/sky_screen.dart';
import 'package:schritt/features/sleep/sleep_screen.dart';
import 'package:schritt/features/start/locked_out_screen.dart' show CantOpenScreen, slowAfter;
import 'package:schritt/features/tasks/all_tasks_screen.dart';
import 'package:schritt/features/tasks/editor_screen.dart';
import 'package:schritt/features/stash/stash_screen.dart';
import 'package:schritt/features/therapy/boegen_screen.dart';
import 'package:schritt/features/therapy/dbt_screen.dart';
import 'package:schritt/features/therapy/questionnaires.dart';
import 'package:schritt/features/therapy/session_sheet.dart';
import 'package:schritt/features/therapy/situation_sheet.dart';
import 'package:schritt/features/therapy/skills_screen.dart';
import 'package:schritt/features/therapy/tension_sheet.dart';
import 'package:schritt/features/therapy/therapy_screen.dart';
import 'package:schritt/features/today/day_cover.dart';
import 'package:schritt/features/today/player.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/features/today/today_screen.dart';
import 'package:schritt/features/today/token_sheet.dart';
import 'package:schritt/features/today/track.dart';
import 'package:schritt/features/trips/trip_pings.dart' show tripPayload;
import 'package:schritt/features/trips/trips.dart' show tripRowKey;
import 'package:schritt/features/trips/trips_screen.dart';
import 'package:schritt/features/tv/tv.dart' show shelfHeading, tvHeading;
import 'package:schritt/features/visit/visits_screen.dart';
import 'package:schritt/features/wake/tones_screen.dart';
import 'package:schritt/features/wake/wake_screen.dart';
import 'package:schritt/features/wardrobe/wardrobe.dart' show clothFrom, clothIdea, skyText;
import 'package:schritt/features/wardrobe/wardrobe_screen.dart';
import 'package:schritt/features/wall/wall_screen.dart';
import 'package:schritt/features/week_plan/week_plan_screen.dart';
import 'package:schritt/notify/notifier.dart' show eveningPayload;
import 'package:schritt/notify/planner.dart';
import 'package:schritt/pair/pace.dart';
import 'package:schritt/pair/together.dart';
import 'package:schritt/src/rust/api/food.dart' show Effort;
import 'package:schritt/src/rust/api/money.dart' show MoneyFlow, NoticeUnit;
import 'package:schritt/src/rust/api/sky.dart' show skyNight;
import 'package:schritt/src/rust/api/tag.dart';
import 'package:schritt/src/rust/api/tasks.dart';
import 'package:schritt/src/rust/api/therapy.dart';
import 'package:schritt/src/rust/api/walks.dart' show NewWalk;
import 'package:schritt/src/rust/api/weather.dart' show DayForecast;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/symbols.dart';
import 'package:schritt/sync/account.dart';
import 'package:schritt/sync/api.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/weather/weather.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fake_link.dart';
import 'fake_server.dart';
import 'fakes.dart';
import 'keystore.dart';
import 'walker.dart';
import 'pictures.dart';

void main() {
  late AppDb db;
  late FakeWaker waker;
  late FakeNotifier notifier;
  late List<Bogen> boegen;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
    boegen = await loadQuestionnaires(dir: Directory('test/assets/questionnaires'));
  });

  setUp(() async {
    db = await bareDb();
    notifier = FakeNotifier();
    waker = FakeWaker();
    rootBundle.clear();
  });
  tearDown(() => db.close());

  Future<void> settle(WidgetTester tester) async {
    // „Mehr“ liest nacheinander aus Datenbank, Rust und Dateien, eine Runde reicht dafür nicht
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pumpAndSettle();
    }
  }

  String today() => todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);
  // einmal vorab gelesen, Dateizugriffe laufen in der Testuhr nicht weiter
  Future<List<Bogen>> forms() async => boegen;

  // so breit und hoch wie ein übliches Handy
  void phone(WidgetTester tester, {double scale = 1, double height = 780}) {
    tester.view.physicalSize = Size(1080, height * 3);
    tester.view.devicePixelRatio = 3;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  Future<void> seed(WidgetTester tester, {int tasks = 1, int since = 0}) async {
    final day = today();
    final start = daysBefore(day, since);
    await tester.runAsync(() async {
      await db.savePrefs(const SettingsCompanion(onboarded: Value(true), notifyAsked: Value(true)));
      await db.setGoal(1, start);
      for (var i = 1; i <= tasks; i++) {
        final id = await db.saveTask(
          TasksCompanion(title: Value('Aufgabe $i'), repeatKind: const Value(RepeatKind.daily), startDay: Value(start)),
          [],
        );
        for (var d = start; i == 1 && d != day; d = nextDay(d)) {
          await db.complete(id, d, 'Europe/Berlin');
        }
      }
    });
  }

  Future<void> show(
    WidgetTester tester, {
    String? launch,
    Weather? weather,
    Ways? ways,
    Account? account,
    LoadBoegen? load,
    PairPace? pairs,
    int hour = 7,
    Brightness brightness = Brightness.light,
  }) async {
    final cal = FakeCalendars();
    await tester.pumpWidget(
      RepaintBoundary(
        key: pictureFrame,
        child: MaterialApp(
          theme: buildTheme(brightness),
          builder: (_, page) {
            final inner = pairs == null ? page! : PairScope(pace: pairs, waker: waker, child: page!);
            return account == null
                ? inner
                : ServerScope(link: linkFor(db, account), unlocker: FakeUnlocker(), child: inner);
          },
          home: Shell(
            db: db,
            notifier: notifier,
            calendars: cal,
            unlocker: FakeUnlocker(),
            replanner: Replanner(db, notifier, cal, waker: waker, vision: FakeVision(), dir: Directory.systemTemp),
            weather: weather,
            ways: ways,
            account: account,
            launchPayload: launch,
            now: () => berlin(today(), hour),
            boegen: load ?? forms,
          ),
        ),
      ),
    );
    await settle(tester);
  }

  // auf Heute steht das Wort auch als Überschrift da
  Finder point(String word) => find.descendant(of: find.byType(SectionBar), matching: find.text(word));
  Future<void> go(WidgetTester tester, String word) async {
    await tester.tap(point(word));
    await settle(tester);
  }

  Finder tile(String name) => find.widgetWithText(MoreTile, name);
  Future<void> openTile(WidgetTester tester, String name) async {
    // gesucht wird nur nach unten
    tester.state<ScrollableState>(find.byType(Scrollable).first).position.jumpTo(0);
    await tester.pump();
    await tester.scrollUntilVisible(tile(name), 200, scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(tile(name));
    await tester.pumpAndSettle();
    await tester.tap(tile(name));
    await settle(tester);
  }

  Section at(WidgetTester tester) => tester.widget<SectionBar>(find.byType(SectionBar)).at;

  group('Tipp auf eine Meldung des Weckers', () {
    testWidgets('aus Heute wechselt die Leiste, danach geht jede andere Meldung zu Heute', (tester) async {
      await seed(tester);
      await show(tester);
      notifier.tapped.add('wecker');
      await settle(tester);
      expect(at(tester), Section.wake);
      expect(find.byType(WakeScreen), findsOneWidget);
      notifier.tapped.add(null);
      await settle(tester);
      expect(at(tester), Section.today);
    });

    testWidgets('Start über die Meldung zeigt gleich den Wecker', (tester) async {
      await seed(tester);
      await show(tester, launch: 'wecker');
      expect(at(tester), Section.wake);
      await go(tester, 'Heute');
      expect(at(tester), Section.today);
    });

    testWidgets('„Wecker anlegen“ aus dem Schlafprogramm wechselt zum Wecker und öffnet den Editor', (tester) async {
      await seed(tester);
      await show(tester);
      await go(tester, 'Mehr');
      tester.widget<MoreScreen>(find.byType(MoreScreen)).onNewAlarm!(8 * 60 + 30);
      await settle(tester);
      expect(find.text('Neuer Wecker'), findsOneWidget);
      expect(find.text('08:30'), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await settle(tester);
      expect(at(tester), Section.wake);
    });

    testWidgets('über einer offenen Seite liegt der Wecker obenauf, Zurück führt wieder dorthin', (tester) async {
      await seed(tester);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(tripsOn: Value(true))));
      await show(tester, launch: '${tripPayload}x');
      expect(find.byType(TripsScreen), findsOneWidget);
      notifier.tapped.add('wecker');
      await settle(tester);
      expect(find.byType(WakeScreen), findsOneWidget);
      notifier.tapped.add('wecker');
      await settle(tester);
      expect(find.byType(WakeScreen, skipOffstage: false), findsOneWidget);
      await tester.pageBack();
      await settle(tester);
      expect(find.byType(TripsScreen), findsOneWidget);
      notifier.tapped.add('wecker');
      await settle(tester);
      expect(find.byType(WakeScreen), findsOneWidget);
    });
  });

  group('Leiste', () {
    testWidgets('jeder Punkt öffnet seine Seite, ohne Zurück-Pfeil', (tester) async {
      await seed(tester);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(foodOn: Value(true))));
      await show(tester);
      expect(find.byType(TodayScreen), findsOneWidget);
      for (final (word, page) in [
        ('Aufgaben', AllTasksScreen),
        ('Essen', FoodScreen),
        ('Wecker', WakeScreen),
        ('Mehr', MoreScreen),
      ]) {
        await go(tester, word);
        expect(find.byType(page), findsOneWidget, reason: word);
        expect(find.byType(TodayScreen), findsNothing, reason: word);
        expect(find.byType(BackButton), findsNothing, reason: word);
      }
    });

    testWidgets('das Konto kommt bis in die Einstellungen', (tester) async {
      final store = Keystore()..plugIn();
      addTearDown(store.unplug);
      phone(tester);
      await seed(tester);
      await show(tester, account: Account(ApiClient(Uri.parse('https://sicherung.example/'))));
      await go(tester, 'Mehr');
      await openTile(tester, 'Einstellungen');
      expect(find.text('Server'), findsOneWidget);
    });

    testWidgets('von „Heute“ aus bestimmt ein Foto die Pflanze, ohne Server nicht', (tester) async {
      final store = Keystore()..plugIn();
      addTearDown(store.unplug);
      store.entries['sync_refresh'] = 'r0';
      phone(tester);
      await seed(tester);
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(plantsOn: Value(true)));
        await db.addPlant(PlantsCompanion(name: const Value('Monstera'), addedDay: Value(daysBefore(today(), 60))));
      });
      for (final account in [null, Account(ApiClient(Uri.parse('https://sicherung.example/')))]) {
        await tester.pumpWidget(const SizedBox());
        await show(tester, account: account);
        final row = find.text('Fühl mal bei der Monstera, ob die Erde trocken ist.');
        await tester.ensureVisible(row);
        await tester.pump(const Duration(milliseconds: 420));
        await tester.tap(find.text('Ansehen'));
        await settle(tester);
        await tester.ensureVisible(find.bySemanticsLabel('Pflanze anlegen'));
        await tester.tap(find.bySemanticsLabel('Pflanze anlegen'));
        await settle(tester);
        expect(find.text('Neue Pflanze'), findsOneWidget);
        expect(find.text('Mit Foto bestimmen'), account == null ? findsNothing : findsOneWidget);
      }
    });

    testWidgets('Wecker steht in der Leiste, nicht mehr in den Einstellungen', (tester) async {
      phone(tester);
      await seed(tester);
      await show(tester);
      await go(tester, 'Mehr');
      await openTile(tester, 'Einstellungen');
      expect(find.descendant(of: find.byType(SettingsScreen), matching: find.text('Wecker')), findsNothing);
      await tester.tap(find.byType(BackButton));
      await settle(tester);
      await go(tester, 'Wecker');
      expect(
        find.descendant(of: find.byType(WakeScreen), matching: find.textContaining('Noch keine Wecker.')),
        findsOneWidget,
      );
    });

    testWidgets('jede Kachel öffnet ihre Seite über der Leiste', (tester) async {
      phone(tester, height: 3400);
      await seed(tester);
      await tester.runAsync(
        () => db.savePrefs(
          const SettingsCompanion(
            apptsOn: Value(true),
            activitiesOn: Value(true),
            questionnairesOn: Value(true),
            signsOn: Value(true),
          ),
        ),
      );
      await show(tester);
      await go(tester, 'Mehr');
      for (final (name, page) in [
        ('Medikamente', MedsScreen),
        ('Fragebögen', BoegenScreen),
        ('Termine', AppointmentsScreen),
        ('Losgehen', TripsScreen),
        ('Woche planen', WeekPlanScreen),
        ('Besuch', VisitsScreen),
        ('Schlaf', SleepScreen),
        ('Geld', MoneyScreen),
        ('Sparen', SavingsScreen),
        ('Strom und Heizung', EnergyScreen),
        ('Ideen für heute', IdeasScreen),
        ('Geschenke', GiftsScreen),
        ('Auto', CarScreen),
        ('Kleiderschrank', WardrobeScreen),
        ('Pflanzen', PlantsScreen),
        ('Kühlschrank auf', FridgeScreen),
        ('Vorrat', StashScreen),
        ('Zimmer', MakeoverScreen),
        ('Wand', WallScreen),
        ('Einkaufsliste', ShoppingScreen),
        ('Mein Plan', MyPlanScreen),
        ('Wegfahren', JourneysScreen),
        (hutHeading, HutScreen),
        ('Bad', BathScreen),
        ('Etwas Neues', LearnScreen),
        ('Dein Monat', MonthScreen),
        ('Himmel', SkyScreen),
        ('Verlauf', HistoryScreen),
        ('Aktivitäten', ActivitiesScreen),
        ('Gesundheitsakte', HealthScreen),
        ('Hausapotheke', CabinetScreen),
        ('Hilfe', HelpScreen),
        ('Einstellungen', SettingsScreen),
      ]) {
        await openTile(tester, name);
        expect(find.byType(page), findsOneWidget, reason: name);
        expect(find.byType(SectionBar), findsNothing, reason: name);
        await tester.tap(find.byType(BackButton));
        await settle(tester);
        expect(find.byType(MoreScreen), findsOneWidget, reason: name);
      }
      await openTile(tester, 'Abend-Check');
      expect(find.byType(EveningCheck), findsOneWidget);
    });

    testWidgets('gewählt ist ink mit Pille, sonst ink-soft, ohne Akzentfarbe', (tester) async {
      await seed(tester);
      await show(tester);
      Color? word(String w) => tester.widget<Text>(point(w)).style!.color;
      expect(word('Heute'), Palette.light.ink);
      expect(word('Mehr'), Palette.light.inkSoft);
      await go(tester, 'Mehr');
      expect(word('Heute'), Palette.light.inkSoft);
      expect(word('Mehr'), Palette.light.ink);
      final symbols = tester.widgetList<Symbol>(
        find.descendant(of: find.byType(SectionBar), matching: find.byType(Symbol)),
      );
      expect(
        {
          for (final s in symbols) ...[s.ink, s.spark],
        },
        {Palette.light.ink, Palette.light.inkSoft, Palette.light.chip, Palette.light.ground},
      );
    });

    testWidgets('Zurück führt zu Heute, eine Unterseite geht vorher zu', (tester) async {
      await seed(tester);
      await show(tester);
      await go(tester, 'Mehr');
      await openTile(tester, 'Hilfe');
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(at(tester), Section.more);
      expect(await tester.binding.handlePopRoute(), isTrue);
      await settle(tester);
      expect(at(tester), Section.today);
      expect(tester.state<NavigatorState>(find.byType(Navigator)).canPop(), isFalse);
      expect(ModalRoute.of(tester.element(find.byType(TodayScreen)))!.popDisposition, RoutePopDisposition.bubble);
    });

    testWidgets('ein zweiter Tipp scrollt nach oben, ohne Bewegung sofort', (tester) async {
      await seed(tester, tasks: 30);
      await show(tester);
      double offset() => tester.state<ScrollableState>(find.byType(Scrollable).first).position.pixels;
      Future<void> down() async {
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -900));
        await tester.pumpAndSettle();
        expect(offset(), greaterThan(300));
      }

      await down();
      await tester.tap(point('Heute'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      expect(offset(), greaterThan(0));
      await tester.pumpAndSettle();
      expect(offset(), 0);

      tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
        disableAnimations: true,
      );
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      await tester.pumpAndSettle();
      await down();
      await tester.tap(point('Heute'));
      await tester.pump();
      expect(offset(), 0);
    });

    testWidgets('jede Seite behält ihre Stelle und lädt, sobald sie gewählt wird', (tester) async {
      await seed(tester, tasks: 30);
      await show(tester);
      expect(find.byType(AllTasksScreen, skipOffstage: false), findsNothing);
      await go(tester, 'Aufgaben');
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -700));
      await tester.pumpAndSettle();
      final before = tester.state<ScrollableState>(find.byType(Scrollable).first).position.pixels;
      expect(before, greaterThan(300));

      await go(tester, 'Heute');
      expect(tester.state<ScrollableState>(find.byType(Scrollable).first).position.pixels, 0);
      await go(tester, 'Mehr');
      await tester.scrollUntilVisible(tile('Abend-Check'), 200, scrollable: find.byType(Scrollable).first);
      expect(find.text('Heute noch offen'), findsOneWidget);
      // Stimmung steht nicht in db.changes
      await go(tester, 'Heute');
      await tester.runAsync(() => db.saveDayLog(today(), const DayLogDraft(mood: 3)));
      await go(tester, 'Mehr');
      expect(find.text('Eingetragen'), findsOneWidget);

      await go(tester, 'Aufgaben');
      expect(tester.state<ScrollableState>(find.byType(Scrollable).first).position.pixels, before);
    });

    testWidgets('Aufgaben und Wecker laden, sobald sie gewählt werden', (tester) async {
      await seed(tester);
      await show(tester);
      await go(tester, 'Aufgaben');
      await go(tester, 'Wecker');
      expect(find.text('Aus. Kein Wecker klingelt.'), findsOneWidget);
      await go(tester, 'Heute');
      // roh geschrieben, damit db.changes schweigt
      await tester.runAsync(() => db.customStatement("UPDATE tasks SET title = 'Altglas'"));
      await tester.runAsync(() => db.customStatement('UPDATE settings SET wake_on = 1'));
      await go(tester, 'Aufgaben');
      expect(find.widgetWithText(TrackRow, 'Altglas'), findsOneWidget);
      await go(tester, 'Wecker');
      expect(find.text('Aus. Kein Wecker klingelt.'), findsNothing);
    });

    for (final scale in [1.0, 1.3, 2.0]) {
      testWidgets('Wörter gleich groß, 48 dp und TalkBack bei ${(scale * 100).round()} %', (tester) async {
        phone(tester, scale: scale);
        final semantics = tester.ensureSemantics();
        await seed(tester);
        await tester.runAsync(() => db.savePrefs(const SettingsCompanion(foodOn: Value(true))));
        await show(tester);
        final words = [for (final s in Section.values) tester.widget<Text>(point(s.word))];
        final sizes = {for (final w in words) w.style!.fontSize!};
        expect(sizes, hasLength(1));
        expect(sizes.single, scale == 2 ? greaterThanOrEqualTo(18) : 12 * scale);
        final rects = [for (final s in Section.values) tester.getRect(point(s.word))];
        for (var i = 1; i < rects.length; i++) {
          expect(rects[i].left, greaterThan(rects[i - 1].right));
        }
        expect(rects.first.left, greaterThanOrEqualTo(0));
        expect(rects.last.right, lessThanOrEqualTo(360));
        for (final s in Section.values) {
          final node = find.semantics.byLabel('${s.word}, Punkt ${s.index + 1} von 5');
          expect(
            node.evaluate().single,
            isSemantics(isButton: true, hasTapAction: true, isSelected: s == Section.today),
          );
          expect(node.evaluate().single.rect.height, greaterThanOrEqualTo(48));
        }
        expect(tester.takeException(), isNull);
        semantics.dispose();
      });
    }

    testWidgets('fehlt vor dem Einrichten, beim Laden und auf dem Notbildschirm', (tester) async {
      await show(tester);
      expect(find.text('Fang klein an.'), findsOneWidget);
      expect(find.byType(SectionBar), findsNothing);
      await tester.tap(find.text('Ohne Vorlage starten'));
      await settle(tester);
      expect(find.byType(SectionBar), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(questionnairesOn: Value(true))));
      await show(tester, load: () async => throw StateError('kaputt'));
      expect(find.byType(CantOpenScreen), findsOneWidget);
      expect(find.byType(SectionBar), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(slowAfter);
    });
  });

  group('Snackbar', () {
    testWidgets('steht einmal, über Player und Leiste; Rückgängig geht nach einem Wechsel', (tester) async {
      phone(tester);
      final semantics = tester.ensureSemantics();
      await seed(tester, tasks: 2);
      await show(tester);
      await tester.tap(find.bySemanticsLabel('Aufgabe 1 abhaken').first);
      await settle(tester);
      expect(find.byType(SnackBar), findsOneWidget);
      final snack = tester.getRect(find.descendant(of: find.byType(SnackBar), matching: find.byType(Material)).first);
      expect(find.byType(MiniPlayer), findsOneWidget);
      expect(snack.bottom, lessThanOrEqualTo(tester.getRect(find.byType(MiniPlayer)).top));
      expect(
        tester.getRect(find.byType(MiniPlayer)).bottom,
        lessThanOrEqualTo(tester.getRect(find.byType(SectionBar)).top),
      );

      await go(tester, 'Aufgaben');
      expect(find.byType(MiniPlayer), findsNothing);
      expect(find.byType(SnackBar), findsOneWidget);
      expect(tester.getRect(find.text('Rückgängig')).bottom, lessThan(tester.getRect(find.byType(SectionBar)).top));
      expect((await tester.runAsync(db.liveCompletions))!, hasLength(1));
      await tester.tap(find.text('Rückgängig'));
      await settle(tester);
      expect((await tester.runAsync(db.liveCompletions))!, isEmpty);
      semantics.dispose();
    });
  });

  group('Heute im Hintergrund', () {
    final thirty = find.text('30 Tage geschafft.');

    testWidgets('ein Meilenstein wartet, bis Heute wieder gewählt ist', (tester) async {
      await seed(tester, since: 29);
      await show(tester);
      await go(tester, 'Wecker');
      final id = (await tester.runAsync(db.liveTasks))!.single.id;
      await tester.runAsync(() => db.complete(id, today(), 'Europe/Berlin'));
      await settle(tester);
      expect(thirty, findsNothing);
      await go(tester, 'Heute');
      await settle(tester);
      expect(thirty, findsOneWidget);
    });

    testWidgets('lädt nach, wenn eine Unterseite über ihm zugeht', (tester) async {
      phone(tester);
      await seed(tester, since: 29);
      await show(tester, hour: 19);
      expect(find.text('Wie war dein Tag?'), findsOneWidget);
      await go(tester, 'Mehr');
      await openTile(tester, 'Verlauf');
      // die Leiste wechselt unter der Seite, erst danach wird dort eingetragen
      notifier.tapped.add(null);
      await settle(tester);
      expect(find.byType(HistoryScreen), findsOneWidget);
      final id = (await tester.runAsync(db.liveTasks))!.single.id;
      await tester.runAsync(() async {
        await db.complete(id, today(), 'Europe/Berlin');
        await db.saveDayLog(today(), const DayLogDraft(mood: 3));
      });
      await settle(tester);
      expect(thirty, findsNothing);
      await tester.tap(find.byType(BackButton));
      await settle(tester);
      expect(at(tester), Section.today);
      expect(find.text('Wie war dein Tag?'), findsNothing);
      expect(thirty, findsOneWidget);
    });

    for (final from in ['Mehr', 'Verlauf']) {
      testWidgets('„Rückgängig“ zum Abend-Check aus „$from“ holt die Zeile auf Heute zurück', (tester) async {
        phone(tester);
        await seed(tester);
        await show(tester, hour: 19);
        await go(tester, 'Mehr');
        if (from == 'Verlauf') {
          await openTile(tester, 'Verlauf');
          await tester.tap(find.text('Heute eintragen'));
          await settle(tester);
        } else {
          await openTile(tester, 'Abend-Check');
        }
        await tester.tap(find.text('schwer').first);
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Fertig'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Fertig'));
        await settle(tester);
        if (from == 'Verlauf') {
          await tester.tap(find.byType(BackButton));
          await settle(tester);
        }
        await go(tester, 'Heute');
        expect(find.text('Wie war dein Tag?'), findsNothing);
        await tester.tap(find.text('Rückgängig'));
        await settle(tester);
        expect(find.text('Wie war dein Tag?'), findsOneWidget);
      });
    }

    testWidgets('verdeckt lädt „Mehr“ nicht mit, erst beim Wählen', (tester) async {
      phone(tester, height: 3400);
      await seed(tester);
      await show(tester);
      await go(tester, 'Mehr');
      String? appts() => tester.widget<MoreTile>(find.widgetWithText(MoreTile, 'Termine', skipOffstage: false)).status;
      expect(appts(), 'Aus');
      await go(tester, 'Heute');
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(apptsOn: Value(true))));
      await settle(tester);
      expect(appts(), 'Aus');
      await go(tester, 'Mehr');
      expect(appts(), 'Keine geplant');
    });

    testWidgets('neuer App-Tag: „Mehr“ und „Aufgaben“ laden mit', (tester) async {
      phone(tester, height: 3400);
      await seed(tester);
      final (one, two) = (await tester.runAsync(
        () async => (await loadToday(db, today(), boegen: forms), await loadToday(db, nextDay(today()), boegen: forms)),
      ))!;
      for (final (page, before, after) in [
        (
          (ValueNotifier<Today?> live) => MoreScreen(
            db: db,
            live: live,
            notifier: notifier,
            calendars: FakeCalendars(),
            unlocker: FakeUnlocker(),
            waker: waker,
            onWake: () {},
            onBack: () {},
            selected: true,
            boegen: forms,
          ) as Widget,
          'Aus',
          'Keine geplant',
        ),
        ((live) => AllTasksScreen(db: db, live: live, selected: true) as Widget, 'Aufgabe 1', 'Altglas'),
      ]) {
        final live = ValueNotifier<Today?>(one);
        addTearDown(live.dispose);
        await tester.pumpWidget(MaterialApp(theme: buildTheme(Brightness.light), home: page(live)));
        await settle(tester);
        expect(find.text(before), findsWidgets);
        expect(find.text(after), findsNothing);
        // roh geschrieben, damit db.changes schweigt
        await tester.runAsync(() async {
          await db.customStatement('UPDATE settings SET appts_on = 1');
          await db.customStatement("UPDATE tasks SET title = 'Altglas'");
        });
        await settle(tester);
        expect(find.text(after), findsNothing);
        live.value = two;
        await settle(tester);
        expect(find.text(after), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(() => db.customStatement("UPDATE tasks SET title = 'Aufgabe 1'"));
      }
    });

    testWidgets('verdeckt läuft nichts weiter, und weder Fokus noch TalkBack kommen hin', (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      const storage = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
      messenger.setMockMethodCallHandler(
        storage,
        (call) async => call.method == 'read' && (call.arguments as Map)['key'] == 'weather'
            ? jsonEncode({
                'on': true,
                'place': {'name': 'Göttingen', 'region': '', 'country': '', 'lat': 51.5, 'lon': 9.9},
                'sun': <Object>[],
              })
            : null,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
      final semantics = tester.ensureSemantics();
      await seed(tester);
      final weather = Weather(FakeWeather());
      await show(tester, weather: weather);
      await settle(tester);

      // nach dem Weglegen beginnt die Bewegung im Foto von vorn
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.binding.hasScheduledFrame, isTrue);

      await tester.tap(point('Wecker'));
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(tester.binding.hasScheduledFrame, isFalse);
      expect(find.byType(DayCover, skipOffstage: false), findsOneWidget);
      expect(find.semantics.byLabel(RegExp('Aufgabe 1')).evaluate(), isEmpty);
      for (var i = 0; i < 12; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        final on = FocusManager.instance.primaryFocus!.context!;
        expect(on.findAncestorWidgetOfExactType<TodayScreen>(), isNull);
      }
      semantics.dispose();
      await tester.pumpWidget(const SizedBox());
      weather.dispose();
    });
  });

  group('Benachrichtigung', () {
    testWidgets('wechselt zu Heute und öffnet dann das Sheet, auch über einer Unterseite', (tester) async {
      await seed(tester);
      await show(tester);
      await go(tester, 'Mehr');
      await openTile(tester, 'Hilfe');
      notifier.tapped.add(eveningPayload);
      await settle(tester);
      expect(find.byType(TokenSheet), findsOneWidget);
      expect(find.byType(HelpScreen), findsOneWidget);
      await tester.binding.handlePopRoute();
      await settle(tester);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(at(tester), Section.today);
    });

    testWidgets('ohne Payload geht es auch zu Heute', (tester) async {
      await seed(tester);
      await show(tester);
      await go(tester, 'Wecker');
      notifier.tapped.add(null);
      await settle(tester);
      expect(at(tester), Section.today);
      expect(find.byType(TokenSheet), findsNothing);
    });

    testWidgets('Kaltstart über den Abendhinweis steht auf Heute', (tester) async {
      await seed(tester);
      await show(tester, launch: eveningPayload);
      expect(find.byType(TokenSheet), findsOneWidget);
      expect(at(tester), Section.today);
    });
  });

  group('Mehr', () {
    String? status(WidgetTester tester, String name) => tester.widget<MoreTile>(tile(name)).status;
    bool due(WidgetTester tester, String name) => tester.widget<MoreTile>(tile(name)).due;

    Future<Ways> map(WidgetTester tester, {FakeWalker? walker}) async {
      final ways = (await tester.runAsync(() async => Ways(db, walker ?? FakeWalker())))!;
      addTearDown(ways.dispose);
      return ways;
    }

    testWidgets('Deine Wege: Kachel zeigt die laufende Aufnahme, danach den Weg', (tester) async {
      phone(tester, height: 3400);
      await seed(tester);
      final walker = FakeWalker();
      final ways = await map(tester, walker: walker);
      await tester.runAsync(() => ways.setOn(true));
      await show(tester, ways: ways);
      await go(tester, 'Mehr');
      expect(status(tester, mapHeading), 'Noch kein Weg');
      await openTile(tester, mapHeading);
      await tester.tap(find.text('Weg merken'));
      await settle(tester);
      expect(walker.now, isNotNull);
      await tester.tap(find.byType(BackButton));
      await settle(tester);
      expect(status(tester, mapHeading), 'Dein Weg wird gemerkt');
      walker.end();
      final walk = NewWalk(startedMs: berlin(today(), 6).millisecondsSinceEpoch, line: '[[[0.01,0.02],[0.01,0.0204]]]');
      await tester.runAsync(() => db.addWalk('w', walk));
      // Ende und neue Zeile laden „Mehr“ zweimal hintereinander
      for (var i = 0; i < 10 && status(tester, mapHeading) == 'Dein Weg wird gemerkt'; i++) {
        await settle(tester);
      }
      expect((status(tester, mapHeading), due(tester, mapHeading)), ('Hier warst du schon', false));
    });

    testWidgets('Deine Wege: endet die Aufnahme ohne Linie, steht „Dein Weg wird gemerkt“ nicht mehr da', (
      tester,
    ) async {
      phone(tester, height: 3400);
      await seed(tester);
      final walker = FakeWalker()..now = 'a';
      final ways = await map(tester, walker: walker);
      await tester.runAsync(() => ways.setOn(true));
      await show(tester, ways: ways);
      await go(tester, 'Mehr');
      expect(status(tester, mapHeading), 'Dein Weg wird gemerkt');
      walker
        ..end()
        ..told.add(null);
      await settle(tester);
      expect(status(tester, mapHeading), 'Noch kein Weg');
      expect(await tester.runAsync(() => db.select(db.walks).get()), isEmpty);
    });

    // bei 200 % steht alles untereinander, sonst in zwei Spalten
    for (final (brightness, scale) in [(Brightness.light, 1.0), (Brightness.dark, 1.0), (Brightness.light, 2.0)]) {
      for (final whole in [true, false]) {
        final look = '${whole ? 'alles an' : 'ohne Therapie und Wege'}, ${brightness.name}, ${(scale * 100).round()} %';
        testWidgets('Überschriften und Reihenfolge: $look', (tester) async {
          phone(tester, scale: scale, height: 5400);
          final semantics = tester.ensureSemantics();
          await tester.runAsync(() async {
            await db.close();
            db = AppDb(NativeDatabase.memory());
          });
          await seed(tester);
          await tester.runAsync(
            () => db.savePrefs(
              SettingsCompanion(
                sessionOn: Value(whole),
                homeworkOn: Value(whole),
                situationsOn: Value(whole),
                ratingsOn: Value(whole),
                dbtOn: Value(whole),
                activitiesOn: const Value(true),
                questionnairesOn: const Value(true),
                questionnaires: const Value('["who5"]'),
              ),
            ),
          );
          await tester.runAsync(() async => db.setMedsOn(true, await db.today()));
          await show(tester, ways: whole ? await map(tester) : null, brightness: brightness, hour: 12);
          await go(tester, 'Mehr');
          final groups = {
            'Zuhause': [
              'Woche planen',
              'Einkaufsliste',
              'Kühlschrank auf',
              'Vorrat',
              'Preise',
              'Geld',
              'Strom und Heizung',
              'Sparen',
              'Pflanzen',
              'Kleiderschrank',
              'Zimmer',
              'Wand',
            ],
            'Unterwegs und Leute': [
              'Losgehen',
              'Ausflug',
              'Wegfahren',
              if (whole) 'Deine Wege',
              'Bergtour',
              'Hütte',
              'Besuch',
              'Geschenke',
              'Auto',
            ],
            'Für dich': [
              'Ideen für heute',
              'Aktivitäten',
              'Heute Abend',
              'Filmregal',
              'Etwas Neues',
              'Dein Monat',
              'Himmel',
              'Verlauf',
            ],
            'Gesundheit': [
              'Medikamente',
              'Abend-Check',
              'Termine',
              if (whole) 'Therapie',
              'Fragebögen',
              'Schlaf',
              'Bad',
              'Puls und Bewegung',
              'Mein Plan',
              'Gesundheitsakte',
              'Hausapotheke',
            ],
            'App': ['Hilfe', 'Einstellungen'],
          };
          final shown = find.descendant(
            of: find.byType(MoreScreen),
            matching: find.byWidgetPredicate((w) => w is Heading || w is MoreTile),
          );
          expect(
            [for (final w in tester.widgetList(shown)) w is Heading ? w.text : (w as MoreTile).name],
            [
              'Frag Kriegich',
              for (final MapEntry(key: group, value: names) in groups.entries) ...[group, ...names],
            ],
          );

          for (final MapEntry(key: group, value: names) in groups.entries) {
            expect(tester.getSemantics(find.text(group)), isSemantics(label: group, isHeader: true));
            // an beiden Rändern liegen die Kacheln lückenlos untereinander
            final rects = [for (final name in names) tester.getRect(tile(name))];
            final edges = [
              [
                for (final r in rects)
                  if (r.left == 16) r,
              ],
              [
                for (final r in rects)
                  if (r.right == 344) r,
              ],
            ];
            for (final side in edges) {
              expect(side.first.top, greaterThan(tester.getRect(find.text(group)).bottom), reason: group);
              for (var i = 1; i < side.length; i++) {
                expect(side[i].top - side[i - 1].bottom, moreOrLessEquals(10), reason: '$group, Reihe $i');
              }
            }
            expect(edges.first.first.top, edges.last.first.top, reason: group);
            expect(edges.first.last.bottom, moreOrLessEquals(edges.last.last.bottom), reason: group);
          }
          await expectLater(tester, meetsGuideline(textContrastGuideline));
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await takePicture(tester, 'mehr-${whole ? 'alles' : 'ohne'}-${brightness.name}-$scale');
          expect(tester.takeException(), isNull);
          semantics.dispose();
        });
      }
    }

    for (final scale in [1.0, 1.09, 1.3, 2.0]) {
      testWidgets('lange Stände stehen ganz da: ${(scale * 100).round()} %', (tester) async {
        phone(tester, scale: scale, height: 6000);
        await seed(tester);
        final date = DateTime.parse(daysBefore(today(), -5));
        await tester.runAsync(() async {
          await db.savePrefs(const SettingsCompanion(giftsOn: Value(true), apptsOn: Value(true)));
          await db.saveGiftPerson(
            GiftPeopleCompanion(
              name: const Value('Oma Wilhelmine'),
              birthMonth: Value(date.month),
              birthDay: Value(date.day),
            ),
          );
          await db.saveAppointment(title: 'Blutabnahme beim Hausarzt', at: berlin(today(), 14), kind: ApptKind.other);
        });
        await show(tester);
        await go(tester, 'Mehr');
        expect(status(tester, 'Geschenke'), startsWith('Oma Wilhelmine hat am'));
        for (final text in tester.renderObjectList<RenderParagraph>(
          find.descendant(of: find.byType(MoreTile), matching: find.byType(RichText)),
        )) {
          expect(text.didExceedMaxLines, isFalse, reason: text.text.toPlainText());
        }
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('frisch angelegt steht keine Kachel auf „Aus“, Heute und Abend-Check laufen auch bei 200 %', (
      tester,
    ) async {
      phone(tester, scale: 2);
      await tester.runAsync(() async {
        await db.close();
        db = AppDb(NativeDatabase.memory());
      });
      await seed(tester);
      await show(tester, hour: 19);
      expect(find.byType(TodayScreen), findsOneWidget);
      await go(tester, 'Mehr');
      expect(find.byType(MoreTile), findsWidgets);
      for (final t in tester.widgetList<MoreTile>(find.byType(MoreTile, skipOffstage: false))) {
        expect(t.status, isNot('Aus'), reason: t.name);
      }
      await openTile(tester, 'Abend-Check');
      expect(find.text('Fertig'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('ist alles aus, stehen die Kacheln mit „Aus“ da', (tester) async {
      phone(tester, height: 3400);
      await seed(tester);
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(moodOn: Value(false), sleepOn: Value(false)));
        await db.setMedsOn(false, today());
      });
      await show(tester, ways: await map(tester));
      await go(tester, 'Mehr');
      for (final name in [
        'Medikamente',
        'Abend-Check',
        'Termine',
        'Losgehen',
        'Woche planen',
        'Besuch',
        'Schlaf',
        'Geld',
        'Sparen',
        'Strom und Heizung',
        'Ideen für heute',
        'Geschenke',
        'Auto',
        'Kleiderschrank',
        'Pflanzen',
        'Kühlschrank auf',
        'Vorrat',
        'Zimmer',
        'Einkaufsliste',
        'Wegfahren',
        'Bad',
        'Etwas Neues',
        'Dein Monat',
        'Himmel',
        mapHeading,
        hutHeading,
        'Aktivitäten',
        'Gesundheitsakte',
        'Hausapotheke',
      ]) {
        expect(status(tester, name), 'Aus', reason: name);
        expect(due(tester, name), isFalse, reason: name);
      }
      for (final name in ['Fragebögen', 'Therapie', 'Mein Plan']) {
        expect(tile(name), findsNothing, reason: name);
      }
      expect(status(tester, 'Verlauf'), 'Letzte 30 Tage');
      expect(status(tester, 'Hilfe'), 'Nummern und Pause');
      expect(status(tester, 'Einstellungen'), 'Alles eingerichtet');
    });

    testWidgets('hinter jeder Kachel mit „Aus“ steht ihr Schalter', (tester) async {
      phone(tester, height: 3400);
      addTearDown((Keystore()..plugIn()).unplug);
      await seed(tester);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(sleepOn: Value(false))));
      await show(tester, ways: await map(tester));
      await go(tester, 'Mehr');
      // hängt am Datum, die Wörter selbst prüft sky_screen_test
      final prefs = (await tester.runAsync(db.prefs))!;
      final sky = skyShort(skyNight(ask: skyAsk(prefs, null, berlin(today(), 7))));
      for (final (name, row, now) in [
        ('Medikamente', 'Medikamente in Kriegich', 'Noch keine'),
        ('Termine', 'Termine', 'Keine geplant'),
        ('Losgehen', 'Losgehen', 'Nichts geplant'),
        ('Ausflug', 'Ausflug', 'Nichts geplant'),
        ('Woche planen', 'Woche planen', 'Noch kein Plan'),
        ('Besuch', 'Besuch', 'Nichts geplant'),
        ('Schlaf', 'Schlafprogramm', 'Nicht angefangen'),
        ('Geld', 'Geld', 'Noch kein Stand'),
        ('Sparen', 'Sparen', 'Noch kein Wunsch'),
        ('Strom und Heizung', 'Strom und Heizung', 'Noch kein Zähler'),
        ('Ideen für heute', 'Ideen für heute', 'Noch keine'),
        ('Geschenke', 'Geschenke', 'Noch niemand eingetragen'),
        ('Auto', 'Auto', 'Noch nichts eingetragen'),
        ('Kleiderschrank', 'Kleiderschrank', 'Noch keine Sachen'),
        ('Pflanzen', 'Pflanzen', 'Noch keine'),
        ('Vorrat', 'Vorrat', 'Noch leer'),
        ('Zimmer', 'Zimmer', 'Kleine Ideen für jeden Raum'),
        ('Einkaufsliste', 'Essen', 'Nichts offen'),
        // erst danach, ohne Essen steht hier dessen Schalter
        ('Kühlschrank auf', 'Kühlschrank auf', 'Was geht heute?'),
        ('Wegfahren', 'Wegfahren', 'Nichts geplant'),
        ('Bad', 'Bad', 'So viel, wie heute geht'),
        (tvHeading, tvHeading, 'Nicht verbunden'),
        ('Etwas Neues', 'Etwas Neues', 'Such dir ein Thema'),
        ('Dein Monat', 'Dein Monat', 'Wird gerade gefüllt'),
        ('Himmel', 'Himmel', sky),
        (mapHeading, mapHeading, 'Noch kein Weg'),
        (hutHeading, hutHeading, bareHut),
        ('Aktivitäten', 'Aktivitäten', 'Was dir guttut'),
        ('Gesundheitsakte', 'Gesundheitsakte', 'Noch leer'),
        ('Hausapotheke', 'Hausapotheke', 'Noch leer'),
      ]) {
        expect(status(tester, name), 'Aus', reason: name);
        await openTile(tester, name);
        await tester.tap(find.widgetWithText(SwitchListTile, row));
        await settle(tester);
        await tester.tap(find.byType(BackButton));
        await settle(tester);
        expect(status(tester, name), now, reason: name);
      }
      // derselbe Schalter wie „Heute Abend“
      expect(status(tester, shelfHeading), 'Nicht verbunden');
    });

    testWidgets('Fragebögen und „Mein Plan“ stehen erst da, wenn sie unter „Bereiche“ an sind', (tester) async {
      phone(tester, height: 5400);
      await seed(tester);
      await show(tester);
      await go(tester, 'Mehr');
      for (final (name, now) in [('Fragebögen', 'Wohlbefinden ist dran'), ('Mein Plan', 'Noch leer')]) {
        expect(tile(name), findsNothing, reason: name);
        await openTile(tester, 'Einstellungen');
        await tester.tap(find.text('Bereiche'));
        await settle(tester);
        await tester.tap(find.widgetWithText(SwitchListTile, name));
        await settle(tester);
        await tester.tap(find.byType(BackButton));
        await settle(tester);
        await tester.tap(find.byType(BackButton));
        await settle(tester);
        expect(status(tester, name), now, reason: name);
      }
    });

    testWidgets('ohne beigelegte Bögen steht nichts von Fragebögen da', (tester) async {
      phone(tester, height: 5400);
      await tester.runAsync(() async {
        await db.close();
        db = AppDb(NativeDatabase.memory());
      });
      await seed(tester);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(questionnairesOn: Value(true))));
      await show(tester, load: () async => const []);
      expect(find.textContaining('Fragebogen'), findsNothing);
      await go(tester, 'Mehr');
      expect(tile('Gesundheitsakte'), findsOneWidget);
      expect(tile('Fragebögen'), findsNothing);
      await openTile(tester, 'Einstellungen');
      await tester.tap(find.text('Bereiche'));
      await settle(tester);
      expect(find.widgetWithText(SwitchListTile, 'Medikamente in Kriegich'), findsOneWidget);
      expect(find.widgetWithText(SwitchListTile, 'Fragebögen'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('gibt es den ausgefüllten Bogen nicht mehr, laden „Heute“ und „Mehr“ trotzdem', (tester) async {
      phone(tester, height: 5400);
      await seed(tester, since: 5);
      await tester.runAsync(() async {
        await db.savePrefs(
          const SettingsCompanion(questionnairesOn: Value(true), questionnaires: Value('["weg","gad7"]')),
        );
        for (final id in ['weg', 'gad7']) {
          await db
              .into(db.questionnaireAnswers)
              .insert(
                QuestionnaireAnswersCompanion.insert(
                  id: newId(),
                  bogenId: id,
                  version: 1,
                  day: daysBefore(today(), 30),
                  at: DateTime.now(),
                  answers: '{"1":2}',
                  complete: true,
                  updatedAt: DateTime.now(),
                ),
              );
        }
      });
      await show(tester, hour: 12);
      expect(find.text('Ein Fragebogen ist dran.'), findsOneWidget);
      await go(tester, 'Mehr');
      expect(status(tester, 'Fragebögen'), 'Angst ist dran');

      await tester.pumpWidget(const SizedBox());
      await show(tester, hour: 12, load: () async => const []);
      expect(find.byType(TodayScreen), findsOneWidget);
      expect(find.text('Ein Fragebogen ist dran.'), findsNothing);
      await go(tester, 'Mehr');
      expect(status(tester, 'Medikamente'), 'Aus');
      expect(tile('Fragebögen'), findsNothing);
      expect(await tester.runAsync(db.liveAnswers), hasLength(2));
      expect(tester.takeException(), isNull);
    });

    testWidgets('Abend-Check aus öffnet „Bereiche“, danach das Sheet', (tester) async {
      phone(tester, height: 5400);
      await seed(tester);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(moodOn: Value(false), sleepOn: Value(false))));
      await show(tester);
      await go(tester, 'Mehr');
      expect(status(tester, 'Abend-Check'), 'Aus');
      await openTile(tester, 'Abend-Check');
      expect(find.byType(AreasScreen), findsOneWidget);
      await tester.tap(find.text('Stimmung'));
      await settle(tester);
      await tester.tap(find.byType(BackButton));
      await settle(tester);
      expect(status(tester, 'Abend-Check'), 'Heute noch offen');
      await openTile(tester, 'Abend-Check');
      expect(find.byType(EveningCheck), findsOneWidget);
    });

    testWidgets('Medikamente: nächste, noch offen, genommen', (tester) async {
      phone(tester, height: 3400);
      await seed(tester);
      late String id;
      await tester.runAsync(() async {
        await db.setMedsOn(true, today());
      });
      await show(tester, hour: 7);
      await go(tester, 'Mehr');
      expect(status(tester, 'Medikamente'), 'Noch keine');
      await tester.runAsync(() async {
        id = await db.saveMed(
          MedsCompanion(
            name: const Value('Metoprolol'),
            dose: const Value(''),
            perIntake: const Value(1),
            warnDays: const Value(7),
            startDay: Value(today()),
          ),
          [8 * 60, 30],
        );
      });
      await settle(tester);
      expect(status(tester, 'Medikamente'), 'Nächste um 08:00');
      expect(due(tester, 'Medikamente'), isFalse);

      await tester.pumpWidget(const SizedBox());
      await show(tester, hour: 9);
      await go(tester, 'Mehr');
      expect(status(tester, 'Medikamente'), 'Noch offen: 08:00');
      expect(due(tester, 'Medikamente'), isTrue);

      // 00:30 gehört zum Ende des App-Tags und ist um 9 Uhr noch nicht dran
      await tester.runAsync(() => db.take(id, today(), 8 * 60, 1));
      await settle(tester);
      expect(status(tester, 'Medikamente'), 'Nächste um 00:30');
      expect(due(tester, 'Medikamente'), isFalse);
      await tester.runAsync(() => db.take(id, today(), 30, 1));
      await settle(tester);
      expect(status(tester, 'Medikamente'), 'Für heute genommen');

      // addCount nimmt die echte Uhr, nach 9 Uhr läge die Zählung für die App in der Zukunft
      final counted = berlin(today(), 8);
      await tester.runAsync(
        () => db
            .into(db.medCounts)
            .insert(
              MedCountsCompanion.insert(id: newId(), medId: id, amount: 3, countedAt: counted, updatedAt: counted),
            ),
      );
      await settle(tester);
      expect(status(tester, 'Medikamente'), 'Für heute genommen, Bestand knapp');
    });

    testWidgets('Einstellungen sagt, wenn einem gestellten Wecker ein Recht fehlt', (tester) async {
      phone(tester, height: 3400);
      await seed(tester);
      waker.camera = false;
      await show(tester);
      await go(tester, 'Mehr');
      expect(status(tester, 'Einstellungen'), 'Alles eingerichtet');
      late String id;
      await tester.runAsync(() async {
        final kettle = await db.saveTarget(
          name: 'Wasserkocher',
          refs: [
            for (var i = 0; i < 3; i++)
              RefDraft(
                id: newId(),
                thumbPath: 'wake/thumbs/$i.jpg',
                embedding: Float32List.fromList([i.toDouble(), 1, 2]),
                model: 'mnv2-1',
              ),
          ],
          threshold: 0.7,
        );
        id = await db.saveAlarm(
          AlarmsCompanion(timeMin: const Value(390), weekdays: const Value(31), targetId: Value(kettle)),
        );
      });
      await settle(tester);
      expect(status(tester, 'Einstellungen'), 'Recht fehlt, siehe „Wecker“');
      await tester.runAsync(() => db.saveAlarm(AlarmsCompanion(id: Value(id), on: const Value(false))));
      await settle(tester);
      expect(status(tester, 'Einstellungen'), 'Alles eingerichtet');
    });

    testWidgets('Farbe nur, solange Heute dasselbe vorschlägt', (tester) async {
      phone(tester, height: 3400);
      await seed(tester);
      await tester.runAsync(
        () => db.savePrefs(const SettingsCompanion(questionnairesOn: Value(true), questionnaires: Value('["phq9"]'))),
      );
      await show(tester, hour: 12);
      await go(tester, 'Mehr');
      expect(status(tester, 'Fragebögen'), 'Depression ist dran');
      expect(due(tester, 'Fragebögen'), isTrue);
      expect(due(tester, 'Abend-Check'), isFalse);
      Color? ground(String name) =>
          tester.widget<Material>(find.descendant(of: tile(name), matching: find.byType(Material)).first).color;
      expect(ground('Fragebögen'), Palette.light.player);
      expect(ground('Abend-Check'), Palette.light.chip);

      await tester.runAsync(() => db.dismissHint(today(), 'q-row'));
      await tester.pumpWidget(const SizedBox());
      await show(tester, hour: 19);
      await go(tester, 'Mehr');
      expect(status(tester, 'Fragebögen'), 'Depression ist dran');
      expect(due(tester, 'Fragebögen'), isFalse);
      expect(status(tester, 'Abend-Check'), 'Heute noch offen');
      expect(due(tester, 'Abend-Check'), isTrue);
    });

    testWidgets('Therapie steht nur mit einem ihrer Schalter da, das Raster bleibt ohne Lücke', (tester) async {
      phone(tester, height: 3400);
      await seed(tester);
      await tester.runAsync(
        () => db.savePrefs(
          const SettingsCompanion(sessionOn: Value(true), questionnairesOn: Value(true), signsOn: Value(true)),
        ),
      );
      await show(tester);
      await go(tester, 'Mehr');
      // ohne Termine gibt es keine Stunde
      expect(tile('Therapie'), findsNothing);

      const others = [
        'Medikamente',
        'Abend-Check',
        'Termine',
        'Losgehen',
        'Woche planen',
        'Besuch',
        'Schlaf',
        'Geld',
        'Sparen',
        'Ideen für heute',
        'Geschenke',
        'Auto',
        'Kleiderschrank',
        'Pflanzen',
        'Kühlschrank auf',
        'Vorrat',
        'Zimmer',
        'Wand',
        'Einkaufsliste',
        'Mein Plan',
        'Wegfahren',
        'Hütte',
        'Bad',
        'Etwas Neues',
        'Dein Monat',
        'Verlauf',
        'Aktivitäten',
        'Gesundheitsakte',
        'Hilfe',
        'Einstellungen',
      ];
      Map<String, Rect> places() => {for (final name in others) name: tester.getRect(tile(name))};
      final before = places();
      final forms = tester.getRect(tile('Fragebögen'));
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(situationsOn: Value(true))));
      await settle(tester);
      final (left, right) = (tester.getRect(tile('Therapie')), tester.getRect(tile('Fragebögen')));
      expect((left.topLeft, right.topRight), (forms.topLeft, forms.topRight));
      expect(right.left - left.right, 10);
      expect((left.top, left.right), (right.top, before['Abend-Check']!.right));
      // zu zweit ist die Reihe etwas niedriger als die breite Kachel allein
      final up = left.bottom - forms.bottom;
      expect(places(), {
        for (final MapEntry(key: name, value: at) in before.entries)
          name: at.top < forms.top ? at : at.shift(Offset(0, up)),
      });

      expect(status(tester, 'Therapie'), 'Für deine Stunden');
      expect(due(tester, 'Therapie'), isFalse);
      await openTile(tester, 'Therapie');
      expect(find.byType(TherapyScreen), findsOneWidget);
    });

    testWidgets('Therapie trägt Farbe, solange Heute nach der Stunde fragt', (tester) async {
      phone(tester, height: 3400);
      await seed(tester);
      final appt = (await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(apptsOn: Value(true), sessionOn: Value(true)));
        return db.saveAppointment(title: 'Frau Kranz', at: berlin(today(), 14), kind: ApptKind.therapy);
      }))!;
      await show(tester, hour: 13);
      await go(tester, 'Mehr');
      expect((status(tester, 'Therapie'), due(tester, 'Therapie')), ('Für deine Stunden', false));

      await tester.pumpWidget(const SizedBox());
      await show(tester, hour: 16);
      await go(tester, 'Mehr');
      expect((status(tester, 'Therapie'), due(tester, 'Therapie')), ('Rückblick noch offen', true));
      await tester.runAsync(() => db.dismissHint(today(), 'session-row:$appt'));
      await settle(tester);
      expect((status(tester, 'Therapie'), due(tester, 'Therapie')), ('Rückblick noch offen', false));
      await tester.runAsync(() => db.saveSessionReview(appt, overall: 4));
      await settle(tester);
      expect(status(tester, 'Therapie'), 'Für deine Stunden');
    });

    testWidgets('Abend-Check steht nach dem Eintragen und nach „Rückgängig“ sofort richtig da', (tester) async {
      phone(tester, height: 3400);
      await seed(tester);
      await show(tester);
      await go(tester, 'Mehr');
      final blank = (await tester.runAsync(() => db.saveDayLog(today(), const DayLogDraft(mood: 3))))!;
      await settle(tester);
      expect(status(tester, 'Abend-Check'), 'Eingetragen');
      await tester.runAsync(() => db.restoreDayLog(today(), blank));
      await settle(tester);
      expect(status(tester, 'Abend-Check'), 'Heute noch offen');
    });

    testWidgets('Abend-Check nur mit Konsum oder Bewertung: offen, dann eingetragen, nie gefärbt', (tester) async {
      phone(tester, height: 3400);
      await seed(tester);
      final walk = (await tester.runAsync(() async {
        await db.savePrefs(
          const SettingsCompanion(moodOn: Value(false), sleepOn: Value(false), consumptionOn: Value(true)),
        );
        return db.startActivity(await db.addActivity('Spazieren'), 2);
      }))!;
      await show(tester, hour: 19);
      await go(tester, 'Mehr');
      expect((status(tester, 'Abend-Check'), due(tester, 'Abend-Check')), ('Heute noch offen', false));
      await tester.runAsync(() => db.saveDayLog(today(), const DayLogDraft(consumption: {Substance.caffeine: 2})));
      await settle(tester);
      expect(status(tester, 'Abend-Check'), 'Eingetragen');

      await tester.runAsync(
        () => db.savePrefs(const SettingsCompanion(consumptionOn: Value(false), ratingsOn: Value(true))),
      );
      await settle(tester);
      expect(status(tester, 'Abend-Check'), 'Heute noch offen');
      await tester.runAsync(() => db.rate(Rated(logId: walk), (mastery: 5, pleasure: null)));
      await settle(tester);
      expect(status(tester, 'Abend-Check'), 'Eingetragen');
      await openTile(tester, 'Abend-Check');
      expect(find.byType(EveningCheck), findsOneWidget);
    });

    testWidgets('Losgehen und Geld tragen Farbe, solange Heute dasselbe zeigt', (tester) async {
      phone(tester, height: 3400);
      await seed(tester);
      final trip = (await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(tripsOn: Value(true), moneyOn: Value(true)));
        await db.saveTrip(
          TripsCompanion(
            title: const Value('Bahnhof'),
            at: Value(DateTime.parse('${nextDay(today())}T10:00')),
            wayMin: const Value(30),
            readyMin: const Value(45),
            breakfastMin: const Value(0),
            bufferMin: const Value(5),
            items: Value(packJson(const [])),
          ),
        );
        await db.saveMoneyItem(
          MoneyItemsCompanion(
            title: const Value('Handyvertrag'),
            cents: const Value(2000),
            flow: const Value(MoneyFlow.cost),
            anchorDay: Value(today()),
            termEnd: Value(daysBefore(today(), -40)),
            noticeCount: const Value(4),
            noticeUnit: const Value(NoticeUnit.weeks),
            renewMonths: const Value(12),
          ),
        );
        return (await db.lastTrips()).single.id;
      }))!;
      await show(tester, hour: 19);
      await go(tester, 'Mehr');
      expect((status(tester, 'Losgehen'), due(tester, 'Losgehen')), ('Morgen los um 09:25', true));
      expect(due(tester, 'Geld'), isTrue);
      expect(status(tester, 'Geld'), startsWith('Frist bis'));
      expect(status(tester, 'Geld'), isNot(contains('Handyvertrag')));
      await tester.runAsync(() => db.dismissHint(today(), tripRowKey(trip)));
      await settle(tester);
      expect((status(tester, 'Losgehen'), due(tester, 'Losgehen')), ('Morgen los um 09:25', false));
    });

    testWidgets('Frag Kriegich: der Hilfe-Knopf öffnet die Hilfe, jede Fundstelle ihre Seite', (tester) async {
      phone(tester, height: 3400);
      await seed(tester);
      final now = DateTime.now();
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(askOn: Value(true)));
        await db
            .into(db.dishes)
            .insert(
              DishesCompanion.insert(id: 'gericht', name: 'Lasagne', effort: Effort.values.first, updatedAt: now),
            );
        await db
            .into(db.receipts)
            .insert(
              ReceiptsCompanion.insert(
                id: 'bon',
                shop: 'Markt',
                shopKey: 'markt',
                day: today(),
                totalCents: 100,
                updatedAt: now,
              ),
            );
        await db
            .into(db.journeys)
            .insert(JourneysCompanion.insert(id: 'reise', startDay: today(), endDay: today(), updatedAt: now));
      });
      await show(tester, ways: await map(tester));
      expect(find.text(askHeading), findsNothing);
      await go(tester, 'Mehr');
      expect((status(tester, askHeading), due(tester, askHeading)), (askState, false));
      await openTile(tester, askHeading);
      await tester.tap(find.text(helpKnob));
      await settle(tester);
      expect(find.byType(HelpScreen), findsOne);
      await tester.binding.handlePopRoute();
      await settle(tester);

      final open = tester.widget<AskScreen>(find.byType(AskScreen)).open;
      for (final page in AskPage.values.where((p) => p != AskPage.wake)) {
        final id = switch (page) {
          AskPage.dish => 'gericht',
          AskPage.receipt => 'bon',
          AskPage.journey => 'reise',
          _ => null,
        };
        open((page: page, id: id, day: today()));
        await settle(tester);
        expect(tester.takeException(), isNull, reason: page.name);
        expect(find.byType(AskScreen), findsNothing, reason: page.name);
        await tester.binding.handlePopRoute();
        await settle(tester);
        expect(find.byType(AskScreen), findsOne, reason: page.name);
      }
      open((page: AskPage.wake, id: null, day: null));
      await settle(tester);
      expect(at(tester), Section.wake);
    });

    testWidgets('Geschenke tragen Farbe, bis Mika ablehnt, Ideen nie', (tester) async {
      phone(tester, height: 3400);
      await seed(tester);
      final feast = daysBefore(today(), -5);
      final mama = await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(giftsOn: Value(true), ideasOn: Value(true)));
        final date = DateTime.parse(feast);
        return db.saveGiftPerson(
          GiftPeopleCompanion(name: const Value('Mama'), birthMonth: Value(date.month), birthDay: Value(date.day)),
        );
      });
      await show(tester);
      await go(tester, 'Mehr');
      final line = 'Mama hat am ${dayAndMonth(feast)} Geburtstag';
      expect((status(tester, 'Geschenke'), due(tester, 'Geschenke')), (line, true));
      expect((status(tester, 'Ideen für heute'), due(tester, 'Ideen für heute')), ('Noch keine', false));
      await tester.runAsync(() => db.quietGifts([mama!], feast));
      await settle(tester);
      expect((status(tester, 'Geschenke'), due(tester, 'Geschenke')), (line, false));
    });

    testWidgets('Pflanzen und Akte tragen Farbe, bis Mika ablehnt oder „Später“ tippt', (tester) async {
      phone(tester, height: 3400);
      await seed(tester);
      final day = today();
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(plantsOn: Value(true), healthOn: Value(true)));
        await db.addPlant(
          PlantsCompanion(name: const Value('Monstera'), addedDay: Value(daysBefore(day, 60))),
          watered: daysBefore(day, 40),
        );
        final eyes = CheckupsCompanion(title: const Value('Sehtest'), nextDay: Value(day));
        await db.addCheckup(eyes);
      });
      await show(tester);
      await go(tester, 'Mehr');
      const feel = 'Mal nach der Monstera schauen';
      expect((status(tester, 'Pflanzen'), due(tester, 'Pflanzen')), (feel, true));
      expect((status(tester, 'Gesundheitsakte'), due(tester, 'Gesundheitsakte')), ('Etwas steht an', true));
      await tester.runAsync(() async {
        await db.dismissHint(day, 'plant-row');
        final eyes = (await db.liveCheckups()).firstWhere((c) => c.title == 'Sehtest');
        await db.quietCheckup(eyes.id, daysBefore(day, -30));
      });
      await settle(tester);
      expect((status(tester, 'Pflanzen'), due(tester, 'Pflanzen')), (feel, false));
      expect((status(tester, 'Gesundheitsakte'), due(tester, 'Gesundheitsakte')), ('Nichts dran', false));
    });

    testWidgets('scheitern Kleidung, Pflanzen, Akte, Reisen, Neues und Heft, stimmen die anderen Kacheln trotzdem', (
      tester,
    ) async {
      phone(tester, height: 3400);
      await seed(tester);
      await tester.runAsync(() async {
        await db.savePrefs(
          const SettingsCompanion(
            wardrobeOn: Value(true),
            plantsOn: Value(true),
            healthOn: Value(true),
            ideasOn: Value(true),
            journeyOn: Value(true),
            learnOn: Value(true),
            monthOn: Value(true),
          ),
        );
        for (final table in ['clothes', 'plants', 'checkups', 'journeys', 'topics', 'month_photos']) {
          await db.customStatement('ALTER TABLE $table RENAME TO fort_$table');
        }
      });
      await show(tester);
      await go(tester, 'Mehr');
      for (final name in ['Kleiderschrank', 'Pflanzen', 'Gesundheitsakte', 'Wegfahren', 'Etwas Neues', 'Dein Monat']) {
        expect(status(tester, name), isNull, reason: name);
      }
      expect(status(tester, 'Ideen für heute'), 'Noch keine');
      expect(status(tester, 'Hilfe'), 'Nummern und Pause');
    });

    testWidgets('Wegfahren trägt Farbe bis „Nein danke“, Bad mit fälligem Friseur, die anderen zwei nie', (
      tester,
    ) async {
      phone(tester, height: 3400);
      await seed(tester);
      final day = today();
      await tester.runAsync(() async {
        await db.savePrefs(
          SettingsCompanion(
            journeyOn: const Value(true),
            bathOn: const Value(true),
            learnOn: const Value(true),
            monthOn: const Value(true),
            barberDay: Value(daysBefore(day, 60)),
          ),
        );
        await db.setMedsOn(true, day);
        await db.saveMed(
          MedsCompanion(name: const Value('Testmittel'), perIntake: const Value(1), startDay: Value(day)),
          const [480],
        );
        await db.addJourney(
          JourneysCompanion(
            place: const Value('Bremen'),
            startDay: Value(daysBefore(day, -5)),
            endDay: Value(daysBefore(day, -7)),
          ),
        );
      });
      await show(tester);
      await go(tester, 'Mehr');
      final trip = 'Bremen ab ${dayAndMonth(daysBefore(day, -5))}';
      expect((status(tester, 'Wegfahren'), due(tester, 'Wegfahren')), (trip, true));
      expect((status(tester, 'Bad'), due(tester, 'Bad')), ('Friseur wäre dran', true));
      expect((due(tester, 'Etwas Neues'), due(tester, 'Dein Monat')), (false, false));
      final id = (await tester.runAsync(db.liveJourneys))!.single.id;
      await tester.runAsync(() => db.dismissHint(day, 'journey-meds:$id'));
      await settle(tester);
      expect((status(tester, 'Wegfahren'), due(tester, 'Wegfahren')), (trip, false));
    });

    testWidgets('aus dem Bad geht es zu den eigenen Liedern', (tester) async {
      phone(tester, height: 3400);
      await seed(tester);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(bathOn: Value(true))));
      await show(tester);
      await go(tester, 'Mehr');
      await openTile(tester, 'Bad');
      final bath = tester.widget<BathScreen>(find.byType(BathScreen));
      expect(bath.device, isNotNull);
      unawaited(bath.onPickSongs!(tester.element(find.byType(BathScreen))));
      await settle(tester);
      expect(find.byType(TonesScreen), findsOneWidget);
    });

    testWidgets('scheitert Geld, stimmen die anderen Kacheln trotzdem', (tester) async {
      phone(tester, height: 3400);
      await seed(tester);
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(tripsOn: Value(true), moneyOn: Value(true)));
        await db.customStatement('ALTER TABLE balances RENAME TO kaputt');
      });
      await show(tester);
      await go(tester, 'Mehr');
      expect(status(tester, 'Geld'), isNull);
      expect(status(tester, 'Losgehen'), 'Nichts geplant');
      expect(status(tester, 'Abend-Check'), 'Heute noch offen');
    });

    testWidgets('der Kleiderschrank kennt das Wetter von heute', (tester) async {
      phone(tester, height: 3400);
      await seed(tester);
      final start = berlin(today(), 0).millisecondsSinceEpoch ~/ 1000;
      final service = FakeWeather()
        ..next = (
          code: 61,
          sun: const [],
          forecast: (zone: 'Europe/Berlin', days: [DayForecast(startS: start, max: 6, min: 2, rain: 80)]),
          clouds: const [],
        );
      final store = Keystore()..plugIn();
      addTearDown(store.unplug);
      final weather = Weather(service);
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(wardrobeOn: Value(true)));
        await db.addCloth(clothFrom(clothIdea('Jeans')!, today: today()));
        await weather.setPlace((name: 'Testort', region: '', country: '', lat: 52.5, lon: 13.4));
      });
      await show(tester, weather: weather);
      await go(tester, 'Mehr');
      expect(status(tester, 'Kleiderschrank'), skyText((max: 6, min: 2, rain: true)));
      expect(due(tester, 'Kleiderschrank'), isFalse);
      await openTile(tester, 'Kleiderschrank');
      final page = tester.widget<WardrobeScreen>(find.byType(WardrobeScreen));
      expect((page.weather, page.sky?.call(today())), (weather, (max: 6.0, min: 2.0, rain: true)));
      await tester.pumpWidget(const SizedBox());
      weather.dispose();
    });

    for (final (name, broken, late, rain) in [
      ('Regen morgen', false, 0, true),
      ('ohne Netz', true, 0, false),
      ('altes Wetter', false, 25, false),
    ]) {
      testWidgets('Losgehen und Ideen kennen das Wetter: $name', (tester) async {
        phone(tester, height: 3400);
        await seed(tester);
        final tomorrow = nextDay(today());
        final start = berlin(tomorrow, 0).millisecondsSinceEpoch ~/ 1000;
        var clock = DateTime.now();
        final service = FakeWeather()
          ..broken = broken
          ..next = (
            code: 61,
            sun: const [],
            forecast: (zone: 'Europe/Berlin', days: [DayForecast(startS: start, max: 6, min: 2, rain: 80)]),
            clouds: const [],
          );
        final store = Keystore()..plugIn();
        addTearDown(store.unplug);
        final weather = Weather(service, now: () => clock);
        await tester.runAsync(() async {
          await db.savePrefs(const SettingsCompanion(tripsOn: Value(true), ideasOn: Value(true)));
          await weather.setPlace((name: 'Testort', region: '', country: '', lat: 52.5, lon: 13.4));
        });
        service.broken = true;
        clock = clock.add(Duration(hours: late));
        await show(tester, weather: weather);
        await go(tester, 'Mehr');
        await openTile(tester, 'Ideen für heute');
        expect(tester.widget<IdeasScreen>(find.byType(IdeasScreen)).weather, weather);
        await tester.tap(find.byType(BackButton));
        await settle(tester);
        await openTile(tester, 'Losgehen');
        await tester.tap(find.text('Weg planen').first);
        await settle(tester);
        expect(find.text('Für den Tag ist Regen angesagt.', skipOffstage: false), rain ? findsOneWidget : findsNothing);
        expect(tester.takeException(), isNull);

        // der Weg über die Meldung führt auf dieselbe Seite
        await tester.pumpWidget(const SizedBox());
        await show(tester, weather: weather, launch: '${tripPayload}x');
        final page = tester.widget<TripsScreen>(find.byType(TripsScreen));
        expect(page.dayWeather?.call(tomorrow)?.rain ?? false, rain);
        await tester.pumpWidget(const SizedBox());
        weather.dispose();
      });
    }

    testWidgets('„Wecker ansehen“ aus Schlaf und Losgehen landet auf dem Punkt Wecker', (tester) async {
      phone(tester);
      await seed(tester);
      await tester.runAsync(
        () => db.savePrefs(const SettingsCompanion(tripsOn: Value(true), sleepPlanOn: Value(true))),
      );
      await show(tester);
      for (final (name, wake) in [
        ('Losgehen', () => tester.widget<TripsScreen>(find.byType(TripsScreen)).onWake),
        ('Schlaf', () => tester.widget<SleepScreen>(find.byType(SleepScreen)).onWake),
      ]) {
        await go(tester, 'Mehr');
        await openTile(tester, name);
        final jump = wake();
        await tester.tap(find.byType(BackButton));
        await settle(tester);
        jump();
        await settle(tester);
        expect(at(tester), Section.wake, reason: name);
      }
    });

    testWidgets('Termine nennt den nächsten, Einstellungen, was fehlt', (tester) async {
      phone(tester, height: 3400);
      await seed(tester);
      notifier.allowed = false;
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(apptsOn: Value(true))));
      await show(tester);
      await go(tester, 'Mehr');
      expect(status(tester, 'Termine'), 'Keine geplant');
      expect(status(tester, 'Einstellungen'), 'Benachrichtigungen sind aus');
      await tester.runAsync(
        () => db.saveAppointment(title: 'Therapie', at: DateTime.parse('${today()}T10:00'), kind: ApptKind.therapy),
      );
      await settle(tester);
      expect(status(tester, 'Termine'), 'Heute\u00a010:00, Therapie');
    });

    for (final brightness in Brightness.values) {
      for (final scale in [1.0, 1.09, 1.15, 1.3, 2.0]) {
        for (final therapy in [false, true]) {
          testWidgets(
            'Tippflächen und Kontrast: ${brightness.name}, ${(scale * 100).round()} %${therapy ? ', mit Therapie' : ''}',
            (tester) async {
              phone(tester, scale: scale);
              final semantics = tester.ensureSemantics();
              await seed(tester);
              await tester.runAsync(() async {
                await db.savePrefs(
                  const SettingsCompanion(
                    questionnairesOn: Value(true),
                    questionnaires: Value('["phq9"]'),
                    tripsOn: Value(true),
                    sleepPlanOn: Value(true),
                    moneyOn: Value(true),
                  ),
                );
                if (!therapy) return;
                await db.savePrefs(const SettingsCompanion(apptsOn: Value(true), sessionOn: Value(true)));
                await db.saveAppointment(title: 'Frau Kranz', at: berlin(today(), 14), kind: ApptKind.therapy);
              });
              // der längste Stand, den eine halbe Kachel tragen muss
              notifier.allowed = false;
              await show(tester, hour: 19, brightness: brightness);
              await go(tester, 'Mehr');
              Future<void> meets() async {
                await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
                await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
                await expectLater(tester, meetsGuideline(textContrastGuideline));
              }

              await meets();
              final wide = tester.getSize(tile('Frag Kriegich')).width;
              final narrow = scale < 1.1 ? (wide - 10) / 2 : wide;
              for (final (name, width) in [
                ('Kleiderschrank', narrow),
                ('Medikamente', wide),
                ('Abend-Check', narrow),
                ('Termine', narrow),
                if (therapy) ('Therapie', narrow),
                ('Fragebögen', therapy ? narrow : wide),
                ('Schlaf', narrow),
              ]) {
                await tester.scrollUntilVisible(tile(name), 200, scrollable: find.byType(Scrollable).first);
                expect(tester.getSize(tile(name)).width, width, reason: name);
                // sonst springt der nächste Zug vom alten Bild aus über eine Kachel hinweg
                await tester.pumpAndSettle();
              }
              await tester.scrollUntilVisible(tile('Einstellungen'), 200, scrollable: find.byType(Scrollable).first);
              expect(status(tester, 'Einstellungen'), 'Benachrichtigungen sind aus');
              await meets();
              for (final text in tester.renderObjectList<RenderParagraph>(
                find.descendant(of: find.byType(MoreTile), matching: find.byType(RichText)),
              )) {
                // so breit wie das längste Wort, sonst bräche es mittendrin um
                expect(text.getMinIntrinsicWidth(double.infinity), lessThanOrEqualTo(text.size.width + .01));
              }
              expect(tester.takeException(), isNull);
              semantics.dispose();
            },
          );
        }
      }
    }
  });

  for (final brightness in Brightness.values) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('Bereiche, Therapie und ihre Sheets: ${brightness.name}, ${(scale * 100).round()} %', (tester) async {
        phone(tester, scale: scale);
        tester.view.physicalSize = const Size(1080, 14000);
        final semantics = tester.ensureSemantics();
        await seed(tester);
        final appt = (await tester.runAsync(() async {
          await db.savePrefs(
            const SettingsCompanion(
              apptsOn: Value(true),
              sessionOn: Value(true),
              homeworkOn: Value(true),
              situationsOn: Value(true),
              ratingsOn: Value(true),
              sleepDiaryOn: Value(true),
              consumptionOn: Value(true),
              symptomsOn: Value(true),
              bodyOn: Value(true),
            ),
          );
          await db.setDbtOn(true);
          await db.addSkill('Eis', high: true);
          await db.addTension(DateTime.now(), 80);
          await db.addSituation(at: DateTime.now(), situation: 'Streit am Telefon', feeling: 'Angst', strength: 7);
          final id = await db.saveAppointment(
            title: 'Frau Kranz',
            at: berlin(daysBefore(today(), 3), 14),
            kind: ApptKind.therapy,
          );
          return (await db.liveAppointments()).firstWhere((a) => a.id == id);
        }))!;
        Widget button(void Function(BuildContext) open) => Scaffold(
          body: Builder(
            builder: (context) => TextButton(onPressed: () => open(context), child: const Text('auf')),
          ),
        );
        for (final (name, page) in [
          ('Bereiche', AreasScreen(db: db, boegen: forms)),
          ('Therapie', TherapyScreen(db: db)),
          ('Stunde', button((context) => showSessionSheet(context, db, appt))),
          ('Situation', button((context) => showSituationSheet(context, db))),
          ('Abend-Check', button((context) => showEveningCheck(context, db, today()))),
          ('Spannung', button((context) => showTensionSheet(context, db))),
          ('Skills', SkillsScreen(db: db)),
          ('Schwelle und Felder', DbtScreen(db: db)),
        ]) {
          await tester.pumpWidget(MaterialApp(key: UniqueKey(), theme: buildTheme(brightness), home: page));
          await settle(tester);
          if (find.text('auf').evaluate().isNotEmpty) {
            await tester.tap(find.text('auf'));
            await settle(tester);
          }
          if (name == 'Abend-Check') {
            await tester.tap(find.text('Tagebuchkarte'));
            await settle(tester);
            await tester.tap(find.text('gehandelt').first);
            await settle(tester);
          }
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline), reason: name);
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline), reason: name);
          await expectLater(tester, meetsGuideline(textContrastGuideline), reason: name);
          expect(tester.takeException(), isNull, reason: name);
          if (name != 'Bereiche') continue;
          for (final text in tester.renderObjectList<RenderParagraph>(
            find.descendant(of: find.byType(AreaRow), matching: find.byType(RichText)),
          )) {
            expect(text.getMinIntrinsicWidth(double.infinity), lessThanOrEqualTo(text.size.width + .01));
          }
        }
        semantics.dispose();
      });
    }
  }

  testWidgets('„Zu zweit“ steht nur mit Server neben dem Auto, ausgeschaltet öffnet sie den Schalter', (tester) async {
    phone(tester, height: 3400);
    await seed(tester);
    await show(tester);
    await go(tester, 'Mehr');
    expect(tile('Zu zweit'), findsNothing);
    await tester.pumpWidget(const SizedBox());

    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(togetherOn: Value(true))));
    final pace = PairPace(Together(db, FakeServer(), FakeSealer()));
    addTearDown(pace.dispose);
    await show(tester, pairs: pace);
    await go(tester, 'Mehr');
    expect(tester.widget<MoreTile>(tile('Zu zweit')).status, 'Noch niemand verbunden');
    expect(tester.getRect(tile('Zu zweit')).top, tester.getRect(tile('Auto')).top);
    await takePicture(tester, 'zuzweit/hell/mehr');
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(togetherOn: Value(false))));
    await settle(tester);
    expect(tester.widget<MoreTile>(tile('Zu zweit')).status, 'Aus');
    await openTile(tester, 'Zu zweit');
    expect(find.byType(PairScreen), findsOneWidget);
    expect(find.text('Jemanden einladen'), findsNothing);
    await tester.tap(find.byType(AreaRow));
    await settle(tester);
    expect(find.byType(AreaRow), findsNothing);
    expect((await tester.runAsync(db.prefs))!.togetherOn, isTrue);
  });

  testWidgets('Aufgaben legt neue an', (tester) async {
    await seed(tester);
    await show(tester);
    await go(tester, 'Aufgaben');
    await tester.tap(find.widgetWithText(FilledButton, 'Aufgabe'));
    await settle(tester);
    expect(find.byType(EditorScreen), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'Altglas');
    await tester.tap(find.text('Speichern'));
    await settle(tester);
    expect(find.widgetWithText(TrackRow, 'Altglas'), findsOneWidget);
  });
}
