import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/cook.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/kcal_days.dart';
import 'package:schritt/data/money.dart' show MoneyDb;
import 'package:schritt/data/stash.dart';
import 'package:schritt/data/week_plan.dart';
import 'package:schritt/features/food/dish_screen.dart';
import 'package:schritt/features/food/dishes_screen.dart';
import 'package:schritt/features/food/earlier_screen.dart';
import 'package:schritt/features/food/food.dart';
import 'package:schritt/features/food/food_screen.dart';
import 'package:schritt/features/food/in_shop.dart';
import 'package:schritt/features/food/meal_sheet.dart';
import 'package:schritt/features/food/often_screen.dart';
import 'package:schritt/features/food/plan_screen.dart';
import 'package:schritt/features/food/shopping_screen.dart';
import 'package:schritt/features/money/deadline.dart' show DeadlineRow;
import 'package:schritt/features/more/tile.dart';
import 'package:schritt/features/purchases/home_screen.dart';
import 'package:schritt/features/purchases/purchases.dart' show homeHeading, lowHeading, lowOff;
import 'package:schritt/features/settings/areas_screen.dart';
import 'package:schritt/features/shell/section_bar.dart';
import 'package:schritt/features/shell/shell.dart';
import 'package:schritt/features/shell/suggestions.dart';
import 'package:schritt/features/stash/stash.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/features/today/today_screen.dart';
import 'package:schritt/features/today/track.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/src/rust/api/food.dart';
import 'package:schritt/src/rust/api/money.dart' show MoneyFlow, NoticeUnit;
import 'package:schritt/src/rust/api/tag.dart';
import 'package:schritt/src/rust/api/tasks.dart' show RepeatKind;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import 'fakes.dart';
import 'pictures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DatedDb db;
  late String day;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    rootBundle.clear();
    db = await bareDb();
    await db.savePrefs(
      const SettingsCompanion(
        foodOn: Value(true),
        stashOn: Value(true),
        shopOn: Value(true),
        lowOn: Value(true),
        onboarded: Value(true),
        notifyAsked: Value(true),
      ),
    );
    day = await db.today();
    await db.setGoal(1, day);
  });
  tearDown(() => db.close());

  Future<Dish> dish(String name, Effort effort, [String lines = '']) async {
    final id = await db.saveDish(DishesCompanion(name: Value(name), effort: Value(effort)), lines);
    return (await db.liveDishes()).firstWhere((d) => d.id == id);
  }

  Future<String> eaten(Dish d, String on, {int? liked}) =>
      db.saveMeal(MealsCompanion(day: Value(on), name: Value(d.name), dishId: Value(d.id), liked: Value(liked)));

  Future<List<String>> list() async => [
    for (final (s, g) in await db.shoppingList())
      [if (s.doneAt != null) 'ab', g.name, if (s.amount != null) amountText(s.amount, s.unit)].join(' '),
  ];

  Future<List<ShopWish>> wishes(Dish d) async => [
    for (final i in await db.dishLines(d.id))
      (name: i.name, amount: i.amount, unit: i.unit, kind: GroceryKind.food, line: i.id),
  ];

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  Future<void> until(WidgetTester tester, bool Function() there, [String? why]) async {
    for (var i = 0; i < 60 && !there(); i++) {
      await settle(tester);
    }
    expect(there(), isTrue, reason: why);
  }

  bool seen(Finder f) => f.evaluate().isNotEmpty;

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    // so lange ist eine neue Frage auf „Heute“ gegen Doppeltipps gesperrt
    await tester.pump(const Duration(milliseconds: 420));
    await tester.tap(f);
    await settle(tester);
  }

  Future<T> read<T>(WidgetTester tester, Future<T> Function() from) async => (await tester.runAsync(from)) as T;

  Future<List<Meal>> meals(WidgetTester tester) => read(tester, db.liveMeals);

  Future<void> full(WidgetTester tester, String table) => tester.runAsync(
    () => db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON $table BEGIN SELECT RAISE(ABORT, 'voll'); END"),
  );

  void tall(WidgetTester tester, {double scale = 1}) {
    tester.view.physicalSize = const Size(1080, 7500);
    tester.view.devicePixelRatio = 3;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
  }

  Future<void> start(WidgetTester tester, {double scale = 1, int hour = 12, Brightness look = Brightness.light}) async {
    tall(tester, scale: scale);
    final notifier = FakeNotifier();
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: buildTheme(look),
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: Shell(
          db: db,
          notifier: notifier,
          calendars: FakeCalendars(),
          unlocker: FakeUnlocker(),
          replanner: Replanner(
            db,
            notifier,
            FakeCalendars(),
            waker: FakeWaker(),
            vision: FakeVision(),
            dir: Directory.systemTemp,
          ),
          now: () => berlin(day, hour),
          boegen: () async => const [],
        ),
      ),
    );
    await until(tester, () => seen(find.byType(SectionBar)));
    await settle(tester);
  }

  Finder point(String word) => find.descendant(of: find.byType(SectionBar), matching: find.text(word));

  Future<void> openFood(WidgetTester tester, {double scale = 1}) async {
    await start(tester, scale: scale);
    await tester.tap(point('Essen'));
    await until(tester, () => seen(find.widgetWithText(FilledButton, 'Eintragen')));
  }

  // zwei Tipps an dieselbe Stelle, der zweite, sobald die Zeile weg ist; false, wenn die Sperre da schon vorbei war
  Future<bool> twice(WidgetTester tester, Finder f, bool Function() moved) async {
    final spot = tester.getCenter(f);
    final since = Stopwatch()..start();
    await tester.tapAt(spot);
    for (var i = 0; i < 100 && !moved(); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump();
    }
    await tester.tapAt(spot);
    final quick = since.elapsedMilliseconds < 350;
    await settle(tester);
    return quick;
  }

  Finder field(String label) => find.descendant(
    of: find.byWidgetPredicate((w) => w is Semantics && w.properties.label == label),
    matching: find.byType(TextField),
  );

  // der App-Tag wechselt, ohne dass die Uhr weiterläuft: erst gilt noch gestern, dann heute
  Future<(String, String)> beforeDayEnd() async {
    final zone = noonZone();
    final now = tz.TZDateTime.now(tz.getLocation(zone));
    await db.savePrefs(SettingsCompanion(timeZone: Value(zone), dayStartMin: Value(now.hour * 60 + now.minute + 5)));
    final before = await db.today();
    final after = todayLocal(timeZone: zone, dayStartMin: 0);
    expect(nextDay(before), after);
    return (before, after);
  }

  Future<void> passDayEnd(WidgetTester tester) async {
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(dayStartMin: Value(0))));
    await settle(tester);
    await settle(tester);
  }

  group('Vorschläge', () {
    test('Gerichte für jeden Aufwand, viele ohne Kochen, keins doppelt', () async {
      final ideas = await loadFoodIdeas();
      expect({for (final d in ideas.dishes) nameKey(name: d.name)}, hasLength(ideas.dishes.length));
      for (final effort in Effort.values) {
        expect(ideas.dishes.where((d) => d.effort == effort).length, greaterThanOrEqualTo(5), reason: effort.name);
      }
      expect(ideas.dishes.where((d) => d.effort == Effort.none).length, greaterThanOrEqualTo(8));
      expect({for (final n in ideas.starters()) ideas.named(n)!.effort}, Effort.values.toSet());
      for (final name in ['Tiefkühlpizza', 'Rührei mit Brot']) {
        expect(ideas.named(name)!.effort, Effort.quick, reason: name);
      }
      expect(ideas.kindOf(' klopapier'), GroceryKind.household);
      expect(ideas.kindOf('Brot'), GroceryKind.food);
    });

    test('Drogerie und Haushalt sind kein Essen', () async {
      final ideas = await loadFoodIdeas();
      for (final name in ['Deo', 'handseife', 'Feuchttücher', 'Backpapier', 'Zahnseide', 'Alufolie']) {
        expect(ideas.kindOf(name), GroceryKind.household, reason: name);
      }
      for (final name in ['Milch', 'Datteln', 'Tiefkühlpizza']) {
        expect(ideas.kindOf(name), GroceryKind.food, reason: name);
      }
    });

    test('Rezept übernehmen: der alte Name aus der Vorlage steht nicht noch einmal da', () async {
      final id = await db.saveDish(
        const DishesCompanion(name: Value('Chili'), effort: Value(Effort.cook), servings: Value(2)),
        '1 Dose Tomaten\n1 Dose Kidneybohnen',
      );
      for (final i in await db.dishLines(id)) {
        await (db.update(
          db.ingredients,
        )..where((row) => row.id.equals(i.id))).write(IngredientsCompanion(name: Value(i.raw.substring(2))));
      }
      await takeSteps(db, await db.dish(id), await db.dishLines(id), (await loadFoodIdeas()).named('Chili')!);
      final names = [for (final i in await db.dishLines(id)) i.name];
      expect(names.where((n) => n.contains('Tomaten') || n.contains('Kidney')), ['Dose Tomaten', 'Dose Kidneybohnen']);
    });

    test('Mengen der Vorlagen versteht Rust ganz', () async {
      for (final d in (await loadFoodIdeas()).dishes) {
        for (final line in d.ingredients) {
          final read = ingredientLine(line: line);
          expect(read.name, isNot(matches(r'\d')), reason: line);
          expect(read.amount != null, line.startsWith(RegExp(r'\d')), reason: line);
        }
      }
    });

    test('Zutaten heißen wie in der Einkaufsliste, sonst stünde dieselbe Sache zweimal da', () async {
      final ideas = await loadFoodIdeas();
      final names = {
        for (final d in ideas.dishes)
          for (final line in d.ingredients) ingredientLine(line: line).name,
      };
      expect(names.intersection({'Zwiebel', 'Apfel', 'Banane', 'Kartoffel', 'Möhre', 'Tomate', 'Ei'}), isEmpty);
      expect(ideas.food, containsAll(['Zwiebeln', 'Äpfel', 'Bananen']));
      expect(names, containsAll(['Kidneybohnen aus der Dose', 'Tomaten aus der Dose']));
      expect(names.where((n) => n.startsWith(RegExp('(Dose|Glas|Scheiben?) '))), isEmpty);
    });

    test('jede Vorlage mit Zutaten sagt, wie es geht', () async {
      for (final d in (await loadFoodIdeas()).dishes) {
        expect(d.steps.trim().isEmpty, d.ingredients.isEmpty, reason: d.name);
      }
    });

    test('Rezept übernehmen: Fehlendes kommt dazu, eigene Zeilen und Mengen bleiben', () async {
      final ideas = await loadFoodIdeas();
      final id = await db.saveDish(
        const DishesCompanion(name: Value('Rührei mit Brot'), effort: Value(Effort.quick)),
        '4 Eier\nErbsen',
      );
      final had = await db.dishLines(id);
      await takeSteps(db, await db.dish(id), had, ideas.named('Rührei mit Brot')!);
      final lines = [for (final i in await db.dishLines(id)) i.raw];
      expect(lines.take(2), ['4 Eier', 'Erbsen']);
      expect(lines, containsAll(['Butter', 'Brot', 'Salz']));
      expect(lines, isNot(contains('3 Eier')));
      expect((await db.dish(id)).steps, ideas.named('Rührei mit Brot')!.steps);
    });

    test('Rezept übernehmen: die Mengen passen zu den Portionen', () async {
      final idea = (await loadFoodIdeas()).named('Rührei mit Brot')!;
      expect(idea.servings, 1);
      Future<(Dish, List<String>)> took(String lines) async {
        final id = await db.saveDish(
          const DishesCompanion(name: Value('Rührei mit Brot'), effort: Value(Effort.quick), servings: Value(2)),
          lines,
        );
        await takeSteps(db, await db.dish(id), await db.dishLines(id), idea);
        return (await db.dish(id), [for (final i in await db.dishLines(id)) i.raw]);
      }

      final (empty, all) = await took('');
      expect(empty.servings, idea.servings);
      expect(all, idea.ingredients);

      // zwei Portionen bleiben zwei, fremde Mengen kämen falsch auf die Einkaufsliste
      final (own, mixed) = await took('2 Tomaten');
      expect(own.servings, 2);
      expect(mixed.first, '2 Tomaten');
      expect(mixed, contains('Brot'));
      expect(mixed.skip(1).where((l) => l.contains(RegExp(r'\d'))), isEmpty);
    });

    test('Mengen und Tage in Worten', () {
      expect(amountText(1500, FoodUnit.g), '1,5\u00a0kg');
      expect(amountText(0.1 + 0.2, FoodUnit.ml), '0,3\u00a0ml');
      expect(amountText(100, FoodUnit.g), '100\u00a0g');
      expect(amountText(2, FoodUnit.piece), '2\u00a0Stück');
      expect(amountText(null, FoodUnit.g), '');
      expect(portions(1), '1 Portion');
      expect(portions(1.5), '1,5 Portionen');
      expect(lastEaten('2026-12-15', '2026-12-22'), 'Gab es zuletzt vor 7 Tagen.');
      expect(lastEaten('2026-12-14', '2026-12-22'), 'Gab es schon länger nicht.');
      expect(lastEaten(null, '2026-12-22'), isNull);
    });
  });

  group('Daten', () {
    test('Zutaten ändern: gleiche Zeile behält Eintrag und Lebensmittel, Getipptes bleibt', () async {
      final chili = await dish('Chili', Effort.cook, '2-3 Zwiebeln\n400 g Hackfleisch\nSalz');
      final lines = await db.dishLines(chili.id);
      expect([for (final i in lines) i.raw], ['2-3 Zwiebeln', '400 g Hackfleisch', 'Salz']);
      expect((lines[1].amount, lines[1].unit, lines[1].name), (400, FoodUnit.g, 'Hackfleisch'));
      await db.putOnList(await wishes(chili));

      await db.saveDish(DishesCompanion(id: Value(chili.id)), 'Salz\n500 g Hackfleisch\nReis');
      final after = await db.dishLines(chili.id);
      expect([for (final i in after) i.name], ['Salz', 'Hackfleisch', 'Reis']);
      expect((after[0].id, after[1].id), (lines[2].id, lines[1].id));
      expect((after[1].amount, after[1].groceryId != null, after[2].groceryId), (500, true, null));
    });

    test('gelöschtes Gericht fehlt im Plan, Mahlzeiten behalten ihren Namen; zurück ist alles wieder da', () async {
      final soup = await dish('Linsensuppe', Effort.cook);
      await db.planDish(day, soup.id);
      await eaten(soup, day);
      await db.deleteDish(soup.id);
      expect(await db.liveDishes(), isEmpty);
      expect(await db.planBetween(day, day), isEmpty);
      expect((await db.liveMeals()).single.name, 'Linsensuppe');
      await db.deleteDish(soup.id, deleted: false);
      expect((await db.planBetween(day, day)).single.$2.name, 'Linsensuppe');
    });

    test('aus dem Plan genommen und wieder gewählt bleibt es eine Zeile', () async {
      final soup = await dish('Linsensuppe', Effort.cook);
      await db.planDish(day, soup.id);
      final (first, _) = (await db.planBetween(day, day)).single;
      await db.unplan(first.id);
      expect(await db.planBetween(day, day), isEmpty);
      await db.planDish(day, soup.id);
      await db.planDish(day, soup.id);
      expect((await db.planBetween(day, day)).single.$1.id, first.id);
    });

    test('zwei Gerichte mit derselben Zutat ergeben eine Zeile, andere Einheit eine zweite', () async {
      final soup = await dish('Linsensuppe', Effort.cook, '200 g Möhren\nSalz');
      final stew = await dish('Eintopf', Effort.cook, '300 g  möhren\n2 Möhren\nSalz');
      await db.putOnList(await wishes(soup));
      await db.putOnList(await wishes(stew));
      expect(await list(), ['Möhren 500\u00a0g', 'Salz', 'Möhren 2\u00a0Stück']);
      expect(await db.liveGroceries(), hasLength(2));
    });

    test('alte Zeile „Dose Tomaten“ und die Vorlage ergeben eine Zeile', () async {
      final soup = await dish('Suppe', Effort.cook, '1 Dose Tomaten');
      final old = (await db.dishLines(soup.id)).single;
      await (db.update(db.ingredients)..where((i) => i.id.equals(old.id))).write(
        const IngredientsCompanion(name: Value('Dose Tomaten'), unit: Value(FoodUnit.piece)),
      );
      final chili = await dish('Chili', Effort.cook, '1 Packung Tomaten aus der Dose');
      await db.planDish(day, soup.id);
      await db.planDish(nextDay(day), chili.id);
      await db.listDishes([
        for (final (row, d) in await db.planBetween(day, nextDay(day)))
          (row: row, dish: d, lines: await db.dishLines(d.id)),
      ], (_) => GroceryKind.food);
      expect(await list(), ['Tomaten aus der Dose 2\u00a0Packungen']);
    });

    group('aus Version 23', () {
      Future<void> stood(String name, [double? amount]) => db.putOnList([
        (name: name, amount: amount, unit: amount == null ? null : FoodUnit.piece, kind: GroceryKind.food, line: null),
      ]);

      for (final (name, amount, then) in [
        ('Dose Tomaten', 1.0, 'Dose Tomaten 2\u00a0Packungen'),
        ('Dosen Tomaten', 2.0, 'Dosen Tomaten 3\u00a0Packungen'),
        ('Dose Tomaten', null, 'Dose Tomaten 2\u00a0Packungen'),
      ]) {
        test('$name, ${amount ?? 'ohne Menge'}: der Wochenplan zählt dazu, Rückgängig stellt sie her', () async {
          await stood(name, amount);
          final (before, foods) = (await list(), await db.liveGroceries());
          final soup = await dish('Suppe', Effort.cook, '1 Dose Tomaten');
          await db.planDish(day, soup.id);
          final back = await db.listDishes([
            for (final (row, d) in await db.planBetween(day, day)) (row: row, dish: d, lines: await db.dishLines(d.id)),
          ], (_) => GroceryKind.food);
          expect(await list(), [then]);
          // Preis, Vorrat und Bon hängen am Lebensmittel, es bleibt also dasselbe
          expect(await db.liveGroceries(), foods);
          expect((await db.dishLines(soup.id)).single.groceryId, foods.single.id);
          await back!();
          expect(await list(), before);
          expect(await db.liveGroceries(), foods);
        });
      }

      test('Stück bleibt Stück, was nie eine Packung war', () async {
        await stood('Paprika', 3);
        await db.putOnList([(name: 'Paprika', amount: 1, unit: FoodUnit.pack, kind: GroceryKind.food, line: null)]);
        expect(await list(), unorderedEquals(['Paprika 3\u00a0Stück', 'Paprika 1\u00a0Packung']));
      });

      test('frische Gurken landen nicht beim alten Glas', () async {
        await stood('Glas Gurken', 1);
        final jar = (await db.liveGroceries()).single.id;
        final salad = await dish('Salat', Effort.cook, '3 Gurken');
        await db.planDish(day, salad.id);
        await db.listDishes([
          for (final (row, d) in await db.planBetween(day, day)) (row: row, dish: d, lines: await db.dishLines(d.id)),
        ], (_) => GroceryKind.food);
        expect(await list(), unorderedEquals(['Glas Gurken 1\u00a0Stück', 'Gurken 3\u00a0Stück']));
        expect((await db.dishLines(salad.id)).single.groceryId, isNot(jar));
      });

      test('ein neues Glas zählt zum alten, Dosen auch ohne Menge', () async {
        await stood('Glas Gurken', 1);
        await stood('Dose Tomaten', 1);
        await db.putOnList([
          (name: 'Gurken', amount: 1, unit: FoodUnit.pack, kind: GroceryKind.food, line: null),
          (name: 'Tomaten aus der Dose', amount: null, unit: null, kind: GroceryKind.food, line: null),
        ]);
        expect(await db.liveGroceries(), hasLength(2));
        expect(await list(), contains('Glas Gurken 2\u00a0Packungen'));
      });

      test('steht schon eine Packung da, wächst sie, die alte Zeile bleibt', () async {
        ShopWish can(FoodUnit unit) =>
            (name: 'Dose Tomaten', amount: 1, unit: unit, kind: GroceryKind.food, line: null);
        await db.putOnList([can(FoodUnit.piece)]);
        final old = (await db.shoppingList()).single.$1;
        await db.deleteItem(old.id);
        await db.putOnList([can(FoodUnit.pack)]);
        await db.deleteItem(old.id, deleted: false);
        await db.putOnList([can(FoodUnit.pack)]);
        expect(await list(), unorderedEquals(['Dose Tomaten 1\u00a0Stück', 'Dose Tomaten 2\u00a0Packungen']));
      });

      test('steht die alte Sache offen da, geht sie der anderen alten vor', () async {
        await stood('Dose Tomaten', 1);
        await db.tickItem((await db.shoppingList()).single.$1.id);
        await stood('Dosen Tomaten', 2);
        await db.putOnList([
          (name: 'Tomaten aus der Dose', amount: 1, unit: FoodUnit.pack, kind: GroceryKind.food, line: null),
        ]);
        expect(await list(), ['Dosen Tomaten 3\u00a0Packungen', 'ab Dose Tomaten 1\u00a0Stück']);
      });
    });

    test('Abgehaktes wird nicht erhöht, Rückgängig stellt die Liste wieder her', () async {
      final soup = await dish('Linsensuppe', Effort.cook, '200 g Linsen\n2 Möhren');
      await db.planDish(day, soup.id);
      final (planned, _) = (await db.planBetween(day, day)).single;
      await db.putOnList(await wishes(soup), dishServings: 2, servings: 2, plan: planned);
      final linsen = (await db.shoppingList()).first.$1;
      await db.tickItem(linsen.id);
      final undo = await db.putOnList(await wishes(soup), dishServings: 2, servings: 4, plan: planned);
      expect(await list(), ['Möhren 6\u00a0Stück', 'Linsen 400\u00a0g', 'ab Linsen 200\u00a0g']);
      expect((await db.planBetween(day, day)).single.$1.listedAt, isNotNull);
      await undo!();
      expect(await list(), ['Möhren 2\u00a0Stück', 'ab Linsen 200\u00a0g']);
      expect((await db.planBetween(day, day)).single.$1.listedAt, isNull);
    });

    test('Rückgängig nimmt neu angelegte Lebensmittel mit, benutzte und alte bleiben', () async {
      await db.putOnList([(name: 'Salz', amount: null, unit: null, kind: GroceryKind.food, line: null)]);
      final soup = await dish('Linsensuppe', Effort.cook, '200 g Linsen\n2 Möhren\nSalz');
      final undo = await db.putOnList(await wishes(soup));
      expect(await db.liveGroceries(), hasLength(3));
      final rows = await db.shoppingList();
      final carrots = rows.firstWhere((r) => r.$2.name == 'Möhren').$2;
      // inzwischen von Hand noch einmal dazugeschrieben
      await db.putOnList([(name: 'Möhren', amount: 500, unit: FoodUnit.g, kind: GroceryKind.food, line: null)]);
      await undo!();
      expect(await list(), ['Salz', 'Möhren 500\u00a0g']);
      expect({for (final g in await db.liveGroceries()) g.name}, {'Möhren', 'Salz'});
      final lines = {for (final i in await db.dishLines(soup.id)) i.name: i.groceryId};
      expect((lines['Linsen'], lines['Möhren']), (null, carrots.id));
      // danach geht es wieder von vorn
      await db.putOnList(await wishes(soup));
      expect(await list(), ['Salz', 'Möhren 500\u00a0g', 'Linsen 200\u00a0g', 'Möhren 2\u00a0Stück']);
    });

    test('Abgehaktes ist am nächsten App-Tag weg, Offenes bleibt', () async {
      final (_, after) = await beforeDayEnd();
      final midnight = DateTime.parse(after);
      for (final name in ['Brot', 'Milch']) {
        await db.putOnList([(name: name, amount: null, unit: null, kind: GroceryKind.food, line: null)]);
      }
      await db.tickItem((await db.shoppingList()).first.$1.id);
      expect(await list(), ['Milch', 'ab Brot']);
      await db.customStatement('UPDATE shopping SET done_at = ? WHERE done_at IS NOT NULL', [
        // parse nähme Mitternacht am Rechner statt in der Zone
        tz.TZDateTime(
          tz.getLocation(noonZone()),
          midnight.year,
          midnight.month,
          midnight.day,
        ).subtract(const Duration(hours: 1)).toUtc().toIso8601String(),
      ]);
      await db.savePrefs(const SettingsCompanion(dayStartMin: Value(0)));
      expect(await list(), ['Milch']);
    });

    test('gerade Abgehaktes bleibt stehen, auch wenn in der eingestellten Zone ein anderer Tag ist', () async {
      await db.putOnList([(name: 'Brot', amount: null, unit: null, kind: GroceryKind.food, line: null)]);
      await db.tickItem((await db.shoppingList()).single.$1.id);
      // dazwischen liegen 25 Stunden, eine der beiden hat also einen anderen Tag als der Rechner
      for (final zone in ['Pacific/Kiritimati', 'Pacific/Pago_Pago']) {
        await db.savePrefs(SettingsCompanion(timeZone: Value(zone)));
        expect(await list(), ['ab Brot'], reason: zone);
      }
    });

    test('der Topf merkt sich seine Zutaten, auch wenn sich das Rezept ändert', () async {
      final chili = await dish('Chili', Effort.cook, '400 g Hackfleisch\nSalz');
      final pot = await db.cook(chili, day);
      await db.saveDish(DishesCompanion(id: Value(chili.id)), 'Bohnen');
      final kept = (await db.potsBetween(day, day)).single;
      expect(kept.parts, pot.parts);
      expect(kept.parts, '[{"name":"Hackfleisch","amount":400.0,"unit":"g"},{"name":"Salz"}]');
      await db.deletePot(pot.id);
      expect(await db.potsBetween(day, day), isEmpty);
    });
  });

  testWidgets('„Zuhause“ steht unter der Einkaufsliste, mit Stand und Seite', (tester) async {
    await tester.runAsync(() async {
      await db.putOnList([(name: 'Milch', amount: null, unit: null, kind: GroceryKind.food, line: null)]);
    });
    await openFood(tester);
    final home = find.text(homeHeading);
    expect(find.text('Noch nichts da'), findsOneWidget);
    expect(tester.getTopLeft(home).dy, greaterThan(tester.getTopLeft(find.text('Einkaufsliste')).dy));
    await tester.runAsync(() async => db.tickItem((await db.shoppingList()).single.$1.id));
    await until(tester, () => !seen(find.text('Noch nichts da')));
    await tap(tester, home);
    await until(tester, () => seen(find.byType(HomeScreen)));
    expect(find.text('Milch'), findsOneWidget);
  });

  testWidgets('„Geht bald leer“ und „Im Laden“ stehen in „Bereiche“ nur mit „Essen“', (tester) async {
    tall(tester);
    // „Bereiche“ ist länger als jede andere Seite
    tester.view.physicalSize = const Size(1080, 18000);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: AreasScreen(db: db, boegen: () async => const []),
      ),
    );
    Finder area(String name) => find.widgetWithText(SwitchListTile, name);
    await until(tester, () => seen(area(foodHeading)));
    expect(find.text(lowOff), findsOneWidget);
    expect(find.text(shopOff), findsOneWidget);
    await tap(tester, area(lowHeading));
    await tap(tester, area(shopHeading));
    await tap(tester, area(stashHeading));
    final prefs = await read(tester, db.prefs);
    expect((prefs.lowOn, prefs.shopOn, prefs.stashOn), (false, false, false));
    await tap(tester, area(foodHeading));
    expect(area(lowHeading), findsNothing);
    expect(area(shopHeading), findsNothing);
    expect(area(stashHeading), findsOneWidget);
  });

  group('Heute', () {
    Finder idea(String name) => find.textContaining('Vielleicht $name?');

    Future<void> soup() => db.putAway(
      StashItemsCompanion(
        kind: const Value(StashKind.food),
        name: const Value('Suppe'),
        left: const Value(2),
        place: const Value(StashPlace.freezer),
        sinceDay: Value(daysBefore(day, 5)),
      ),
    );

    testWidgets('ruhiger Tag, Suppe im Gefrierfach, kein Gericht: „Nehme ich“, Rückgängig, „Nein danke“', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await soup();
        await tokenActions(db, day).quietToday();
      });
      final row = find.text('Im Gefrierfach: Suppe.');
      await start(tester);
      await until(tester, () => seen(row));
      await tap(tester, find.text('Nehme ich'));
      await until(tester, () => !seen(row));
      expect(find.text('Eingetragen: Suppe, noch 1 Portion'), findsOneWidget);
      expect((await meals(tester)).single.stashTook, 1);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(row));
      expect(await meals(tester), isEmpty);
      expect((await read(tester, db.stashed)).single.item.left, 2);
      await tap(tester, find.text('Nein danke'));
      await until(tester, () => !seen(row));
      expect(await read(tester, () => db.dismissedHints(day)), contains(foodRowKey(quiet: true)));
    });

    testWidgets('Vorrat aus: es kommt das Gericht ohne Kochen', (tester) async {
      await tester.runAsync(() async {
        await soup();
        await dish('Müsli', Effort.none);
        await db.savePrefs(const SettingsCompanion(stashOn: Value(false)));
        await tokenActions(db, day).quietToday();
      });
      await start(tester);
      await until(tester, () => seen(idea('Müsli')));
      expect(find.textContaining('Im Gefrierfach'), findsNothing);
    });

    testWidgets('Kacheln: Stand, aus bleibt sie mit „Aus“ stehen und führt zum Schalter', (tester) async {
      await tester.runAsync(() async {
        await soup();
        await db.savePrefs(const SettingsCompanion(foodOn: Value(false)));
      });
      await start(tester);
      await tap(tester, point('Mehr'));
      Finder tile(String name, String status) =>
          find.byWidgetPredicate((w) => w is MoreTile && w.name == name && w.status == status);
      await until(tester, () => seen(tile(stashHeading, '2 Portionen')));
      await tap(tester, tile(shoppingHeading, 'Aus'));
      await until(tester, () => seen(find.text(foodOff)));
    });

    testWidgets('Vorrat, Geplantes und Abend-Check zugleich: immer nur eine Frage', (tester) async {
      await tester.runAsync(() async {
        await soup();
        await dish('Müsli', Effort.none);
        await db.savePrefs(const SettingsCompanion(moodOn: Value(true)));
        await tokenActions(db, day).quietToday();
      });
      await start(tester, hour: 19);
      await until(tester, () => seen(find.textContaining('Im Gefrierfach')));
      expect(find.text('Nein danke'), findsOneWidget);
      expect(find.text('Wie war dein Tag?'), findsNothing);
      expect(idea('Müsli'), findsNothing);
      await tap(tester, find.text('Nein danke'));
      await until(tester, () => !seen(find.textContaining('Im Gefrierfach')));
      expect(idea('Müsli'), findsNothing);
    });

    // die Frist geht in zwei Tagen zu Ende, auch an einem ruhigen Tag steht sie vorn
    Future<void> deadline() async {
      await db.savePrefs(const SettingsCompanion(moneyOn: Value(true)));
      await db.saveMoneyItem(
        MoneyItemsCompanion(
          title: const Value('Zeitung'),
          flow: const Value(MoneyFlow.cost),
          cents: const Value(900),
          everyMonths: const Value(1),
          anchorDay: Value(day),
          termEnd: Value(daysBefore(day, -9)),
          noticeCount: const Value(1),
          noticeUnit: const Value(NoticeUnit.weeks),
          renewMonths: const Value(12),
        ),
      );
    }

    for (final (word, fill) in [('Nehme ich', soup), ('Gibt es', () => dish('Müsli', Effort.none))]) {
      testWidgets('Doppeltipp auf die Zeile davor trägt mit „$word“ nichts ein, etwas später schon', (tester) async {
        await tester.runAsync(() async {
          await fill();
          await deadline();
          await tokenActions(db, day).quietToday();
        });
        await start(tester);
        await until(tester, () => seen(find.byType(DeadlineRow)));
        await tester.ensureVisible(find.text('Als Aufgabe anlegen'));
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 420));
        await tester.tap(find.text('Als Aufgabe anlegen'));
        for (var i = 0; i < 200 && !seen(find.text(word)); i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
          await tester.pump();
        }
        await tester.tap(find.text(word));
        await settle(tester);
        expect(await meals(tester), isEmpty);
        await tester.pump(const Duration(milliseconds: 500));
        await tap(tester, find.text(word));
        await until(tester, () => !seen(find.text(word)));
        expect(await meals(tester), hasLength(1));
      });
    }

    testWidgets('ein unlesbarer Tag im Vorrat: „Heute“ und „Essen“ laden trotzdem', (tester) async {
      await tester.runAsync(() async {
        await soup();
        await dish('Müsli', Effort.none);
        await db.putOnList([(name: 'Reis', amount: null, unit: null, kind: GroceryKind.food, line: null)]);
        await db.tickItem((await db.shoppingList()).single.$1.id);
        await db.customStatement("UPDATE stash_items SET since_day = 'kaputt'");
        await db.customStatement("UPDATE purchases SET day = 'kaputt'");
      });
      await start(tester);
      await until(tester, () => seen(idea('Müsli')));
      expect(find.textContaining('Im Gefrierfach'), findsNothing);
      await tap(tester, point('Essen'));
      await until(tester, () => seen(find.text('Zuhause')));
      expect(find.text('Einkaufsliste'), findsOneWidget);
    });

    testWidgets('scheitert „Nehme ich“, steht es da und die Zeile bleibt', (tester) async {
      await tester.runAsync(() async {
        await soup();
        await tokenActions(db, day).quietToday();
      });
      await start(tester);
      final row = find.textContaining('Im Gefrierfach');
      await until(tester, () => seen(row));
      await full(tester, 'meals');
      await tap(tester, find.text('Nehme ich'));
      await until(tester, () => seen(find.text(notSaved)));
      expect(row, findsOneWidget);
      expect((await read(tester, db.stashed)).single.item.left, 2);
    });

    testWidgets('Weg 1: Vorschlag, „Gibt es“, Rückgängig', (tester) async {
      await tester.runAsync(() async => eaten(await dish('Brot mit Hummus', Effort.none), daysBefore(day, 12)));
      await start(tester);
      await until(tester, () => seen(find.text('Vielleicht Brot mit Hummus? Gab es schon länger nicht.')));
      await tap(tester, find.text('Gibt es'));
      await until(tester, () => !seen(idea('Brot mit Hummus')));
      final now = (await meals(tester)).where((m) => m.day == day).single;
      expect((now.name, now.dishId != null, now.at != null), ('Brot mit Hummus', true, true));
      expect(find.text('Eingetragen: Brot mit Hummus'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(idea('Brot mit Hummus')));
      expect(await meals(tester), hasLength(1));
    });

    testWidgets('zwei schnelle Tipps auf „Gibt es“ tragen einmal ein', (tester) async {
      await tester.runAsync(() => dish('Müsli', Effort.none));
      await start(tester);
      await until(tester, () => seen(find.text('Vielleicht Müsli?')));
      await tester.pump(const Duration(milliseconds: 420));
      await tester.tap(find.text('Gibt es'));
      await tester.tap(find.text('Gibt es'));
      await until(tester, () => !seen(find.text('Gibt es')));
      expect(await meals(tester), hasLength(1));
    });

    testWidgets('scheitert „Gibt es“, steht es da und der nächste Tipp geht', (tester) async {
      await tester.runAsync(() => dish('Müsli', Effort.none));
      await start(tester);
      await until(tester, () => seen(idea('Müsli')));
      await full(tester, 'meals');
      await tap(tester, find.text('Gibt es'));
      await until(tester, () => seen(find.text(notSaved)));
      await tester.runAsync(() => db.customStatement('DROP TRIGGER voll'));
      await tap(tester, find.text('Gibt es'));
      await until(tester, () => !seen(idea('Müsli')));
      expect(await meals(tester), hasLength(1));
    });

    testWidgets('„Nein danke“ gilt für den Tag, Rückgängig holt den Vorschlag zurück', (tester) async {
      await tester.runAsync(() => dish('Müsli', Effort.none));
      await start(tester);
      await until(tester, () => seen(idea('Müsli')));
      await tap(tester, find.text('Nein danke'));
      await until(tester, () => !seen(idea('Müsli')));
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(idea('Müsli')));
    });

    testWidgets('was gekocht wird, öffnet erst das Gericht', (tester) async {
      await tester.runAsync(() => dish('Rührei', Effort.quick));
      await start(tester);
      await until(tester, () => seen(idea('Rührei')));
      expect(find.text('Gibt es'), findsNothing);
      await tap(tester, find.text('Ansehen'));
      await until(tester, () => seen(find.text('Gekocht')));
      expect(await meals(tester), isEmpty);
    });

    testWidgets('morgens abgelehnt, dann „Heute geht nichts“: der Vorschlag ohne Kochen steht trotzdem da', (
      tester,
    ) async {
      await tester.runAsync(() => dish('Müsli', Effort.none));
      await start(tester);
      await until(tester, () => seen(idea('Müsli')));
      await tap(tester, find.text('Nein danke'));
      await until(tester, () => !seen(idea('Müsli')));
      await tester.runAsync(() => tokenActions(db, day).quietToday());
      await until(tester, () => seen(idea('Müsli')));
      await tap(tester, find.text('Nein danke'));
      await until(tester, () => !seen(idea('Müsli')));
      expect(await read(tester, () => db.dismissedHints(day)), {'food-row', 'food-row-quiet'});
    });

    testWidgets('was diese Woche geplant ist, wird heute nicht vorgeschlagen', (tester) async {
      await tester.runAsync(() async {
        await db.planDish(daysBefore(day, -5), (await dish('Chili', Effort.cook)).id);
      });
      await start(tester);
      expect(find.textContaining('Vielleicht'), findsNothing);
      await tester.runAsync(() => dish('Müsli', Effort.none));
      await until(tester, () => seen(idea('Müsli')));
    });

    testWidgets('ohne Gerichte steht nichts da, vor 11 Uhr auch nicht', (tester) async {
      await start(tester);
      expect(find.textContaining('Vielleicht'), findsNothing);
      await tester.runAsync(() => dish('Müsli', Effort.none));
      await until(tester, () => seen(idea('Müsli')));
      await start(tester, hour: 9);
      expect(idea('Müsli'), findsNothing);
    });

    testWidgets('nach „Heute geht nichts“ ohne Kochen, auch früh und wenn es das gerade erst gab', (tester) async {
      await tester.runAsync(() async {
        await eaten(await dish('Brot mit Käse', Effort.none), daysBefore(day, 1));
        await dish('Chili', Effort.cook);
        await db.savePrefs(const SettingsCompanion(sleepOn: Value(true), sleepDiaryOn: Value(true)));
      });
      await start(tester, hour: 7);
      await until(tester, () => seen(find.textContaining('Wie war die Nacht?')));
      expect(find.textContaining('Vielleicht'), findsNothing);
      await tester.runAsync(() => tokenActions(db, day).quietToday());
      await until(tester, () => seen(find.text('Vielleicht Brot mit Käse? Gab es gestern.')));
      expect(find.textContaining('Wie war die Nacht?'), findsNothing);
      expect(find.text('Nein danke'), findsOneWidget);
    });

    testWidgets('immer nur eine Frage; abgelehnt rückt die nächste nach', (tester) async {
      await tester.runAsync(() async {
        await dish('Müsli', Effort.none);
        await db.savePrefs(const SettingsCompanion(moodOn: Value(true), sleepOn: Value(true)));
      });
      await start(tester, hour: 19);
      await until(tester, () => seen(find.text('Wie war dein Tag?')));
      expect(find.text('Nein danke'), findsOneWidget);
      expect(idea('Müsli'), findsNothing);
      await tap(tester, find.text('Nein danke'));
      await until(tester, () => seen(idea('Müsli')));
      expect(find.text('Wie war dein Tag?'), findsNothing);
      expect(find.text('Nein danke'), findsOneWidget);
    });

    testWidgets('Geplantes steht da und öffnet das Gericht', (tester) async {
      await tester.runAsync(() async {
        await dish('Müsli', Effort.none);
        await db.planDish(day, (await dish('Linsensuppe', Effort.cook)).id);
      });
      await start(tester, hour: 8);
      await until(tester, () => seen(find.text('Heute gibt es Linsensuppe.')));
      await tap(tester, find.text('Ansehen'));
      await until(tester, () => seen(find.byType(DishScreen)));
      await tap(tester, find.text('Gekocht'));
      await until(tester, () => seen(find.text('Wie viel hast du gegessen?')));
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      await until(tester, () => !seen(find.byType(MealSheet)));
      await tap(tester, find.byType(BackButton));
      await until(tester, () => seen(find.byType(TodayScreen)));
      expect(find.textContaining('Heute gibt es'), findsNothing);
      expect(find.textContaining('Vielleicht'), findsNothing);
    });

    testWidgets('Geplantes vom Vortag nur warm machen, auch wenn heute nichts geht', (tester) async {
      await tester.runAsync(() async {
        final soup = await dish('Linsensuppe', Effort.cook);
        await db.cook(soup, daysBefore(day, 1));
        await db.planDish(day, soup.id);
      });
      await start(tester, hour: 12);
      await until(tester, () => seen(find.text('Heute gibt es Linsensuppe. Nur warm machen.')));
      await tester.runAsync(() => tokenActions(db, day).quietToday());
      await tester.pump(const Duration(seconds: 1));
      await until(tester, () => seen(find.text('Heute gibt es Linsensuppe. Nur warm machen.')));
    });

    testWidgets('am Kochtag wird gekocht, auch wenn vom letzten Mal noch etwas gefroren ist', (tester) async {
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(stashOn: Value(true), batchOn: Value(true)));
        final chili = await dish('Chili', Effort.cook);
        await db.freezePot(await db.cook(chili, daysBefore(day, 1), servings: 1), portions: 1);
        await db.planDish(day, chili.id);
      });
      await start(tester, hour: 12);
      await until(tester, () => seen(find.text('Heute gibt es Chili. Nur warm machen.')));
      await tester.runAsync(() async {
        final chili = (await db.liveDishes()).single;
        await db.saveCook(
          null,
          day: day,
          days: 4,
          perDay: 1,
          picks: [CookPick(dish: chili.id, portions: 4)],
        );
      });
      await tester.pump(const Duration(seconds: 1));
      await until(tester, () => seen(find.text('Heute gibt es Chili.')));
    });

    testWidgets('Bereich aus: weder Zeile noch Leistenpunkt, offen gewählt geht es zurück zu Heute', (tester) async {
      await tester.runAsync(() => dish('Müsli', Effort.none));
      await openFood(tester);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(foodOn: Value(false))));
      await until(tester, () => !seen(point('Essen')));
      expect(tester.widget<SectionBar>(find.byType(SectionBar)).at, Section.today);
      expect(find.textContaining('Vielleicht'), findsNothing);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(foodOn: Value(true))));
      await until(tester, () => seen(point('Essen')));
    });

    test('ausschalten löscht nichts', () async {
      await dish('Müsli', Effort.none);
      await db.savePrefs(const SettingsCompanion(foodOn: Value(false)));
      expect(await db.liveDishes(), hasLength(1));
      expect((await loadToday(db, day, now: () => berlin(day, 12), boegen: () async => const [])).food, isNull);
    });
  });

  group('Essen', () {
    testWidgets('leer: Vorlagen zum Antippen legen Gerichte samt Aufwand und Zutaten an', (tester) async {
      await openFood(tester);
      expect(find.text('Fang mit etwas an, das du oft isst.'), findsOneWidget);
      expect(find.text('Heute noch nichts eingetragen.'), findsOneWidget);
      await tap(tester, find.widgetWithText(ActionChip, 'Brot mit Käse'));
      await until(tester, () => seen(find.bySemanticsLabel('Brot mit Käse, eingetragen')));
      final [made] = await read(tester, db.liveDishes);
      expect((made.name, made.effort), ('Brot mit Käse', Effort.none));
      expect((await read(tester, () => db.dishLines(made.id))).map((i) => i.name), ['Brot', 'Käse', 'Butter']);
      // die Auswahl bleibt stehen, bis man geht
      expect(find.widgetWithText(ActionChip, 'Müsli mit Milch'), findsOneWidget);
    });

    testWidgets('Aufwand wählt drei Vorschläge, „Andere“ blättert weiter', (tester) async {
      await tester.runAsync(() async {
        for (final name in ['Brot', 'Müsli', 'Joghurt', 'Salat']) {
          await dish(name, Effort.none);
        }
        await dish('Chili', Effort.cook);
      });
      await openFood(tester);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Ohne Kochen'));
      final ideas = find.descendant(of: find.byKey(const ValueKey('ideen')), matching: find.byType(TrackRow));
      Set<String> names() => {for (final r in tester.widgetList<TrackRow>(ideas)) r.title};
      final first = names();
      expect(first, hasLength(3));
      expect(first, isNot(contains('Chili')));
      await tap(tester, find.text('Andere'));
      expect(names(), hasLength(1));
      expect(first.intersection(names()), isEmpty);
      await tap(tester, find.text('Andere'));
      expect(names(), first);
    });

    testWidgets('Weg 2: Gericht anlegen, kochen, essen, am nächsten Tag von gestern', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(beforeDayEnd);
      await openFood(tester);
      expect(find.bySemanticsLabel('Gericht anlegen'), findsOneWidget);
      await tap(tester, find.widgetWithText(OutlinedButton, 'Gericht'));
      await tester.enterText(field('Name'), 'Chili');
      await tap(tester, find.widgetWithText(ChoiceChip, 'Kochen').last);
      await tester.enterText(field('Zutaten, eine je Zeile'), '400 g Hackfleisch\n2 Zwiebeln');
      await tester.enterText(field('Schritte, einer je Zeile'), 'Zwiebeln anbraten\nHackfleisch dazu');
      await tap(tester, find.text('Speichern'));
      await until(tester, () => seen(find.text('1 Gericht')));

      await tap(tester, find.widgetWithText(TrackRow, 'Chili'));
      await until(tester, () => seen(find.text('Zwiebeln anbraten')));
      expect(find.text('400 g Hackfleisch'), findsOneWidget);
      await tap(tester, find.text('Gekocht'));
      await until(tester, () => seen(find.text('Wie viel hast du gegessen?')));
      expect(find.text('1 Portion'), findsOneWidget);
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      await until(tester, () => !seen(find.byType(MealSheet)));
      final chili = (await meals(tester)).single;
      expect((chili.name, chili.share, chili.shareKind), ('Chili', 1.0, ShareKind.portion));
      expect((chili.potId != null, chili.dishId != null), (true, true));
      await tap(tester, find.byType(BackButton));

      await passDayEnd(tester);
      await tap(tester, find.widgetWithText(FilledButton, 'Eintragen'));
      await until(tester, () => seen(find.byType(MealSheet)));
      final chips = tester.widgetList<MarkedChip>(
        find.descendant(of: find.byKey(const ValueKey('auswahl')), matching: find.byType(MarkedChip)),
      );
      expect(chips.first.text, 'Chili von gestern');
      await tap(tester, find.widgetWithText(ActionChip, 'Chili von gestern'));
      await until(tester, () => !seen(find.byType(MealSheet)));
      final both = await meals(tester);
      expect({for (final m in both) m.potId}, {chili.potId});
      expect(both.last.day, nextDay(chili.day));
      semantics.dispose();
    });

    testWidgets('„Gekocht“ und dann doch nicht: Rückgängig nimmt Topf und Mahlzeit weg', (tester) async {
      await tester.runAsync(() => dish('Chili', Effort.cook));
      await openFood(tester);
      Future<int> pots() async => (await read(tester, () => db.potsBetween(day, day))).length;
      await tap(tester, find.widgetWithText(TrackRow, 'Chili'));
      await until(tester, () => seen(find.text('Gekocht')));
      await tester.tap(find.text('Gekocht'));
      await tester.tap(find.text('Gekocht'), warnIfMissed: false);
      await until(tester, () => seen(find.byType(MealSheet)));
      expect(await pots(), 1);
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      await until(tester, () => seen(find.text('Eingetragen: Chili')));
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.text('Gekocht')));
      expect((await pots(), (await meals(tester)).length), (0, 0));

      // zugemacht ohne Speichern: gekocht bleibt es, bis man es zurücknimmt
      await tap(tester, find.text('Gekocht'));
      await until(tester, () => seen(find.byType(MealSheet)));
      await tester.tapAt(const Offset(180, 20));
      await until(tester, () => seen(find.text('Gekocht: Chili')));
      expect((await pots(), (await meals(tester)).length), (1, 0));
      await tap(tester, find.text('Rückgängig'));
      expect(await pots(), 0);
    });

    testWidgets('ohne Kochen steht „Eintragen“ da und es gibt keinen Topf', (tester) async {
      await tester.runAsync(() => dish('Müsli', Effort.none));
      await openFood(tester);
      await tap(tester, find.widgetWithText(TrackRow, 'Müsli'));
      await until(tester, () => seen(find.byType(DishScreen)));
      expect(find.text('Gekocht'), findsNothing);
      await tap(tester, find.widgetWithText(FilledButton, 'Eintragen').last);
      await until(tester, () => seen(find.byType(MealSheet)));
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      await until(tester, () => !seen(find.byType(MealSheet)));
      expect((await meals(tester)).single.potId, isNull);
      expect(await read(tester, () => db.potsBetween(day, day)), isEmpty);
    });

    testWidgets('Weg 8: gestern nachtragen, unter „Früher“ ändern, löschen und zurückholen', (tester) async {
      final semantics = tester.ensureSemantics();
      await openFood(tester);
      await tap(tester, find.widgetWithText(FilledButton, 'Eintragen'));
      await until(tester, () => seen(find.byType(MealSheet)));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Gestern'));
      await tester.enterText(field('Was gab es?'), 'Suppe bei Oma');
      await tap(tester, find.widgetWithText(ChoiceChip, 'Gern'));
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      await until(tester, () => !seen(find.byType(MealSheet)));
      final soup = (await meals(tester)).single;
      expect((soup.day, soup.at, soup.liked, soup.share), (daysBefore(day, 1), null, 3, null));
      expect(find.text('Heute noch nichts eingetragen.'), findsOneWidget);

      await tap(tester, find.text('Früher'));
      await until(tester, () => seen(find.text('Suppe bei Oma')));
      await tap(tester, find.text('Suppe bei Oma'));
      await until(tester, () => seen(find.text('Mahlzeit ändern')));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Ging so'));
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      await until(tester, () => !seen(find.byType(MealSheet)));
      final changed = (await meals(tester)).single;
      expect((changed.id, changed.day, changed.liked), (soup.id, soup.day, 2));

      await tap(tester, find.text('Suppe bei Oma'));
      await until(tester, () => seen(find.text('Löschen')));
      await tap(tester, find.text('Löschen'));
      await until(tester, () => seen(find.text('Hier ist noch nichts eingetragen.')));
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.text('Suppe bei Oma')));
      semantics.dispose();
    });

    testWidgets('Abbruch fragt nach und trägt nichts ein, Doppeltipp auf „Speichern“ einmal', (tester) async {
      final semantics = tester.ensureSemantics();
      await openFood(tester);
      await tap(tester, find.widgetWithText(FilledButton, 'Eintragen'));
      await until(tester, () => seen(find.byType(MealSheet)));
      expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Speichern')).onPressed, isNull);
      await tester.enterText(field('Was gab es?'), 'Pizza');
      await settle(tester);
      await tester.tapAt(const Offset(180, 20));
      await until(tester, () => seen(find.text('Änderungen verwerfen?')));
      await tap(tester, find.text('Verwerfen'));
      await until(tester, () => !seen(find.byType(MealSheet)));
      expect(await meals(tester), isEmpty);

      await tap(tester, find.widgetWithText(FilledButton, 'Eintragen'));
      await until(tester, () => seen(find.byType(MealSheet)));
      await tester.enterText(field('Was gab es?'), 'Pizza');
      await settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Speichern'));
      await tester.tap(find.widgetWithText(FilledButton, 'Speichern'), warnIfMissed: false);
      await until(tester, () => !seen(find.byType(MealSheet)));
      expect(await meals(tester), hasLength(1));
      semantics.dispose();
    });

    testWidgets('getippter Name findet das Gericht, ein neues Wort bleibt ein Wort', (tester) async {
      final semantics = tester.ensureSemantics();
      final id = (await tester.runAsync(() async => (await dish('Brot mit Käse', Effort.none)).id))!;
      await openFood(tester);
      for (final typed in ['  brot mit  käse ', 'Döner']) {
        await tap(tester, find.widgetWithText(FilledButton, 'Eintragen'));
        await until(tester, () => seen(find.byType(MealSheet)));
        await tester.enterText(field('Was gab es?'), typed);
        await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
        await until(tester, () => !seen(find.byType(MealSheet)));
      }
      final [bread, kebab] = await meals(tester);
      expect((bread.name, bread.dishId, kebab.name, kebab.dishId), ('Brot mit Käse', id, 'Döner', null));
      expect(await read(tester, db.liveDishes), hasLength(1));
      semantics.dispose();
    });

    testWidgets('eine angetippte Vorlage wird beim Eintragen zum Gericht, Rückgängig nimmt beides weg', (tester) async {
      await openFood(tester);
      await tap(tester, find.widgetWithText(FilledButton, 'Eintragen'));
      await until(tester, () => seen(find.byType(MealSheet)));
      final chip = find.widgetWithText(ActionChip, 'Müsli mit Milch').last;
      await tester.tap(chip);
      await tester.tap(chip, warnIfMissed: false);
      await until(tester, () => !seen(find.byType(MealSheet)));
      await until(tester, () => seen(find.text('Eingetragen: Müsli mit Milch')));
      final [cereal] = await read(tester, db.liveDishes);
      expect((await meals(tester)).single.dishId, cereal.id);
      await tap(tester, find.text('Rückgängig'));
      expect(await meals(tester), isEmpty);
      expect(await read(tester, db.liveDishes), isEmpty);
    });

    testWidgets('ein Chip nimmt mit, was darüber und darunter schon gewählt ist; später änderbar', (tester) async {
      await tester.runAsync(() => dish('Müsli', Effort.none));
      await openFood(tester);
      await tap(tester, find.widgetWithText(FilledButton, 'Eintragen'));
      await until(tester, () => seen(find.byType(MealSheet)));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Gestern'));
      await tap(tester, find.widgetWithText(ActionChip, 'Müsli'));
      await until(tester, () => !seen(find.byType(MealSheet)));
      expect((await meals(tester)).single.day, daysBefore(day, 1));

      await tap(tester, find.widgetWithText(FilledButton, 'Eintragen'));
      await until(tester, () => seen(find.byType(MealSheet)));
      await tap(tester, find.widgetWithText(ActionChip, 'Müsli'));
      final eatenToday = find.descendant(
        of: find.byKey(const ValueKey('gegessen')),
        matching: find.widgetWithText(TrackRow, 'Müsli'),
      );
      await until(tester, () => seen(eatenToday));
      await tap(tester, eatenToday);
      await until(tester, () => seen(find.text('Mahlzeit ändern')));
      final before = (await meals(tester)).last;
      // „Heute“ noch einmal angetippt ändert die Uhrzeit nicht
      await tap(tester, find.widgetWithText(ChoiceChip, 'Heute'));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Gern'));
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      await until(tester, () => !seen(find.byType(MealSheet)));
      final after = (await meals(tester)).last;
      expect((after.id, after.at, after.liked), (before.id, before.at, 3));
    });

    testWidgets('gleich nach dem Öffnen trägt ein Tipp noch nichts ein', (tester) async {
      await tester.runAsync(() => dish('Müsli', Effort.none));
      await openFood(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Eintragen'));
      final chip = find.widgetWithText(ActionChip, 'Müsli');
      while (chip.evaluate().isEmpty) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump();
      }
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(chip, warnIfMissed: false);
      await tester.pump(const Duration(milliseconds: 150));
      expect(await meals(tester), isEmpty);
      await tap(tester, chip);
      await until(tester, () => !seen(find.byType(MealSheet)));
      expect(await meals(tester), hasLength(1));
    });

    testWidgets('zwei schnelle Tipps auf „Eintragen“ öffnen ein Sheet', (tester) async {
      await openFood(tester);
      final button = find.widgetWithText(FilledButton, 'Eintragen');
      await tester.tap(button);
      await tester.tap(button);
      await until(tester, () => seen(find.byType(MealSheet)));
      await settle(tester);
      expect(find.byType(MealSheet, skipOffstage: false), findsOneWidget);
    });

    testWidgets('scheitert das Speichern, sagt das Sheet es und der nächste Tipp geht', (tester) async {
      final semantics = tester.ensureSemantics();
      await openFood(tester);
      await tap(tester, find.widgetWithText(FilledButton, 'Eintragen'));
      await until(tester, () => seen(find.byType(MealSheet)));
      await tester.enterText(field('Was gab es?'), 'Pizza');
      await settle(tester);
      await tester.runAsync(() => db.customStatement('ALTER TABLE meals RENAME TO weg'));
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      await until(tester, () => seen(find.text(notSaved)));
      await tester.runAsync(() => db.customStatement('ALTER TABLE weg RENAME TO meals'));
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      await until(tester, () => !seen(find.byType(MealSheet)));
      expect((await meals(tester)).single.name, 'Pizza');
      semantics.dispose();
    });

    testWidgets('an ruhigen Tagen steht da, was am längsten her ist, auch wenn es das gerade erst gab', (tester) async {
      await tester.runAsync(() async {
        await eaten(await dish('Brot', Effort.none), daysBefore(day, 1));
        await eaten(await dish('Müsli', Effort.none), daysBefore(day, 2));
        await dish('Chili', Effort.cook);
        await tokenActions(db, day).quietToday();
      });
      await openFood(tester);
      final ideas = find.descendant(of: find.byKey(const ValueKey('ideen')), matching: find.byType(TrackRow));
      expect([for (final r in tester.widgetList<TrackRow>(ideas)) r.title], ['Müsli', 'Brot']);
    });

    testWidgets('verdeckt lädt „Essen“ nicht mit, nach der Rückkehr stimmt es', (tester) async {
      final logged = <String>[];
      final print = debugPrint;
      debugPrint = (line, {wrapWidth}) => logged.add('$line');
      addTearDown(() => debugPrint = print);
      await openFood(tester);
      await tap(tester, find.text('Einkaufsliste'));
      await until(tester, () => seen(find.byType(ShoppingScreen)));
      await tester.runAsync(() => db.customStatement('ALTER TABLE meals RENAME TO weg'));
      await tap(tester, find.widgetWithText(ActionChip, 'Brot'));
      await until(tester, () => seen(find.widgetWithText(TrackRow, 'Brot')));
      await tester.runAsync(() => db.customStatement('ALTER TABLE weg RENAME TO meals'));
      debugPrint = print;
      expect(logged.where((l) => l.startsWith('Essen nicht geladen')), isEmpty);
      await tap(tester, find.byType(BackButton));
      await until(tester, () => seen(find.text('1 Sache')));
    });

    testWidgets('04:00 bei offenem Sheet: „Heute“ ist der neue Tag, „Gestern“ bleibt der getippte', (tester) async {
      final semantics = tester.ensureSemantics();
      final (before, after) = (await tester.runAsync(beforeDayEnd))!;
      await openFood(tester);
      await tap(tester, find.widgetWithText(FilledButton, 'Eintragen'));
      await until(tester, () => seen(find.byType(MealSheet)));
      await tester.enterText(field('Was gab es?'), 'Brot');
      await passDayEnd(tester);
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      await until(tester, () => !seen(find.byType(MealSheet)));
      expect((await meals(tester)).single.day, after);

      await tester.runAsync(beforeDayEnd);
      await until(tester, () => seen(find.text('Heute noch nichts eingetragen.')));
      await tap(tester, find.widgetWithText(FilledButton, 'Eintragen'));
      await until(tester, () => seen(find.byType(MealSheet)));
      await tester.enterText(field('Was gab es?'), 'Suppe');
      await tap(tester, find.widgetWithText(ChoiceChip, 'Gestern'));
      await passDayEnd(tester);
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      await until(tester, () => !seen(find.byType(MealSheet)));
      expect((await meals(tester)).firstWhere((m) => m.name == 'Suppe').day, daysBefore(before, 1));
      semantics.dispose();
    });

    testWidgets('Editor: ohne Namen sagt er, was fehlt; ein Rückweg fragt nach; löschen und zurück', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(() => dish('Chili', Effort.cook, 'Salz'));
      await openFood(tester);
      await tap(tester, find.widgetWithText(OutlinedButton, 'Gericht'));
      await tap(tester, find.text('Speichern'));
      expect(find.text('Gib dem Gericht noch einen Namen.'), findsOneWidget);
      await tap(tester, find.widgetWithText(ActionChip, 'Brot'));
      await tap(tester, find.byType(BackButton));
      expect(find.text('Änderungen verwerfen?'), findsOneWidget);
      await tap(tester, find.text('Verwerfen'));
      await until(tester, () => seen(find.widgetWithText(FilledButton, 'Eintragen')));

      await tap(tester, find.widgetWithText(TrackRow, 'Chili'));
      await until(tester, () => seen(find.byType(DishScreen)));
      await tap(tester, find.text('Bearbeiten'));
      await tap(tester, find.text('Gericht löschen'));
      await until(tester, () => seen(find.text('Gelöscht: Chili')));
      expect(find.byType(DishScreen), findsNothing);
      expect(await read(tester, db.liveDishes), isEmpty);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.widgetWithText(TrackRow, 'Chili')));
      semantics.dispose();
    });

    testWidgets('Editor: eine Vorlage füllt Aufwand und Zutaten, Selbstgetipptes bleibt', (tester) async {
      await openFood(tester);
      await tap(tester, find.widgetWithText(OutlinedButton, 'Gericht'));
      await until(tester, () => seen(find.widgetWithText(ChoiceChip, 'Rührei mit Brot')));
      String lines() => tester.widget<TextField>(field('Zutaten, eine je Zeile')).controller!.text;
      await tap(tester, find.widgetWithText(ChoiceChip, 'Rührei mit Brot'));
      expect(lines(), contains('3 Eier'));
      expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '5 Minuten Arbeit')).selected, isTrue);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Rührei mit Brot'));
      expect(lines(), isEmpty);
      await tester.enterText(field('Zutaten, eine je Zeile'), 'Haferflocken');
      await tap(tester, find.widgetWithText(ChoiceChip, 'Rührei mit Brot'));
      expect(lines(), 'Haferflocken');
      await tap(tester, find.text('Speichern'));
      await until(tester, () => seen(find.text('1 Gericht')));
      expect((await read(tester, db.liveDishes)).single.name, 'Rührei mit Brot');
    });

    testWidgets('Topf leer: fehlt danach beim Eintragen, Rückgängig holt ihn zurück', (tester) async {
      await tester.runAsync(() async => db.cook(await dish('Chili', Effort.cook), daysBefore(day, 1)));
      await openFood(tester);
      await tap(tester, find.widgetWithText(TrackRow, 'Chili'));
      await until(tester, () => seen(find.text('Chili von gestern')));
      await tap(tester, find.text('Topf ist leer'));
      await until(tester, () => !seen(find.text('Chili von gestern')));
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.text('Chili von gestern')));
    });

    testWidgets('aufgegessen fehlt der Topf von selbst, beim Ändern der Mahlzeit ist er noch da', (tester) async {
      final (chili, pot) = (await tester.runAsync(() async {
        final chili = await dish('Chili', Effort.cook);
        return (chili, await db.cook(chili, daysBefore(day, 1)));
      }))!;
      Future<String> ate(double share) => db.saveMeal(
        MealsCompanion(
          day: Value(day),
          name: const Value('Chili'),
          dishId: Value(chili.id),
          potId: Value(pot.id),
          share: Value(share),
          shareKind: const Value(ShareKind.portion),
        ),
      );
      await tester.runAsync(() => ate(pot.servings - .5));
      await openFood(tester);
      await tap(tester, find.text('Alle Gerichte'));
      await tap(tester, find.widgetWithText(TrackRow, 'Chili'));
      await until(tester, () => seen(find.text('Chili von gestern')));
      final last = (await tester.runAsync(() => ate(.5)))!;
      await until(tester, () => !seen(find.text('Noch da')));
      await tester.runAsync(() => db.deleteMeal(last));
      await until(tester, () => seen(find.text('Chili von gestern')));
      await tester.runAsync(() => db.deleteMeal(last, deleted: false));
      await until(tester, () => !seen(find.text('Noch da')));
      await tap(tester, find.byType(BackButton));
      await tap(tester, find.byType(BackButton));

      await tap(tester, find.widgetWithText(FilledButton, 'Eintragen'));
      await until(tester, () => seen(find.byType(MealSheet)));
      expect(find.text('Chili von gestern'), findsNothing);
      await tester.tapAt(const Offset(180, 20));
      await settle(tester);
      await tap(tester, find.widgetWithText(TrackRow, 'Chili').last);
      await until(tester, () => seen(find.text('Mahlzeit ändern')));
      expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Chili von gestern')).selected, isTrue);
    });
  });

  group('Plan und Einkauf', () {
    Finder planRow(int days) => find.byKey(ValueKey('plan-$days'));

    testWidgets('Weg 3: planen, Zutaten auf die Liste, noch mal dazu, abhaken', (tester) async {
      await tester.runAsync(() => dish('Linsensuppe', Effort.cook, '200 g Linsen\n2 Möhren\nSalz'));
      await openFood(tester);
      await tap(tester, planRow(2));
      await until(tester, () => seen(find.text('Was soll es geben?')));
      await tap(tester, find.widgetWithText(ActionChip, 'Linsensuppe'));
      await until(tester, () => seen(find.text('Zutaten auf die Liste')));
      await tap(tester, find.text('Zutaten auf die Liste'));
      await until(tester, () => seen(find.widgetWithText(CheckboxListTile, 'Salz')));
      expect(tester.widgetList<CheckboxListTile>(find.byType(CheckboxListTile)).map((c) => c.value), [
        true,
        true,
        true,
      ]);
      await tap(tester, find.widgetWithText(CheckboxListTile, 'Salz'));
      await tap(tester, find.widgetWithText(FilledButton, 'Auf die Liste'));
      await until(tester, () => seen(find.text('Steht auf der Liste')));
      expect(await read(tester, list), ['Linsen 200\u00a0g', 'Möhren 2\u00a0Stück']);

      await tap(tester, find.text('Steht auf der Liste'));
      await until(tester, () => seen(find.text('Noch mal dazu?')));
      await tap(tester, find.text('Nein'));
      expect(await read(tester, list), hasLength(2));
      await tap(tester, find.text('Steht auf der Liste'));
      await tap(tester, find.text('Noch mal dazu'));
      await until(tester, () => seen(find.widgetWithText(FilledButton, 'Auf die Liste')));
      await tap(tester, find.widgetWithText(FilledButton, 'Auf die Liste'));
      await until(tester, () => !seen(find.byType(CheckboxListTile)));
      expect(await read(tester, list), ['Linsen 400\u00a0g', 'Möhren 4\u00a0Stück', 'Salz']);
      await tap(tester, find.widgetWithText(FilledButton, 'Fertig'));

      await tap(tester, find.text('Einkaufsliste'));
      await until(tester, () => seen(find.byType(ShoppingScreen)));
      List<String> rows() => [for (final r in tester.widgetList<TrackRow>(find.byType(TrackRow))) r.title];
      await until(tester, () => rows().length == 3);
      final semantics = tester.ensureSemantics();
      await tap(tester, find.bySemanticsLabel('Linsen, 400\u00a0g abhaken'));
      await until(tester, () => rows().last == 'Linsen');
      expect(tester.widget<TrackRow>(find.widgetWithText(TrackRow, 'Linsen')).struck, isTrue);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => rows().first == 'Linsen');
      semantics.dispose();
    });

    testWidgets('im Plan: eigenes Gericht getippt, herausgenommen und zurück', (tester) async {
      final semantics = tester.ensureSemantics();
      await openFood(tester);
      await tap(tester, planRow(1));
      await until(tester, () => seen(find.text('Was soll es geben?')));
      await tester.enterText(field('Eigenes Gericht'), 'Auflauf');
      // ohne eigenen Knopf für das Feld, „Fertig“ nimmt es mit
      await tap(tester, find.widgetWithText(FilledButton, 'Fertig'));
      await until(tester, () => seen(find.descendant(of: planRow(1), matching: find.text('Auflauf'))));
      await until(tester, () => seen(find.text('Geplant: Auflauf')));
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => !seen(find.descendant(of: planRow(1), matching: find.text('Auflauf'))));
      expect(await read(tester, db.liveDishes), isEmpty);

      await tap(tester, planRow(1));
      await until(tester, () => seen(find.text('Was soll es geben?')));
      await tester.enterText(field('Eigenes Gericht'), 'Auflauf');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await until(tester, () => seen(find.byTooltip('Auflauf aus dem Plan nehmen')));
      await tap(tester, find.widgetWithText(FilledButton, 'Fertig'));
      await tap(tester, planRow(1));
      await until(tester, () => seen(find.byTooltip('Auflauf aus dem Plan nehmen')));
      await tap(tester, find.byTooltip('Auflauf aus dem Plan nehmen'));
      await until(tester, () => !seen(find.byTooltip('Auflauf aus dem Plan nehmen')));
      await tap(tester, find.widgetWithText(FilledButton, 'Fertig'));
      expect(find.descendant(of: planRow(1), matching: find.text('Auflauf')), findsNothing);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.descendant(of: planRow(1), matching: find.text('Auflauf'))));
      semantics.dispose();
    });

    testWidgets('im Plan: angefangen zu tippen, dann den Vorschlag genommen, ergibt ein Gericht', (tester) async {
      final semantics = tester.ensureSemantics();
      await openFood(tester);
      await tap(tester, planRow(1));
      await until(tester, () => seen(find.text('Was soll es geben?')));
      await tester.enterText(field('Eigenes Gericht'), 'mü');
      await tap(tester, find.widgetWithText(ActionChip, 'Müsli mit Milch'));
      await tap(tester, find.widgetWithText(FilledButton, 'Fertig'));
      await until(tester, () => seen(find.descendant(of: planRow(1), matching: find.text('Müsli mit Milch'))));
      await settle(tester);
      expect((await read(tester, db.liveDishes)).map((d) => d.name), ['Müsli mit Milch']);
      semantics.dispose();
    });

    testWidgets('steht alles schon auf der Liste, sagt der Plan es', (tester) async {
      await tester.runAsync(() async {
        await db.putOnList([(name: 'Salz', amount: null, unit: null, kind: GroceryKind.food, line: null)]);
        await db.planDish(nextDay(day), (await dish('Suppe', Effort.cook, 'Salz')).id);
      });
      await openFood(tester);
      await tap(tester, planRow(1));
      await until(tester, () => seen(find.text('Zutaten auf die Liste')));
      await tap(tester, find.text('Zutaten auf die Liste'));
      await until(tester, () => seen(find.text('Was musst du kaufen?')));
      await tap(tester, find.widgetWithText(FilledButton, 'Auf die Liste'));
      await until(tester, () => seen(find.text('Steht alles schon auf der Liste.')));
      expect(await read(tester, list), ['Salz']);
    });

    testWidgets('30 Portionen gehen durch Plan und Liste', (tester) async {
      await tester.runAsync(() async {
        final id = await db.saveDish(
          const DishesCompanion(name: Value('Gulasch'), effort: Value(Effort.cook), servings: Value(30)),
          '3 kg Rind',
        );
        await db.planDish(nextDay(day), id);
      });
      await openFood(tester);
      await tap(tester, planRow(1));
      await until(tester, () => seen(find.text('Zutaten auf die Liste')));
      await tap(tester, find.text('Zutaten auf die Liste'));
      await until(tester, () => seen(find.text('Was musst du kaufen?')));
      expect(find.text('30 Portionen'), findsOneWidget);
      await tap(tester, find.byTooltip('Eine Portion mehr'));
      expect(find.text('31 Portionen'), findsOneWidget);
      expect(find.text('3,1\u00a0kg'), findsOneWidget);
      await tap(tester, find.widgetWithText(FilledButton, 'Auf die Liste'));
      await until(tester, () => seen(find.text('Auf der Liste: Zutaten für Gulasch')));
      expect(await read(tester, list), ['Rind 3,1\u00a0kg']);
    });

    testWidgets('scheitert das Eintragen, steht das Getippte wieder im Feld', (tester) async {
      await openFood(tester);
      await tap(tester, find.text('Einkaufsliste'));
      final typed = find.byType(TextField);
      await until(tester, () => seen(typed));
      await full(tester, 'shopping');
      await tester.enterText(typed, '2 Zitronen');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await until(tester, () => seen(find.text(notSaved)));
      expect(tester.widget<TextField>(typed).controller!.text, '2 Zitronen');
    });

    testWidgets('Doppeltipp hakt, löscht und nimmt aus dem Plan nur eine Zeile', (tester) async {
      await tester.runAsync(() async {
        for (final name in ['Brot', 'Milch', 'Eier', 'Reis']) {
          await db.putOnList([(name: name, amount: null, unit: null, kind: GroceryKind.food, line: null)]);
        }
        for (final name in ['Chili', 'Suppe']) {
          await db.planDish(nextDay(day), (await dish(name, Effort.cook)).id);
        }
      });
      await openFood(tester);
      await tap(tester, find.text('Einkaufsliste'));
      await until(tester, () => seen(find.widgetWithText(TrackRow, 'Reis')));
      String first() => tester.widgetList<TrackRow>(find.byType(TrackRow)).first.title;
      if (await twice(tester, find.byType(CheckRing).first, () => first() == 'Milch')) {
        expect((await read(tester, list)).where((l) => l.startsWith('ab ')), ['ab Brot']);
      }
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 450)));
      final top = first();
      if (await twice(tester, find.byTooltip('$top von der Liste nehmen'), () => first() != top)) {
        expect(await read(tester, list), hasLength(3));
      }
      await tap(tester, find.byType(BackButton));

      await tap(tester, planRow(1));
      await until(tester, () => seen(find.byTooltip('Suppe aus dem Plan nehmen')));
      final gone = find.byTooltip('Chili aus dem Plan nehmen');
      if (await twice(tester, gone, () => !seen(gone))) {
        expect((await read(tester, () => db.planBetween(nextDay(day), nextDay(day)))).single.$2.name, 'Suppe');
      }
    });

    testWidgets('Einkaufsliste: Vorschläge, eigenes Feld mit Menge, Doppeltes, Getipptes beim Zurück', (tester) async {
      final semantics = tester.ensureSemantics();
      await openFood(tester);
      await tap(tester, find.text('Einkaufsliste'));
      await until(tester, () => seen(find.text('Die Liste ist leer.')));
      await tap(tester, find.widgetWithText(ActionChip, 'Brot'));
      await until(tester, () => seen(find.widgetWithText(TrackRow, 'Brot')));
      await tester.enterText(field('Dazu auf die Liste'), '500 g Mehl');
      await tap(tester, find.byTooltip('Auf die Liste'));
      await until(tester, () => seen(find.widgetWithText(TrackRow, 'Mehl')));
      expect(
        find.descendant(of: find.widgetWithText(TrackRow, 'Mehl'), matching: find.text('500\u00a0g')),
        findsOneWidget,
      );
      await tester.enterText(field('Dazu auf die Liste'), 'brot');
      await tap(tester, find.byTooltip('Auf die Liste'));
      await until(tester, () => seen(find.text('Brot steht schon auf der Liste.')));

      // bekannte Lebensmittel beim Tippen
      await tester.enterText(field('Dazu auf die Liste'), 'klo');
      await settle(tester);
      await tap(tester, find.widgetWithText(ActionChip, 'Klopapier'));
      await until(tester, () => seen(find.widgetWithText(TrackRow, 'Klopapier')));
      final paper = (await read(tester, db.liveGroceries)).firstWhere((g) => g.name == 'Klopapier');
      expect(paper.kind, GroceryKind.household);

      await tap(tester, find.byTooltip('Mehl von der Liste nehmen'));
      await until(tester, () => !seen(find.widgetWithText(TrackRow, 'Mehl')));
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.widgetWithText(TrackRow, 'Mehl')));

      await tester.enterText(field('Dazu auf die Liste'), 'Kerzen');
      await tap(tester, find.byType(BackButton));
      await until(tester, () => !seen(find.byType(ShoppingScreen)));
      await settle(tester);
      expect(await read(tester, list), containsAll(['Brot', 'Klopapier', 'Mehl 500\u00a0g', 'Kerzen']));
      semantics.dispose();
    });

    testWidgets('Einkaufsliste: „Dose Tomaten“ und „2 Dosen Tomaten“ sind eine Zeile', (tester) async {
      await openFood(tester);
      await tap(tester, find.text('Einkaufsliste'));
      await until(tester, () => seen(find.text('Die Liste ist leer.')));
      Future<void> put(String typed) async {
        await tester.enterText(field('Dazu auf die Liste'), typed);
        await tap(tester, find.byTooltip('Auf die Liste'));
        await settle(tester);
      }

      await put('Dose Tomaten');
      await put('2 Dosen Tomaten');
      await put('Packung Nudeln');
      await put('1 Packung Nudeln');
      expect(
        await read(tester, list),
        unorderedEquals(['Tomaten aus der Dose 3\u00a0Packungen', 'Nudeln 2\u00a0Packungen']),
      );

      // beim Tippen kommt das Gemerkte aus der Dose, nicht die frischen
      await tap(tester, find.byTooltip('Tomaten aus der Dose von der Liste nehmen'));
      await settle(tester);
      await tester.enterText(field('Dazu auf die Liste'), '2 Dosen tom');
      await settle(tester);
      expect(find.widgetWithText(ActionChip, 'Tomatensoße'), findsNothing);
      await tap(tester, find.widgetWithText(ActionChip, 'Tomaten aus der Dose'));
      await settle(tester);
      expect(await read(tester, list), contains('Tomaten aus der Dose 2\u00a0Packungen'));
    });

    for (final (name, amount) in [('Dose Tomaten', 1.0), ('Dosen Tomaten', 2.0)]) {
      testWidgets('Einkaufsliste: ein altes „$name“ bleibt die eine Sache', (tester) async {
        await tester.runAsync(
          () => db.putOnList([(name: name, amount: amount, unit: FoodUnit.piece, kind: GroceryKind.food, line: null)]),
        );
        await openFood(tester);
        await tap(tester, find.text('Einkaufsliste'));
        await until(tester, () => seen(find.widgetWithText(TrackRow, name)));
        await tester.enterText(field('Dazu auf die Liste'), 'Dose Tomaten');
        await tap(tester, find.byTooltip('Auf die Liste'));
        await until(tester, () => seen(find.text('Auf der Liste: $name')));
        expect(await read(tester, list), ['$name ${amount.round() + 1}\u00a0Packungen']);
        expect(await read(tester, db.liveGroceries), hasLength(1));
      });
    }

    testWidgets('Einkaufsliste: „3 Gurken“ wird nicht zum alten „Glas Gurken“', (tester) async {
      await tester.runAsync(
        () =>
            db.putOnList([(name: 'Glas Gurken', amount: 1, unit: FoodUnit.piece, kind: GroceryKind.food, line: null)]),
      );
      await openFood(tester);
      await tap(tester, find.text('Einkaufsliste'));
      await until(tester, () => seen(find.widgetWithText(TrackRow, 'Glas Gurken')));
      await tester.enterText(field('Dazu auf die Liste'), '3 Gurken');
      await tap(tester, find.byTooltip('Auf die Liste'));
      await until(tester, () => seen(find.text('Auf der Liste: Gurken')));
      expect(await read(tester, list), unorderedEquals(['Glas Gurken 1\u00a0Stück', 'Gurken 3\u00a0Stück']));
    });

    testWidgets('gestern Geplantes ist still weg', (tester) async {
      await tester.runAsync(() async {
        final soup = await dish('Linsensuppe', Effort.cook);
        await db.planDish(daysBefore(day, 1), soup.id);
      });
      await openFood(tester);
      for (var d = 0; d < 7; d++) {
        expect(find.descendant(of: planRow(d), matching: find.text('Linsensuppe')), findsNothing);
      }
      expect(planRow(7), findsNothing);
    });
  });

  group('Darstellung', () {
    const long = 'Ofenkartoffeln mit Kräuterquark, Lachs und dem übrigen Feldsalat vom Wochenmarkt';

    testWidgets('ohne eigene Schritte zeigt ein Gericht die der Vorlage, übernehmen und zurück', (tester) async {
      tall(tester);
      final d = await read(tester, () async {
        final id = await db.saveDish(
          const DishesCompanion(name: Value('Rührei mit Brot'), effort: Value(Effort.quick)),
          '2 Eier\nButter',
        );
        return db.dish(id);
      });
      Future<void> open(Dish dish) => tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          theme: buildTheme(Brightness.light),
          home: DishScreen(db: db, live: ValueNotifier(null), dish: dish),
        ),
      );
      await open(d);
      await until(tester, () => seen(find.text('So könnte es gehen')));
      expect(find.textContaining('mit dem Pfannenwender schieben'), findsOneWidget);
      expect(find.text('So geht es'), findsNothing);

      await tap(tester, find.text('Rezept übernehmen'));
      await until(tester, () => seen(find.text('So geht es')));
      expect(find.textContaining(RegExp(r'^Rezept übernommen, \d Zutaten dazu\.$')), findsOneWidget);
      expect(find.text('So könnte es gehen'), findsNothing);
      expect(find.text('Salz'), findsOneWidget);

      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.text('So könnte es gehen')));
      expect([for (final i in await read(tester, () => db.dishLines(d.id))) i.raw], ['2 Eier', 'Butter']);

      final mine = await read(tester, () async {
        await db.saveDish(DishesCompanion(id: Value(d.id), steps: const Value('Einfach braten')), '2 Eier');
        return db.dish(d.id);
      });
      await open(mine);
      await until(tester, () => seen(find.text('Einfach braten')));
      expect(find.text('Rezept übernehmen'), findsNothing);
    });

    testWidgets('200 % Schrift und sehr lange Namen laufen nirgends über', (tester) async {
      final d = (await tester.runAsync(() async {
        final d = await dish(long, Effort.cook, '1,5 kg vorwiegend festkochende Kartoffeln\nSalz');
        await db.planDish(day, d.id);
        await db.planDish(nextDay(day), d.id);
        await db.cook(d, day);
        await eaten(d, day, liked: 3);
        await eaten(d, daysBefore(day, 3), liked: 1);
        await db.putOnList(await wishes(d));
        await db.saveTask(
          TasksCompanion(title: const Value('Lüften'), repeatKind: const Value(RepeatKind.daily), startDay: Value(day)),
          const [],
        );
        return d;
      }))!;
      await openFood(tester, scale: 2);
      expect(tester.takeException(), isNull);
      await tap(tester, find.widgetWithText(FilledButton, 'Eintragen'));
      await until(tester, () => seen(find.byType(MealSheet)));
      expect(tester.takeException(), isNull);
      await tester.tapAt(const Offset(180, 10));
      await settle(tester);
      await tap(tester, find.byKey(const ValueKey('plan-0')));
      await until(tester, () => seen(find.text('Zutaten auf die Liste')));
      await tap(tester, find.text('Zutaten auf die Liste'));
      await until(tester, () => seen(find.byType(CheckboxListTile)));
      expect(tester.takeException(), isNull);
      await tester.tapAt(const Offset(180, 10));
      await settle(tester);
      await tap(tester, find.widgetWithText(FilledButton, 'Fertig'));
      for (final open in ['Früher', 'Einkaufsliste', 'Alle Gerichte']) {
        await tap(tester, find.text(open));
        await settle(tester);
        expect(tester.takeException(), isNull, reason: open);
        await tap(tester, find.byType(BackButton));
      }
      tester
          .state<NavigatorState>(find.byType(Navigator).first)
          .push(
            MaterialPageRoute<void>(
              builder: (_) => DishScreen(db: db, live: ValueNotifier(null), dish: d),
            ),
          );
      await until(tester, () => seen(find.byType(DishScreen)));
      await settle(tester);
      expect(tester.takeException(), isNull);
      await tap(tester, find.text('Bearbeiten'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('bei 200 % stehen die Namen im Sheet ganz da, egal wie breit das Handy ist', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(() async {
        for (final name in ['Kartoffeln mit Quark', 'Ofengemüse mit Feta', 'Knäckebrot mit Frischkäse']) {
          await dish(name, Effort.none);
        }
        final soup = await dish('Kartoffelsuppe', Effort.cook);
        await db.cook(soup, daysBefore(day, 1));
        await eaten(soup, day);
      });
      await openFood(tester, scale: 2);
      Future<void> whole() async {
        for (var width = 320.0; width <= 430; width += 5) {
          tester.view.physicalSize = Size(width * 3, 7500);
          await tester.pumpAndSettle();
          final names = find.descendant(of: find.byKey(const ValueKey('auswahl')), matching: find.byType(RichText));
          for (final p in tester.renderObjectList<RenderParagraph>(names)) {
            final needed = p.getMaxIntrinsicHeight(p.size.width);
            expect(p.size.height, greaterThanOrEqualTo(needed - .01), reason: '${p.text.toPlainText()} bei $width');
          }
        }
        expect(tester.takeException(), isNull);
      }

      await tap(tester, find.widgetWithText(FilledButton, 'Eintragen'));
      await until(tester, () => seen(find.byType(MealSheet)));
      await whole();
      await tester.tapAt(const Offset(180, 10));
      await settle(tester);
      await tap(tester, find.widgetWithText(TrackRow, 'Kartoffelsuppe').last);
      await until(tester, () => seen(find.text('Mahlzeit ändern')));
      await whole();
      semantics.dispose();
    });

    for (final (kind, look, scale) in [
      ('hell', Brightness.light, 1.0),
      ('dunkel', Brightness.dark, 1.0),
      ('200', Brightness.light, 2.0),
    ]) {
      testWidgets('jede Seite: Tippflächen und Kontrast, $kind', (tester) async {
        final semantics = tester.ensureSemantics();
        final size = scale == 1 ? const Size(360, 892) : const Size(360, 780);
        Future<void> shot(String name, {bool long = false}) async {
          tester.view.physicalSize = long ? Size(size.width, scale == 1 ? 1700 : 3200) : size;
          tester.view.devicePixelRatio = 1;
          await settle(tester);
          expect(tester.takeException(), isNull, reason: name);
          await takePicture(tester, 'essen_${name}_$kind');
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        }

        // die hohe Ansicht, damit alles ohne Scrollen antippbar ist
        void high() {
          tester.view.physicalSize = Size(size.width, scale == 1 ? 1700 : 3200);
        }

        await start(tester, scale: scale, look: look);
        await tester.tap(point('Essen'));
        await until(tester, () => seen(find.widgetWithText(FilledButton, 'Eintragen')));
        await shot('leer', long: true);
        final chili = (await tester.runAsync(() async {
          final ideas = await loadFoodIdeas();
          for (final name in ideas.starters()) {
            await addIdea(db, ideas.named(name)!);
          }
          final chili = await dish('Chili', Effort.cook, '400 g Hackfleisch\n2 Zwiebeln\n1 Dose Bohnen\nSalz');
          await db.saveDish(
            DishesCompanion(
              id: Value(chili.id),
              steps: const Value('Zwiebeln anbraten\nHackfleisch dazu\nBohnen dazu, 20 Minuten köcheln'),
            ),
            '400 g Hackfleisch\n2 Zwiebeln\n1 Dose Bohnen\nSalz',
          );
          final dishes = await db.liveDishes();
          final pot = await db.cook(chili, daysBefore(day, 1));
          await db.saveMeal(
            MealsCompanion(
              day: Value(daysBefore(day, 1)),
              name: const Value('Chili'),
              dishId: Value(chili.id),
              potId: Value(pot.id),
              share: const Value(.5),
              shareKind: const Value(ShareKind.portion),
              liked: const Value(3),
            ),
          );
          await eaten(dishes.first, daysBefore(day, 5));
          await eaten(dishes.last, day, liked: 2);
          await db.planDish(nextDay(day), dishes.last.id);
          await db.planDish(daysBefore(day, -3), chili.id);
          await db.putOnList(
            await wishes(chili),
            plan: (await db.planBetween(nextDay(day), daysBefore(day, -4))).last.$1,
          );
          await db.tickItem((await db.shoppingList()).first.$1.id);
          return db.dish(chili.id);
        }))!;
        await tester.tap(point('Heute'));
        await settle(tester);
        await tester.tap(point('Essen'));
        await until(tester, () => seen(find.byKey(const ValueKey('ideen'))));
        await shot('voll', long: true);
        await shot('oben');

        high();
        await tap(tester, find.widgetWithText(FilledButton, 'Eintragen'));
        await until(tester, () => seen(find.byType(MealSheet)));
        await shot('eintragen');
        high();
        await tap(tester, find.widgetWithText(ActionChip, 'Chili von gestern'));
        await until(tester, () => !seen(find.byType(MealSheet)));
        high();
        await tap(tester, find.widgetWithText(TrackRow, 'Chili').last);
        await until(tester, () => seen(find.text('Mahlzeit ändern')));
        await shot('aendern', long: true);
        high();
        await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));

        for (final (open, name) in [('Früher', 'frueher'), ('Einkaufsliste', 'liste'), ('Alle Gerichte', 'gerichte')]) {
          high();
          await settle(tester);
          await tap(tester, find.text(open));
          await shot(name);
          await tap(tester, find.byType(BackButton));
        }
        high();
        await settle(tester);
        await tap(tester, find.byKey(const ValueKey('plan-3')));
        await shot('plan');
        await tap(tester, find.text('Steht auf der Liste'));
        await tap(tester, find.text('Noch mal dazu'));
        await until(tester, () => seen(find.byType(CheckboxListTile)));
        await shot('zutaten');
        await tester.tapAt(const Offset(180, 10));
        await settle(tester);
        await tap(tester, find.widgetWithText(FilledButton, 'Fertig'));
        tester
            .state<NavigatorState>(find.byType(Navigator).first)
            .push(
              MaterialPageRoute<void>(
                builder: (_) => DishScreen(db: db, live: ValueNotifier(null), dish: chili),
              ),
            );
        await until(tester, () => seen(find.byType(DishScreen)));
        await until(tester, () => seen(find.text('2 Zwiebeln')));
        await shot('gericht');
        await tap(tester, find.text('Bearbeiten'));
        await shot('editor', long: true);
        semantics.dispose();
      });

      testWidgets('Heute mit Vorschlag, $kind', (tester) async {
        await tester.runAsync(() async => eaten(await dish('Brot mit Hummus', Effort.none), daysBefore(day, 12)));
        await start(tester, scale: scale, look: look);
        tester.view
          ..physicalSize = scale == 1 ? const Size(360, 892) : const Size(360, 780)
          ..devicePixelRatio = 1;
        await until(tester, () => seen(find.text('Gibt es')));
        await takePicture(tester, 'heute_$kind');
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('Einstellungen: „Essen“ lässt sich ausschalten', (tester) async {
      tall(tester);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: AreasScreen(db: db, boegen: () async => const []),
        ),
      );
      await until(tester, () => seen(find.text(foodOff)));
      await tap(tester, find.widgetWithText(SwitchListTile, 'Essen'));
      expect((await read(tester, db.prefs)).foodOn, isFalse);
    });
  });

  group('Was du oft isst', () {
    const long = 'Ofenkartoffeln mit Kräuterquark, Lachs und dem übrigen Feldsalat vom Wochenmarkt';
    final card = find.byKey(const ValueKey('oft'));
    final rows = find.byType(CountRow);
    final bars = find.descendant(of: rows, matching: find.byType(FractionallySizedBox));

    Future<void> ate(Dish d, List<int> daysAgo, {int? liked}) async {
      for (final n in daysAgo) {
        await eaten(d, daysBefore(day, n), liked: liked);
      }
    }

    List<String> names(WidgetTester tester) => [for (final r in tester.widgetList<CountRow>(rows)) r.count.name];

    CountRow row(WidgetTester tester, String name) =>
        tester.widgetList<CountRow>(rows).firstWhere((r) => r.count.name == name);

    Future<void> open(WidgetTester tester, {double scale = 1}) async {
      tall(tester, scale: scale);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: OftenScreen(db: db, live: ValueNotifier(null)),
        ),
      );
      await until(tester, () => seen(rows) || seen(find.text(oftenEmpty)));
    }

    test('zuletzt in Worten, ab zwei Wochen mit Datum statt einer großen Zahl', () {
      expect(lastTime('2026-12-22', '2026-12-22'), 'zuletzt heute');
      expect(lastTime('2026-12-21', '2026-12-22'), 'zuletzt gestern');
      expect(lastTime('2026-12-09', '2026-12-22'), 'zuletzt vor 13\u00a0Tagen');
      expect(lastTime('2026-12-08', '2026-12-22'), 'zuletzt am 8.\u00a0Dezember');
      expect(lastTime('2025-11-03', '2026-12-22'), 'zuletzt am 3.\u00a0November 2025');
    });

    testWidgets(
      'bis es drei Gerichte je zweimal gab, führt nur eine Zeile zur Seite; gelöschte Mahlzeiten zählen nicht',
      (tester) async {
        final last = (await tester.runAsync(() async {
          final [chili, brot, suppe] = [
            await dish('Chili', Effort.cook),
            await dish('Brot', Effort.none),
            await dish('Suppe', Effort.cook),
          ];
          await ate(chili, [1, 2, 3], liked: 3);
          await ate(brot, [1, 4]);
          await ate(suppe, [5]);
          // länger her als der Zeitraum der Karte
          await ate(suppe, [91]);
          return suppe;
        }))!;
        await openFood(tester);
        expect(card, findsNothing);
        await tap(tester, find.text(oftenHeading));
        await until(tester, () => seen(rows));
        expect(names(tester), ['Chili', 'Brot', 'Suppe']);
        await tap(tester, find.byType(BackButton));
        await settle(tester);
        final second = await read(tester, () => eaten(last, daysBefore(day, 6)));
        await until(tester, () => seen(card));
        final shown = tester.widgetList<TrackRow>(find.descendant(of: card, matching: find.byType(TrackRow)));
        expect(
          [for (final r in shown) (r.title, r.meta)],
          [('Chili', '3-mal · gern'), ('Brot', '2-mal'), ('Suppe', '2-mal')],
        );
        await tester.runAsync(() => db.deleteMeal(second));
        await until(tester, () => !seen(card));
        await tester.runAsync(() => db.deleteMeal(second, deleted: false));
        await until(tester, () => seen(card));
        await tap(tester, find.text('Alle ansehen'));
        await until(tester, () => seen(rows));
        expect(names(tester), ['Chili', 'Brot', 'Suppe']);
      },
    );

    testWidgets('heute zählt mit: 7 Tage sind heute und die sechs davor, auf der Karte reichen 90 ebenso weit', (
      tester,
    ) async {
      final suppe = (await tester.runAsync(() async {
        await ate(await dish('Chili', Effort.cook), [0, 6, 7, 29, 30, 89, 90]);
        await ate(await dish('Brot', Effort.none), [1, 89]);
        final last = await dish('Suppe', Effort.cook);
        await ate(last, [2, 90]);
        return last;
      }))!;
      await openFood(tester);
      expect(card, findsNothing);
      await tap(tester, find.text(oftenHeading));
      await until(tester, () => seen(rows));
      for (final (range, times) in [('7 Tage', 2), ('30 Tage', 4), ('90 Tage', 6), ('Alles', 7)]) {
        await tap(tester, find.widgetWithText(ChoiceChip, range));
        expect(row(tester, 'Chili').count.times, times, reason: range);
      }
      await tap(tester, find.byType(BackButton));
      await tester.runAsync(() => ate(suppe, [89]));
      await until(tester, () => seen(card));
      expect(find.descendant(of: card, matching: find.text('6-mal')), findsOneWidget);
    });

    testWidgets('Zeitraum und Reihenfolge wählen, der Balken heißt immer wie oft', (tester) async {
      await tester.runAsync(() async {
        await ate(await dish('Brot', Effort.none), [0, 3, 6, 40], liked: 2);
        await ate(await dish('Chili', Effort.cook), [2, 5], liked: 3);
        await ate(await dish('Salat', Effort.none), [1]);
        await ate(await dish('Auflauf', Effort.cook), [100, 101, 102, 103, 104]);
      });
      await open(tester);
      expect(names(tester), ['Brot', 'Chili', 'Salat']);
      expect(row(tester, 'Brot').count.times, 4);
      expect(find.text('ging so · zuletzt heute'), findsOneWidget);
      expect(find.text('gern · zuletzt vor 2\u00a0Tagen'), findsOneWidget);
      expect(find.text('zuletzt gestern'), findsOneWidget);
      final full = tester.getSize(find.descendant(of: bars.at(0), matching: find.byType(DecoratedBox))).width;
      final half = tester.getSize(find.descendant(of: bars.at(1), matching: find.byType(DecoratedBox))).width;
      expect(half, moreOrLessEquals(full / 2, epsilon: .5));

      await tap(tester, find.text('Am liebsten'));
      expect(names(tester), ['Chili', 'Brot']);
      expect(row(tester, 'Chili').count.share, .5);

      await tap(tester, find.text('Am häufigsten'));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Alles'));
      expect(names(tester), ['Auflauf', 'Brot', 'Chili', 'Salat']);
      await tap(tester, find.widgetWithText(ChoiceChip, '7 Tage'));
      expect(row(tester, 'Brot').count.times, 3);
    });

    testWidgets('ein Tipp öffnet das Gericht; gelöscht oder nur getippt steht es ohne Pfeil da', (tester) async {
      await tester.runAsync(() async {
        final weg = await dish('Auflauf', Effort.cook);
        await ate(weg, [1, 2, 3]);
        await db.deleteDish(weg.id);
        await ate(await dish('Chili', Effort.cook), [1, 2]);
        await db.saveMeal(MealsCompanion(day: Value(day), name: const Value('Döner')));
      });
      await open(tester);
      expect(names(tester), ['Auflauf', 'Chili', 'Döner']);
      expect(find.byIcon(Icons.chevron_right_rounded), findsOneWidget);
      await tap(tester, find.text('Auflauf'));
      expect(find.byType(DishScreen), findsNothing);
      await tap(tester, find.text('Chili'));
      await until(tester, () => seen(find.byType(DishScreen)));
    });

    testWidgets('leer, im Zeitraum leer und ohne Bewertungen steht da, was zu tun ist', (tester) async {
      await open(tester);
      expect(find.byType(ChoiceChip), findsNothing);
      await tester.runAsync(() async => ate(await dish('Chili', Effort.cook), [20], liked: 3));
      await until(tester, () => seen(rows));
      // ein Balken allein vergleicht nichts
      expect(bars, findsNothing);
      await tap(tester, find.text('Am liebsten'));
      expect(find.text(oftenUnrated), findsOneWidget);
      await tap(tester, find.widgetWithText(ChoiceChip, '7 Tage'));
      expect(find.text(oftenNotThen), findsOneWidget);
      await tap(tester, find.text('Am häufigsten'));
      expect(find.text(oftenNotThen), findsOneWidget);
    });

    testWidgets('TalkBack hört eine Zeile als einen Knopf mit Name, Zahl und Bewertung', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(() async {
        await ate(await dish('Chili', Effort.cook), [1, 2], liked: 3);
        await db.saveMeal(MealsCompanion(day: Value(day), name: const Value('Döner')));
      });
      await open(tester);
      expect(
        tester.getSemantics(rows.first),
        isSemantics(label: 'Chili\n2-mal\ngern · zuletzt gestern', isButton: true, hasTapAction: true),
      );
      expect(
        tester.getSemantics(rows.last),
        isSemantics(label: 'Döner\n1-mal\nzuletzt heute', isButton: false, hasTapAction: false),
      );
      semantics.dispose();
    });

    testWidgets('TalkBack hört auch auf der Karte jede Zeile für sich, nur Getipptes ohne Knopf', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(() async {
        await ate(await dish('Chili', Effort.cook), [1, 2, 3], liked: 3);
        await ate(await dish('Brot', Effort.none), [4, 5]);
        for (final n in [0, 1]) {
          await db.saveMeal(MealsCompanion(day: Value(daysBefore(day, n)), name: const Value('Döner')));
        }
      });
      await openFood(tester);
      await until(tester, () => seen(card));
      final lines = find.descendant(of: card, matching: find.byType(TrackRow));
      expect(
        tester.getSemantics(lines.at(0)),
        isSemantics(label: 'Chili\n3-mal · gern', isButton: true, hasTapAction: true),
      );
      expect(
        tester.getSemantics(lines.at(1)),
        isSemantics(label: 'Döner\n2-mal', isButton: false, hasTapAction: false),
      );
      semantics.dispose();
    });

    testWidgets('der Umschalter bricht nie im Wort um, egal wie groß die Schrift ist', (tester) async {
      await tester.runAsync(() async => ate(await dish('Chili', Effort.cook), [1]));
      await open(tester);
      final words = find.descendant(of: find.byType(SegmentedButton<bool>), matching: find.byType(RichText));
      for (final width in [320.0, 360.0, 412.0]) {
        for (final scale in [1.0, 1.1, 1.15, 1.3, 1.5, 2.0]) {
          tester.view.physicalSize = Size(width * 3, 7500);
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: '$width bei $scale');
          for (final p in tester.renderObjectList<RenderParagraph>(words)) {
            expect(
              p.size.width,
              greaterThanOrEqualTo(p.getMaxIntrinsicWidth(double.infinity) - .01),
              reason: '${p.text.toPlainText()}, $width bei $scale',
            );
          }
        }
      }
    });

    testWidgets('mit der Schriftkurve von Android stehen die beiden Wörter untereinander', (tester) async {
      await tester.runAsync(() async => ate(await dish('Chili', Effort.cook), [1]));
      tall(tester, scale: 1);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: const AndroidScaler(2)),
            child: child!,
          ),
          home: OftenScreen(db: db, live: ValueNotifier(null)),
        ),
      );
      await until(tester, () => seen(rows));
      final often = tester.getRect(find.text('Am häufigsten'));
      expect(tester.getRect(find.text('Am liebsten')).top, greaterThan(often.bottom));
    });

    for (final (kind, look, scale) in [
      ('hell', Brightness.light, 1.0),
      ('dunkel', Brightness.dark, 1.0),
      ('200', Brightness.light, 2.0),
    ]) {
      testWidgets('Karte und Seite: Tippflächen, Kontrast, lange Namen, $kind', (tester) async {
        final semantics = tester.ensureSemantics();
        final width = scale == 1 ? 412.0 : 360.0;
        Future<void> shot(String name, double height) async {
          tester.view.physicalSize = Size(width, height);
          tester.view.devicePixelRatio = 1;
          await settle(tester);
          expect(tester.takeException(), isNull, reason: name);
          await takePicture(tester, 'oft_${name}_$kind');
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          await expectLater(tester, meetsGuideline(textContrastGuideline));
        }

        await tester.runAsync(() async {
          await ate(await dish('Nudeln mit Tomatensoße', Effort.quick), [0, 3, 6, 9, 13, 20, 28, 35], liked: 3);
          await ate(await dish('Brot mit Käse', Effort.none), [1, 2, 5, 8, 11], liked: 2);
          await ate(await dish(long, Effort.cook), [4, 17, 44], liked: 3);
          await ate(await dish('Chili', Effort.cook), [7, 60]);
          await ate(await dish('Rosenkohl', Effort.cook), [15, 48], liked: 1);
          await db.saveMeal(MealsCompanion(day: Value(daysBefore(day, 10)), name: const Value('Döner')));
          await db.closeKcalOffer();
        });
        await start(tester, scale: scale, look: look);
        await tester.tap(point('Essen'));
        await until(tester, () => seen(card));
        await shot('karte', scale == 1 ? 1900 : 3400);
        await tap(tester, find.text('Alle ansehen'));
        await until(tester, () => seen(rows));
        await shot('haeufig', scale == 1 ? 892 : 1500);
        final order = tester.getSize(find.byType(SegmentedButton<bool>));
        expect(order.height, scale == 1 ? 48 : greaterThan(110));
        await tap(tester, find.text('Am liebsten'));
        await shot('liebsten', scale == 1 ? 892 : 1500);
        await tap(tester, find.widgetWithText(ChoiceChip, '7 Tage'));
        await shot('woche', scale == 1 ? 892 : 1500);
        await tester.runAsync(() => db.update(db.meals).write(const MealsCompanion(liked: Value(null))));
        await until(tester, () => seen(find.text(oftenUnrated)));
        await shot('ohne_bewertung', scale == 1 ? 892 : 1500);
        await tester.runAsync(() => db.update(db.meals).write(MealsCompanion(deletedAt: Value(DateTime.now()))));
        await until(tester, () => seen(find.text(oftenEmpty)));
        await shot('leer', scale == 1 ? 892 : 1500);
        semantics.dispose();
      });
    }
  });

  testWidgets('scheitert das Laden, sagt es jede Unterseite und lädt auf Tipp neu', (tester) async {
    final chili = (await tester.runAsync(() => dish('Chili', Effort.cook)))!;
    tall(tester);
    final live = ValueNotifier<Today?>(null);
    for (final (page, table, wanted) in [
      (ShoppingScreen(db: db), 'shopping', 'Die Liste ist leer.'),
      (PlanScreen(db: db, live: live, day: day), 'meal_plan', 'Was soll es geben?'),
      (DishScreen(db: db, live: live, dish: chili), 'pots', 'Gekocht'),
      (DishesScreen(db: db, live: live), 'meals', 'Neues Gericht'),
      (EarlierScreen(db: db, live: live), 'meals', 'Hier ist noch nichts eingetragen.'),
      (OftenScreen(db: db, live: live), 'meals', oftenEmpty),
    ]) {
      await tester.runAsync(() => db.customStatement('ALTER TABLE $table RENAME TO weg'));
      await tester.pumpWidget(MaterialApp(key: UniqueKey(), theme: buildTheme(Brightness.light), home: page));
      await until(tester, () => seen(find.text('Noch mal versuchen')), '$page');
      await tester.runAsync(() => db.customStatement('ALTER TABLE weg RENAME TO $table'));
      await tap(tester, find.text('Noch mal versuchen'));
      await until(tester, () => seen(find.text(wanted)), '$page');
      expect(find.text('Noch mal versuchen'), findsNothing);
    }
  });

  testWidgets('mit der Schriftkurve von Android bricht kein Wochentag um', (tester) async {
    tall(tester);
    // Montag, sonst steht am Donnerstag „Heute“ oder „Morgen“
    db.day = '2027-01-11';
    for (final grown in [1.0, 1.3, 1.5, 1.8, 2.0]) {
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          theme: buildTheme(Brightness.light),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: AndroidScaler(grown)),
            child: child!,
          ),
          home: FoodScreen(db: db, live: ValueNotifier(null), selected: true),
        ),
      );
      await until(tester, () => seen(find.text('Donnerstag')));
      final word = tester.renderObject<RenderParagraph>(
        find.descendant(of: find.text('Donnerstag'), matching: find.byType(RichText)),
      );
      expect(word.size.width, greaterThanOrEqualTo(word.getMaxIntrinsicWidth(double.infinity) - .01), reason: '$grown');
    }
  });

  testWidgets('scheitert das Laden, sagt „Essen“ es und lädt auf Tipp neu', (tester) async {
    await tester.runAsync(() => db.customStatement('ALTER TABLE meals RENAME TO weg'));
    tall(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: FoodScreen(db: db, live: ValueNotifier(null), selected: true),
      ),
    );
    await until(tester, () => seen(find.text('Noch mal versuchen')));
    await tester.runAsync(() => db.customStatement('ALTER TABLE weg RENAME TO meals'));
    await tap(tester, find.text('Noch mal versuchen'));
    await until(tester, () => seen(find.widgetWithText(FilledButton, 'Eintragen')));
  });
}
