import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/kcal_days.dart';
import 'package:schritt/data/stash.dart';
import 'package:schritt/features/food/kcal.dart' show recipeFact;
import 'package:schritt/features/food/macros.dart';
import 'package:schritt/features/food/meal_sheet.dart' show eatDish;
import 'package:schritt/src/rust/api/food.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';

const mince = '4006381333931';
const lean = Macros(protein: 20, fat: 17, carbs: 0);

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

  Future<Dish> dish(String name, String lines, {int servings = 2}) async => db.dish(
    await db.saveDish(
      DishesCompanion(name: Value(name), effort: const Value(Effort.cook), servings: Value(servings)),
      lines,
    ),
  );

  Future<Future<void> Function()> rate(Dish d, int at, double? kcal100, Macros? macros) async => db.pickKcal(
    LineSpot((await db.dishLines(d.id))[at].id),
    kcal100: Value.absentIfNull(kcal100),
    macros: macros,
    source: const Value(KcalSource.own),
    sourceKey: const Value(null),
  );

  // 80 g Eiweiß, 68 g Fett und 0 g Kohlenhydrate im Topf, zwei Portionen
  Future<Dish> chili([String lines = '400 g Hackfleisch']) async {
    final d = await dish('Chili', lines);
    await rate(d, 0, 230, lean);
    return d;
  }

  Future<String> eat({Pot? pot, String name = 'Döner', MacroRanges grams = const MacroRanges()}) => db.saveMeal(
    withMacros(
      MealsCompanion(
        day: Value(day),
        name: Value(pot?.name ?? name),
        potId: Value(pot?.id),
        share: Value(pot == null ? null : 1),
        shareKind: Value(pot == null ? null : ShareKind.portion),
      ),
      grams,
    ),
  );

  Future<String> today() async => macroLine((await db.kcalDay(day))!.macros).replaceAll('\u00a0', ' ');

  Future<Meal> row(String id) => (db.select(db.meals)..where((m) => m.id.equals(id))).getSingle();

  Future<Grocery> food(String name) async => (await db.liveGroceries()).singleWhere((g) => g.name == name);

  group('Lebensmittel und Topf', () {
    test('gewählt, gekocht, gegessen: je Portion und für den Tag', () async {
      final d = await chili();
      expect((await db.dishParts(d.id)).single.macros100, lean);
      final pot = await db.cook(d, day);
      expect(portionLine(potFact(pot))!.replaceAll('\u00a0', ' '), startsWith('Je Portion: Eiweiß etwa 40 g · Fett'));
      await eat(pot: pot);
      expect(await today(), 'Eiweiß etwa 40 g · Fett etwa 34 g · Kohlenhydrate etwa 0 g');
    });

    test('fehlt einer Zutat etwas, heißt es „mindestens“ oder „unbekannt“, nie 0', () async {
      final d = await chili('400 g Hackfleisch\n200 g Bohnen');
      await rate(d, 1, 90, const Macros(fat: 1));
      await eat(pot: await db.cook(d, day));
      expect(await today(), 'Eiweiß mindestens 40 g · Fett etwa 35 g · Kohlenhydrate unbekannt');
    });

    test('was 0 kcal hat, hat auch von den dreien 0 g', () async {
      final d = await chili('400 g Hackfleisch\n10 g Salz');
      await rate(d, 1, 0, null);
      await eat(pot: await db.cook(d, day));
      final water = await eat(name: 'Wasser');
      await db.saveMeal(MealsCompanion(id: Value(water), kcalMin: const Value(0)));
      expect(await today(), 'Eiweiß etwa 40 g · Fett etwa 34 g · Kohlenhydrate etwa 0 g');
    });

    test('Rückgängig nimmt auch die drei Werte zurück', () async {
      final d = await chili();
      final undo = await rate(d, 0, null, const Macros(protein: 21));
      var mince = await food('Hackfleisch');
      expect((mince.kcal100, mince.protein100, mince.fat100), (230, 21, null));
      await undo();
      mince = await food('Hackfleisch');
      expect((mince.protein100, mince.fat100, mince.carbs100), (20, 17, 0));
    });

    test('nur die drei Werte an einer älteren Sorte im Topf: 920 kcal bleiben, das Lebensmittel auch', () async {
      final d = await chili();
      final pot = await db.cook(d, day);
      await rate(d, 0, 150, const Macros());
      final was = await food('Hackfleisch');
      final undo = await db.pickKcal(
        PotSpot(pot.id, 0),
        macros: const Macros(protein: 21),
        source: const Value(KcalSource.own),
        sourceKey: const Value(null),
      );
      Future<PotFact> now() async => potFact(await db.potRow(pot.id));
      expect(potKcal(parts: (await now()).parts).kcal, 920);
      expect((await now()).parts.single.macros100, const Macros(protein: 21));
      expect(await food('Hackfleisch'), was);
      await undo();
      expect((await now()).parts.single.macros100, lean);
    });

    test('mehr als 100 g je 100 g geht nicht', () async {
      final d = await chili();
      await expectLater(rate(d, 0, 230, const Macros(fat: 100.5)), throwsArgumentError);
      expect((await food('Hackfleisch')).fat100, 17);
    });

    test('vor Fassung 13 gewählt: der Lebensmittelschlüssel liefert die Werte nach', () async {
      final d = await dish('Brot', '500 g Mehl');
      final hit = foodSearch(text: 'Mehl').first;
      await db.pickKcal(
        LineSpot((await db.dishLines(d.id)).single.id),
        kcal100: Value(hit.kcal100),
        source: const Value(KcalSource.bls),
        sourceKey: Value(hit.key),
      );
      expect((await food('Mehl')).protein100, isNull);
      expect(hit.macros100.protein, isNotNull);
      expect((await db.dishParts(d.id)).single.macros100, hit.macros100);
    });

    // so stand ein Topf in der Datenbank, bevor es die drei Werte gab
    Future<Pot> strip(Pot pot) async {
      final parts = [
        for (final part in (jsonDecode(pot.parts) as List).cast<Map<String, Object?>>())
          {...part}..removeWhere((key, _) => const {'protein100', 'fat100', 'carbs100'}.contains(key)),
      ];
      await (db.update(
        db.pots,
      )..where((p) => p.id.equals(pot.id))).write(PotsCompanion(parts: Value(jsonEncode(parts))));
      return (db.select(db.pots)..where((p) => p.id.equals(pot.id))).getSingle();
    }

    test('ein alter Topf bekommt sie, solange das Lebensmittel dieselben Kalorien hat', () async {
      final d = await chili();
      final old = await strip(await db.cook(d, day));
      expect(portionLine(potFact(old)), isNull);
      await eat(pot: old);
      expect(await today(), startsWith('Eiweiß etwa 40 g'));
      expect(potParts(await db.potRow(old.id)).single.macros100, lean);
      expect(potParts((await db.potsLeft(day, day)).single).single.macros100, lean);

      await rate(d, 0, 150, const Macros(protein: 5));
      expect(await today(), 'Eiweiß unbekannt · Fett unbekannt · Kohlenhydrate unbekannt');
    });
  });

  group('Packung', () {
    Future<void> scan(double? kcal100, [Macros macros = const Macros()]) =>
        db.savePack(mince, name: 'Hack', kcal100: kcal100, macros: macros, source: KcalSource.off);

    test('neue Kalorien ersetzen auch die drei Werte, dieselben lassen sie stehen', () async {
      await scan(230, lean);
      await scan(230, const Macros(protein: 19));
      var hack = await food('Hack');
      expect((hack.protein100, hack.fat100, hack.carbs100), (19, 17, 0));
      await scan(null);
      expect((await food('Hack')).protein100, 19);
      await scan(180, const Macros(protein: 21));
      hack = await food('Hack');
      expect((hack.kcal100, hack.protein100, hack.fat100, hack.carbs100), (180, 21, null, null));
    });

    test('nur Eiweiß bekannt: das Lebensmittel wird nicht als leer weggeräumt', () async {
      await scan(null, const Macros(protein: 21));
      final hack = await food('Hack');
      await (db.delete(db.barcodes)).go();
      await db.dropUnused([hack.id]);
      expect(await food('Hack'), isNotNull);
    });
  });

  group('Mahlzeit ohne Topf', () {
    const typed = MacroRanges(
      protein: KcalRange(min: 30, max: 20, atLeast: false),
      fat: KcalRange(min: 12.34, max: 12.34, atLeast: false),
    );

    test('festgehalten wie die Kalorien: sortiert, auf Zehntel, was fehlt bleibt leer', () async {
      final kept = await row(await eat(grams: typed));
      expect(storedGrams(kept), [(20.0, 30.0), (12.3, 12.3), (null, null)]);
      expect(await today(), 'Eiweiß etwa 28 g · Fett etwa 12 g · Kohlenhydrate unbekannt');
    });

    test('anderes Essen oder ein Topf nehmen sie weg, sonst bleiben sie', () async {
      final id = await eat(grams: typed);
      await db.saveMeal(MealsCompanion(id: Value(id), liked: const Value(3)));
      expect((await row(id)).proteinMin, 20);
      await db.saveMeal(MealsCompanion(id: Value(id), name: const Value('Salat')));
      expect(storedGrams(await row(id)), [(null, null), (null, null), (null, null)]);

      final pot = await db.cook(await chili(), day);
      final other = await eat(grams: typed);
      await db.saveMeal(MealsCompanion(id: Value(other), name: Value(pot.name), potId: Value(pot.id)));
      expect((await row(other)).fatMin, isNull);
    });

    test('unmögliche Gramm werden nicht gespeichert', () async {
      await expectLater(
        eat(grams: const MacroRanges(carbs: KcalRange(min: -1, max: 5, atLeast: false))),
        throwsArgumentError,
      );
      expect(await db.liveMeals(), isEmpty);
    });

    test('aus dem Rezept: nur was ganz bekannt ist', () async {
      final d = await chili('400 g Hackfleisch\n200 g Bohnen');
      await rate(d, 1, 90, const Macros(fat: 1));
      final read = estimateMacros(await recipeFact(db, d), 1, ShareKind.portion);
      expect((read.protein, read.fat?.min, read.carbs), (null, 35, null));
      await eatDish(db, d);
      expect(storedGrams((await db.liveMeals()).single), [(null, null), (35.0, 35.0), (null, null)]);
    });

    test('aus dem Vorrat: Getipptes vor dem Rezept', () async {
      final d = await chili();
      await db.putAway(
        StashItemsCompanion(
          name: const Value('Chili'),
          kind: const Value(StashKind.food),
          place: const Value(StashPlace.freezer),
          dishId: Value(d.id),
        ),
      );
      final shelf = (await db.stashed()).single.item;
      await db.eatStashed(shelf.id, macros: const Macros(protein: 50));
      expect(storedGrams((await db.liveMeals()).single), [(50.0, 50.0), (34.0, 34.0), (0.0, 0.0)]);
    });
  });

  test('der Schnitt je Wert nur aus Tagen, an denen er ganz bekannt ist', () async {
    MacroSums sums(int protein, {int? fat}) => MacroSums(
      protein: GramSum(min: protein, max: protein, unknown: 0),
      fat: GramSum(min: fat ?? 0, max: fat ?? 0, unknown: fat == null ? 1 : 0),
      carbs: const GramSum(min: 10, max: 10, unknown: 1),
    );
    expect(averageOf([sums(60)]), isNull);
    final mean = averageOf([sums(60, fat: 40), sums(80)])!;
    expect(macroLine(mean).replaceAll('\u00a0', ' '), 'Eiweiß etwa 70 g · Fett unbekannt · Kohlenhydrate unbekannt');
  });

  test('ausgeschaltet steht auch davon nichts in der Übersicht', () async {
    await eat(pot: await db.cook(await chili(), day));
    expect((await db.kcalDays(day, day))[day]!.macros.protein.min, 40);
    await db.savePrefs(const SettingsCompanion(kcalOn: Value(false)));
    expect(await db.kcalDays(day, day), isEmpty);
  });

  test('das Feld nimmt keine Ziele und kein Rot auf', () {
    final macros = File('lib/features/food/macros.dart').readAsStringSync();
    expect(macros.contains(RegExp(r'\.over\b|[zZ]iel|goal')), isFalse);
  });
}
