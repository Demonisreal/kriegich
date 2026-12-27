import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/fridge.dart';
import 'package:schritt/data/never.dart';
import 'package:schritt/features/food/dishes_screen.dart';
import 'package:schritt/features/food/food.dart';
import 'package:schritt/features/food/food_screen.dart';
import 'package:schritt/features/food/meal_sheet.dart';
import 'package:schritt/features/food/plan_screen.dart';
import 'package:schritt/features/food/shopping_screen.dart';
import 'package:schritt/features/fridge/fridge_screen.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/features/visit/visit_sheet.dart';
import 'package:schritt/features/week_plan/week_plan_screen.dart';
import 'package:schritt/src/rust/api/food.dart' show Effort;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';

const day = '2027-01-12';
const avoided = 'Sonntagspfanne';

void main() {
  late DatedDb db;
  late String pan;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    rootBundle.clear();
    db = await dbOn(day);
    await db.savePrefs(
      const SettingsCompanion(foodOn: Value(true), fridgeOn: Value(true), foodNever: Value('["Oliven"]')),
    );
    pan = await db.saveDish(
      const DishesCompanion(name: Value(avoided), effort: Value(Effort.none)),
      '100 g Oliven\n1 Zwiebel',
    );
    await db.saveDish(
      const DishesCompanion(name: Value('Quarkbrot'), effort: Value(Effort.none)),
      '250 g Quark\n2 Scheiben Brot',
    );
  });
  tearDown(() => db.close());

  Future<void> show(WidgetTester tester, Widget page) async {
    tester.view
      ..physicalSize = const Size(360, 6000)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(key: UniqueKey(), theme: buildTheme(Brightness.light), home: page));
    await settled(tester, db);
  }

  final live = ValueNotifier<Today?>(null);
  final places = <String, Widget Function()>{
    'Essen': () => FoodScreen(db: db, live: live, selected: true),
    'Woche': () => PlanScreen(db: db, live: live, day: day),
    'Kühlschrank auf': () => FridgeScreen(db: db, live: live),
  };
  for (final MapEntry(key: place, value: page) in places.entries) {
    testWidgets('$place schlägt nichts Gemiedenes vor', (tester) async {
      await tester.runAsync(
        () => db.saveFridgeRound([
          for (final name in ['Quark', 'Brot', 'Zwiebel', 'Oliven']) FridgeThing.typed(name),
        ]),
      );
      await show(tester, page());
      expect(find.textContaining('Quarkbrot'), findsWidgets);
      expect(find.textContaining(avoided), findsNothing);
      expect(find.textContaining('Oliven'), findsNothing);
    });
  }

  testWidgets('„Was gab es?“ auch nicht', (tester) async {
    await show(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(onPressed: () => showMealSheet(context, db, live), child: const Text('Los')),
        ),
      ),
    );
    await tester.tap(find.text('Los'));
    await settled(tester, db);
    expect(find.textContaining('Quarkbrot'), findsWidgets);
    expect(find.textContaining(avoided), findsNothing);
  });

  testWidgets('beim Besuch auch nicht', (tester) async {
    await show(
      tester,
      Scaffold(
        body: VisitSheet(db: db, calendars: FakeCalendars(), now: () => berlin(day, 12)),
      ),
    );
    await tester.tap(find.text('Essen'));
    await settled(tester, db);
    expect(find.text('Quarkbrot'), findsOneWidget);
    expect(find.text(avoided), findsNothing);
  });

  testWidgets('im Wochenplan auch nicht, selbst Geplantes bleibt', (tester) async {
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(weekPlanOn: Value(true), weekFree: Value(0))));
    WeekPlanScreen week() => WeekPlanScreen(db: db, live: live, calendars: FakeCalendars(), onAreas: () {});
    await show(tester, week());
    expect(find.textContaining('Quarkbrot'), findsWidgets);
    expect(find.textContaining(avoided), findsNothing);
    await tester.runAsync(() => db.planDish(day, pan));
    await show(tester, week());
    expect(find.textContaining(avoided), findsWidgets);
  });

  testWidgets('unter „Alle Gerichte“ steht alles', (tester) async {
    await show(tester, DishesScreen(db: db, live: live));
    expect(find.textContaining(avoided), findsWidgets);
    expect(find.textContaining('Quarkbrot'), findsWidgets);
  });

  testWidgets('die Einkaufsliste bietet Gemiedenes nicht an, nimmt es getippt aber an', (tester) async {
    await tester.runAsync(() async {
      await db.savePrefs(const SettingsCompanion(foodNever: Value('["Quark"]')));
      await db.putOnList([(name: 'Oliven', amount: null, unit: null, kind: GroceryKind.food, line: null)]);
    });
    await show(tester, ShoppingScreen(db: db));
    expect(find.textContaining('Oliven'), findsOneWidget);
    expect(find.text('Quark'), findsNothing);
  });

  test('„Heute“: selbst Geplantes bleibt, vorgeschlagen wird es nie', () async {
    Future<TodayFood?> food() async => (await loadToday(db, day, now: () => berlin(day, 12))).food;
    expect((await food())?.dish?.name, 'Quarkbrot');
    await db.planDish(day, pan);
    final planned = await food();
    expect((planned?.dish?.name, planned?.planned), (avoided, true));
  });

  test('eine leere Liste sperrt nichts, ein Eintrag schon', () async {
    Future<List<String>> dishes() async => [for (final d in await db.dishesToSuggest()) d.name]..sort();
    await db.savePrefs(const SettingsCompanion(foodNever: Value('[]')));
    expect(await dishes(), ['Quarkbrot', avoided]);
    expect(await db.foodsToSuggest(['Oliven', 'Butter']), ['Oliven', 'Butter']);
    await db.savePrefs(const SettingsCompanion(foodNever: Value('["Oliven"]')));
    expect(await dishes(), ['Quarkbrot']);
    expect(await db.foodsToSuggest(['Oliven', 'Butter']), ['Butter']);
  });

  test('die eigene Liste gilt für Gerichte, Vorlagen und einzelne Sachen', () async {
    final ideas = await loadFoodIdeas();
    expect([for (final d in await db.dishesToSuggest()) d.name], ['Quarkbrot']);
    await db.savePrefs(const SettingsCompanion(foodNever: Value('["Quark","Oliven"]')));
    expect(await db.dishesToSuggest(), isEmpty);
    expect(await db.foodsToSuggest(['Quark', 'Butter', 'Oliven']), ['Butter']);
    final left = await db.ideasToSuggest(ideas);
    expect(left.dishes.length, lessThan(ideas.dishes.length));
    expect([for (final d in left.dishes) ...d.ingredients], everyElement(isNot(contains('Quark'))));
  });
}
