import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/cook.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/fridge.dart';
import 'package:schritt/data/purchases.dart';
import 'package:schritt/data/stash.dart';
import 'package:schritt/features/food/food.dart' show loadFoodIdeas;
import 'package:schritt/features/stash/stash.dart';
import 'package:schritt/features/today/today.dart' show daysBefore, loadToday;
import 'package:schritt/src/rust/api/food.dart';
import 'package:schritt/src/rust/api/stash.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  late String day;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    rootBundle.clear();
    db = await bareDb();
    await db.savePrefs(
      const SettingsCompanion(foodOn: Value(true), stashOn: Value(true), shopOn: Value(true), lowOn: Value(true)),
    );
    day = await db.today();
  });
  tearDown(() => db.close());

  Future<void> put(
    String name, {
    int left = 1,
    int ago = 0,
    StashPlace place = StashPlace.freezer,
    StashKind kind = StashKind.food,
    String? groceryId,
    String? dishId,
  }) => db.putAway(
    StashItemsCompanion(
      name: Value(name),
      kind: Value(kind),
      left: Value(left),
      place: Value(place),
      sinceDay: Value(daysBefore(day, ago)),
      groceryId: Value(groceryId),
      dishId: Value(dishId),
    ),
  );

  Future<List<(String, int)>> there() async => [for (final s in await db.stashed()) (s.item.name, s.item.left)];

  Future<String> idOf(String name) async => (await db.stashed()).firstWhere((s) => s.item.name == name).item.id;

  // so lange her gekauft
  Future<String> had(String name, List<int> ago, {GroceryKind kind = GroceryKind.food}) async {
    await db.putOnList([(name: name, amount: null, unit: null, kind: kind, line: null)]);
    final (row, g) = (await db.shoppingList()).firstWhere((r) => r.$2.name == name);
    await db.deleteItem(row.id);
    for (final n in ago) {
      await db
          .into(db.purchases)
          .insert(
            PurchasesCompanion.insert(id: newId(), groceryId: g.id, day: daysBefore(day, n), updatedAt: DateTime.now()),
          );
    }
    return g.id;
  }

  Future<Dish> dish(String name, {Effort effort = Effort.cook, int servings = 4}) async => db.dish(
    await db.saveDish(
      DishesCompanion(name: Value(name), effort: Value(effort), servings: Value(servings), steps: const Value('')),
      '',
    ),
  );

  group('Weglegen und nehmen', () {
    test('das Älteste zuerst, Rückgängig nimmt es wieder heraus', () async {
      await put('Suppe', ago: 3);
      final undo = await db.putAway(
        StashItemsCompanion(
          name: const Value('Chili'),
          kind: const Value(StashKind.food),
          left: const Value(3),
          place: const Value(StashPlace.freezer),
          sinceDay: Value(daysBefore(day, 40)),
        ),
      );
      expect(await there(), [('Chili', 3), ('Suppe', 1)]);
      await undo();
      expect(await there(), [('Suppe', 1)]);
    });

    test('eine Portion weniger, mit der letzten verschwindet es, Rückgängig holt beides zurück', () async {
      await put('Chili', left: 2);
      final id = await idOf('Chili');
      final first = await db.takeOne(id);
      expect(first.left, 1);
      expect(await there(), [('Chili', 1)]);
      final last = await db.takeOne(id);
      expect(last.left, 0);
      expect(await there(), isEmpty);
      await last.undo();
      expect(await there(), [('Chili', 1)]);
      await first.undo();
      expect(await there(), [('Chili', 2)]);
    });

    test('was schon weg ist, geht nicht unter null', () async {
      await put('Chili');
      final id = await idOf('Chili');
      await db.takeOne(id);
      await expectLater(db.takeOne(id), throwsStateError);
      expect((await db.select(db.stashItems).getSingle()).left, 0);
    });

    test('ändern und Rückgängig stellt Zahl und Ort zurück', () async {
      await put('Chili', left: 2);
      final undo = await db.putAway(
        StashItemsCompanion(
          id: Value(await idOf('Chili')),
          left: const Value(5),
          place: const Value(StashPlace.other),
          placeName: const Value('Truhe im Keller'),
        ),
      );
      var row = (await db.stashed()).single.item;
      expect((row.left, row.place, row.placeName, row.sinceDay), (5, StashPlace.other, 'Truhe im Keller', day));
      await undo();
      row = (await db.stashed()).single.item;
      expect((row.left, row.place, row.placeName), (2, StashPlace.freezer, ''));
    });

    test('aus dem Vorrat nehmen und zurück', () async {
      await put('Kuscheldecke', kind: StashKind.thing);
      final undo = await db.dropStashed(await idOf('Kuscheldecke'));
      expect(await there(), isEmpty);
      await undo();
      expect(await there(), [('Kuscheldecke', 1)]);
    });
  });

  group('Nehme ich', () {
    test('trägt die Mahlzeit ein und zieht ab, Rückgängig ergibt denselben Stand', () async {
      final chili = await dish('Chili');
      await db.putAway(
        StashItemsCompanion(
          name: const Value('Chili'),
          kind: const Value(StashKind.food),
          left: const Value(2),
          place: const Value(StashPlace.freezer),
          sinceDay: Value(daysBefore(day, 9)),
          dishId: Value(chili.id),
        ),
      );
      final eaten = await db.eatStashed(await idOf('Chili'));
      final meal = (await db.liveMeals()).single;
      expect((meal.name, meal.day, meal.dishId, meal.share), ('Chili', day, chili.id, 1));
      expect(meal.at, isNotNull);
      expect(eaten.left, 1);
      expect(await there(), [('Chili', 1)]);
      await eaten.undo();
      expect(await db.liveMeals(), isEmpty);
      expect(await there(), [('Chili', 2)]);
    });

    test('gestern zwei Portionen, gern: steht so da, zwei sind weg, Rückgängig holt alles zurück', () async {
      await put('Chili', left: 3, ago: 9);
      final eaten = await db.eatStashed(await idOf('Chili'), day: daysBefore(day, 1), share: 2, liked: 3);
      final meal = (await db.liveMeals()).single;
      expect((meal.day, meal.at, meal.share, meal.liked), (daysBefore(day, 1), null, 2, 3));
      expect(eaten.left, 1);
      expect(await there(), [('Chili', 1)]);
      await eaten.undo();
      expect(await db.liveMeals(), isEmpty);
      expect(await there(), [('Chili', 3)]);
    });

    test('mehr gegessen, als da war: zurück kommt nur, was da war', () async {
      await put('Chili');
      final eaten = await db.eatStashed(await idOf('Chili'), share: 2.5);
      expect(eaten.left, 0);
      expect(await there(), isEmpty);
      await eaten.undo();
      expect(await there(), [('Chili', 1)]);
    });

    test('scheitert Rückgängig, bleiben Mahlzeit und Abzug zusammen stehen', () async {
      await put('Chili', left: 2);
      final eaten = await db.eatStashed(await idOf('Chili'));
      await db.customStatement(
        "CREATE TRIGGER voll BEFORE UPDATE ON stash_items BEGIN SELECT RAISE(ABORT, 'voll'); END",
      );
      await expectLater(eaten.undo(), throwsA(anything));
      expect(await db.liveMeals(), hasLength(1));
      expect(await there(), [('Chili', 1)]);
    });

    test('zum Eintragen nur Essen, und nur mit eingeschaltetem Vorrat', () async {
      await put('Chili');
      await put('Kuscheldecke', kind: StashKind.thing);
      expect([for (final s in await db.stashedFood()) s.item.name], ['Chili']);
      await db.savePrefs(const SettingsCompanion(stashOn: Value(false)));
      expect(await db.stashedFood(), isEmpty);
    });

    group('die Mahlzeit später', () {
      late Pot pot;
      late Meal meal;
      late Taken eaten;
      late String chili;

      // vier Portionen aus dem Topf eingefroren, eine davon gegessen
      Future<void> frozen() async {
        pot = await db.cook(await dish('Chili'), daysBefore(day, 2));
        await db.freezePot(pot);
        chili = await idOf('Chili');
        eaten = await db.eatStashed(chili);
        meal = (await db.liveMeals()).single;
      }

      Future<double> inPot() async => 4 * (1 - (await db.potsGone([pot]))[pot.id]!);

      test('gelöscht und zurückgeholt: die Portion liegt im Gefrierfach, nicht im Topf', () async {
        await frozen();
        await db.deleteMeal(meal.id);
        expect(await there(), [('Chili', 4)]);
        expect(await inPot(), closeTo(0, 1e-9));
        await db.deleteMeal(meal.id, deleted: false);
        expect(await there(), [('Chili', 3)]);
        expect(await inPot(), closeTo(0, 1e-9));
        // schon gelöscht, dann noch das alte Rückgängig: zählt nicht doppelt
        await db.deleteMeal(meal.id);
        await eaten.undo();
        expect(await there(), [('Chili', 4)]);
      });

      test('die letzte Portion kommt auch zurück', () async {
        await put('Suppe');
        await db.eatStashed(await idOf('Suppe'));
        expect(await there(), isEmpty);
        await db.deleteMeal((await db.liveMeals()).single.id);
        expect(await there(), [('Suppe', 1)]);
      });

      test('zwei gegessen statt einer, Rückgängig; eine halbe ist trotzdem aufgetaut', () async {
        await frozen();
        Future<void> share(double n) =>
            db.saveMeal(MealsCompanion(id: Value(meal.id), share: Value(n), shareKind: const Value(ShareKind.portion)));
        await share(2);
        expect(await there(), [('Chili', 2)]);
        expect(await inPot(), closeTo(0, 1e-9));
        await db.saveMeal(meal.toCompanion(false));
        expect(await there(), [('Chili', 3)]);
        await share(0.5);
        expect(await there(), [('Chili', 3)]);
        expect(await inPot(), closeTo(0, 1e-9));
        // mehr als da war: nur was da war, und genau das kommt zurück
        await share(9);
        expect(await there(), isEmpty);
        await db.deleteMeal(meal.id);
        expect(await there(), [('Chili', 4)]);
      });

      test('es war doch etwas anderes: die Portion liegt wieder da, Rückgängig nimmt sie', () async {
        await frozen();
        await db.saveMeal(
          MealsCompanion(
            id: Value(meal.id),
            name: const Value('Nudeln'),
            dishId: const Value(null),
            potId: const Value(null),
          ),
        );
        expect(await there(), [('Chili', 4)]);
        expect(await inPot(), closeTo(0, 1e-9));
        await db.saveMeal(meal.toCompanion(false));
        expect(await there(), [('Chili', 3)]);
      });

      test('ein anderer Tag oder „gern“ ändert am Vorrat nichts', () async {
        await frozen();
        await db.saveMeal(MealsCompanion(id: Value(meal.id), day: Value(daysBefore(day, 1)), liked: const Value(3)));
        expect(await there(), [('Chili', 3)]);
      });

      test('liegt der Vorrat nicht mehr da, zählt die Portion zum Topf', () async {
        await frozen();
        final undrop = await db.dropStashed(chili);
        await db.deleteMeal(meal.id);
        expect(await there(), isEmpty);
        expect(await inPot(), closeTo(1, 1e-9));
        await db.deleteMeal(meal.id, deleted: false);
        expect(await inPot(), closeTo(0, 1e-9));
        await undrop();
        expect(await there(), [('Chili', 3)]);
        await db.deleteMeal(meal.id);
        expect(await there(), [('Chili', 4)]);
        expect(await inPot(), closeTo(0, 1e-9));
      });
    });

    test('ein gelöschtes Gericht: der Name bleibt, die Mahlzeit steht ohne Gericht da', () async {
      final chili = await dish('Chili');
      await db.putAway(
        StashItemsCompanion(
          name: const Value('Chili'),
          kind: const Value(StashKind.food),
          place: const Value(StashPlace.freezer),
          sinceDay: Value(day),
          dishId: Value(chili.id),
        ),
      );
      await db.deleteDish(chili.id);
      expect(await there(), [('Chili', 1)]);
      await db.eatStashed(await idOf('Chili'));
      expect((await db.liveMeals()).single.dishId, isNull);
    });

    test('scheitert die Mahlzeit, bleibt die Portion da', () async {
      await put('Chili', left: 2);
      await db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON meals BEGIN SELECT RAISE(ABORT, 'voll'); END");
      await expectLater(db.eatStashed(await idOf('Chili')), throwsA(anything));
      expect(await there(), [('Chili', 2)]);
    });
  });

  group('Gekauftes', () {
    test('zählt nicht mit: „Leer“ nimmt es weg, der nächste Kauf bringt es zurück', () async {
      final bar = await had('Müsliriegel', [3]);
      await put('Müsliriegel', place: StashPlace.pantry, groceryId: bar);
      final seen = (await db.stashed()).single;
      expect((seen.bought, seen.since), (true, daysBefore(day, 3)));
      final undo = await db.usedUp(bar);
      expect(await db.stashed(), isEmpty);
      expect((await db.shoppingList()).single.$2.name, 'Müsliriegel');
      await undo();
      expect(await db.stashed(), hasLength(1));
      await db.usedUp(bar);
      final (row, _) = (await db.shoppingList()).single;
      await db.tickItem(row.id);
      expect((await db.stashed()).single.since, day);
    });

    test('auch nach 30 Tagen noch da, unter „Zuhause“ nicht mehr', () async {
      final soup = await had('Dosensuppe', [70]);
      await put('Dosensuppe', place: StashPlace.pantry, groceryId: soup);
      expect((await db.homePage()).things, isEmpty);
      expect((await db.stashed()).single.since, daysBefore(day, 70));
    });

    test('„Nehme ich“ trägt nur die Mahlzeit ein', () async {
      final soup = await had('Dosensuppe', [5]);
      await put('Dosensuppe', place: StashPlace.pantry, groceryId: soup);
      final eaten = await db.eatStashed(await idOf('Dosensuppe'));
      expect((eaten.left, (await db.liveMeals()).single.name), (null, 'Dosensuppe'));
      expect(await db.stashed(), hasLength(1));
      await eaten.undo();
      expect(await db.liveMeals(), isEmpty);
    });

    test('zweimal weggelegt bleibt eine Zeile', () async {
      final soup = await had('Dosensuppe', [5]);
      await put('Dosensuppe', place: StashPlace.pantry, groceryId: soup);
      await put('Dosensuppe', place: StashPlace.bag, groceryId: soup);
      expect((await db.stashed()).single.item.place, StashPlace.bag);
    });

    Future<void> unbuy() async {
      await db.customStatement('UPDATE purchases SET deleted_at = 1');
    }

    test('der einzige Kauf ist gelöscht: es liegt weiter da und wird ab jetzt gezählt', () async {
      final soup = await had('Dosensuppe', [5]);
      await put('Dosensuppe', ago: 3, place: StashPlace.pantry, groceryId: soup);
      await unbuy();
      final seen = (await db.stashed()).single;
      expect((seen.bought, seen.since, seen.item.left), (false, daysBefore(day, 3), 1));
      final eaten = await db.eatStashed(seen.item.id);
      expect(eaten.left, 0);
      expect(await there(), isEmpty);
      await eaten.undo();
      expect(await there(), [('Dosensuppe', 1)]);
    });

    test('war es leer, holt ein gelöschter Kauf es nicht zurück', () async {
      final soup = await had('Dosensuppe', [5]);
      await put('Dosensuppe', place: StashPlace.pantry, groceryId: soup);
      await db.usedUp(soup);
      await unbuy();
      expect(await db.stashed(), isEmpty);
    });

    test('nach „Leer“ von Hand weggelegt: auch der nächste Kauf macht keine zweite Zeile', () async {
      final soup = await had('Dosensuppe', [5]);
      await put('Dosensuppe', place: StashPlace.pantry, groceryId: soup);
      await db.usedUp(soup);
      final undo = await db.putAway(
        const StashItemsCompanion(
          name: Value('dosensuppe'),
          kind: Value(StashKind.food),
          left: Value(2),
          place: Value(StashPlace.bag),
        ),
      );
      expect(await there(), [('dosensuppe', 2)]);
      await db.tickItem((await db.shoppingList()).single.$1.id);
      expect(await there(), [('dosensuppe', 2)]);
      expect((await db.stashed()).single.since, day);
      await undo();
      expect(await there(), [('Dosensuppe', 1)]);
      expect((await db.stashed()).single.bought, isTrue);
    });

    test('Aufräumen lässt stehen, was im Vorrat liegt, und nur das', () async {
      final soup = await had('Dosensuppe', []);
      final rice = await had('Reis', []);
      await put('Dosensuppe', place: StashPlace.pantry, groceryId: soup);
      await put('Suppe');
      await db.dropUnused([soup, rice]);
      expect([for (final g in await db.liveGroceries()) g.name], ['Dosensuppe']);
    });

    test('„Rückgängig“ von „Leer“ merkt auch „Heute“', () async {
      final soup = await had('Dosensuppe', [5]);
      final undo = await db.usedUp(soup);
      final heard = db.entries.first.timeout(const Duration(seconds: 2));
      await undo();
      await heard;
    });
  });

  group('Was auf „Heute“ steht', () {
    test('das Älteste aus Gefrierfach oder Vorratsschrank', () async {
      await put('Reis', ago: 90, place: StashPlace.fridge);
      await put('Wasser', ago: 80, place: StashPlace.pantry, kind: StashKind.thing);
      expect(await db.readyStash(), isNull);
      await put('Suppe', ago: 2);
      await put('Linseneintopf', ago: 20, place: StashPlace.pantry);
      final ready = (await db.readyStash())!;
      expect((ready.item.name, shelfOf(ready.item.place)), ('Linseneintopf', Shelf.pantry));
    });

    test('Rohes nie, auch wenn es am längsten liegt; selbst getipptes Chili schon', () async {
      await put('Hackfleisch', ago: 40);
      await put('Lachs', ago: 30);
      expect(await db.readyStash(), isNull);
      expect(await db.heatable(await loadFoodIdeas()), isEmpty);
      await put('Chili', ago: 2);
      expect((await db.readyStash())!.item.name, 'Chili');
    });

    test('die Zeile auf „Heute“ nennt nie Rohes', () async {
      await db
          .into(db.moods)
          .insert(MoodsCompanion.insert(id: 'm', day: day, drive: const Value(1), updatedAt: DateTime.now()));
      Future<String?> ready() async => (await loadToday(db, day, now: () => berlin(day, 12))).food?.ready?.name;
      await put('Hackfleisch', ago: 40);
      await put('Lachs', ago: 30);
      expect(await ready(), isNull);
      await put('Chili', ago: 2);
      expect(await ready(), 'Chili');
    });

    test('Zutaten sind nicht fertig, grüne Bohnen sind roh giftig', () async {
      for (final name in ['Bohnen', 'grüne Bohnen', 'Blattspinat', 'Reis', 'Tiefkühlgemüse']) {
        await put(name, ago: 30);
      }
      expect(await db.heatable(await loadFoodIdeas()), isEmpty);
      for (final name in ['Chili', 'Suppe', 'Lasagne', 'Bohneneintopf']) {
        await put(name, ago: 5);
      }
      expect(
        {for (final s in await db.heatable(await loadFoodIdeas())) s.item.name},
        {'Chili', 'Suppe', 'Lasagne', 'Bohneneintopf'},
      );
    });

    test('aus dem Topf ist es gekocht, auch mit Fleisch im Namen', () async {
      await db.freezePot(await db.cook(await dish('Hackfleisch mit Reis'), daysBefore(day, 1)));
      expect((await db.readyStash())!.item.name, 'Hackfleisch mit Reis');
    });

    test('Rohes bleibt roh, auch wenn ein Gericht genauso heißt', () async {
      await db
          .into(db.moods)
          .insert(MoodsCompanion.insert(id: 'm', day: day, drive: const Value(2), updatedAt: DateTime.now()));
      final names = ['Lachs', 'Kotelett', 'Gulasch', 'Putenbrust'];
      final ids = {for (final name in names) name: (await dish(name)).id};
      for (final name in names) {
        await put(name, ago: 30, dishId: ids[name]);
      }
      final ideas = await loadFoodIdeas();
      expect(await db.heatable(ideas), isEmpty);
      expect(await db.readyDishes({...ids.values}, day), isEmpty);
      expect([
        for (final h in (await db.fridgeInput(ideas)).home) (h.name, h.frozen),
      ], unorderedEquals([for (final name in names) (name, true)]));
      await db.planDish(day, ids['Lachs']!);
      final food = (await loadToday(db, day, now: () => berlin(day, 12))).food!;
      expect((food.dish?.name, food.warm, food.ready), ('Lachs', false, null));
    });

    test('ein eigenes Gericht ohne Topf liegt da, ist aber weder gekocht noch Zutat', () async {
      final chili = (await dish('Chili')).id;
      await put('Chili', dishId: chili);
      final ideas = await loadFoodIdeas();
      expect(stashRowText((await db.readyStash())!.item), 'Im Gefrierfach: Chili.');
      expect(await db.readyDishes({chili}, day), isEmpty);
      expect((await db.fridgeInput(ideas)).home, isEmpty);
    });

    test('was Mika nie isst, liegt nicht als Vorschlag bereit', () async {
      await db.savePrefs(const SettingsCompanion(foodNever: Value('["Oliven","Suppe"]')));
      final pasta = await db.dish(
        await db.saveDish(
          const DishesCompanion(name: Value('Nudelpfanne'), effort: Value(Effort.cook), steps: Value('')),
          'Nudeln\nOliven',
        ),
      );
      await put('Linsensuppe', ago: 9);
      await put('Auflauf mit Oliven', ago: 8);
      await db.freezePot(await db.cook(pasta, daysBefore(day, 1)));
      expect(await db.heatable(await loadFoodIdeas()), isEmpty);
      expect(await db.readyStash(), isNull);
      await put('Chili');
      expect((await db.readyStash())!.item.name, 'Chili');
    });

    test('Gekauftes zählt ab dem letzten Kauf', () async {
      final soup = await had('Dosensuppe', [50, 4]);
      await put('Dosensuppe', ago: 60, place: StashPlace.pantry, groceryId: soup);
      await put('Suppe', ago: 6);
      expect((await db.readyStash())!.item.name, 'Suppe');
    });

    test('ist der Vorrat aus, liegt nichts bereit', () async {
      await put('Suppe');
      await db.savePrefs(const SettingsCompanion(stashOn: Value(false)));
      expect(await db.readyStash(), isNull);
    });
  });

  group('Einfrieren', () {
    test('zwei Tage nach dem Kochen, nur ganze Portionen', () async {
      final chili = await dish('Chili');
      final pot = await db.cook(chili, daysBefore(day, 2));
      final fresh = await db.cook(chili, daysBefore(day, 1));
      final old = await db.cook(chili, daysBefore(day, 4));
      expect(await db.freezable([pot, fresh, old]), {pot.id: 4});
      await db.saveMeal(
        MealsCompanion(
          day: Value(daysBefore(day, 2)),
          name: const Value('Chili'),
          potId: Value(pot.id),
          share: const Value(1.5),
          shareKind: const Value(ShareKind.portion),
        ),
      );
      expect(await db.freezable([pot]), {pot.id: 2});
      await db.savePrefs(const SettingsCompanion(stashOn: Value(false)));
      expect(await db.freezable([pot]), isEmpty);
    });

    test('der Topf wird leer, der Vorrat voll, Rückgängig ergibt denselben Stand', () async {
      final pot = await db.cook(await dish('Chili', servings: 2), daysBefore(day, 2));
      Future<int> pots() async => (await db.potsLeft(daysBefore(day, 3), day)).length;
      final undo = await db.freezePot(pot);
      expect(await there(), [('Chili', 2)]);
      expect(await pots(), 0);
      final row = (await db.stashed()).single.item;
      expect((row.place, row.sinceDay, row.dishId), (StashPlace.freezer, day, pot.dishId));
      await undo();
      expect(await there(), isEmpty);
      expect(await pots(), 1);
    });

    test('eine halbe Portion bleibt im Topf, auch wenn später aus dem Gefrierfach gegessen wird', () async {
      final pot = await db.cook(await dish('Chili', servings: 3), daysBefore(day, 2));
      await db.saveMeal(
        MealsCompanion(
          day: Value(day),
          name: const Value('Chili'),
          potId: Value(pot.id),
          share: const Value(0.5),
          shareKind: const Value(ShareKind.portion),
        ),
      );
      await db.freezePot(pot);
      Future<double> left() async => 3 * (1 - (await db.potsGone([pot]))[pot.id]!);
      expect(await left(), closeTo(0.5, 1e-9));
      final id = await idOf('Chili');
      final eaten = await db.eatStashed(id);
      // mit Topf, sonst fehlten der Mahlzeit die Kalorien
      expect((await db.liveMeals()).last.potId, pot.id);
      expect(await left(), closeTo(0.5, 1e-9));
      await eaten.undo();
      expect(await left(), closeTo(0.5, 1e-9));
      await db.takeOne(id);
      await db.takeOne(id);
      expect(await left(), closeTo(0.5, 1e-9));
    });

    test('ist nichts Ganzes übrig, friert nichts ein', () async {
      final pot = await db.cook(await dish('Chili', servings: 1), daysBefore(day, 2));
      await db.freezePot(pot);
      await expectLater(db.freezePot(pot), throwsStateError);
      expect(await there(), [('Chili', 1)]);
    });
  });

  test('Texte: Zahl, Ort, seit wann', () {
    StashItem row(int left, StashPlace place, {StashKind kind = StashKind.food, String own = '', String? potId}) =>
        StashItem(
          id: 'a',
          kind: kind,
          name: 'Chili',
          left: left,
          place: place,
          placeName: own,
          potId: potId,
          sinceDay: '2026-11-10',
          frozen: 0,
          updatedAt: DateTime(2026, 12, 22),
        );
    Stashed seen(StashItem item, {String since = '2026-11-10', bool bought = false}) =>
        (item: item, since: since, bought: bought);
    const today = '2026-12-22';
    expect(stashTitle(seen(row(3, StashPlace.freezer))), 'Chili, 3 Portionen');
    expect(stashTitle(seen(row(1, StashPlace.freezer))), 'Chili, 1 Portion');
    expect(stashTitle(seen(row(3, StashPlace.bag, kind: StashKind.thing))), 'Chili, 3 Stück');
    expect(stashTitle(seen(row(1, StashPlace.bag, kind: StashKind.thing))), 'Chili');
    expect(stashTitle(seen(row(1, StashPlace.pantry), bought: true)), 'Chili');
    expect(stashMeta(seen(row(3, StashPlace.freezer)), today), 'Gefrierfach, seit 10.\u00a0November');
    expect(stashMeta(seen(row(3, StashPlace.other, own: 'Truhe')), today), 'Truhe, seit 10.\u00a0November');
    expect(stashMeta(seen(row(3, StashPlace.other)), today), 'seit 10.\u00a0November');
    expect(stashMeta(seen(row(3, StashPlace.freezer), since: '2025-12-30'), today), contains('30.\u00a0Dezember 2025'));
    expect(stashMeta(seen(row(3, StashPlace.freezer), since: today), today), 'Gefrierfach, seit heute');
    expect(
      stashMeta(seen(row(1, StashPlace.pantry), since: '2026-12-19', bought: true), today),
      'Vorratsschrank, gekauft vor 3 Tagen',
    );
    expect(stashRowText(row(2, StashPlace.freezer, potId: 'c')), 'Im Gefrierfach: Chili. Nur warm machen.');
    expect(stashRowText(row(2, StashPlace.freezer)), 'Im Gefrierfach: Chili.');
    expect(stashRowText(row(2, StashPlace.pantry)), 'Im Vorratsschrank: Chili.');
  });

  test('Kachel: Portionen, sonst Sachen, sonst „Noch leer“', () async {
    expect(await stashStatus(db), 'Noch leer');
    await put('Kuscheldecke', kind: StashKind.thing, place: StashPlace.other);
    expect(await stashStatus(db), '1 Sache');
    final soup = await had('Dosensuppe', [5]);
    await put('Dosensuppe', place: StashPlace.pantry, groceryId: soup);
    expect(await stashStatus(db), '2 Sachen');
    await put('Chili', left: 3);
    await put('Suppe', left: 2);
    expect(await stashStatus(db), '5 Portionen');
    await db.savePrefs(const SettingsCompanion(stashOn: Value(false)));
    expect(await stashStatus(db), 'Aus');
  });

  test('Vorschläge: nichts doppelt', () {
    final all = [...stashFood.keys, ...stashThings];
    expect({for (final n in all) nameKey(name: n)}, hasLength(all.length));
  });
}
