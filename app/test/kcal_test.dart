import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/stash.dart';
import 'package:schritt/features/today/today.dart' show daysBefore, nextDay;
import 'package:schritt/src/rust/api/food.dart';
import 'package:schritt/src/rust/api/tag.dart' show todayLocal;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';

const mince = '4006381333931';
const mince2 = '4000417025005';

void main() {
  late AppDb db;
  late String day;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await bareDb();
    await db.savePrefs(const SettingsCompanion(foodOn: Value(true), kcalOn: Value(true)));
    day = await db.today();
  });
  tearDown(() => db.close());

  Future<Dish> dish(String name, String lines, {int servings = 2, Effort effort = Effort.cook}) async => db.dish(
    await db.saveDish(DishesCompanion(name: Value(name), effort: Value(effort), servings: Value(servings)), lines),
  );

  Future<DishLine> line(Dish d, [int at = 0]) async => (await db.dishLines(d.id))[at];

  Future<Future<void> Function()> own(
    FoodSpot spot,
    double? kcal100, {
    Value<double?>? pieceG,
    Value<double?>? grams,
  }) => db.pickKcal(
    spot,
    kcal100: Value(kcal100),
    source: Value(kcal100 == null ? null : KcalSource.own),
    sourceKey: const Value(null),
    pieceG: pieceG ?? const Value.absent(),
    grams: grams ?? const Value.absent(),
  );

  Future<String> eat(
    Pot? pot, {
    double? share = 1,
    ShareKind? kind = ShareKind.portion,
    String? on,
    int? min,
    int? max,
  }) => db.saveMeal(
    MealsCompanion(
      day: Value(on ?? day),
      name: Value(pot?.name ?? 'Döner'),
      dishId: Value(pot?.dishId),
      potId: Value(pot?.id),
      share: Value(pot == null ? null : share),
      shareKind: Value(pot == null ? null : kind),
      kcalMin: Value(min),
      kcalMax: Value(max),
    ),
  );

  Future<Pot> potNow(Pot pot) async => (db.select(db.pots)..where((p) => p.id.equals(pot.id))).getSingle();

  Future<List<PotItem>> partsNow(Pot pot) async => potParts(await potNow(pot));

  Future<Map<String, double?>> foods() async => {for (final g in await db.liveGroceries()) g.name: g.kcal100};

  Future<void> full(String event) =>
      db.customStatement("CREATE TRIGGER voll BEFORE $event BEGIN SELECT RAISE(ABORT, 'voll'); END");

  // 920 kcal im ganzen Topf, zwei Portionen
  Future<Pot> chili() async {
    final d = await dish('Chili', '400 g Hackfleisch');
    await own(LineSpot((await line(d)).id), 230);
    return db.cook(d, day);
  }

  group('Nährwert wählen', () {
    test('aus der Suche: gilt für jedes Gericht mit dem Namen, Rückgängig räumt wieder auf', () async {
      final bread = await dish('Brot', '500 g Mehl');
      final cake = await dish('Kuchen', '200 g  mehl');
      final hit = foodSearch(text: 'Mehl').first;
      final undo = await db.pickKcal(
        LineSpot((await line(bread)).id),
        kcal100: Value(hit.kcal100),
        source: const Value(KcalSource.bls),
        sourceKey: Value(hit.key),
      );
      final flour = (await db.liveGroceries()).single;
      expect(
        (flour.name, flour.kcal100, flour.source, flour.sourceKey),
        ('Mehl', hit.kcal100, KcalSource.bls, hit.key),
      );
      expect((await line(bread)).groceryId, flour.id);
      expect([for (final p in await db.dishParts(cake.id)) (p.grams, p.kcal100)], [(200, hit.kcal100)]);

      await undo();
      expect(await db.liveGroceries(), isEmpty);
      expect((await line(bread)).groceryId, isNull);
      expect((await db.dishParts(cake.id)).single.kcal100, isNull);
    });

    test('ändern: der alte Wert kommt mit Rückgängig zurück, Gramm je Stück bleiben', () async {
      final d = await dish('Rührei', '3 Eier');
      final egg = LineSpot((await line(d)).id);
      await own(egg, 137, pieceG: const Value(60));
      final undo = await db.pickKcal(
        egg,
        kcal100: const Value(150),
        source: const Value(KcalSource.bls),
        sourceKey: const Value('E1'),
      );
      var food = (await db.liveGroceries()).single;
      expect((food.kcal100, food.pieceG, food.source, food.sourceKey), (150, 60, KcalSource.bls, 'E1'));
      expect((await db.dishParts(d.id)).single.grams, 180);
      await undo();
      food = (await db.liveGroceries()).single;
      expect((food.kcal100, food.pieceG, food.source, food.sourceKey), (137, 60, KcalSource.own, null));
      await own(egg, null, pieceG: const Value(null));
      food = (await db.liveGroceries()).single;
      expect((food.kcal100, food.pieceG, food.source), (null, null, null));
    });

    test('ein überholtes Rückgängig ändert nichts mehr', () async {
      final d = await dish('Brot', '500 g Mehl');
      final flour = LineSpot((await line(d)).id);
      final undo = await own(flour, 340);
      await own(flour, 350);
      await undo();
      expect(await foods(), {'Mehl': 350});
      expect((await line(d)).groceryId, isNotNull);
    });

    test('zweimal Gramm geändert: das erste Rückgängig ist überholt, an der Zutat und im Topf', () async {
      final d = await dish('Brot', '500 g Mehl');
      final pot = await db.cook(d, day);
      final flour = LineSpot((await line(d)).id);
      var stale = await db.fillSpot(flour, grams: const Value(400));
      await db.fillSpot(flour, grams: const Value(300));
      await stale();
      expect((await line(d)).grams, 300);

      stale = await db.fillSpot(PotSpot(pot.id, 0), grams: const Value(400));
      await db.fillSpot(PotSpot(pot.id, 0), grams: const Value(300));
      await stale();
      expect((await partsNow(pot)).single.grams, 300);
    });

    test(
      'danach im Topf neu gewogen: das alte Rückgängig nimmt nichts mehr zurück, auch nicht das Lebensmittel',
      () async {
        final d = await dish('Brot', '500 g Mehl');
        final pot = await db.cook(d, day);
        final spot = PotSpot(pot.id, 0);
        final unpick = await own(spot, 340);
        final unweigh = await db.fillSpot(spot, grams: const Value(400));
        await unpick();
        expect(await foods(), {'Mehl': 340});
        expect(((await partsNow(pot)).single.grams, (await partsNow(pot)).single.kcal100), (400, 340));
        // der Reihe nach geht es
        await unweigh();
        await unpick();
        expect(await foods(), isEmpty);
        expect((await potNow(pot)).parts, pot.parts);

        final unscan = await db.savePack(mince, name: 'Dinkel', kcal100: 330, source: KcalSource.off, spot: spot);
        await db.fillSpot(spot, grams: const Value(400));
        await unscan();
        expect((await db.packOf(mince))!.$2.kcal100, 330);
        expect((await partsNow(pot)).single.kcal100, 330);
      },
    );

    test('Packung inzwischen anders zugeordnet: das Rückgängig des Scans lässt auch den Nährwert stehen', () async {
      final unscan = await db.savePack(mince, name: 'Hack', kcal100: 230, source: KcalSource.off);
      await db.movePack(mince, 'Tatar');
      await unscan();
      expect(await foods(), {'Hack': 230, 'Tatar': null});
    });

    test('Doppeltipp: ein Lebensmittel, eine Nummer', () async {
      final d = await dish('Brot', '500 g Mehl');
      final flour = LineSpot((await line(d)).id);
      await Future.wait([own(flour, 340), own(flour, 340)]);
      expect(await foods(), {'Mehl': 340});
      Future<void> scan() => db.savePack(mince, name: 'Hack', kcal100: 230, source: KcalSource.off);
      await Future.wait([scan(), scan()]);
      expect(await db.select(db.barcodes).get(), hasLength(1));
      expect(await foods(), {'Hack': 230, 'Mehl': 340});
    });

    test('scheitert das Speichern, bleibt nichts Halbes', () async {
      final d = await dish('Brot', '500 g Mehl');
      final pot = await db.cook(d, day);
      await full('UPDATE ON pots');
      await expectLater(own(PotSpot(pot.id, 0), 340), throwsA(anything));
      await expectLater(
        db.savePack(mince, name: 'Hack', kcal100: 230, source: KcalSource.off, spot: PotSpot(pot.id, 0)),
        throwsA(anything),
      );
      expect([...await db.liveGroceries(), ...await db.select(db.barcodes).get()], isEmpty);
      await db.customStatement('DROP TRIGGER voll');
      await own(PotSpot(pot.id, 0), 340);
      expect((await partsNow(pot)).single.kcal100, 340);
    });

    test('Unsinn wird abgelehnt, die Meldung nennt keine Zahl', () async {
      final d = await dish('Brot', '500 g Mehl');
      final flour = LineSpot((await line(d)).id);
      for (final kcal in [-1.0, 3700.0, double.nan, double.infinity]) {
        await expectLater(
          own(flour, kcal),
          throwsA(isA<ArgumentError>().having((e) => '$e', 'Text', isNot(contains('3700')))),
        );
      }
      await expectLater(own(flour, 340, grams: const Value(-5)), throwsArgumentError);
      await expectLater(own(flour, 340, pieceG: const Value(double.infinity)), throwsArgumentError);
      await expectLater(db.setPotWeight('t', -1), throwsArgumentError);
      expect(await db.liveGroceries(), isEmpty);
      await own(flour, 0);
      expect(await foods(), {'Mehl': 0});
      await own(flour, 900);
      expect(await foods(), {'Mehl': 900});
    });

    test('von der Einkaufsliste bekannt: dasselbe Lebensmittel, und die Liste nimmt es nicht wieder mit', () async {
      final d = await dish('Brot', '500 g Mehl');
      final flour = await line(d);
      final undoList = await db.putOnList([
        (name: flour.name, amount: 500, unit: FoodUnit.g, kind: GroceryKind.food, line: flour.id),
      ]);
      await own(LineSpot(flour.id), 340);
      await undoList!();
      expect(await db.shoppingList(), isEmpty);
      expect(await foods(), {'Mehl': 340});
      expect((await line(d)).groceryId, isNotNull);
    });

    test('umbenanntes Lebensmittel: die Zutat behält es, auch auf der Einkaufsliste', () async {
      final d = await dish('Brot', '500 g Mehl');
      final flour = await line(d);
      await own(LineSpot(flour.id), 340);
      await db.customStatement("UPDATE groceries SET name = 'Dinkelmehl'");
      expect((await db.dishParts(d.id)).single.kcal100, 340);
      await own(LineSpot(flour.id), 345);
      expect(await foods(), {'Dinkelmehl': 345});
      await db.putOnList([(name: 'Mehl', amount: 500, unit: FoodUnit.g, kind: GroceryKind.food, line: flour.id)]);
      expect((await db.shoppingList()).single.$2.name, 'Dinkelmehl');
      expect(await foods(), {'Dinkelmehl': 345});
    });

    test('gelöschtes Gericht: wählen geht noch, nach dem Zurückholen ist alles da', () async {
      final d = await dish('Brot', '500 g Mehl');
      await db.deleteDish(d.id);
      await own(LineSpot((await line(d)).id), 340);
      await db.deleteDish(d.id, deleted: false);
      expect((await db.dishParts(d.id)).single.kcal100, 340);
    });
  });

  group('Gramm je Zutat', () {
    test('von Hand gilt vor der Rechnung, leer rechnet wieder, andere Menge verwirft sie', () async {
      final d = await dish('Brot', '2 EL Öl\nMehl');
      expect([for (final p in await db.dishParts(d.id)) p.grams], [30, null]);
      final undo = await db.fillSpot(LineSpot((await line(d)).id), grams: const Value(26));
      await db.fillSpot(LineSpot((await line(d, 1)).id), grams: const Value(500));
      expect([for (final p in await db.dishParts(d.id)) p.grams], [26, 500]);
      await undo();
      expect((await db.dishParts(d.id)).first.grams, 30);

      await db.fillSpot(LineSpot((await line(d)).id), grams: const Value(26));
      await db.saveDish(DishesCompanion(id: Value(d.id)), 'Mehl\n2 EL Öl');
      expect([for (final i in await db.dishLines(d.id)) i.grams], [500, 26]);
      await db.saveDish(DishesCompanion(id: Value(d.id)), 'Mehl\n3 EL Öl');
      expect([for (final i in await db.dishLines(d.id)) i.grams], [500, null]);
      expect(await db.liveGroceries(), isEmpty);
    });

    test('Gramm mit Komma überstehen das Speichern des Gerichts unverändert', () async {
      final d = await dish('Brot', '2 EL Öl\nMehl');
      await db.fillSpot(LineSpot((await line(d)).id), grams: const Value(33.3));
      await db.saveDish(DishesCompanion(id: Value(d.id)), 'Mehl\n2 EL Öl');
      expect((await line(d, 1)).grams, 33.3);
      await db.saveDish(DishesCompanion(id: Value(d.id)), 'Mehl\n2 EL  Öl');
      expect((await line(d, 1)).grams, 33.3);
    });

    test('0 Gramm sind bekannt, Riesiges gilt als unbekannt und bricht das Kochen nicht ab', () async {
      final d = await dish('Brot', 'Salz\n${'9' * 38} EL Mehl');
      final salt = LineSpot((await line(d)).id);
      await own(salt, 0, grams: const Value(0));
      await own(LineSpot((await line(d, 1)).id), 340);
      final pot = await db.cook(d, day);
      expect([for (final p in potParts(pot)) (p.grams, p.kcal100)], [(0, 0), (null, 340)]);
      expect(potKcal(parts: potFact(pot).parts).missing, [1]);
    });
  });

  group('Topf', () {
    test('hält Gramm und Nährwert fest, spätere Änderungen lassen ihn in Ruhe', () async {
      final d = await dish('Chili', '400 g Hackfleisch\nSalz');
      final meat = LineSpot((await line(d)).id);
      await own(meat, 230);
      final pot = await db.cook(d, day);
      final id = (await db.liveGroceries()).single.id;
      expect(
        pot.parts,
        '[{"name":"Hackfleisch","amount":400.0,"unit":"g","groceryId":"$id","grams":400.0,"kcal100":230.0},{"name":"Salz"}]',
      );
      await own(meat, 100);
      await db.saveDish(DishesCompanion(id: Value(d.id)), '900 g Hackfleisch');
      expect((await partsNow(pot)).first.kcal100, 230);
      final count = potKcal(parts: potFact(await potNow(pot)).parts);
      expect(
        [count.kcal, count.missing],
        [
          920,
          [1],
        ],
      );
    });

    test('Kalorien aus: der Topf entsteht wie früher und zählt als unbekannt', () async {
      final d = await dish('Chili', '400 g Hackfleisch');
      await own(LineSpot((await line(d)).id), 230);
      await db.savePrefs(const SettingsCompanion(kcalOn: Value(false)));
      final pot = await db.cook(d, day);
      expect(pot.parts, isNot(anyOf(contains('grams'), contains('kcal'))));
      await eat(pot);
      await db.savePrefs(const SettingsCompanion(kcalOn: Value(true)));
      final sum = (await db.kcalDay(day))!;
      expect(
        [sum.sum.min, sum.sum.unknown, sum.meals.single.missing],
        [
          0,
          1,
          ['Hackfleisch'],
        ],
      );
    });

    test('im Topf nachgetragen: gilt für ihn und ab jetzt, andere Töpfe und die Zutat bleiben', () async {
      final d = await dish('Pfannkuchen', '3 Eier\n200 g Mehl');
      final first = await db.cook(d, day);
      final second = await db.cook(d, day);
      final undo = await own(PotSpot(first.id, 0), 137, pieceG: const Value(60));
      expect([for (final p in await partsNow(first)) (p.grams, p.kcal100)], [(180, 137), (200, null)]);
      expect((await partsNow(second)).first.kcal100, isNull);
      expect((await db.dishParts(d.id)).first.grams, 180);

      final heavier = await own(PotSpot(first.id, 0), 137, pieceG: const Value(70));
      expect((await partsNow(first)).first.grams, 210);
      await heavier();
      expect((await partsNow(first)).first.grams, 180);

      final weighed = await db.fillSpot(PotSpot(first.id, 0), grams: const Value(170));
      expect((await partsNow(first)).first.grams, 170);
      await weighed();
      expect((await partsNow(first)).first.grams, 180);
      await db.fillSpot(PotSpot(first.id, 0), grams: const Value(170));
      await db.fillSpot(PotSpot(first.id, 0), grams: const Value(null));
      expect((await partsNow(first)).first.grams, 180);

      await undo();
      expect((await potNow(first)).parts, first.parts);
      expect(await db.liveGroceries(), isEmpty);
    });

    test('Rückgängig im Topf lässt stehen, was danach an anderer Stelle dazukam', () async {
      final d = await dish('Pfannkuchen', '300 g Milch\n200 g Mehl');
      final pot = await db.cook(d, day);
      final undo = await own(PotSpot(pot.id, 0), 64);
      await own(PotSpot(pot.id, 1), 340);
      await undo();
      expect([for (final p in await partsNow(pot)) p.kcal100], [null, 340]);
    });

    test('Gewicht nachtragen, ändern und wieder weg', () async {
      final pot = await chili();
      Future<int?> weight() async => (await potNow(pot)).weightG;
      final first = await db.setPotWeight(pot.id, 800);
      final second = await db.setPotWeight(pot.id, 1000);
      expect(await weight(), 1000);
      // überholt, die neuere Wahl bleibt
      await first();
      expect(await weight(), 1000);
      await second();
      expect(await weight(), 800);
      await first();
      expect(await weight(), isNull);
      await db.setPotWeight(pot.id, 800);
      final gone = await db.setPotWeight(pot.id, null);
      expect(await weight(), isNull);
      await gone();
      expect(await weight(), 800);
    });

    test('Grenzen: Topf ab 1 g, Stück ab 0,1 g, beides bis 100 kg', () async {
      final d = await dish('Rührei', '3 Eier');
      final pot = await db.cook(d, day);
      final egg = LineSpot((await line(d)).id);
      for (final weight in [1, 100000]) {
        await db.setPotWeight(pot.id, weight);
        expect((await potNow(pot)).weightG, weight);
      }
      for (final weight in [0, 100001]) {
        await expectLater(db.setPotWeight(pot.id, weight), throwsArgumentError, reason: '$weight');
      }
      for (final piece in [0.1, 100000.0]) {
        await own(egg, 137, pieceG: Value(piece));
        expect((await db.liveGroceries()).single.pieceG, piece);
      }
      for (final piece in [0.0, 0.09, 100001.0]) {
        await expectLater(own(egg, 137, pieceG: Value(piece)), throwsArgumentError, reason: '$piece');
      }
      expect(((await potNow(pot)).weightG, (await db.liveGroceries()).single.pieceG), (100000, 100000));
    });

    test('was übrig ist, zählt Portionen, Anteile und Gramm zusammen', () async {
      final pot = await chili();
      Future<int> left() async => (await db.potsLeft(day, day)).length;
      await eat(pot);
      await eat(pot, share: 0.25, kind: ShareKind.fraction);
      final weighed = await eat(pot, share: 200, kind: ShareKind.grams);
      // ohne Gewicht des Topfs weiß niemand, wie viel 200 g davon sind
      expect(await left(), 1);
      await db.setPotWeight(pot.id, 800);
      expect(await left(), 0);
      await db.deleteMeal(weighed);
      expect(await left(), 1);
      expect(await db.potsLeft(day, day, also: pot.id), hasLength(1));
    });

    test('zehn Zehntel sind der ganze Topf', () async {
      final pot = await chili();
      for (var i = 0; i < 10; i++) {
        expect(await db.potsLeft(day, day), hasLength(1));
        await eat(pot, share: 0.1, kind: ShareKind.fraction);
      }
      expect(await db.potsLeft(day, day), isEmpty);
    });
  });

  group('Mahlzeit und Tag', () {
    test('Portion, Anteil und Gramm ergeben dasselbe, ohne Topfgewicht fehlen die Gramm', () async {
      final pot = await chili();
      await eat(pot);
      await eat(pot, share: 0.5, kind: ShareKind.fraction);
      await eat(pot, share: 400, kind: ShareKind.grams);
      var today = (await db.kcalDay(day))!;
      expect(
        [for (final m in today.meals) (m.kcal.range?.min, m.kcal.needsWeight)],
        [(460, false), (460, false), (null, true)],
      );
      expect((today.sum.min, today.sum.unknown), (920, 1));
      await db.setPotWeight(pot.id, 800);
      today = (await db.kcalDay(day))!;
      expect((today.sum.min, today.sum.max, today.sum.unknown), (1380, 1380, 0));
    });

    test('0 ist bekannt, mehr als der Topf und eine leere Menge nicht', () async {
      final pot = await chili();
      await eat(pot, share: 0);
      expect((await db.kcalDay(day))!.sum.unknown, 0);
      await eat(pot, share: 1.5, kind: ShareKind.fraction);
      await eat(pot, share: null, kind: null);
      expect((await db.kcalDay(day))!.sum.unknown, 2);
    });

    test('eigene Spanne ohne Topf, ein Wert allein ist beides', () async {
      await eat(null, min: 500, max: 900);
      await eat(null, min: 300);
      await eat(null, max: 100);
      await eat(null, min: 900, max: 700);
      await eat(null);
      final today = (await db.kcalDay(day))!;
      expect(
        [for (final m in today.meals) (m.kcal.range?.min, m.kcal.range?.max)],
        [(500, 900), (300, 300), (100, 100), (700, 900), (null, null)],
      );
      expect((today.sum.min, today.sum.max, today.sum.unknown), (2050, 2050, 1));
      await expectLater(eat(null, min: -1), throwsArgumentError);
      await expectLater(eat(null, min: 1 << 40), throwsArgumentError);
    });

    test('aus dem Vorrat ohne Topf schätzt das Rezept, umbenannt gehen Schätzung und Portion zurück', () async {
      await db.savePrefs(const SettingsCompanion(stashOn: Value(true)));
      final d = await dish('Suppe', '100 g Nudeln', servings: 1);
      await own(LineSpot((await line(d)).id), 350);
      await db.putAway(
        StashItemsCompanion(
          kind: const Value(StashKind.food),
          name: const Value('Suppe'),
          dishId: Value(d.id),
          left: const Value(2),
          place: const Value(StashPlace.freezer),
        ),
      );
      await db.eatStashed((await db.stashed()).single.item.id);
      final eaten = (await db.liveMeals()).single;
      expect((eaten.kcalMin, eaten.kcalMax, eaten.stashTook), (350, 350, 1));
      expect((await db.stashed()).single.item.left, 1);

      await db.saveMeal(MealsCompanion(id: Value(eaten.id), name: const Value('Salat')));
      final salad = (await db.liveMeals()).single;
      expect((salad.kcalMin, salad.stashTook), (null, 0));
      expect((await db.stashed()).single.item.left, 2);
    });

    test('kommt ein Topf dazu, gilt er statt der eigenen Spanne', () async {
      final id = await eat(null, min: 500, max: 900);
      final pot = await chili();
      await db.saveMeal(
        MealsCompanion(
          id: Value(id),
          potId: Value(pot.id),
          share: const Value(1),
          shareKind: const Value(ShareKind.portion),
        ),
      );
      final meal = (await db.liveMeals()).single;
      expect((meal.kcalMin, meal.kcalMax), (null, null));
      expect((await db.kcalDay(day))!.sum.min, 460);
    });

    test('eine Mahlzeit mit Topf bekommt nie eigene Kalorien, auch ohne den Topf mitzuschicken', () async {
      final id = await eat(await chili());
      await db.saveMeal(MealsCompanion(id: Value(id), kcalMin: const Value(500), kcalMax: const Value(900)));
      final meal = (await db.liveMeals()).single;
      expect((meal.potId != null, meal.kcalMin, meal.kcalMax), (true, null, null));
      // ohne Topf gelten eigene wieder
      await db.saveMeal(MealsCompanion(id: Value(id), potId: const Value(null), kcalMin: const Value(500)));
      expect((await db.liveMeals()).single.kcalMax, 500);
    });

    test('aus Döner wird Salat: die alten Kalorien gehen, bei gleicher Speise bleiben sie', () async {
      Future<(int?, int?)> now() async {
        final meal = (await db.liveMeals()).single;
        return (meal.kcalMin, meal.kcalMax);
      }

      final id = await eat(null, min: 500, max: 900);
      await db.saveMeal(MealsCompanion(id: Value(id), liked: const Value(3)));
      await db.saveMeal(MealsCompanion(id: Value(id), name: const Value(' döner'), dishId: const Value(null)));
      expect(await now(), (500, 900));
      final was = (await db.liveMeals()).single;
      await db.saveMeal(MealsCompanion(id: Value(id), name: const Value('Salat')));
      expect(await now(), (null, null));
      await db.saveMeal(was.toCompanion(false));
      expect(await now(), (500, 900));
      await db.saveMeal(MealsCompanion(id: Value(id), name: const Value('Salat'), kcalMin: const Value(200)));
      expect(await now(), (200, 200));

      final (one, two) = (await dish('Salat', ''), await dish('Salat', ''));
      await db.saveMeal(MealsCompanion(id: Value(id), dishId: Value(one.id)));
      expect(await now(), (200, 200));
      await db.saveMeal(MealsCompanion(id: Value(id), dishId: Value(two.id)));
      expect(await now(), (null, null));
    });

    test('gelöschter Topf und gelöschtes Gericht: die Mahlzeit rechnet weiter', () async {
      final pot = await chili();
      final id = await eat(pot);
      await db.deletePot(pot.id);
      await db.deleteDish(pot.dishId!);
      expect((await db.kcalDay(day))!.sum.min, 460);
      await db.deleteMeal(id);
      expect(await db.kcalDay(day), isNull);
    });

    test('fehlt etwas im Topf, steht sein Name dabei', () async {
      final d = await dish('Chili', '400 g Hackfleisch\nSalz\n200 g Bohnen');
      await own(LineSpot((await line(d)).id), 230);
      await eat(await db.cook(d, day));
      final today = (await db.kcalDay(day))!;
      expect((today.sum.min, today.sum.unknown), (460, 1));
      expect(
        [today.meals.single.kcal.range!.atLeast, today.meals.single.missing],
        [
          true,
          ['Salz', 'Bohnen'],
        ],
      );
    });

    test('ein Topf aus Fassung 9 bleibt lesbar und zählt als unbekannt', () async {
      final pot = await chili();
      await db.customStatement('UPDATE pots SET parts = ?', [
        '[{"name":"Hackfleisch","amount":400,"unit":"g","groceryId":"weg"},{"name":"Salz"}]',
      ]);
      await eat(pot);
      expect((await partsNow(pot)).first, (
        name: 'Hackfleisch',
        amount: 400.0,
        unit: FoodUnit.g,
        groceryId: 'weg',
        grams: null,
        kcal100: null,
        macros100: const Macros(),
      ));
      expect((await db.kcalDay(day))!.sum.unknown, 1);
      await db.fillSpot(PotSpot(pot.id, 0), groceryId: (await db.liveGroceries()).single.id);
      expect((await db.kcalDay(day))!.sum.min, 460);
    });

    test('rot nur heute, nur mit Schalter und erst ab 10 über dem Ziel', () async {
      final yesterday = daysBefore(day, 1);
      await db.setKcalGoal(2200);
      await eat(null, min: 2204, on: yesterday);
      final id = await eat(null, min: 2204);
      expect((await db.kcalDay(day))!.sum.over, isNull);
      await db.saveMeal(MealsCompanion(id: Value(id), kcalMin: const Value(2205), kcalMax: const Value(2205)));
      final today = (await db.kcalDay(day))!;
      expect((today.sum.min, today.sum.over, today.goal), (2210, 10, 2200));

      await db.saveMeal(MealsCompanion(id: Value(id), day: Value(yesterday)));
      final past = (await db.kcalDay(yesterday))!;
      expect((past.sum.min, past.sum.over, past.goal), (4410, null, null));

      await eat(null, min: 5000);
      await db.savePrefs(const SettingsCompanion(kcalAlertOn: Value(false)));
      final calm = (await db.kcalDay(day))!;
      expect((calm.sum.min, calm.sum.over, calm.goal), (5000, null, 2200));
    });

    test('nach der Tagesgrenze zählt der neue Tag, das Rot von gestern ist weg', () async {
      final zone = noonZone();
      // dort ist es kurz nach zwölf, der Tag beginnt erst um drei
      await db.savePrefs(SettingsCompanion(timeZone: Value(zone), dayStartMin: const Value(15 * 60)));
      final before = await db.today();
      await db.setKcalGoal(1500);
      await eat(null, min: 2000, on: before);
      expect((await db.kcalDay(before))!.sum.over, 500);
      await db.savePrefs(const SettingsCompanion(dayStartMin: Value(0)));
      final after = todayLocal(timeZone: zone, dayStartMin: 0);
      expect(nextDay(before), after);
      expect((await db.kcalDay(before))!.sum.over, isNull);
      expect(await db.kcalDay(after), isNull);
    });

    test('ausgeschaltet kommt nichts, auch wenn nur „Essen“ aus ist', () async {
      await db.setKcalGoal(2200);
      await eat(null, min: 500);
      for (final off in [
        const SettingsCompanion(kcalOn: Value(false)),
        const SettingsCompanion(kcalOn: Value(true), foodOn: Value(false)),
      ]) {
        await db.savePrefs(off);
        expect((await db.kcalDay(day), await db.kcalGoal()), (null, null));
      }
      await db.savePrefs(const SettingsCompanion(foodOn: Value(true)));
      expect((await db.kcalDay(day))!.goal, 2200);
    });

    test('Summe und Ziel melden sich nach Mahlzeit, Topf, Gewicht und Schalter', () async {
      final pot = await chili();
      var calls = 0;
      final sub = db.kcalChanges.listen((_) => calls++);
      addTearDown(sub.cancel);
      for (final change in [
        () => eat(pot),
        () => db.setPotWeight(pot.id, 800),
        () => db.saveWeight(day, 80000),
        () => db.setKcalGoal(2200),
        () => db.savePack(mince, name: 'Hackfleisch', kcal100: 230, source: KcalSource.off),
      ]) {
        final had = calls;
        await change();
        await pumpEventQueue();
        expect(calls, greaterThan(had));
      }
    });
  });

  group('Ziel und Körperdaten', () {
    Future<void> body({int? birth}) => db.savePrefs(
      SettingsCompanion(
        heightCm: const Value(180),
        birthYear: Value(birth ?? int.parse(day.substring(0, 4)) - 30),
        formula: const Value(Formula.m),
        activity: const Value(1.4),
      ),
    );

    test('das Gewicht ist das letzte aus dem Verlauf, gelöschte zählen nicht', () async {
      await body();
      expect((await db.needInput()).weightKg, isNull);
      await db.saveWeight(daysBefore(day, 9), 90000);
      await db.saveWeight(daysBefore(day, 2), 80000);
      await db.saveWeight(day, 70000);
      await db.saveWeight(day, null);
      final input = await db.needInput();
      expect((input.weightKg, input.heightCm, input.age, input.formula, input.activity), (80, 180, 30, Formula.m, 1.4));
      final est = need(body: input);
      expect((est.rest, est.goal), (1780, 2500));
    });

    test('gezeigt wird nie weniger als der Ruheumsatz, gespeichert bleibt die Wahl', () async {
      expect(await db.kcalGoal(), isNull);
      await db.setKcalGoal(1600);
      expect(await db.kcalGoal(), 1600);
      await body();
      await db.saveWeight(day, 80000);
      expect((await db.kcalGoal(), (await db.prefs()).kcalGoal), (1780, 1600));
      await eat(null, min: 1700);
      final today = (await db.kcalDay(day))!;
      expect((today.goal, today.sum.over), (1780, null));
      final undo = await db.setKcalGoal(null);
      expect(await db.kcalGoal(), isNull);
      expect((await db.kcalDay(day))!.sum.min, 1700);
      await undo();
      expect((await db.prefs()).kcalGoal, 1600);
    });

    test('ein überholtes Rückgängig überschreibt das neuere Ziel nicht', () async {
      final first = await db.setKcalGoal(2200);
      final second = await db.setKcalGoal(2300);
      await first();
      expect(await db.kcalGoal(), 2300);
      await second();
      expect(await db.kcalGoal(), 2200);
      await first();
      expect(await db.kcalGoal(), isNull);
    });

    test('0, Negatives und Riesiges ergeben kein falsches Ziel', () async {
      await db.setKcalGoal(0);
      expect(await db.kcalGoal(), 1500);
      await expectLater(db.setKcalGoal(-1), throwsArgumentError);
      await expectLater(db.setKcalGoal(1 << 40), throwsArgumentError);
      final year = int.parse(day.substring(0, 4));
      for (final birth in [year + 1, -5, 1 << 40]) {
        await body(birth: birth);
        expect((await db.needInput()).age, isNull, reason: '$birth');
      }
      for (final height in [0, -180, (1 << 32) + 180]) {
        await db.savePrefs(SettingsCompanion(heightCm: Value(height)));
        expect((await db.needInput()).heightCm, isNull, reason: '$height');
      }
    });
  });

  group('Barcodes', () {
    test('zwei Packungen eines Lebensmittels mischen g und ml nicht', () async {
      const tub = '4311501659533';
      Future<(double?, FoodUnit?)> size() async => switch ((await db.packOf(tub))!.$1) {
        final pack => (pack.packAmount, pack.packUnit),
      };
      await db.savePack(mince, name: 'Eis', kcal100: 240, source: KcalSource.own, amount: 500, unit: FoodUnit.g);
      await db.savePack(tub, name: 'Eis', kcal100: null, source: KcalSource.own, amount: 900, unit: FoodUnit.ml);
      expect(await size(), (null, null));
      await db.savePack(tub, name: 'Eis', kcal100: null, source: KcalSource.own, amount: 450, unit: FoodUnit.g);
      expect(await size(), (450, FoodUnit.g));

      await db.savePack(tub, name: 'Eiscreme', kcal100: 130, source: KcalSource.own, amount: 900, unit: FoodUnit.ml);
      final undo = await db.movePack(tub, 'Eis');
      expect(await size(), (null, null));
      expect((await db.packOf(tub))!.$2.kcal100, 240);
      await undo();
      expect(await size(), (900, FoodUnit.ml));
    });

    test('nach „Rückgängig“ belebt ein neuer Scan die alte Größe nicht', () async {
      final undo = await db.savePack(
        mince,
        name: 'Hack',
        kcal100: 130,
        source: KcalSource.own,
        amount: 900,
        unit: FoodUnit.ml,
      );
      await undo();
      final again = await db.savePack(mince, name: 'Hack', kcal100: 240, source: KcalSource.own);
      Future<(double?, FoodUnit?)> size() async => switch ((await db.packOf(mince))!.$1) {
        final pack => (pack.packAmount, pack.packUnit),
      };
      expect(await size(), (null, null));
      await again();
      expect(await db.packOf(mince), isNull);
      await db.savePack(mince, name: 'Hack', kcal100: 240, source: KcalSource.own, amount: 500, unit: FoodUnit.g);
      expect(await size(), (500, FoodUnit.g));
    });

    test('geleerte Kalorien sind weg, samt Quelle und im Topf; Rückgängig holt alles', () async {
      final d = await dish('Chili', '500 g Hack');
      final pot = await db.cook(d, day);
      final spot = PotSpot(pot.id, 0);
      await db.savePack(mince, name: 'Hack', kcal100: 230, source: KcalSource.off, spot: spot);
      Future<(double?, KcalSource?, String?, double?)> now() async {
        final food = (await db.packOf(mince))!.$2;
        return (food.kcal100, food.source, food.sourceKey, potParts(await db.potRow(pot.id)).single.kcal100);
      }

      final full = await now();
      expect(full, (230, KcalSource.off, mince, 230));
      await db.savePack(mince, name: 'Hack', kcal100: null, source: KcalSource.own, spot: spot);
      expect(await now(), full, reason: 'nicht gewusst ist nicht gelöscht');
      final undo = await db.savePack(
        mince,
        name: 'Hack',
        kcal100: null,
        hadKcal: true,
        source: KcalSource.own,
        spot: spot,
      );
      expect(await now(), (null, null, null, null));
      await undo();
      expect(await now(), full);
    });

    test('speichern und ohne Netz wiederfinden, UPC-A ist dieselbe Nummer', () async {
      expect(await db.packOf(mince), isNull);
      await db.savePack(
        mince,
        name: 'Hackfleisch gemischt',
        kcal100: 230,
        source: KcalSource.off,
        amount: 500,
        unit: FoodUnit.g,
      );
      final (code, food) = (await db.packOf(mince))!;
      expect((code.packAmount, code.packUnit), (500, FoodUnit.g));
      expect(
        (food.name, food.kcal100, food.source, food.sourceKey),
        ('Hackfleisch gemischt', 230, KcalSource.off, mince),
      );

      await db.savePack('036000291452', name: 'Bohnen', kcal100: 90, source: KcalSource.own);
      expect((await db.packOf('0036000291452'))!.$2.name, 'Bohnen');
      expect((await db.packOf('036000291452'))!.$2.sourceKey, isNull);
    });

    test('Nummern vom Markt und verlesene werden nicht gespeichert', () async {
      for (final code in ['2000000000008', '4006381333930', '', '123']) {
        expect(await db.packOf(code), isNull);
        await expectLater(db.savePack(code, name: 'Käse', kcal100: 300, source: KcalSource.own), throwsArgumentError);
      }
      expect([...await db.liveGroceries(), ...await db.select(db.barcodes).get()], isEmpty);
    });

    test('im Topf gescannt: der Topf rechnet neu, Rückgängig nimmt alles zurück', () async {
      final d = await dish('Chili', '400 g Hackfleisch');
      final pot = await db.cook(d, day);
      final undo = await db.savePack(
        mince,
        name: 'Hackfleisch gemischt',
        kcal100: 230,
        source: KcalSource.off,
        spot: PotSpot(pot.id, 0),
      );
      final part = (await partsNow(pot)).single;
      expect((part.name, part.grams, part.kcal100), ('Hackfleisch', 400, 230));
      expect((await line(d)).groceryId, isNull);
      await undo();
      expect((await potNow(pot)).parts, pot.parts);
      expect([await db.packOf(mince), await foods()], [isNull, isEmpty]);

      // danach geht es wieder, die Nummer bleibt eine Zeile
      await db.savePack(mince, name: 'Hackfleisch gemischt', kcal100: 230, source: KcalSource.off);
      expect((await db.packOf(mince))!.$2.kcal100, 230);
      expect(await db.select(db.barcodes).get(), hasLength(1));
    });

    test('eine bekannte Packung für die nächste Zutat, ohne den Nährwert anzufassen', () async {
      await db.savePack(mince, name: 'Hackfleisch gemischt', kcal100: 230, source: KcalSource.off);
      final d = await dish('Hackpfanne', '1 Packung Hackfleisch');
      final (_, food) = (await db.packOf(mince))!;
      final undo = await db.fillSpot(LineSpot((await line(d)).id), groceryId: food.id, grams: const Value(500));
      expect([for (final p in await db.dishParts(d.id)) (p.grams, p.kcal100)], [(500, 230)]);
      await undo();
      expect(((await line(d)).groceryId, (await line(d)).grams), (null, null));
      expect(await foods(), {'Hackfleisch gemischt': 230});
    });

    test('ohne Kalorien auf der Packung bleibt der bekannte Nährwert stehen', () async {
      await db.savePack(mince, name: 'Hack', kcal100: 230, source: KcalSource.off);
      await db.savePack(mince2, name: 'hack ', kcal100: null, source: KcalSource.off);
      final (_, food) = (await db.packOf(mince2))!;
      expect((food.kcal100, food.sourceKey), (230, mince));
      expect(await db.liveGroceries(), hasLength(1));
    });

    test('ohne Größe gespeichert bleibt die bekannte Packungsgröße stehen', () async {
      await db.savePack(mince, name: 'Hack', kcal100: 230, source: KcalSource.off, amount: 500, unit: FoodUnit.g);
      await db.savePack(mince, name: 'Hack', kcal100: 240, source: KcalSource.own);
      var (code, food) = (await db.packOf(mince))!;
      expect((food.kcal100, code.packAmount, code.packUnit), (240, 500, FoodUnit.g));
      await db.savePack(mince, name: 'Hack', kcal100: 240, source: KcalSource.own, amount: 400, unit: FoodUnit.g);
      (code, food) = (await db.packOf(mince))!;
      expect(code.packAmount, 400);
    });

    test('anderem Lebensmittel zuordnen und zurück', () async {
      await db.savePack(mince, name: 'Hack', kcal100: 230, source: KcalSource.off, amount: 500, unit: FoodUnit.g);
      await db.savePack(mince2, name: 'Rinderhack', kcal100: 180, source: KcalSource.off);
      final undo = await db.movePack(mince, 'rinderhack');
      var (code, food) = (await db.packOf(mince))!;
      expect((food.name, food.kcal100, code.packAmount), ('Rinderhack', 180, 500));
      expect(await foods(), {'Hack': 230, 'Rinderhack': 180});
      await undo();
      (code, food) = (await db.packOf(mince))!;
      expect(food.name, 'Hack');

      final back = await db.movePack(mince, 'Tatar');
      expect((await db.packOf(mince))!.$2.kcal100, isNull);
      await back();
      expect(await foods(), {'Hack': 230, 'Rinderhack': 180});
      await expectLater(db.movePack('4311501659533', 'Hack'), throwsA(anything));

      final stale = await db.movePack(mince, 'Rinderhack');
      await db.movePack(mince, 'Tatar');
      await stale();
      expect((await db.packOf(mince))!.$2.name, 'Tatar');
    });

    test('zweimal Rückgängig nacheinander nimmt Zuordnen und Speichern zurück', () async {
      final unsave = await db.savePack(mince, name: 'Hack', kcal100: 230, source: KcalSource.off);
      final unmove = await db.movePack(mince, 'Tatar');
      await unmove();
      await unsave();
      expect([await db.packOf(mince), await foods()], [isNull, isEmpty]);
    });

    test('Rückgängig der Einkaufsliste lässt ein Lebensmittel mit Packung stehen', () async {
      final undo = await db.putOnList([(name: 'Hack', amount: null, unit: null, kind: GroceryKind.food, line: null)]);
      await db.savePack(mince, name: 'Hack', kcal100: null, source: KcalSource.off);
      await undo!();
      expect(await db.shoppingList(), isEmpty);
      expect(await foods(), {'Hack': null});
    });

    test('Rückgängig beim Zuordnen lässt ein inzwischen gekauftes Lebensmittel stehen', () async {
      await db.savePack(mince, name: 'Hack', kcal100: 230, source: KcalSource.off);
      final undo = await db.movePack(mince, 'Tatar');
      final tatar = (await db.liveGroceries()).firstWhere((g) => g.name == 'Tatar').id;
      await db
          .into(db.purchases)
          .insert(PurchasesCompanion.insert(id: newId(), groceryId: tatar, day: day, updatedAt: DateTime.now()));
      await undo();
      expect((await foods()).keys, unorderedEquals(['Hack', 'Tatar']));
      expect((await db.packOf(mince))!.$2.name, 'Hack');
    });

    test('ebenso eins, das nur Gramm je Stück kennt', () async {
      final d = await dish('Rührei', '3 Eier');
      final egg = await line(d);
      final undo = await db.putOnList([
        (name: egg.name, amount: 3, unit: FoodUnit.piece, kind: GroceryKind.food, line: egg.id),
      ]);
      await own(LineSpot(egg.id), null, pieceG: const Value(60));
      await undo!();
      expect(await db.shoppingList(), isEmpty);
      final food = (await db.liveGroceries()).single;
      expect((food.kcal100, food.pieceG, (await line(d)).groceryId), (null, 60, food.id));
    });
  });

  test('Kalorien, Ziel und Körperdaten stehen in keiner Benachrichtigung, keinem Kalender und keinem Bericht', () {
    final own = RegExp('kcal|kalorie|heightcm|birthyear|needinput|barcode', caseSensitive: false);
    for (final dir in [
      'lib/notify',
      'lib/calendar',
      'lib/watch',
      'lib/features/history',
      'lib/features/therapy',
      'lib/features/today',
    ]) {
      for (final file in Directory(dir).listSync(recursive: true).whereType<File>()) {
        expect(file.readAsStringSync(), isNot(contains(own)), reason: file.path);
      }
    }
    final code = File('lib/data/db.dart').readAsStringSync();
    for (final log in ['debugPrint', 'print(', 'logCause', ' log(']) {
      expect(code, isNot(contains(log)), reason: log);
    }
  });
}
