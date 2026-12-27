import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/stash.dart';
import 'package:schritt/features/food/dish_screen.dart';
import 'package:schritt/features/food/meal_sheet.dart';
import 'package:schritt/features/stash/stash.dart';
import 'package:schritt/features/stash/stash_screen.dart';
import 'package:schritt/features/tasks/count_stepper.dart';
import 'package:schritt/features/today/today.dart' show Today, daysBefore;
import 'package:schritt/src/rust/api/food.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  late String day;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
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
      ),
    );
    day = await db.today();
  });
  tearDown(() => db.close());

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  bool seen(Finder f) => f.evaluate().isNotEmpty;

  Future<void> until(WidgetTester tester, bool Function() there, [String? why]) async {
    for (var i = 0; i < 30 && !there(); i++) {
      await settle(tester);
    }
    expect(there(), isTrue, reason: why);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await settle(tester);
  }

  Future<T> ask<T>(WidgetTester tester, Future<T> Function() query) async => (await tester.runAsync(query)) as T;

  Future<void> block(WidgetTester tester, String table, [String on = 'UPDATE']) => tester.runAsync(
    () => db.customStatement("CREATE TRIGGER voll BEFORE $on ON $table BEGIN SELECT RAISE(ABORT, 'voll'); END"),
  );
  Future<void> unblock(WidgetTester tester) => tester.runAsync(() => db.customStatement('DROP TRIGGER voll'));

  Future<void> show(
    WidgetTester tester,
    Widget page,
    Finder ready, {
    double scale = 1,
    Brightness look = Brightness.light,
    Size size = const Size(360, 1800),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        debugShowCheckedModeBanner: false,
        theme: buildTheme(look),
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: page,
      ),
    );
    await until(tester, () => seen(ready));
  }

  Future<void> put(
    String name, {
    int left = 1,
    int ago = 0,
    StashPlace place = StashPlace.freezer,
    StashKind kind = StashKind.food,
    String? groceryId,
    String own = '',
  }) => db.putAway(
    StashItemsCompanion(
      name: Value(name),
      kind: Value(kind),
      left: Value(left),
      place: Value(place),
      placeName: Value(own),
      sinceDay: Value(daysBefore(day, ago)),
      groceryId: Value(groceryId),
    ),
  );

  Future<String> had(String name, int ago, {GroceryKind kind = GroceryKind.food}) async {
    await db.putOnList([(name: name, amount: null, unit: null, kind: kind, line: null)]);
    final (row, g) = (await db.shoppingList()).firstWhere((r) => r.$2.name == name);
    await db.deleteItem(row.id);
    await db
        .into(db.purchases)
        .insert(
          PurchasesCompanion.insert(id: newId(), groceryId: g.id, day: daysBefore(day, ago), updatedAt: DateTime.now()),
        );
    return g.id;
  }

  Future<Dish> chili() async => db.dish(
    await db.saveDish(
      const DishesCompanion(name: Value('Chili'), effort: Value(Effort.cook), servings: Value(4), steps: Value('')),
      '',
    ),
  );

  Finder button(String word) => find.widgetWithText(TextButton, word);

  Future<void> full() async {
    await put('Chili', left: 3, ago: 42);
    await put('Gemüsesuppe mit Reis und Kräutern aus dem großen Topf', left: 1, ago: 8);
    await put('Müsliriegel', place: StashPlace.pantry, groceryId: await had('Müsliriegel', 9));
    await put('Kuscheldecke', kind: StashKind.thing, place: StashPlace.other, own: 'Neben dem Sofa', ago: 30);
    await put('Wasser am Bett', kind: StashKind.thing, place: StashPlace.bedside, left: 2);
  }

  group('Vorrat', () {
    testWidgets('leer: ein Satz und „In den Vorrat“', (tester) async {
      await show(tester, StashScreen(db: db), find.text(stashEmpty));
      expect(find.text('Noch leer'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'In den Vorrat'), findsOneWidget);
      expect(find.text('Zum Essen'), findsNothing);
    });

    testWidgets('„Gegessen“ trägt ein und zieht ab, zuletzt ist es weg, Rückgängig; Doppeltipp zählt einmal', (
      tester,
    ) async {
      await tester.runAsync(() => put('Chili', left: 2, ago: 3));
      await show(tester, StashScreen(db: db), find.text('Chili, 2 Portionen'));
      await tester.tap(button('Gegessen'));
      await tester.tap(button('Gegessen'));
      await until(tester, () => seen(find.text('Chili, 1 Portion')));
      expect(find.text('Eingetragen: Chili, noch 1 Portion'), findsOneWidget);
      expect(await ask(tester, db.liveMeals), hasLength(1));
      await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
      await tap(tester, button('Gegessen'));
      await until(tester, () => seen(find.text(stashEmpty)));
      expect(find.text('Eingetragen: Chili'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.text('Chili, 1 Portion')));
      expect(await ask(tester, db.liveMeals), hasLength(1));
    });

    testWidgets('„Benutzt“ zieht nur ab', (tester) async {
      await tester.runAsync(() => put('Wasser am Bett', kind: StashKind.thing, place: StashPlace.bedside, left: 2));
      await show(tester, StashScreen(db: db), find.text('Wasser am Bett, 2 Stück'));
      await tap(tester, button('Benutzt'));
      await until(tester, () => seen(find.text('Wasser am Bett')));
      expect(find.text('Noch 1 Stück: Wasser am Bett'), findsOneWidget);
      expect(await ask(tester, db.liveMeals), isEmpty);
    });

    testWidgets('„Essen“ aus: nichts steht auf Listen, die Mika nicht sieht', (tester) async {
      await tester.runAsync(() async {
        await put('Chili', left: 2);
        await put('Müsliriegel', place: StashPlace.pantry, groceryId: await had('Müsliriegel', 9));
        await db.savePrefs(const SettingsCompanion(foodOn: Value(false)));
      });
      await show(tester, StashScreen(db: db), find.text('Müsliriegel'));
      await tap(tester, button('Leer'));
      await until(tester, () => !seen(find.text('Müsliriegel')));
      expect(find.text('Nicht mehr im Vorrat: Müsliriegel'), findsOneWidget);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 600)));
      await tap(tester, button('Gegessen'));
      await until(tester, () => seen(find.text('Noch 1 Portion: Chili')));
      expect(await ask(tester, db.liveMeals), isEmpty);
    });

    testWidgets('Bereich aus: ein Satz und der Schalter', (tester) async {
      await tester.runAsync(() async {
        await put('Chili');
        await db.savePrefs(const SettingsCompanion(stashOn: Value(false)));
      });
      await show(tester, StashScreen(db: db), find.text(stashOff));
      expect(find.text('Aus'), findsOneWidget);
      expect(find.text('In den Vorrat'), findsNothing);
      await takePicture(tester, 'vorrat-aus');
      expect(find.text('Chili, 1 Portion'), findsNothing);
      await tap(tester, find.byType(Switch));
      await until(tester, () => seen(find.text('Chili, 1 Portion')));
    });

    testWidgets('Gekauftes hat „Leer“: weg, auf der Liste, Rückgängig', (tester) async {
      await tester.runAsync(() async {
        await put('Müsliriegel', place: StashPlace.pantry, groceryId: await had('Müsliriegel', 9));
        await put('Nüsse', place: StashPlace.pantry, groceryId: await had('Nüsse', 0));
      });
      await show(tester, StashScreen(db: db), find.text('Müsliriegel'));
      // „Nüsse“ von heute hat den Knopf noch nicht
      expect(button('Leer'), findsOneWidget);
      await tap(tester, button('Leer'));
      await until(tester, () => !seen(find.text('Müsliriegel')));
      expect(find.text('Auf der Liste: Müsliriegel'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.text('Müsliriegel')));
    });

    testWidgets('scheitert „Gegessen“, bleibt alles und ein zweiter Tipp geht', (tester) async {
      await tester.runAsync(() => put('Chili', left: 2));
      await show(tester, StashScreen(db: db), find.text('Chili, 2 Portionen'));
      await block(tester, 'stash_items');
      await tap(tester, button('Gegessen'));
      await until(tester, () => seen(find.text(notSaved)));
      expect(find.text('Chili, 2 Portionen'), findsOneWidget);
      await unblock(tester);
      await tap(tester, button('Gegessen'));
      await until(tester, () => seen(find.text('Chili, 1 Portion')));
    });

    testWidgets('Zeile antippen: Zahl und Ort ändern, herausnehmen, Rückgängig', (tester) async {
      await tester.runAsync(() => put('Chili', left: 2, ago: 3));
      await show(tester, StashScreen(db: db), find.text('Chili, 2 Portionen'));
      await tap(tester, find.text('Chili, 2 Portionen'));
      await tap(tester, find.byTooltip('Eine Portion mehr'));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Kühlschrank'));
      await tap(tester, find.text('Speichern'));
      await until(tester, () => seen(find.text('Chili, 3 Portionen')));
      expect(find.textContaining('Kühlschrank, seit'), findsOneWidget);
      await tap(tester, find.text('Chili, 3 Portionen'));
      await tap(tester, find.text('Aus dem Vorrat nehmen'));
      await until(tester, () => seen(find.text(stashEmpty)));
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.text('Chili, 3 Portionen')));
    });

    testWidgets('ein großer Topf: mehr als 20 Portionen lassen sich ändern', (tester) async {
      await tester.runAsync(() => put('Chili', left: 24));
      await show(tester, StashScreen(db: db), find.text('Chili, 24 Portionen'));
      await tap(tester, find.text('Chili, 24 Portionen'));
      expect(tester.takeException(), isNull);
      await tap(tester, find.byTooltip('Eine Portion weniger'));
      await tap(tester, find.text('Speichern'));
      await until(tester, () => seen(find.text('Chili, 23 Portionen')));
    });
  });

  group('In den Vorrat', () {
    Future<void> open(WidgetTester tester) async {
      await show(tester, StashScreen(db: db), find.text('In den Vorrat'));
      await tap(tester, find.text('In den Vorrat'));
      await until(tester, () => seen(find.text('Was kommt in den Vorrat?')));
    }

    String place(WidgetTester tester) => tester.widget<TextField>(find.byType(TextField).last).controller!.text;

    testWidgets('eigenes Gericht, zwei Portionen, Gefrierfach steht schon da', (tester) async {
      final dish = await ask(tester, chili);
      await open(tester);
      expect(place(tester), 'Gefrierfach');
      await tap(tester, find.widgetWithText(ChoiceChip, 'Chili'));
      await tap(tester, find.byTooltip('Eine Portion mehr'));
      await tap(tester, find.widgetWithText(FilledButton, 'In den Vorrat').last);
      await until(tester, () => seen(find.text('Chili, 2 Portionen')));
      expect((await ask(tester, db.stashed)).single.item.dishId, dish.id);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.text(stashEmpty)));
    });

    testWidgets('der Ort folgt dem Namen, bis Mika ihn selbst wählt', (tester) async {
      await open(tester);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Zwieback'));
      expect(place(tester), 'Vorratsschrank');
      await tap(tester, find.widgetWithText(ChoiceChip, 'Suppe'));
      expect(place(tester), 'Gefrierfach');
      await tap(tester, find.widgetWithText(ChoiceChip, 'Tasche'));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Zwieback'));
      expect(place(tester), 'Tasche');
    });

    testWidgets('was schon zuhause ist, braucht keine Zahl', (tester) async {
      await tester.runAsync(() => had('Dosensuppe', 4));
      await open(tester);
      expect(find.text('Schon zuhause'), findsOneWidget);
      expect(find.byType(CountStepper), findsOneWidget);
      // steht nur einmal da, nicht noch einmal unter den Vorschlägen
      await tap(tester, find.widgetWithText(ChoiceChip, 'Dosensuppe'));
      expect(find.byType(CountStepper), findsNothing);
      expect(find.text(stashBought), findsOneWidget);
      expect(place(tester), 'Vorratsschrank');
      await tap(tester, find.widgetWithText(FilledButton, 'In den Vorrat').last);
      await until(tester, () => seen(find.text('Vorratsschrank, gekauft vor 4 Tagen')));
      expect((await ask(tester, db.stashed)).single.bought, isTrue);
    });

    testWidgets('steht es schon im Vorrat, ändert ein zweites Mal nur die Zeile', (tester) async {
      await tester.runAsync(() async {
        await put('Dosensuppe', place: StashPlace.bag, groceryId: await had('Dosensuppe', 40));
      });
      await open(tester);
      expect(find.text('Schon zuhause'), findsNothing);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Dosensuppe'));
      expect(find.text(stashBought), findsOneWidget);
      // wo es schon liegt
      expect(place(tester), 'Tasche');
      await tap(tester, find.widgetWithText(ChoiceChip, 'Vorratsschrank'));
      await tap(tester, find.widgetWithText(FilledButton, 'In den Vorrat').last);
      await until(tester, () => seen(find.textContaining('Vorratsschrank, gekauft')));
      expect(await ask(tester, db.stashed), hasLength(1));
    });

    testWidgets('auch die siebte Sache zuhause wird erkannt, wenn Mika sie schreibt', (tester) async {
      await tester.runAsync(() async {
        for (final (i, name) in ['Brot', 'Milch', 'Käse', 'Äpfel', 'Joghurt', 'Butter', 'Datteln'].indexed) {
          await had(name, i);
        }
      });
      await open(tester);
      expect(find.widgetWithText(ChoiceChip, 'Datteln'), findsNothing);
      await tester.enterText(find.byType(TextField).first, 'datteln');
      await settle(tester);
      expect(find.text(stashBought), findsOneWidget);
      await tap(tester, find.widgetWithText(FilledButton, 'In den Vorrat').last);
      await until(tester, () => seen(find.text('Datteln')));
      expect((await ask(tester, db.stashed)).single.bought, isTrue);
    });

    testWidgets('etwas anderes: eigener Name, eigener Ort', (tester) async {
      await open(tester);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Etwas anderes'));
      expect(find.widgetWithText(ChoiceChip, 'Suppe'), findsNothing);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Wasser am Bett'));
      expect(place(tester), 'Nachttisch');
      await tester.enterText(find.byType(TextField).first, 'Warme Socken');
      await tester.enterText(find.byType(TextField).last, 'Korb im Flur');
      await settle(tester);
      await tap(tester, find.widgetWithText(FilledButton, 'In den Vorrat').last);
      await until(tester, () => seen(find.text('Sonst griffbereit')));
      expect(find.text('Warme Socken'), findsOneWidget);
      expect(find.text('Korb im Flur, seit heute'), findsOneWidget);
    });

    testWidgets('ohne Namen sagt es, was fehlt; scheitert es, bleibt die Eingabe', (tester) async {
      await open(tester);
      final save = find.widgetWithText(FilledButton, 'In den Vorrat').last;
      await tap(tester, save);
      expect(find.text('Tipp etwas an oder schreib einen Namen.'), findsOneWidget);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Suppe'));
      await block(tester, 'stash_items', 'INSERT');
      await tap(tester, save);
      await until(tester, () => seen(find.text(notSaved)));
      expect(tester.widget<TextField>(find.byType(TextField).first).controller!.text, 'Suppe');
      await unblock(tester);
      await tester.tap(save);
      await tester.tap(save, warnIfMissed: false);
      await until(tester, () => !seen(find.text('Was kommt in den Vorrat?')));
      expect(await ask(tester, db.stashed), hasLength(1));
    });
  });

  group('Einfrieren beim Gericht', () {
    Future<void> open(WidgetTester tester, Dish dish) =>
        show(tester, DishScreen(db: db, live: ValueNotifier<Today?>(null), dish: dish), find.text('Noch da'));

    testWidgets('zwei Tage nach dem Kochen, Rückgängig bringt den Topf zurück', (tester) async {
      final dish = await ask(tester, chili);
      await tester.runAsync(() => db.cook(dish, daysBefore(day, 2)));
      await open(tester, dish);
      await tap(tester, find.text('4 Portionen einfrieren'));
      await until(tester, () => !seen(find.text('Noch da')));
      expect(find.text('Im Gefrierfach: Chili, 4 Portionen'), findsOneWidget);
      expect((await ask(tester, db.stashed)).single.item.left, 4);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.text('4 Portionen einfrieren')));
      expect(await ask(tester, db.stashed), isEmpty);
    });

    testWidgets('frisch Gekochtes oder Vorrat aus: kein Knopf', (tester) async {
      final dish = await ask(tester, chili);
      await tester.runAsync(() => db.cook(dish, daysBefore(day, 1)));
      await open(tester, dish);
      expect(find.textContaining('einfrieren'), findsNothing);
      await tester.runAsync(() async {
        await db.cook(dish, daysBefore(day, 2));
        await db.savePrefs(const SettingsCompanion(stashOn: Value(false)));
      });
      await open(tester, dish);
      expect(find.textContaining('einfrieren'), findsNothing);
    });
  });

  group('Eintragen', () {
    Finder chip(String word) => find.widgetWithText(ActionChip, word);

    Future<void> open(
      WidgetTester tester, {
      double scale = 1,
      Brightness look = Brightness.light,
      Size size = const Size(360, 1800),
    }) async {
      await show(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showMealSheet(context, db, ValueNotifier<Today?>(null)),
              child: const Text('Öffnen'),
            ),
          ),
        ),
        find.text('Öffnen'),
        scale: scale,
        look: look,
        size: size,
      );
      await tap(tester, find.text('Öffnen'));
      await until(tester, () => seen(find.byType(MealSheet)));
      // so lange nimmt das Sheet noch keinen Tipp an
      await tester.pump(const Duration(milliseconds: 420));
    }

    testWidgets('ein Tipp trägt ein und zieht eine Portion ab, Doppeltipp auch nur eine, Rückgängig', (tester) async {
      await tester.runAsync(() async {
        final dish = await chili();
        await put('Chili', left: 3, ago: 9);
        await db.eatStashed((await db.stashed()).single.item.id, day: daysBefore(day, 2));
        expect((await db.liveMeals()).single.dishId, isNull);
        expect(dish.name, 'Chili');
      });
      await open(tester);
      expect(find.text('Aus dem Vorrat, wird abgezogen'), findsOneWidget);
      expect(chip('Chili'), findsOneWidget);
      expect(find.textContaining('zieht dort nichts ab'), findsNothing);
      expect(find.textContaining('kcal'), findsNothing);
      final frozen = chip('Chili, noch 2 im Gefrierfach');
      await tester.tap(frozen);
      await tester.tap(frozen, warnIfMissed: false);
      await until(tester, () => !seen(find.byType(MealSheet)));
      expect(find.text('Eingetragen: Chili, noch 1 Portion'), findsOneWidget);
      expect(await ask(tester, db.liveMeals), hasLength(2));
      expect((await ask(tester, db.stashed)).single.item.left, 1);
      await tap(tester, find.text('Rückgängig'));
      expect(await ask(tester, db.liveMeals), hasLength(1));
      expect((await ask(tester, db.stashed)).single.item.left, 2);
    });

    testWidgets('der normale Vorschlag lässt den Vorrat in Ruhe', (tester) async {
      await tester.runAsync(() async {
        await chili();
        await put('Chili', left: 2);
      });
      await open(tester);
      await tap(tester, chip('Chili'));
      await until(tester, () => !seen(find.byType(MealSheet)));
      expect((await ask(tester, db.liveMeals)).single.stashId, isNull);
      expect((await ask(tester, db.stashed)).single.item.left, 2);
    });

    testWidgets('Tag, Portionen und Bewertung gehen mit; was es da noch nicht gab, fehlt', (tester) async {
      await tester.runAsync(() async {
        await put('Chili', left: 3, ago: 4);
        await put('Suppe');
      });
      await open(tester);
      expect(chip('Suppe, noch 1 im Gefrierfach'), findsOneWidget);
      await tap(tester, find.text('Gestern'));
      expect(chip('Suppe, noch 1 im Gefrierfach'), findsNothing);
      await tap(tester, find.byTooltip('Eine halbe Portion mehr'));
      await tap(tester, find.byTooltip('Eine halbe Portion mehr'));
      await tap(tester, find.byTooltip('Eine halbe Portion mehr'));
      await tap(tester, find.text('Gern'));
      await tap(tester, chip('Chili, noch 3 im Gefrierfach'));
      await until(tester, () => !seen(find.byType(MealSheet)));
      final meal = (await ask(tester, db.liveMeals)).single;
      expect((meal.day, meal.share, meal.liked), (daysBefore(day, 1), 2, 3));
      expect({for (final s in await ask(tester, db.stashed)) s.item.name: s.item.left}, {'Chili': 1, 'Suppe': 1});
    });

    testWidgets('getippt, was auch im Vorrat liegt: ein Satz sagt, dass dort nichts abgeht', (tester) async {
      await tester.runAsync(() => put('Chili', left: 2));
      await open(tester);
      final note = find.text('Liegt auch im Vorrat. „Speichern“ zieht dort nichts ab.');
      await tester.enterText(find.byType(TextField).first, 'Chil');
      await tester.pump();
      expect(note, findsNothing);
      await tester.enterText(find.byType(TextField).first, 'chili');
      await tester.pump();
      expect(note, findsOneWidget);
    });

    testWidgets('eingetippte Kalorien kommen mit, ohne Zahl zählt das Rezept', (tester) async {
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(kcalOn: Value(true)));
        await put('Chili', left: 2);
      });
      await open(tester, size: const Size(360, 2400));
      final kcal = find.descendant(
        of: find.byWidgetPredicate((w) => w is Semantics && w.properties.label == 'Kalorien der ganzen Mahlzeit'),
        matching: find.byType(TextField),
      );
      await tester.ensureVisible(kcal);
      await tester.enterText(kcal, '640');
      await tap(tester, chip('Chili, noch 2 im Gefrierfach'));
      await until(tester, () => !seen(find.byType(MealSheet)));
      final meal = (await ask(tester, db.liveMeals)).single;
      expect((meal.kcalMin, meal.kcalMax), (640, 640));
    });

    testWidgets('scheitert es, bleibt das Sheet offen und nichts ist abgezogen', (tester) async {
      await tester.runAsync(() => put('Chili', left: 2));
      await open(tester);
      await block(tester, 'stash_items');
      await tap(tester, chip('Chili, noch 2 im Gefrierfach'));
      await until(tester, () => seen(find.text(notSaved)));
      expect(await ask(tester, db.liveMeals), isEmpty);
      await unblock(tester);
      await tap(tester, chip('Chili, noch 2 im Gefrierfach'));
      await until(tester, () => !seen(find.byType(MealSheet)));
      expect((await ask(tester, db.stashed)).single.item.left, 1);
    });

    testWidgets('Vorrat leer oder aus: das Sheet ist wie immer', (tester) async {
      await open(tester);
      expect(find.text('Aus dem Vorrat, wird abgezogen'), findsNothing);
      await tester.runAsync(() async {
        await put('Chili');
        await db.savePrefs(const SettingsCompanion(stashOn: Value(false)));
      });
      await open(tester);
      expect(find.text('Aus dem Vorrat, wird abgezogen'), findsNothing);
    });

    testWidgets('ein voller Vorrat zeigt acht, der Rest kommt auf Tipp; Gekauftes fehlt, da geht nichts ab', (
      tester,
    ) async {
      await tester.runAsync(() async {
        for (var i = 1; i <= 9; i++) {
          await put('Suppe $i', ago: 20 - i, place: StashPlace.other, own: 'Truhe im Keller');
        }
        await put('Müsliriegel', place: StashPlace.pantry, groceryId: await had('Müsliriegel', 1));
      });
      await open(tester);
      expect(chip('Suppe 8, noch 1 (Truhe im Keller)'), findsOneWidget);
      expect(chip('Suppe 9, noch 1 (Truhe im Keller)'), findsNothing);
      await tap(tester, find.text('Alles aus dem Vorrat'));
      expect(chip('Suppe 9, noch 1 (Truhe im Keller)'), findsOneWidget);
      expect(find.textContaining('Vorratsschrank'), findsNothing);
      expect(await ask(tester, db.stashed), hasLength(10));
    });

    testWidgets('beim Gericht: „Davon gegessen“ nimmt die eingefrorene Portion, kein neuer Topf', (tester) async {
      final dish = await ask(tester, chili);
      await tester.runAsync(() => put('Chili', left: 2, ago: 5));
      await show(tester, DishScreen(db: db, live: ValueNotifier<Today?>(null), dish: dish), find.text('Im Vorrat'));
      expect(find.text('Noch 2 im Gefrierfach'), findsOneWidget);
      await tester.tap(find.text('Davon gegessen'));
      await tester.tap(find.text('Davon gegessen'), warnIfMissed: false);
      await until(tester, () => seen(find.text('Noch 1 im Gefrierfach')));
      // nur über den Namen gefunden, die Mahlzeit gehört trotzdem zum Gericht
      expect((await ask(tester, db.liveMeals)).single.dishId, dish.id);
      expect(await ask(tester, () => db.potsBetween(daysBefore(day, 9), day)), isEmpty);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.text('Noch 2 im Gefrierfach')));
      expect(await ask(tester, db.liveMeals), isEmpty);
    });

    testWidgets('Tippflächen, Kontrast und 200 % Schrift', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(() async {
        await chili();
        await full();
      });
      for (final look in Brightness.values) {
        for (final scale in [1.0, 2.0]) {
          await open(tester, look: look, scale: scale, size: Size(360, 1000 * scale));
          expect(tester.takeException(), isNull);
          await expectLater(tester, meetsGuideline(textContrastGuideline));
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await takePicture(tester, 'eintragen-vorrat-${look.name}-$scale');
        }
      }
      semantics.dispose();
    });
  });

  testWidgets('„Nehme ich“ von „Heute“ trägt ein, Rückgängig', (tester) async {
    await tester.runAsync(() => put('Chili', left: 2, ago: 9));
    final item = (await ask(tester, db.readyStash))!.item;
    await show(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) =>
              TextButton(onPressed: () => eatReady(context, db, item), child: const Text('Nehme ich')),
        ),
      ),
      find.text('Nehme ich'),
    );
    await block(tester, 'stash_items');
    await tap(tester, button('Nehme ich'));
    await until(tester, () => seen(find.text(notSaved)));
    expect(await ask(tester, db.liveMeals), isEmpty);
    await unblock(tester);
    await tap(tester, button('Nehme ich'));
    await until(tester, () => seen(find.text('Eingetragen: Chili, noch 1 Portion')));
    expect(await ask(tester, db.liveMeals), hasLength(1));
    await tap(tester, find.text('Rückgängig'));
    expect(await ask(tester, db.liveMeals), isEmpty);
    expect((await ask(tester, db.stashed)).single.item.left, 2);
  });

  testWidgets('Tippflächen, Kontrast und 200 % Schrift', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.runAsync(full);
    for (final look in Brightness.values) {
      for (final scale in [1.0, 2.0]) {
        await show(
          tester,
          StashScreen(db: db),
          find.text('Kuscheldecke'),
          look: look,
          scale: scale,
          size: Size(360, 1000 * scale),
        );
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await takePicture(tester, 'vorrat-${look.name}-$scale');
        await tap(tester, find.widgetWithText(FilledButton, 'In den Vorrat'));
        await until(tester, () => seen(find.text('Was kommt in den Vorrat?')));
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await takePicture(tester, 'vorrat-fuellen-${look.name}-$scale');
        await show(
          tester,
          StashScreen(db: db),
          find.text('Kuscheldecke'),
          look: look,
          scale: scale,
          size: Size(360, 1000 * scale),
        );
        await tap(tester, find.textContaining('Chili,').first);
        await until(tester, () => seen(find.text('Speichern')));
        expect(tester.takeException(), isNull);
        await takePicture(tester, 'aendern-${look.name}-$scale');
      }
    }
    semantics.dispose();
  });

  testWidgets('leer als Bild', (tester) async {
    await show(tester, StashScreen(db: db), find.text(stashEmpty), size: const Size(360, 700));
    await takePicture(tester, 'vorrat-leer');
  });
}
