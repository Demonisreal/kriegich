import 'dart:async';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/calendar/calendar.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/plan_apply.dart';
import 'package:schritt/data/signs.dart';
import 'package:schritt/data/week_plan.dart';
import 'package:schritt/features/account/server_scope.dart';
import 'package:schritt/features/food/dish_editor.dart';
import 'package:schritt/features/history/review_screen.dart';
import 'package:schritt/features/household/rooms.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/features/signs/small_view.dart' show smallHeading;
import 'package:schritt/features/week_plan/week_plan.dart';
import 'package:schritt/features/week_plan/week_plan_screen.dart';
import 'package:schritt/features/week_plan/week_row_sheet.dart';
import 'package:schritt/src/rust/api/food.dart' show Effort;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/symbols.dart';
import 'package:schritt/sync/account.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fake_link.dart';
import 'fake_server.dart';
import 'fakes.dart';
import 'keystore.dart';
import 'pictures.dart';

// hält den Kalender an, bis der Test ihn weiterlässt
class _HeldCalendars extends FakeCalendars {
  Completer<void>? gate;

  @override
  Future<bool> permitted() async {
    await gate?.future;
    return allowed;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DatedDb db;
  late _HeldCalendars cal;
  late String day;
  late String end;
  var areas = 0;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });
  setUp(() async {
    rootBundle.clear();
    areas = 0;
    day = sevenDays[1];
    cal = _HeldCalendars();
    db = await dbOn(day);
    // ohne Ruhetag bleibt auch am Samstag mehr als ein Tag übrig
    await db.savePrefs(
      const SettingsCompanion(
        householdOn: Value(true),
        foodOn: Value(true),
        weekPlanOn: Value(true),
        weekFree: Value(0),
      ),
    );
    end = weekEnd(day);
  });
  tearDown(() => db.close());

  void onEachDay(void Function() tests) {
    for (final today in sevenDays) {
      group(weekdayOf(today), () {
        setUp(() {
          day = db.day = today;
          end = weekEnd(day);
        });
        tests();
      });
    }
  }

  Future<void> until(WidgetTester tester, bool Function() there) async {
    for (var i = 0; i < 60 && !there(); i++) {
      await settled(tester, db);
    }
    expect(there(), isTrue);
  }

  bool seen(Finder f) => f.evaluate().isNotEmpty;

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await settled(tester, db);
    await tester.pumpAndSettle();
  }

  Future<void> fill(WidgetTester tester) => tester.runAsync(() async {
    final bath = await db.addRoom('Bad');
    for (final (title, minutes) in [('Waschbecken putzen', 5), ('Toilette putzen', 5), ('Boden wischen', 15)]) {
      await addChore(db, bath, (title: title, every: 7, minutes: minutes));
    }
    for (final (name, effort) in [('Chili', Effort.cook), ('Nudeln mit Pesto', Effort.quick)]) {
      await db.saveDish(DishesCompanion(name: Value(name), effort: Value(effort)), '1 Zwiebel');
    }
  });

  Future<void> show(
    WidgetTester tester,
    Finder ready, {
    double scale = 1,
    Brightness look = Brightness.light,
    double height = 6000,
    TransitionBuilder? around,
  }) async {
    tester.view.physicalSize = Size(1080, height);
    tester.view.devicePixelRatio = 3;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      RepaintBoundary(
        key: pictureFrame,
        child: MaterialApp(
          key: UniqueKey(),
          debugShowCheckedModeBanner: false,
          theme: buildTheme(look),
          builder: around,
          home: WeekPlanScreen(db: db, live: ValueNotifier<Today?>(null), calendars: cal, onAreas: () => areas++),
        ),
      ),
    );
    await until(tester, () => seen(ready));
    await tester.pumpAndSettle();
  }

  // aus dem Hintergrund zurück
  Future<void> comeBack(WidgetTester tester) async {
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await settled(tester, db);
  }

  Finder apply() => find.widgetWithText(FilledButton, 'Übernehmen');

  Future<(int, int)> stored(WidgetTester tester) async => (await tester.runAsync(
    () async => (
      (await db.weekItemsBetween(daysBefore(end, 6), end)).length,
      (await db.planBetween(daysBefore(end, 6), end)).length,
    ),
  ))!;

  // die Karte zu einem Tag, in der Reihenfolge der Seite
  List<String> cards(WidgetTester tester) => [
    for (final t in tester.widgetList<Text>(find.byType(Text)))
      if (t.data case final text? when RegExp(r'^[A-Z][a-z]+tag, |^Mittwoch, ').hasMatch(text)) text,
  ];

  group('leer', () {
    testWidgets('beide Bereiche aus: führt zu den Bereichen', (tester) async {
      await tester.runAsync(
        () => db.savePrefs(const SettingsCompanion(householdOn: Value(false), foodOn: Value(false))),
      );
      await show(tester, find.text('Zum Planen brauche ich Haushalt oder Essen.'));
      expect(apply(), findsNothing);
      await tap(tester, find.text('Bereiche öffnen'));
      expect(areas, 1);
    });

    testWidgets('ein Gericht von hier geht auch aus einem Text, ohne Konto nicht', (tester) async {
      final store = Keystore()..plugIn();
      addTearDown(store.unplug);
      store.entries['sync_refresh'] = 'r0';
      final link = linkFor(db, Account(FakeServer()));
      Future<void> dish({required bool server}) async {
        await show(
          tester,
          find.text('Gericht'),
          around: server ? (_, child) => ServerScope(link: link, unlocker: FakeUnlocker(), child: child!) : null,
        );
        await tap(tester, find.text('Gericht'));
        await until(tester, () => seen(find.byType(DishEditor)));
        await settled(tester, db);
      }

      await dish(server: true);
      await until(tester, () => seen(find.text('Aus einem Text')));
      store.entries.clear();
      await dish(server: true);
      expect(find.text('Aus einem Text'), findsNothing);
      await dish(server: false);
      expect(find.text('Aus einem Text'), findsNothing);
      expect(find.text('Aus einem Link'), findsOneWidget);
    });

    testWidgets('nichts eingetragen: Sachen zum Antippen, jede legt ihren Raum mit an', (tester) async {
      await show(tester, find.text('Trag zuerst ein Gericht oder eine Haushaltssache ein.'));
      expect(find.text('Gericht'), findsOneWidget);
      expect(find.text('Haushalt öffnen'), findsOneWidget);
      await tap(tester, find.text('Geschirr spülen'));
      await until(tester, () => seen(apply()));
      final (rooms, chores) = (await tester.runAsync(() async => (await db.liveRooms(), await db.liveTasks())))!;
      expect(rooms.single.name, 'Küche');
      expect((chores.single.title, chores.single.roomId), ('Geschirr spülen', rooms.single.id));
      // die Chips bleiben, damit gleich noch einer geht
      expect(find.text('Zum Antippen'), findsOneWidget);
      await takePicture(tester, 'woche-erste-sache');
    });

    testWidgets('lädt nicht: sagt es und versucht es noch einmal', (tester) async {
      await fill(tester);
      await tester.runAsync(() => db.customStatement('ALTER TABLE week_items RENAME TO weg'));
      await show(tester, find.text('Noch mal versuchen'));
      await tester.runAsync(() => db.customStatement('ALTER TABLE weg RENAME TO week_items'));
      await tap(tester, find.text('Noch mal versuchen'));
      await until(tester, () => seen(apply()));
    });
  });

  onEachDay(() {
    testWidgets('Vorschlag ändert nichts, „Übernehmen“ schreibt, Rückgängig nimmt alles zurück', (tester) async {
      await fill(tester);
      await show(tester, apply());
      expect(find.text(noCalendar), findsOneWidget);
      expect(find.text('Noch kein Plan'), findsOneWidget);
      expect(await stored(tester), (0, 0));
      await takePicture(tester, 'woche-vorschlag');

      await tester.ensureVisible(apply());
      await tester.pumpAndSettle();
      // ein Doppeltipp plant nicht zweimal
      await tester.tap(apply());
      await tester.tap(apply(), warnIfMissed: false);
      await until(tester, () => seen(find.text('Die Woche steht.')));
      await until(tester, () => seen(find.text('Bis Sonntag geplant')));
      final (chores, dishes) = await stored(tester);
      expect(chores, greaterThan(0));
      expect(dishes, greaterThan(0));
      expect(apply(), findsNothing);
      expect(find.text('Wie viel ist drin?'), findsNothing);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(apply()));
      expect(await stored(tester), (0, 0));
      expect(find.text('Zutaten auf die Einkaufsliste?'), findsNothing);
    });

    testWidgets('danach die Frage nach den Zutaten, einmal', (tester) async {
      await fill(tester);
      await show(tester, apply());
      await tap(tester, apply());
      await until(tester, () => seen(find.text('Zutaten auf die Einkaufsliste?')));
      await takePicture(tester, 'woche-zutaten');
      await tap(tester, find.text('Auf die Liste'));
      await until(tester, () => !seen(find.text('Zutaten auf die Einkaufsliste?')));
      expect((await tester.runAsync(() => db.select(db.shopping).get()))!, isNotEmpty);
      expect(find.textContaining('Auf der Liste: Zutaten für'), findsOneWidget);
    });

    testWidgets('die Frage ist nach dem Verlassen noch da, „Nein danke“ gilt für die Woche', (tester) async {
      await fill(tester);
      await show(tester, apply());
      await tap(tester, apply());
      final ask = find.text('Zutaten auf die Einkaufsliste?');
      await until(tester, () => seen(ask));
      await show(tester, find.text('Bis Sonntag geplant'));
      await until(tester, () => seen(ask));
      await tap(tester, find.text('Nein danke'));
      await until(tester, () => !seen(ask));
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(ask));
      await tap(tester, find.text('Nein danke'));
      await until(tester, () => !seen(ask));
      await show(tester, find.text('Bis Sonntag geplant'));
      await settled(tester, db);
      expect(ask, findsNothing);
      expect((await tester.runAsync(() => db.select(db.shopping).get()))!, isEmpty);
    });

    testWidgets('was für den letzten Tag abgelehnt ist, kommt mit der neuen Woche nicht wieder', (tester) async {
      await tester.runAsync(() async {
        final chili = await db.saveDish(
          const DishesCompanion(name: Value('Chili'), effort: Value(Effort.cook)),
          '1 Zwiebel',
        );
        await db.planDish(end, chili);
        await db.acceptWeek(to: end, load: Load.some, items: const [], dishes: const []);
      });
      final ask = find.text('Zutaten auf die Einkaufsliste?');
      await show(tester, ask);
      await tap(tester, find.text('Nein danke'));
      await until(tester, () => !seen(ask));
      db.day = end;
      await tester.runAsync(() => db.acceptWeek(to: weekEnd(end), load: Load.some, items: const [], dishes: const []));
      await show(tester, find.text('Bis Sonntag geplant'));
      await settled(tester, db);
      expect(ask, findsNothing);
    });

    testWidgets('Speichern scheitert: der Vorschlag bleibt, „Noch mal versuchen“ geht', (tester) async {
      await fill(tester);
      await show(tester, apply());
      await tester.runAsync(
        () =>
            db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON meal_plan BEGIN SELECT RAISE(ABORT, 'voll'); END"),
      );
      await tap(tester, apply());
      await until(tester, () => seen(find.text(notApplied)));
      expect(await stored(tester), (0, 0));
      await tester.runAsync(() => db.customStatement('DROP TRIGGER voll'));
      await tap(tester, find.text('Noch mal versuchen'));
      await until(tester, () => seen(find.text('Bis Sonntag geplant')));
      expect(find.text(notApplied), findsNothing);
    });

    testWidgets('Zeile: weglassen im Vorschlag und im Plan, beide Male mit Rückgängig', (tester) async {
      await fill(tester);
      await show(tester, apply());
      await tap(tester, find.text('Chili').first);
      await takePicture(tester, 'woche-zeile');
      await tap(tester, find.text('Weglassen'));
      expect(find.text('Weggelassen: Chili'), findsOneWidget);
      expect(find.text('Chili'), findsNothing);
      await tap(tester, find.text('Rückgängig'));
      expect(find.text('Chili'), findsOneWidget);

      await tap(tester, apply());
      await until(tester, () => seen(find.text('Bis Sonntag geplant')));
      final (chores, dishes) = await stored(tester);
      await tap(tester, find.text('Chili').first);
      await tap(tester, find.text('Weglassen'));
      await until(tester, () => !seen(find.text('Chili')));
      expect(await stored(tester), (chores, dishes - 1));
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.text('Chili')));
      expect(await stored(tester), (chores, dishes));
    });

    testWidgets('Zeile: anderer Tag und eigenes Gericht im übernommenen Plan', (tester) async {
      late final String chili;
      await tester.runAsync(() async {
        chili = await db.saveDish(const DishesCompanion(name: Value('Chili'), effort: Value(Effort.cook)), '');
        await db.acceptWeek(
          to: end,
          load: Load.some,
          items: const [],
          dishes: [(day: end, dishId: chili, listedAt: null)],
        );
      });
      await show(tester, find.text('Chili'));
      await tap(tester, find.text('Chili'));
      await tap(tester, find.text('Anderer Tag'));
      // samstags ist auch der heutige Tag noch dabei
      final before = daysBefore(end, 1);
      await tap(tester, find.widgetWithText(ActionChip, weekdayOf(before)));
      final there = (await tester.runAsync(() => db.planBetween(before, before)))!;
      expect(there.single.$2.id, chili);
      expect(find.text('Auf Samstag gelegt: Chili'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      expect((await tester.runAsync(() => db.planBetween(end, end)))!, hasLength(1));
      await tap(tester, find.text('Chili'));
      await tap(tester, find.text('Etwas anderes'));
      await tester.enterText(find.byType(TextField), ' Lasagne ');
      await tap(tester, find.widgetWithText(OutlinedButton, 'Eintragen'));
      await until(tester, () => seen(find.text('Lasagne')));
      expect(find.text('Chili'), findsNothing);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.text('Chili')));
      expect((await tester.runAsync(db.liveDishes))!.single.name, 'Chili');
    });

    testWidgets('„Etwas anderes“ im Haushalt nennt nur Sachen, die noch nicht in der Woche stehen', (tester) async {
      await tester.runAsync(() async {
        final bath = await db.addRoom('Bad');
        final sink = await addChore(db, bath, (title: 'Waschbecken putzen', every: 7, minutes: 5));
        await addChore(db, bath, (title: 'Toilette putzen', every: 7, minutes: 5));
        await db.acceptWeek(to: end, load: Load.some, items: [(day: end, taskId: sink)], dishes: const []);
      });
      await show(tester, find.text('Waschbecken putzen'));
      await tap(tester, find.text('Waschbecken putzen'));
      await tap(tester, find.text('Etwas anderes'));
      expect(find.text('Waschbecken putzen'), findsNWidgets(2));
      await tap(tester, find.text('Toilette putzen'));
      await until(tester, () => !seen(find.text('Waschbecken putzen')));
      expect(find.text('Dafür jetzt: Toilette putzen'), findsOneWidget);
    });

    testWidgets('Plan: Erledigtes durchgestrichen und nicht antippbar, vergangene Tage nur mit Erledigtem', (
      tester,
    ) async {
      late final String sink;
      await tester.runAsync(() async {
        final bath = await db.addRoom('Bad');
        sink = await addChore(db, bath, (title: 'Waschbecken putzen', every: 7, minutes: 5));
        final floor = await addChore(db, bath, (title: 'Boden wischen', every: 7, minutes: 15));
        await db.applyPlan(
          items: [
            (day: end, taskId: sink),
            // liegt vor heute, außer montags und sonntags
            (day: daysBefore(end, 6), taskId: floor),
          ],
        );
        await db.acceptWeek(to: end, load: Load.some, items: const [], dishes: const []);
        await db.complete(sink, day, 'Europe/Berlin');
      });
      await show(tester, find.text('Waschbecken putzen'));
      final style = tester.widget<Text>(find.text('Waschbecken putzen')).style!;
      expect(style.decoration, TextDecoration.lineThrough);
      await tap(tester, find.text('Waschbecken putzen'));
      expect(find.text('Weglassen'), findsNothing);
      final monday = daysBefore(end, 6);
      expect(seen(find.text('Boden wischen')), monday.compareTo(day) >= 0);
      expect(find.textContaining('überfällig'), findsNothing);
      expect(
        cards(tester).length,
        monday.compareTo(day) >= 0 ? 7 : DateTime.parse(end).difference(DateTime.parse(day)).inDays + 1,
      );
    });

    testWidgets('Kraft und Ruhetag verteilen neu, Termine stehen am Tag', (tester) async {
      await fill(tester);
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(calendarOn: Value(true), readCalendarIds: Value('["g"]')));
        final start = dayStart(end, 600);
        cal
          ..invite('a', 'Amt', start, start.add(const Duration(hours: 2)), null)
          ..invite('b', 'Kaffee', start.add(const Duration(hours: 3)), start.add(const Duration(hours: 6)), null);
      });
      await show(tester, apply());
      expect(find.text(noCalendar), findsNothing);
      expect(find.text('2 Termine'), findsOneWidget);
      expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Etwas')).selected, isTrue);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Wenig'));
      // bei „Wenig“ nur, was schnell geht
      expect(find.text('Chili'), findsNothing);
      expect(find.text('Boden wischen'), findsNothing);
      await tap(tester, find.widgetWithText(ChoiceChip, 'So'));
      await until(tester, () => seen(find.text('Ruhetag im Plan: Sonntag')));
      expect((await tester.runAsync(db.prefs))!.weekFree, 7);
      await tap(tester, find.text('Rückgängig'));
      expect((await tester.runAsync(db.prefs))!.weekFree, 0);
    });

    testWidgets('alles voll: schlägt nichts dazu vor', (tester) async {
      await fill(tester);
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(calendarOn: Value(true), readCalendarIds: Value('["g"]')));
        for (var i = 0; i < 9; i++) {
          final start = dayStart(daysBefore(day, -i), 600);
          cal.invite('t$i', 'Arbeit', start, start.add(const Duration(hours: 8)), null);
        }
      });
      await show(tester, find.text('Die Woche ist voll. Ich schlage nichts dazu vor.'));
      expect(apply(), findsNothing);
    });
  });

  onEachDay(() {
    testWidgets('„Anderer Tag“ nennt jeden Tag der Woche höchstens einmal und keinen davor', (tester) async {
      await tester.runAsync(() async {
        final chili = await db.saveDish(const DishesCompanion(name: Value('Chili'), effort: Value(Effort.cook)), '');
        await db.acceptWeek(
          to: end,
          load: Load.some,
          items: const [],
          dishes: [(day: daysBefore(end, 1), dishId: chili, listedAt: null)],
        );
      });
      await show(tester, find.text('Chili'));
      await tap(tester, find.text('Chili'));
      await tap(tester, find.text('Anderer Tag'));
      final words = find.descendant(
        of: find.descendant(of: find.byType(WeekRowSheet), matching: find.byType(ActionChip)),
        matching: find.byType(Text),
      );
      final chips = [for (final t in tester.widgetList<Text>(words)) t.data];
      final monday = daysBefore(end, 6);
      expect(chips, [
        for (var d = monday.compareTo(day) > 0 ? monday : day; d.compareTo(end) <= 0; d = nextDay(d))
          if (d != daysBefore(end, 1)) weekdayOf(d),
      ]);
      await tap(tester, find.widgetWithText(ActionChip, 'Sonntag'));
      expect((await tester.runAsync(() => db.planBetween(end, end)))!, hasLength(1));
    });

    testWidgets('angepasster Vorschlag bleibt über Nacht liegen: nichts landet auf gestern', (tester) async {
      await fill(tester);
      await show(tester, apply());
      await tap(tester, find.text('Chili').first);
      await tap(tester, find.text('Weglassen'));
      db.day = nextDay(day);
      await comeBack(tester);
      await until(tester, () => !seen(find.textContaining(dayAndMonth(day))));
      await tap(tester, apply());
      await until(tester, () => seen(find.text('Bis Sonntag geplant')));
      final stale = (await tester.runAsync(
        () async => (await db.weekItemsBetween(day, day), await db.planBetween(day, day)),
      ))!;
      expect((stale.$1.length, stale.$2.length), (0, 0));
    });
  });

  testWidgets('eigenes Gericht im Essensplan: im Vorschlag gekennzeichnet und nicht änderbar', (tester) async {
    await fill(tester);
    await tester.runAsync(() async {
      final curry = await db.saveDish(const DishesCompanion(name: Value('Curry'), effort: Value(Effort.cook)), '');
      await db.planDish(end, curry);
    });
    await show(tester, apply());
    expect(find.textContaining('steht schon im Essensplan'), findsOneWidget);
    await tap(tester, find.text('Curry'));
    expect(find.text('Weglassen'), findsNothing);
    await takePicture(tester, 'woche-eigenes');
    await tap(tester, apply());
    await until(tester, () => seen(find.text('Bis Sonntag geplant')));
    expect(find.textContaining('steht schon im Essensplan'), findsNothing);
    await tap(tester, find.text('Curry'));
    expect(find.text('Weglassen'), findsOneWidget);
  });

  testWidgets('kleinere Ansicht: ihre Tage bleiben leer, danach geht es weiter', (tester) async {
    await fill(tester);
    await tester.runAsync(() => db.startSmallView(day, 3));
    await show(tester, find.text(smallNote));
    expect(find.text(smallHeading), findsNWidgets(3));
    expect(find.text('Übernehmen'), findsOneWidget);
    await tap(tester, find.text('Übernehmen'));
    final rows = (await tester.runAsync(() => db.weekItemsBetween(day, end)))!;
    expect(rows, isNotEmpty);
    expect(rows.map((r) => r.$1.day), everyElement(predicate<String>((d) => d.compareTo(daysBefore(day, -2)) > 0)));
  });

  testWidgets('kleinere Ansicht bis Sonntag: ein Satz, kein Vorschlag, kein „Übernehmen“', (tester) async {
    await fill(tester);
    await tester.runAsync(() => db.startSmallView(day, 7));
    await show(tester, find.text(smallNote));
    expect(find.text('Übernehmen'), findsNothing);
    expect(find.text('Waschbecken putzen'), findsNothing);
  });

  testWidgets('kleinere Ansicht beginnt bei angepasstem Vorschlag: ihre Tage werden frei', (tester) async {
    await fill(tester);
    await show(tester, find.text('Übernehmen'));
    await tap(tester, find.text('Waschbecken putzen').first);
    await tap(tester, find.text('Weglassen'));
    await tester.runAsync(() => db.startSmallView(day, 7));
    await until(tester, () => seen(find.text(smallNote)));
    expect(find.text('Toilette putzen'), findsNothing);
    expect(find.text('Boden wischen'), findsNothing);
  });

  testWidgets('aus: nur die Zeile zum Einschalten', (tester) async {
    await fill(tester);
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(weekPlanOn: Value(false))));
    await show(tester, find.text(weekPlanOff));
    expect(find.text('Aus'), findsOneWidget);
    expect(apply(), findsNothing);
    expect(find.text('Wie viel ist drin?'), findsNothing);
    await takePicture(tester, 'woche-aus');
    await tap(tester, find.byType(Switch));
    await until(tester, () => seen(apply()));
    expect((await tester.runAsync(db.prefs))!.weekPlanOn, isTrue);
  });

  testWidgets('gleiche Sache in zwei Räumen: der Raum steht dabei, und jede hat ihre eigenen Tage', (tester) async {
    await tester.runAsync(() async {
      final floors = [
        for (final room in ['Küche', 'Bad'])
          await addChore(db, await db.addRoom(room), (title: 'Boden wischen', every: 14, minutes: 10)),
      ];
      await db.acceptWeek(
        to: end,
        load: Load.some,
        items: [(day: end, taskId: floors[0]), (day: daysBefore(end, 1), taskId: floors[1])],
        dishes: const [],
      );
    });
    await show(tester, find.text('Küche · 10\u00a0min'));
    expect(find.text('Bad · 10\u00a0min'), findsOneWidget);
    await tap(tester, find.text('Küche · 10\u00a0min'));
    await tap(tester, find.text('Anderer Tag'));
    expect(find.widgetWithText(ActionChip, 'Samstag'), findsOneWidget);
  });

  testWidgets('Kalender nach dem Zurückkommen geht nicht verloren, wenn ein zweites Laden überholt', (tester) async {
    await fill(tester);
    await tester.runAsync(
      () => db.savePrefs(const SettingsCompanion(calendarOn: Value(true), readCalendarIds: Value('["g"]'))),
    );
    await show(tester, apply());
    expect(find.text('1 Termin'), findsNothing);
    cal.invite('a', 'Amt', dayStart(end, 600), dayStart(end, 660), null);
    final gate = cal.gate = Completer();
    await comeBack(tester);
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(weekFree: Value(1))));
    await settled(tester, db);
    gate.complete();
    await until(tester, () => seen(find.text('1 Termin')));
  });

  testWidgets('„Etwas anderes“ im übernommenen Plan fragt nach den Zutaten des neuen Gerichts', (tester) async {
    await fill(tester);
    await tester.runAsync(() async {
      final chili = (await db.liveDishes()).firstWhere((d) => d.name == 'Chili').id;
      await db.acceptWeek(
        to: end,
        load: Load.some,
        items: const [],
        dishes: [(day: end, dishId: chili, listedAt: DateTime.now())],
      );
    });
    await show(tester, find.text('Chili'));
    expect(find.text('Zutaten auf die Einkaufsliste?'), findsNothing);
    await tap(tester, find.text('Chili'));
    await tap(tester, find.text('Etwas anderes'));
    await tap(tester, find.text('Nudeln mit Pesto'));
    await until(tester, () => seen(find.text('Zutaten auf die Einkaufsliste?')));
    await tap(tester, find.text('Rückgängig'));
    await until(tester, () => !seen(find.text('Zutaten auf die Einkaufsliste?')));
  });

  testWidgets('eigenes Gericht im Vorschlag wird erst mit „Übernehmen“ gespeichert', (tester) async {
    await fill(tester);
    await show(tester, apply());
    await tap(tester, find.text('Chili').first);
    await tap(tester, find.text('Etwas anderes'));
    await tester.enterText(find.byType(TextField), 'Lasagne');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    await until(tester, () => seen(find.text('Lasagne')));
    Future<List<String>> names() async => [for (final d in (await tester.runAsync(db.liveDishes))!) d.name];
    expect(await names(), ['Chili', 'Nudeln mit Pesto']);
    await tap(tester, apply());
    await until(tester, () => seen(find.text('Bis Sonntag geplant')));
    expect(await names(), ['Chili', 'Lasagne', 'Nudeln mit Pesto']);
    expect(find.text('Lasagne'), findsOneWidget);
    await tap(tester, find.text('Rückgängig'));
    await until(tester, () => seen(apply()));
    // der angepasste Vorschlag ist wieder da
    expect(find.text('Lasagne'), findsOneWidget);
    expect(await names(), ['Chili', 'Nudeln mit Pesto']);
  });

  testWidgets('Handy gesperrt bei offener Zeile: „Weglassen“ wirkt trotzdem', (tester) async {
    await fill(tester);
    await show(tester, apply());
    await tap(tester, find.text('Chili').first);
    await comeBack(tester);
    await tap(tester, find.text('Weglassen'));
    expect(find.text('Weggelassen: Chili'), findsOneWidget);
    expect(find.text('Chili'), findsNothing);
  });

  testWidgets('Zeile weg, während ihr Bogen offen ist: keine Erfolgsmeldung', (tester) async {
    await fill(tester);
    await show(tester, apply());
    await tap(tester, find.text('Chili').first);
    await tester.runAsync(() async => db.deleteDish((await db.liveDishes()).firstWhere((d) => d.name == 'Chili').id));
    await settled(tester, db);
    await tap(tester, find.text('Weglassen'));
    expect(find.text('Weggelassen: Chili'), findsNothing);
    expect(find.text('Der Vorschlag ist inzwischen ein anderer. Es wurde nichts geändert.'), findsOneWidget);
  });

  testWidgets('Vorschlag, Zeilenbogen über 04:00 offen: nichts landet auf gestern', (tester) async {
    await fill(tester);
    await show(tester, apply());
    await tap(tester, find.text('Boden wischen'));
    await tap(tester, find.text('Anderer Tag'));
    db.day = nextDay(day);
    await comeBack(tester);
    await tap(tester, find.widgetWithText(ActionChip, 'Dienstag'));
    await until(tester, () => seen(find.text('Ein neuer Tag hat angefangen. Ich habe neu verteilt.')));
    expect(find.text('Boden wischen'), findsOneWidget);
    await tap(tester, apply());
    await until(tester, () => seen(find.text('Bis Sonntag geplant')));
    expect((await tester.runAsync(() => db.weekItemsBetween(day, day)))!, isEmpty);
  });

  testWidgets('Plan, Zeilenbogen über 04:00 offen: nichts landet auf gestern', (tester) async {
    await fill(tester);
    await tester.runAsync(() async {
      final chili = (await db.liveDishes()).firstWhere((d) => d.name == 'Chili').id;
      await db.acceptWeek(
        to: end,
        load: Load.some,
        items: const [],
        dishes: [(day: end, dishId: chili, listedAt: null)],
      );
    });
    await show(tester, find.text('Chili'));
    await tap(tester, find.text('Chili'));
    await tap(tester, find.text('Anderer Tag'));
    db.day = nextDay(day);
    await tap(tester, find.widgetWithText(ActionChip, 'Dienstag'));
    await until(tester, () => seen(find.text('Ein neuer Tag hat angefangen. Es wurde nichts geändert.')));
    expect((await tester.runAsync(() => db.planBetween(day, day)))!, isEmpty);
    expect((await tester.runAsync(() => db.planBetween(end, end)))!, hasLength(1));
  });

  testWidgets('„Übernehmen“ nach 04:00, das Laden scheitert: es heißt nicht, es sei neu verteilt', (tester) async {
    await fill(tester);
    await show(tester, apply());
    db.day = nextDay(day);
    await tester.runAsync(() => db.customStatement('ALTER TABLE week_items RENAME TO week_items_weg'));
    await tap(tester, apply());
    await until(tester, () => seen(find.byType(SnackBar)));
    expect(find.text(notApplied), findsOneWidget);
    expect(find.text('Ein neuer Tag hat angefangen. Ich habe neu verteilt.'), findsNothing);
  });

  testWidgets('„Übernehmen“ nach 04:00 sagt, dass neu verteilt ist', (tester) async {
    await fill(tester);
    await show(tester, apply());
    db.day = nextDay(day);
    await tap(tester, apply());
    await until(tester, () => seen(find.text('Ein neuer Tag hat angefangen. Ich habe neu verteilt.')));
    expect(await stored(tester), (0, 0));
  });

  testWidgets('scheitert der Tausch im übernommenen Plan, bleibt kein leeres Gericht liegen', (tester) async {
    await fill(tester);
    await tester.runAsync(() async {
      final chili = (await db.liveDishes()).firstWhere((d) => d.name == 'Chili').id;
      await db.acceptWeek(
        to: end,
        load: Load.some,
        items: const [],
        dishes: [(day: end, dishId: chili, listedAt: null)],
      );
      await db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON meal_plan BEGIN SELECT RAISE(ABORT, 'voll'); END");
    });
    await show(tester, find.text('Chili'));
    await tap(tester, find.text('Chili'));
    await tap(tester, find.text('Etwas anderes'));
    await tester.enterText(find.byType(TextField), 'Lasagne');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    await until(tester, () => seen(find.text(notSaved)));
    expect((await tester.runAsync(db.liveDishes))!, hasLength(2));
    expect(find.text('Chili'), findsOneWidget);
  });

  testWidgets('neue Stufe nimmt das alte Rückgängig mit weg', (tester) async {
    await fill(tester);
    await show(tester, apply());
    await tap(tester, find.text('Chili').first);
    await tap(tester, find.text('Weglassen'));
    expect(find.text('Rückgängig'), findsOneWidget);
    await tap(tester, find.widgetWithText(ChoiceChip, 'Wenig'));
    expect(find.text('Rückgängig'), findsNothing);
  });

  testWidgets('Rückblick: „Nächste Woche planen“ steht nur da, wenn es dorthin geht', (tester) async {
    var opened = 0;
    for (final plan in [null, () => opened++]) {
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          theme: buildTheme(Brightness.light),
          home: ReviewScreen(db: db, monday: daysBefore(end, 6), onPlan: plan),
        ),
      );
      await settled(tester, db);
      await tester.pumpAndSettle();
      expect(find.text(planNextWeek), plan == null ? findsNothing : findsOneWidget);
    }
    await tap(tester, find.text(planNextWeek));
    expect(opened, 1);
  });

  for (final (look, scale) in [(Brightness.light, 1.0), (Brightness.dark, 1.0), (Brightness.light, 2.0)]) {
    testWidgets('lange Namen, ${look.name}, Schrift ${scale}fach: nichts läuft über, Kontrast und Tippflächen', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await fill(tester);
      await tester.runAsync(() async {
        await addChore(db, (await db.liveRooms()).single.id, (
          title: 'Badezimmerspiegel und Schränkchen gründlich abwischen',
          every: 7,
          minutes: 10,
        ));
        await db.saveDish(
          const DishesCompanion(
            name: Value('Kartoffelgratin mit Süßkartoffeln, Lauch und ganz viel Käse'),
            effort: Value(Effort.cook),
          ),
          '',
        );
      });
      await show(tester, apply(), scale: scale, look: look, height: 9000);
      expect(tester.takeException(), isNull);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      await takePicture(tester, 'woche-${look.name}-$scale');
      final row = find.textContaining('Badezimmerspiegel');
      if (seen(row)) {
        await tap(tester, row.first);
        await tap(tester, find.text('Etwas anderes'));
        await tap(tester, find.text('Anderer Tag'));
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await takePicture(tester, 'woche-zeile-${look.name}-$scale');
      }
      semantics.dispose();
    });
  }

  testWidgets('Symbol der Kachel', (tester) async {
    await tester.pumpWidget(
      RepaintBoundary(
        key: pictureFrame,
        child: MaterialApp(
          theme: buildTheme(Brightness.light),
          home: const Scaffold(
            body: Row(
              children: [
                Symbol(Sym.week, size: 88, ink: onCover, spark: apricot),
                Symbol(Sym.appt, size: 88, ink: onCover, spark: apricot),
                Symbol(Sym.history, size: 88, ink: onCover, spark: apricot),
              ],
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    await takePicture(tester, 'woche-symbol');
  });
}
