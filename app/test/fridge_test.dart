import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/fridge.dart';
import 'package:schritt/data/stash.dart';
import 'package:schritt/features/food/food.dart' show loadFoodIdeas;
import 'package:schritt/features/today/today.dart' show daysBefore;
import 'package:schritt/src/rust/api/food.dart' show Effort;
import 'package:schritt/src/rust/api/fridge.dart';
import 'package:schritt/src/rust/api/shop.dart' show Aisle;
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
    await db.savePrefs(const SettingsCompanion(foodOn: Value(true), stashOn: Value(true), fridgeOn: Value(true)));
    day = await db.today();
  });
  tearDown(() => db.close());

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

  Future<String> put(
    String name, {
    int ago = 0,
    StashPlace place = StashPlace.freezer,
    StashKind kind = StashKind.food,
    String? groceryId,
    String? dishId,
  }) async {
    await db.putAway(
      StashItemsCompanion(
        name: Value(name),
        kind: Value(kind),
        place: Value(place),
        sinceDay: Value(daysBefore(day, ago)),
        groceryId: Value(groceryId),
        dishId: Value(dishId),
      ),
    );
    return 'vorrat:${(await db.stashed()).firstWhere((s) => s.item.name == name).item.id}';
  }

  Future<FridgeInput> input() async => db.fridgeInput(await loadFoodIdeas());

  Future<Map<String, (Here, bool, bool)>> start() async {
    final (:day, :home, :never, :hidden) = await input();
    return {
      for (final s in fridgeStart(home: home, never: never, hidden: hidden, today: day))
        s.id: (s.here, s.first, s.frozen),
    };
  }

  group('Runde', () {
    const quark = FridgeThing(id: 'quark', name: 'Quark', groceryId: 'quark', first: true);
    const leek = FridgeThing(id: 'lauch', name: 'Lauch', here: false, seen: true);

    test('kommt zurück, wie sie war, und bleibt eine Zeile', () async {
      expect(await db.fridgeRound(), isNull);
      await db.saveFridgeRound([quark]);
      await db.saveFridgeRound([quark, leek]);
      final round = (await db.fridgeRound())!;
      expect([for (final t in round.things) t.toJson()], [quark.toJson(), leek.toJson()]);
      expect(round.ideas, isNull);
      expect(await db.select(db.fridgeRounds).get(), hasLength(1));
    });

    test('Ideen bleiben beim Antippen stehen und gehen nur ausdrücklich', () async {
      await db.saveFridgeRound([quark], ideas: const Value('[{"titel":"Quarkauflauf"}]'));
      await db.saveFridgeRound([quark, leek]);
      expect((await db.fridgeRound())!.ideas, '[{"titel":"Quarkauflauf"}]');
      await db.saveFridgeRound([quark], ideas: const Value(null));
      expect((await db.fridgeRound())!.ideas, isNull);
    });

    test('ein Tipp meldet sich in foodChanges, bloßes Lesen nicht', () async {
      var told = 0;
      final listening = db.foodChanges.listen((_) => told++);
      addTearDown(listening.cancel);
      await db.saveFridgeRound([quark]);
      await pumpEventQueue();
      expect(told, greaterThan(0));
      told = 0;
      await db.fridgeRound();
      await pumpEventQueue();
      expect(told, 0);
    });

    test('die von gestern ist beim Öffnen weg, auch mit ihren Ideen', () async {
      Future<void> yesterday() async {
        await db.saveFridgeRound([quark], ideas: const Value('[]'));
        await db.update(db.fridgeRounds).write(FridgeRoundsCompanion(day: Value(daysBefore(day, 1))));
      }

      await yesterday();
      expect(await db.fridgeRound(), isNull);
      expect(await db.select(db.fridgeRounds).get(), isEmpty);
      await yesterday();
      await db.saveFridgeRound([leek]);
      final round = (await db.fridgeRound())!;
      expect((round.things.single.name, round.ideas), ('Lauch', null));
    });
  });

  group('Was da ist', () {
    test('Hackfleisch aus dem Gefrierfach kommt auch nach 40 Tagen an', () async {
      final mince = await had('Hackfleisch', 40);
      final id = await put('Hackfleisch', ago: 40, groceryId: mince);
      expect(await start(), {id: (Here.yes, false, true)});
    });

    test('eingefroren und neu gekauft sind zwei, das neue fragt', () async {
      final mince = await had('Hackfleisch', 6);
      final id = await put('Hackfleisch', ago: 25, groceryId: mince);
      expect(await start(), {mince: (Here.ask, false, false), id: (Here.yes, false, true)});
    });

    test('Haushalt, eigene Mittel, bekannte Marken und Gemiedenes fehlen', () async {
      final leek = await had('Lauch', 1);
      await had('Spülmittel', 1, kind: GroceryKind.household);
      await had('Abendkapseln', 1);
      await had('Ibuprofen', 1);
      await had('Rosenkohl', 1);
      await db
          .into(db.meds)
          .insert(
            MedsCompanion.insert(id: 'm', name: 'Abendkapseln', perIntake: 1, startDay: day, updatedAt: DateTime.now()),
          );
      await db.savePrefs(const SettingsCompanion(foodNever: Value('["Rosenkohl"]')));
      expect((await start()).keys, [leek]);
    });

    test('Vorgekochtes und Haushalt aus dem Vorrat sind keine Zutat', () async {
      final dish = await db.saveDish(
        const DishesCompanion(name: Value('Chili'), effort: Value(Effort.cook), steps: Value('')),
        '',
      );
      await put('Chili', dishId: dish);
      await put('Müllbeutel', place: StashPlace.pantry, kind: StashKind.thing);
      final fries = await put('Pommes');
      final home = (await input()).home;
      expect([for (final f in home) (f.id, f.frozen, f.aisle)], [(fries, true, Aisle.frozen)]);
    });

    test('ohne Vorrat zählt nur das Gekaufte', () async {
      final mince = await had('Hackfleisch', 3);
      await put('Pommes');
      await db.savePrefs(const SettingsCompanion(stashOn: Value(false)));
      expect([for (final f in (await input()).home) f.id], [mince]);
    });
  });
}
