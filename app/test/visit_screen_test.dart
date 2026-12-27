import 'dart:async';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/calendar/calendar.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/visits.dart';
import 'package:schritt/data/week_plan.dart';
import 'package:schritt/features/account/server_scope.dart';
import 'package:schritt/features/household/rooms.dart';
import 'package:schritt/features/food/dish_screen.dart';
import 'package:schritt/features/food/shopping_screen.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/features/today/track.dart';
import 'package:schritt/features/visit/visit.dart';
import 'package:schritt/features/visit/visit_screen.dart';
import 'package:schritt/features/visit/visits_screen.dart';
import 'package:schritt/src/rust/api/food.dart' show Effort;
import 'package:schritt/src/rust/frb_generated.dart';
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
  late DateTime at;
  late DateTime noon;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });
  setUp(() async {
    rootBundle.clear();
    cal = _HeldCalendars();
    day = sevenDays[1];
    db = await dbOn(day);
    await db.savePrefs(const SettingsCompanion(foodOn: Value(true), visitOn: Value(true)));
    noon = dayStart(day, 12 * 60);
    at = dayStart(daysBefore(day, -3), 18 * 60);
  });
  tearDown(() => db.close());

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

  Future<void> show(
    WidgetTester tester,
    Widget page,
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
          home: page,
        ),
      ),
    );
    await until(tester, () => seen(ready));
    await tester.pumpAndSettle();
  }

  VisitsScreen list() => VisitsScreen(db: db, live: ValueNotifier<Today?>(null), calendars: cal, now: () => noon);

  PlannedStep step(String title, {int ahead = 0, bool must = true, bool spare = false, int minutes = 10}) => (
    title: title,
    day: daysBefore(at.toIso8601String().substring(0, 10), ahead),
    minutes: minutes,
    must: must,
    spare: spare,
  );

  Future<String> visit({
    List<PlannedStep>? steps,
    String who = 'Freunde',
    String? dishId,
    Treat serve = Treat.nothing,
  }) async {
    await db.applyVisit((
      who: who,
      at: at,
      people: 2,
      serve: serve,
      mustOnly: false,
      dishId: dishId,
      newDish: null,
      snacks: const [],
      steps:
          steps ??
          [
            step('Bad kurz putzen', ahead: 1),
            step('Flur freiräumen', ahead: 1, must: false),
            step('Lüften'),
            step('Staubsaugen', must: false, spare: true),
          ],
    ), (_) => GroceryKind.food);
    return (await db.liveVisits()).last.id;
  }

  VisitScreen page(String id) =>
      VisitScreen(db: db, live: ValueNotifier<Today?>(null), calendars: cal, id: id, now: () => noon);

  Finder ring(String title) =>
      find.descendant(of: find.widgetWithText(TrackRow, title), matching: find.byType(CheckRing));

  Future<void> openSheet(WidgetTester tester) async {
    await show(tester, list(), find.text(noVisit));
    await tap(tester, find.widgetWithText(FilledButton, 'Besuch'));
    await until(tester, () => seen(find.text('Vorschlag ansehen')));
    await tester.pumpAndSettle();
  }

  group('Eintragen', () {
    testWidgets('von leer bis zum Plan, Abgewähltes fehlt, Rückgängig nimmt den Besuch zurück', (tester) async {
      await openSheet(tester);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Freunde'));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Kaffee und Kuchen'));
      await tap(tester, find.widgetWithText(FilterChip, 'Kekse'));
      await takePicture(tester, 'besuch-bogen');
      await tap(tester, find.text('Vorschlag ansehen'));
      await until(tester, () => seen(find.text('So könnte es gehen')));
      expect(find.text('Bad kurz putzen'), findsOneWidget);
      await tap(tester, find.text('Müll rausbringen'));
      await takePicture(tester, 'besuch-vorschlag');
      expect((await tester.runAsync(db.liveVisits))!, isEmpty);
      await tester.tap(find.text('Übernehmen'));
      await tester.tap(find.text('Übernehmen'), warnIfMissed: false);
      await until(tester, () => seen(find.text('Der Plan steht.')));
      final visits = (await tester.runAsync(db.liveVisits))!;
      final steps = (await tester.runAsync(() => db.stepsOf(visits.single.id)))!;
      final titles = {for (final s in steps) s.title};
      expect(titles, containsAll(['Einkaufen', 'Bad kurz putzen', 'Lüften']));
      expect(titles, isNot(contains('Müll rausbringen')));
      expect((await tester.runAsync(() => db.select(db.shopping).get()))!, hasLength(1));
      await tester.pumpAndSettle();
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.text(noVisit)));
    });

    testWidgets('Speichern scheitert: der Bogen bleibt offen und geht danach durch', (tester) async {
      await openSheet(tester);
      await tap(tester, find.text('Vorschlag ansehen'));
      await until(tester, () => seen(find.text('Übernehmen')));
      await tester.runAsync(
        () => db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON visits BEGIN SELECT RAISE(ABORT, 'voll'); END"),
      );
      await tap(tester, find.text('Übernehmen'));
      await until(tester, () => seen(find.text(notSaved)));
      expect(find.text('Lüften'), findsOneWidget);
      await tester.runAsync(() => db.customStatement('DROP TRIGGER voll'));
      await tap(tester, find.text('Übernehmen'));
      await until(tester, () => seen(find.text('Der Plan steht.')));
    });

    testWidgets('Zurück aus dem Vorschlag behält alles, Schließen fragt nach', (tester) async {
      await openSheet(tester);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Eltern'));
      await tap(tester, find.text('Vorschlag ansehen'));
      await until(tester, () => seen(find.text('Zurück')));
      await tap(tester, find.text('Zurück'));
      expect(tester.widget<TextField>(find.byType(TextField).first).controller!.text, 'Eltern');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Änderungen verwerfen?'), findsOneWidget);
    });

    testWidgets('Handwerker braucht nur Platz und Luft', (tester) async {
      await openSheet(tester);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Handwerker'));
      expect(find.text('Was gibt es?'), findsNothing);
      await tap(tester, find.text('Vorschlag ansehen'));
      await until(tester, () => seen(find.text('Platz zum Arbeiten freiräumen')));
      expect(find.byType(CheckboxListTile), findsNWidgets(2));
    });

    testWidgets('Essen: Gericht aus der Liste, „Wir bestellen“ lässt Kochen und Einkaufen weg', (tester) async {
      await openSheet(tester);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Essen'));
      expect(find.text('Noch keine Gerichte. Schreib eins dazu oder bestellt etwas.'), findsOneWidget);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Wir bestellen'));
      await tap(tester, find.text('Vorschlag ansehen'));
      await until(tester, () => seen(find.text('Lüften')));
      expect(find.text('Kochen'), findsNothing);
      expect(find.text('Einkaufen'), findsNothing);
      await tap(tester, find.text('Zurück'));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Wir bestellen'));
      await tester.enterText(find.widgetWithText(TextField, 'Eigenes Gericht'), 'Lasagne');
      await tap(tester, find.text('Vorschlag ansehen'));
      await until(tester, () => seen(find.text('Kochen')));
      await tap(tester, find.text('Übernehmen'));
      await until(tester, () => seen(find.text('Der Plan steht.')));
      expect((await tester.runAsync(db.liveDishes))!.single.name, 'Lasagne');
    });

    testWidgets('zweiter Besuch am selben Tag: geputzt ist dann schon', (tester) async {
      at = dayStart(daysBefore(day, -1), 15 * 60);
      await tester.runAsync(() => visit());
      await show(tester, list(), find.text('Freunde'));
      await tap(tester, find.widgetWithText(FilledButton, 'Besuch'));
      await until(tester, () => seen(find.text('Geputzt ist dann schon.')));
    });

    testWidgets('nach dem Handwerker ist nicht geputzt', (tester) async {
      at = dayStart(daysBefore(day, -1), 10 * 60);
      await tester.runAsync(
        () => visit(who: 'Handwerker', steps: [step('Platz zum Arbeiten freiräumen'), step('Lüften')]),
      );
      await show(tester, list(), find.text('Handwerker'));
      await tap(tester, find.widgetWithText(FilledButton, 'Besuch'));
      await until(tester, () => seen(find.text('Vorschlag ansehen')));
      await tester.pumpAndSettle();
      expect(find.text('Geputzt ist dann schon.'), findsNothing);
      await tap(tester, find.text('Vorschlag ansehen'));
      await until(tester, () => seen(find.text('Bad kurz putzen')));
      // die Luft vom Vormittag hält nicht bis zum Abend
      expect(find.text('Lüften'), findsOneWidget);
    });

    testWidgets('selbst dazugeschriebener Schritt, den es dann ohnehin gibt, steht einmal da', (tester) async {
      await openSheet(tester);
      await tap(tester, find.text('Vorschlag ansehen'));
      await until(tester, () => seen(find.text('Etwas dazuschreiben')));
      await tap(tester, find.text('Etwas dazuschreiben'));
      await tester.enterText(find.byType(TextField).last, 'einkaufen');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settled(tester, db);
      await tester.pumpAndSettle();
      await tap(tester, find.text('Zurück'));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Kaffee und Kuchen'));
      await tap(tester, find.text('Vorschlag ansehen'));
      await until(tester, () => seen(find.text('Einkaufen')));
      expect(find.text('einkaufen'), findsNothing);
    });

    testWidgets('kurz vor dem Essen: bestellen geht auch', (tester) async {
      await tester.runAsync(
        () => db.saveDish(const DishesCompanion(name: Value('Chili'), effort: Value(Effort.cook)), ''),
      );
      await openSheet(tester);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Essen'));
      expect(find.text(orderToo), findsNothing);
      noon = dayStart(day, 17 * 60 + 30);
      at = dayStart(day, 18 * 60);
      final id = (await tester.runAsync(() => visit(steps: const [])))!;
      await show(tester, page(id), find.text('Ändern'));
      await tap(tester, find.text('Ändern'));
      await until(tester, () => seen(find.text('Vorschlag ansehen')));
      await tester.pumpAndSettle();
      expect(find.text(orderToo), findsNothing);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Essen'));
      expect(find.text(orderToo), findsOneWidget);
      await takePicture(tester, 'besuch-knapp');
      await tap(tester, find.widgetWithText(ChoiceChip, 'Wir bestellen'));
      expect(find.text(orderToo), findsNothing);
    });

    testWidgets('Bogen über 04:00 offen: erst neu verteilen, dann speichern', (tester) async {
      await openSheet(tester);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Freunde'));
      await tap(tester, find.text('Vorschlag ansehen'));
      await until(tester, () => seen(find.text('Übernehmen')));
      day = db.day = nextDay(day);
      noon = dayStart(day, 8 * 60);
      await tap(tester, find.text('Übernehmen'));
      await until(tester, () => seen(find.text(newDayNote)));
      expect((await tester.runAsync(db.liveVisits))!, isEmpty);
      await tap(tester, find.text('Übernehmen'));
      await until(tester, () => seen(find.text('Der Plan steht.')));
      final only = (await tester.runAsync(db.liveVisits))!.single;
      final steps = (await tester.runAsync(() => db.stepsOf(only.id)))!;
      expect({for (final s in steps) s.day}, {day});
    });

    testWidgets('Bogen offen, bis der Besuch vorbei ist: zurück zum Datum statt speichern', (tester) async {
      await openSheet(tester);
      await tap(tester, find.text('Vorschlag ansehen'));
      await until(tester, () => seen(find.text('Übernehmen')));
      day = db.day = nextDay(day);
      noon = dayStart(day, 20 * 60);
      await tap(tester, find.text('Übernehmen'));
      await until(tester, () => seen(find.text('Der Zeitpunkt ist schon vorbei.')));
      expect((await tester.runAsync(db.liveVisits))!, isEmpty);
    });

    testWidgets('Datum und Uhrzeit haben ein Symbol', (tester) async {
      await openSheet(tester);
      expect(find.byIcon(Icons.event_rounded), findsOneWidget);
      expect(find.byIcon(Icons.schedule_rounded), findsOneWidget);
    });

    testWidgets('Getränke und Snacks gehen auch beim Essen und beim Bestellen auf die Liste', (tester) async {
      await tester.runAsync(
        () => db.saveDish(
          const DishesCompanion(name: Value('Chili'), effort: Value(Effort.cook), servings: Value(2)),
          '400 g Bohnen',
        ),
      );
      await openSheet(tester);
      expect(find.widgetWithText(FilterChip, 'Saft'), findsNothing);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Essen'));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Chili'));
      await tap(tester, find.widgetWithText(FilterChip, 'Saft'));
      await tap(tester, find.text('Vorschlag ansehen'));
      await until(tester, () => seen(find.text('Kommt auf die Einkaufsliste')));
      expect(find.text('Die Zutaten für Chili, 2 Portionen'), findsOneWidget);
      expect(find.text('Saft'), findsOneWidget);
      await tap(tester, find.text('Zurück'));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Wir bestellen'));
      expect(tester.widget<FilterChip>(find.widgetWithText(FilterChip, 'Saft')).selected, isTrue);
      await tap(tester, find.text('Vorschlag ansehen'));
      await until(tester, () => seen(find.text('Kommt auf die Einkaufsliste')));
      expect(find.textContaining('Die Zutaten'), findsNothing);
      await tap(tester, find.text('Übernehmen'));
      final names = [for (final (_, g) in (await tester.runAsync(db.shoppingList))!) g.name];
      expect(names, ['Saft']);
    });

    testWidgets('Einkaufsliste: der Satz steht nur da, wenn etwas dazukommt', (tester) async {
      final id = (await tester.runAsync(() async {
        final dish = await db.saveDish(
          const DishesCompanion(name: Value('Chili'), effort: Value(Effort.cook), servings: Value(2)),
          '400 g Bohnen',
        );
        return visit(dishId: dish, serve: Treat.meal, steps: [step('Kochen', minutes: 60)]);
      }))!;
      Future<void> propose(int more) async {
        await show(tester, page(id), find.text('Ändern'));
        await tap(tester, find.text('Ändern'));
        await until(tester, () => seen(find.text('Vorschlag ansehen')));
        await tester.pumpAndSettle();
        for (var i = 0; i < more; i++) {
          await tap(tester, find.byTooltip('Ein Gast mehr'));
        }
        await tap(tester, find.text('Vorschlag ansehen'));
        await until(tester, () => seen(find.text('Übernehmen')));
        await tester.pumpAndSettle();
      }

      await propose(0);
      expect(find.text('Kommt auf die Einkaufsliste'), findsNothing);
      await propose(3);
      expect(find.text('Die Zutaten für Chili, noch 3 Portionen'), findsOneWidget);
      await takePicture(tester, 'besuch-mehr-gaeste');
      await tap(tester, find.text('Übernehmen'));
      await until(tester, () => seen(find.text('Der Plan steht.')));
      expect((await tester.runAsync(() => db.select(db.shopping).get()))!.single.amount, 1200);
    });

    testWidgets('Gericht inzwischen gelöscht: der Bogen geht auf und bietet ein eigenes an', (tester) async {
      final id = (await tester.runAsync(() async {
        final dish = await db.saveDish(
          const DishesCompanion(name: Value('Chili'), effort: Value(Effort.cook), servings: Value(2)),
          '400 g Bohnen',
        );
        final id = await visit(dishId: dish, serve: Treat.meal, steps: [step('Kochen', minutes: 60)]);
        await db.deleteDish(dish);
        return id;
      }))!;
      await show(tester, page(id), find.text('Ändern'));
      await tap(tester, find.text('Ändern'));
      await until(tester, () => seen(find.text('Vorschlag ansehen')));
      await tester.pumpAndSettle();
      await tap(tester, find.byTooltip('Ein Gast mehr'));
      expect(find.widgetWithText(TextField, 'Eigenes Gericht'), findsOneWidget);
      await tap(tester, find.text('Vorschlag ansehen'));
      await until(tester, () => seen(find.text('Übernehmen')));
      expect(tester.takeException(), isNull);
      expect(find.text('Kommt auf die Einkaufsliste'), findsNothing);
    });

    testWidgets('Gericht gelöscht, während der Vorschlag über 04:00 offen steht: kein Absturz', (tester) async {
      final dish = (await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(calendarOn: Value(true), readCalendarIds: Value('["g"]')));
        return db.saveDish(const DishesCompanion(name: Value('Chili'), effort: Value(Effort.cook)), '400 g Bohnen');
      }))!;
      await openSheet(tester);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Essen'));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Chili'));
      await tap(tester, find.text('Vorschlag ansehen'));
      await until(tester, () => seen(find.text('Kommt auf die Einkaufsliste')));
      await tester.runAsync(() => db.deleteDish(dish));
      day = db.day = nextDay(day);
      noon = dayStart(day, 8 * 60);
      cal.gate = Completer();
      await tap(tester, find.text('Übernehmen'));
      await until(tester, () => seen(find.text(newDayNote)));
      expect(tester.takeException(), isNull);
      cal.gate!.complete();
      await settled(tester, db);
      expect(find.text('Kommt auf die Einkaufsliste'), findsNothing);
    });

    testWidgets('Zutaten schon selbst auf der Liste: der Vorschlag sagt es', (tester) async {
      await tester.runAsync(() async {
        final dish = await db.saveDish(
          const DishesCompanion(name: Value('Chili'), effort: Value(Effort.cook), servings: Value(2)),
          '400 g Bohnen',
        );
        final tomorrow = nextDay(day);
        await db.planDish(tomorrow, dish);
        await db.listDishes(await db.unlisted(tomorrow, tomorrow), (_) => GroceryKind.food);
      });
      await openSheet(tester);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Essen'));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Chili'));
      await tap(tester, find.text('Vorschlag ansehen'));
      await until(tester, () => seen(find.text('Kochen')));
      expect(find.text('Zutaten für Chili stehen schon auf der Liste. Schau nach der Menge.'), findsOneWidget);
      expect(find.text('Kommt auf die Einkaufsliste'), findsNothing);
      await takePicture(tester, 'besuch-schon-auf-der-liste');
    });

    testWidgets('zweiter Besuch zieht auf einen anderen Tag um: das Putzen kommt angehakt dazu', (tester) async {
      final id = (await tester.runAsync(() async {
        await visit(who: 'Eltern', steps: [step('Bad kurz putzen'), step('Lüften')]);
        // „Müll rausbringen“ hat Mika hier selbst weggelassen
        return visit(who: 'Nachbarn', steps: [step('Platz zum Sitzen freiräumen'), step('Lüften')]);
      }))!;
      await show(tester, page(id), find.text('Ändern'));
      await tap(tester, find.text('Ändern'));
      await until(tester, () => seen(find.text('Vorschlag ansehen')));
      await tester.pumpAndSettle();
      await tap(tester, find.byIcon(Icons.event_rounded));
      await tap(tester, find.text('20'));
      await tap(tester, find.text('OK'));
      await tap(tester, find.text('Vorschlag ansehen'));
      await until(tester, () => seen(find.text('Übernehmen')));
      bool on(String title) => tester.widget<CheckboxListTile>(find.widgetWithText(CheckboxListTile, title)).value!;
      expect((on('Bad kurz putzen'), on('Müll rausbringen')), (true, false));
    });

    testWidgets('nachts um eins ist „morgen“ der nächste App-Tag', (tester) async {
      noon = dayStart(nextDay(day), 60);
      await openSheet(tester);
      expect(find.text('Mittwoch, 13. Jan.'), findsOneWidget);
    });

    testWidgets('Gericht ohne Zutaten: kein Satz zur Einkaufsliste', (tester) async {
      await tester.runAsync(
        () => db.saveDish(const DishesCompanion(name: Value('Chili'), effort: Value(Effort.cook)), ''),
      );
      await openSheet(tester);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Essen'));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Chili'));
      await tap(tester, find.text('Vorschlag ansehen'));
      await until(tester, () => seen(find.text('Kochen')));
      expect(find.text('Kommt auf die Einkaufsliste'), findsNothing);
    });

    testWidgets('wenig Antrieb wählt „Nur das Nötigste“ vor, sonst „In Ruhe“', (tester) async {
      await openSheet(tester);
      expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'In Ruhe')).selected, isTrue);
      await tester.runAsync(
        () => db
            .into(db.moods)
            .insert(MoodsCompanion.insert(id: 'm', day: day, drive: const Value(2), updatedAt: DateTime.now())),
      );
      await openSheet(tester);
      expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Nur das Nötigste')).selected, isTrue);
      await tap(tester, find.text('Vorschlag ansehen'));
      await until(tester, () => seen(find.text('Lüften')));
      expect(find.text('Staubsaugen'), findsNothing);
    });
  });

  group('Seite', () {
    testWidgets('„Nur das Nötigste“ und zurück ohne Verlust', (tester) async {
      final id = (await tester.runAsync(() => visit()))!;
      await show(tester, page(id), find.text('Bad kurz putzen'));
      await takePicture(tester, 'besuch-seite');
      expect(find.text('Wenn noch Luft ist'), findsOneWidget);
      await tap(tester, find.text('Nur das Nötigste'));
      await until(tester, () => !seen(find.text('Flur freiräumen')));
      expect(find.text('Staubsaugen'), findsNothing);
      expect(find.text('Bad kurz putzen'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1100)));
      await tap(tester, find.text('Alles zeigen'));
      await until(tester, () => seen(find.text('Flur freiräumen')));
      expect(find.text('Staubsaugen'), findsOneWidget);
    });

    testWidgets('abhaken, Doppeltipp, Rückgängig', (tester) async {
      final id = (await tester.runAsync(() => visit()))!;
      Future<int> done() async => (await tester.runAsync(() => db.stepsOf(id)))!.where((s) => s.doneAt != null).length;
      await show(tester, page(id), find.text('Lüften'));
      await tester.tap(ring('Lüften'));
      // der zweite Tipp trifft schon den umgedrehten Haken
      await until(tester, () => tester.widget<CheckRing>(ring('Lüften')).done);
      await tester.tap(ring('Lüften'));
      await settled(tester, db);
      expect(await done(), 1);
      await tester.pumpAndSettle();
      await tap(tester, find.text('Rückgängig'));
      expect(await done(), 0);
    });

    testWidgets('versehentlich wieder offen: Rückgängig stellt genau die alte Erledigung her', (tester) async {
      final id = (await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(householdOn: Value(true)));
        await addChore(db, await db.addRoom('Küche'), (title: 'Müll rausbringen', every: 3, minutes: 5));
        final id = await visit(steps: [step('Müll rausbringen'), step('Lüften')]);
        await db.tickStep((await db.stepsOf(id)).firstWhere((s) => s.title == 'Müll rausbringen').id, done: true);
        return id;
      }))!;
      final friday = (await tester.runAsync(db.liveCompletions))!.single;
      final was = (await tester.runAsync(() => db.stepsOf(id)))!;
      db.day = nextDay(day);
      await show(tester, page(id), find.text('Müll rausbringen'));
      await tap(tester, ring('Müll rausbringen'));
      expect((await tester.runAsync(db.liveCompletions))!, isEmpty);
      await tap(tester, find.text('Rückgängig'));
      final again = (await tester.runAsync(db.liveCompletions))!.single;
      expect((again.id, again.localDay, again.doneAt), (friday.id, day, friday.doneAt));
      final now = (await tester.runAsync(() => db.stepsOf(id)))!;
      expect(
        {for (final s in now) (s.id, s.doneAt, s.taskDoneAt)},
        {for (final s in was) (s.id, s.doneAt, s.taskDoneAt)},
      );
    });

    testWidgets('„Reicht so“, dann Ändern: nichts steht wieder angehakt da', (tester) async {
      final id = (await tester.runAsync(() async {
        final id = await visit();
        await db.dropOpenSteps(id);
        return id;
      }))!;
      await show(tester, page(id), find.text('Ändern'));
      await tap(tester, find.text('Ändern'));
      await until(tester, () => seen(find.text('Vorschlag ansehen')));
      await tap(tester, find.text('Vorschlag ansehen'));
      await until(tester, () => seen(find.text('Übernehmen')));
      expect(
        {for (final box in tester.widgetList<CheckboxListTile>(find.byType(CheckboxListTile))) box.value},
        {false},
      );
    });

    testWidgets('Essen ist aus: Ändern lässt Gericht und Essensplan in Ruhe', (tester) async {
      final id = (await tester.runAsync(() async {
        final dish = await db.saveDish(const DishesCompanion(name: Value('Chili'), effort: Value(Effort.cook)), '');
        final id = await visit(dishId: dish, serve: Treat.meal, steps: [step('Kochen', minutes: 60)]);
        await db.savePrefs(const SettingsCompanion(foodOn: Value(false)));
        return id;
      }))!;
      await show(tester, page(id), find.text('Ändern'));
      await tap(tester, find.text('Ändern'));
      await until(tester, () => seen(find.text('Vorschlag ansehen')));
      await tap(tester, find.text('Vorschlag ansehen'));
      await until(tester, () => seen(find.text('Übernehmen')));
      await tap(tester, find.text('Übernehmen'));
      await until(tester, () => seen(find.text('Der Plan steht.')));
      expect((await tester.runAsync(db.liveVisits))!.single.dishId, isNotNull);
      final there = appDayOf(at, 240);
      expect((await tester.runAsync(() => db.planBetween(there, there)))!, hasLength(1));
    });

    testWidgets('Schritt weglassen und Dauer ändern', (tester) async {
      final id = (await tester.runAsync(() => visit()))!;
      await show(tester, page(id), find.text('Lüften'));
      await tap(tester, find.text('Bad kurz putzen'));
      await tap(tester, find.byTooltip('Länger'));
      await tap(tester, find.text('Fertig'));
      await until(tester, () => seen(find.text('Bad kurz putzen: 15\u00a0min')));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
      await tap(tester, find.text('Bad kurz putzen'));
      await tap(tester, find.text('Weglassen'));
      await until(tester, () => !seen(find.text('Bad kurz putzen')));
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.text('Bad kurz putzen')));
    });

    testWidgets('„Reicht so“ räumt Offenes weg, ohne es zu benennen', (tester) async {
      final id = (await tester.runAsync(() => visit()))!;
      await show(tester, page(id), find.text('Lüften'));
      await tap(tester, find.text('Reicht so'));
      await until(tester, () => seen(find.text('Mehr brauchst du nicht zu machen.')));
      expect(find.byType(TrackRow), findsNothing);
      expect(find.text('Das reicht so.'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.text('Lüften')));
    });

    testWidgets('am Tag selbst: wann anfangen, danach kein Wort mehr', (tester) async {
      at = dayStart(day, 18 * 60);
      final id = (await tester.runAsync(
        () => visit(steps: [step('Kochen', minutes: 60), step('Lüften', minutes: 5)]),
      ))!;
      await show(tester, page(id), find.text('Kochen'));
      expect(find.text('Fang gegen 16:40 an, dann passt es.'), findsOneWidget);
      noon = dayStart(day, 17 * 60);
      await show(tester, page(id), find.text('Kochen'));
      expect(find.textContaining('Fang gegen'), findsNothing);
      noon = dayStart(day, 19 * 60);
      await show(tester, page(id), find.text('Löschen'));
      expect(find.text('Kochen'), findsNothing);
    });

    testWidgets('Offenes von gestern steht bei heute, ohne Hinweis', (tester) async {
      at = dayStart(daysBefore(day, -1), 18 * 60);
      final id = (await tester.runAsync(() => visit(steps: [step('Bad kurz putzen', ahead: 2), step('Lüften')])))!;
      await show(tester, page(id), find.text('Bad kurz putzen'));
      expect(find.text('Heute'), findsOneWidget);
      expect(find.text('Gestern'), findsNothing);
    });

    testWidgets('absagen: Schritte weg, das Gericht bleibt, Rückgängig', (tester) async {
      final id = (await tester.runAsync(() async {
        final dish = await db.saveDish(const DishesCompanion(name: Value('Chili'), effort: Value(Effort.cook)), '');
        return visit(dishId: dish, serve: Treat.meal, steps: [step('Kochen', minutes: 60)]);
      }))!;
      await show(tester, page(id), find.text('Kochen'));
      expect(find.text('Chili · 60\u00a0min'), findsOneWidget);
      await tap(tester, find.text('Besuch absagen'));
      await until(tester, () => seen(find.text('$canceledNote $canceledDish')));
      expect(find.text('Kochen'), findsNothing);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.text('Kochen')));
    });

    testWidgets('ändern: Weggelassenes bleibt weg, Erledigtes bleibt erledigt', (tester) async {
      final id = (await tester.runAsync(() async {
        final id = await visit(steps: [step('Bad kurz putzen', ahead: 1), step('Lüften'), step('Tisch decken')]);
        await db.tickStep((await db.stepsOf(id)).firstWhere((s) => s.title == 'Bad kurz putzen').id, done: true);
        return id;
      }))!;
      await show(tester, page(id), find.text('Ändern'));
      await tap(tester, find.text('Ändern'));
      await until(tester, () => seen(find.text('Vorschlag ansehen')));
      await tap(tester, find.text('Vorschlag ansehen'));
      await until(tester, () => seen(find.text('Übernehmen')));
      bool on(String title) => tester.widget<CheckboxListTile>(find.widgetWithText(CheckboxListTile, title)).value!;
      expect((on('Lüften'), on('Tisch decken'), on('Müll rausbringen')), (true, true, false));
      expect(find.widgetWithText(CheckboxListTile, 'Bad kurz putzen'), findsNothing);
      await tap(tester, find.text('Übernehmen'));
      await until(tester, () => seen(find.text('Der Plan steht.')));
      final steps = (await tester.runAsync(() => db.stepsOf(id)))!;
      expect(
        {for (final s in steps) (s.title, s.doneAt != null)},
        {('Bad kurz putzen', true), ('Lüften', false), ('Tisch decken', false)},
      );
    });
  });

  testWidgets('aus: nur die Zeile zum Einschalten', (tester) async {
    await tester.runAsync(() async {
      await visit();
      await db.savePrefs(const SettingsCompanion(visitOn: Value(false)));
    });
    await show(tester, list(), find.text(visitOff));
    expect(find.text('Aus'), findsOneWidget);
    expect(find.text('Freunde'), findsNothing);
    expect(find.widgetWithText(FilledButton, 'Besuch'), findsNothing);
    await tap(tester, find.byType(Switch));
    await until(tester, () => seen(find.text('Freunde')));
    expect((await tester.runAsync(db.prefs))!.visitOn, isTrue);
  });

  testWidgets('Liste: Abgesagtes und Vergangenes unter „Früher“, löschen mit Rückgängig', (tester) async {
    await tester.runAsync(() async {
      await db.cancelVisit(await visit(who: 'Nachbarn', steps: const []));
      at = dayStart(daysBefore(day, 5), 18 * 60);
      await visit(who: 'Eltern', steps: const []);
    });
    await show(tester, list(), find.text('Früher'));
    expect(find.text(noVisit), findsOneWidget);
    expect(find.text('Eltern'), findsNothing);
    await tap(tester, find.text('Früher'));
    expect(find.textContaining('Abgesagt'), findsOneWidget);
    expect(
      tester.getSemantics(find.bySemanticsLabel(RegExp('^Eltern'))),
      isSemantics(isButton: true, hasTapAction: true),
    );
    expect(find.bySemanticsLabel('Besuch eintragen'), findsOneWidget);
    await takePicture(tester, 'besuch-liste');
    await tap(tester, find.text('Eltern'));
    await until(tester, () => seen(find.text('Löschen')));
    await tap(tester, find.text('Löschen'));
    await until(tester, () => !seen(find.text('Löschen')));
    expect(find.text('Gelöscht: Eltern'), findsOneWidget);
    await tap(tester, find.text('Rückgängig'));
    await until(tester, () => (seen(find.text('Eltern'))));
  });

  for (final (look, scale) in [(Brightness.light, 1.0), (Brightness.dark, 1.0), (Brightness.light, 2.0)]) {
    testWidgets('${look.name}, Schrift ${scale}fach: nichts läuft über, Kontrast und Tippflächen', (tester) async {
      final semantics = tester.ensureSemantics();
      Future<void> check(String name) async {
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        await takePicture(tester, 'besuch-$name-${look.name}-$scale');
      }

      final id = (await tester.runAsync(
        () => visit(
          who: 'Freunde aus der alten Nachbarschaft Süd',
          steps: [
            step('Bad kurz putzen', ahead: 1),
            step('Frisches Handtuch hinhängen und den Flur freiräumen', ahead: 1, must: false),
            step('Lüften'),
            step('Staubsaugen', must: false, spare: true),
          ],
        ),
      ))!;
      await show(tester, page(id), find.text('Lüften'), scale: scale, look: look, height: 9000);
      await check('seite');
      await tap(tester, find.text('Ändern'));
      await until(tester, () => seen(find.text('Vorschlag ansehen')));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Kaffee und Kuchen'));
      await check('bogen');
      await tap(tester, find.text('Vorschlag ansehen'));
      await until(tester, () => seen(find.text('Übernehmen')));
      await tester.pumpAndSettle();
      await check('vorschlag');
      semantics.dispose();
    });
  }

  testWidgets('bei „Einkaufen“ und „Kochen“ führt ein Knopf zur Liste und zum Rezept', (tester) async {
    late final String dish;
    late final String id;
    late final String plain;
    await tester.runAsync(() async {
      dish = await db.saveDish(
        const DishesCompanion(name: Value('Chili'), effort: Value(Effort.cook), servings: Value(2)),
        '400 g Bohnen',
      );
      final steps = [step('Einkaufen', ahead: 1), step('Kochen')];
      id = await visit(steps: steps, dishId: dish, serve: Treat.meal);
      plain = await visit(steps: steps, who: 'Familie', serve: Treat.meal);
    });
    await show(tester, page(id), find.text('Rezept'));
    await takePicture(tester, 'besuch-knoepfe');
    await show(tester, page(id), find.text('Rezept'), scale: 2);
    expect(tester.takeException(), isNull);
    await tap(tester, find.text('Einkaufsliste'));
    await until(tester, () => seen(find.byType(ShoppingScreen)));
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tap(tester, find.text('Rezept'));
    await until(tester, () => seen(find.byType(DishScreen)));
    await tester.pageBack();
    await tester.pumpAndSettle();
    // erledigt braucht es den Weg nicht mehr
    await tap(tester, ring('Kochen'));
    await until(tester, () => !seen(find.text('Rezept')));

    await show(tester, page(plain), find.text('Einkaufsliste'));
    expect(find.text('Rezept'), findsNothing);
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(foodOn: Value(false))));
    await show(tester, page(plain), find.text('Einkaufen'));
    expect(find.text('Einkaufsliste'), findsNothing);
  });

  testWidgets('die Einkaufsliste von hier liest auch Bons, ohne Konto nicht', (tester) async {
    final store = Keystore()..plugIn();
    addTearDown(store.unplug);
    store.entries['sync_refresh'] = 'r0';
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(receiptsOn: Value(true))));
    final id = (await tester.runAsync(() => visit(steps: [step('Einkaufen')])))!;
    final link = linkFor(db, Account(FakeServer()));
    Future<void> list({required bool server}) async {
      await show(
        tester,
        page(id),
        find.text('Einkaufsliste'),
        around: server ? (_, child) => ServerScope(link: link, unlocker: FakeUnlocker(), child: child!) : null,
      );
      await tap(tester, find.text('Einkaufsliste'));
      await until(tester, () => seen(find.byType(ShoppingScreen)) && seen(find.text('Die Liste ist leer.')));
    }

    await list(server: true);
    await until(tester, () => seen(find.text('Bon einlesen')));
    store.entries.clear();
    await list(server: true);
    expect(find.text('Bon einlesen'), findsNothing);
    await list(server: false);
    expect(find.text('Bon einlesen'), findsNothing);
  });
}
