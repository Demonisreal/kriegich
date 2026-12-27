import 'package:drift/drift.dart' show OrderingTerm, Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/prices.dart';
import 'package:schritt/data/receipts.dart';
import 'package:schritt/data/shops.dart';
import 'package:schritt/features/today/today.dart' show daysBefore;
import 'package:schritt/src/rust/api/food.dart' show Effort;
import 'package:schritt/src/rust/api/prices.dart';
import 'package:schritt/src/rust/api/receipt.dart' show LineKind, shopKey;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';

final day0 = DateTime(2026);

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
    await db.savePrefs(const SettingsCompanion(foodOn: Value(true), receiptsOn: Value(true), pricesOn: Value(true)));
    day = await db.today();
  });
  tearDown(() => db.close());

  Future<String> food(String name) async {
    await db.putOnList([(name: name, amount: null, unit: null, kind: GroceryKind.food, line: null)]);
    return (await db.liveGroceries()).firstWhere((g) => g.name == name).id;
  }

  // ein Bon mit je einer Packung, Ware als Bon-Name, Sache und Cent
  Future<String> bought(String shop, int ago, List<(String, String, int)> goods) async {
    final id = newId();
    await db
        .into(db.receipts)
        .insert(
          ReceiptsCompanion.insert(
            id: id,
            shop: shop,
            shopKey: shopKey(shop: shop),
            day: daysBefore(day, ago),
            totalCents: goods.fold(0, (sum, g) => sum + g.$3),
            updatedAt: DateTime.now(),
          ),
        );
    for (final (i, (raw, groceryId, cents)) in goods.indexed) {
      await db
          .into(db.receiptLines)
          .insert(
            ReceiptLinesCompanion.insert(
              id: newId(),
              receiptId: id,
              position: i,
              raw: raw,
              kind: LineKind.goods,
              groceryId: Value(groceryId),
              cents: cents,
              updatedAt: DateTime.now(),
            ),
          );
    }
    return id;
  }

  List<int> centsOf(PriceBook book) => [for (final s in book.sights) s.cents]..sort();

  test('jeder Preis führt zu seiner Zeile, auch wenn ein Bon dazwischen nichts lehrt', () async {
    final butter = await food('Butter'), milk = await food('Milch');
    await bought('Rewe', 3, [('BUTTER 250G', butter, 229), ('MILCH 1L', milk, 119)]);
    await bought('Lidl', 2, const []);
    await bought('Aldi', 1, [('MILCH 1L', milk, 105)]);
    final aldi = await db.enterShop('Aldi', DateTime.now());
    await db.notePrice(butter, aldi.id, 199);

    final book = await db.priceBook();
    expect(centsOf(book), [105, 119, 199, 229]);
    for (final s in book.sights) {
      if (lineOf(book, s) case final line?) {
        expect((line.groceryId, line.cents), (s.groceryId, s.cents));
      } else {
        expect(book.shelf[s.typed!].cents, s.cents);
      }
    }
    expect(book.sights.where((s) => lineOf(book, s) == null).single.cents, 199);
  });

  test('„Stimmt nicht“ nimmt den Preis heraus, zurück ist die Zeile wie vorher', () async {
    final butter = await food('Butter');
    await bought('Rewe', 3, [('BUTTER 250G', butter, 229)]);
    await bought('Rewe', 1, [('BUTTER 250G', butter, 2290)]);
    final before = await db.select(db.receiptLines).get();

    final book = await db.priceBook();
    final undo = await db.rejectPrice(book, book.sights.firstWhere((s) => s.cents == 2290));
    expect(centsOf(await db.priceBook()), [229]);
    expect((await db.priceBook()).rejected.single.cents, 2290);
    expect([for (final p in (await db.knownPrices()).seen[butter]!) p.cents], [229]);
    final [kept, wrong] = await (db.select(db.receiptLines)..orderBy([(l) => OrderingTerm.asc(l.cents)])).get();
    expect([(kept.wrong, kept.unclear), (wrong.wrong, wrong.unclear)], [(false, false), (true, false)]);
    await undo();
    expect(centsOf(await db.priceBook()), [229, 2290]);
    final after = await db.select(db.receiptLines).get();
    expect([for (final l in after) l.copyWith(updatedAt: day0)], [for (final l in before) l.copyWith(updatedAt: day0)]);
  });

  test('abgelehnt und danach richtig zugeordnet: der Preis zählt bei der neuen Sache', () async {
    final butter = await food('Butter'), herbs = await food('Kräuterbutter');
    await bought('Rewe', 1, [('KRAEUTERBUTTER 125G', butter, 189)]);
    final book = await db.priceBook();
    await db.rejectPrice(book, book.sights.single);
    final line = await db.select(db.receiptLines).getSingle();
    final undo = await db.assignLine(line, (id: herbs, name: null, household: false, skip: false));
    expect((await db.priceBook()).sights.single.groceryId, herbs);
    expect((await db.priceBook()).rejected, isEmpty);
    await undo();
    expect((await db.priceBook()).sights, isEmpty);
    expect((await db.priceBook()).rejected.single.groceryId, butter);
  });

  test('„Stimmt nicht“ bei einem getippten Preis, zurück ist er wieder da', () async {
    final butter = await food('Butter');
    final rewe = await db.enterShop('Rewe', DateTime.now());
    await db.notePrice(butter, rewe.id, 229);
    final book = await db.priceBook();
    final undo = await db.rejectPrice(book, book.sights.single);
    expect((await db.priceBook()).sights, isEmpty);
    await undo();
    expect(centsOf(await db.priceBook()), [229]);
  });

  test('ein gelöschter Bon nimmt seine Preise mit', () async {
    final butter = await food('Butter');
    final id = await bought('Rewe', 3, [('BUTTER 250G', butter, 229)]);
    final undo = await db.deleteReceipt(id);
    expect((await db.priceBook()).sights, isEmpty);
    await undo();
    expect(centsOf(await db.priceBook()), [229]);
  });

  test('ein Jahr zurück, die Kosten je Portion weiter nur 180 Tage', () async {
    final butter = await food('Butter');
    await bought('Rewe', 366, [('BUTTER 250G', butter, 179)]);
    await bought('Rewe', 365, [('BUTTER 250G', butter, 189)]);
    await bought('Rewe', 181, [('BUTTER 250G', butter, 199)]);
    expect(centsOf(await db.priceBook()), [189, 199]);
    final dish = await db.dish(
      await db.saveDish(
        const DishesCompanion(
          name: Value('Butterbrot'),
          effort: Value(Effort.cook),
          servings: Value(1),
          steps: Value(''),
        ),
        '250 g Butter',
      ),
    );
    expect(await db.costOf(dish), isNull);
    await bought('Rewe', 180, [('BUTTER 250G', butter, 210)]);
    expect((await db.costOf(dish))!.cents, 210);
    final book = await db.priceBook();
    await db.rejectPrice(book, book.sights.firstWhere((s) => s.cents == 210));
    expect(await db.costOf(dish), isNull);
  });

  test('eine Kette steht einmal da, mit ihrem kürzesten Namen', () async {
    final butter = await food('Butter');
    await bought('REWE Markt GmbH', 3, [('BUTTER 250G', butter, 229)]);
    await bought('Rewe', 1, [('BUTTER 250G', butter, 229)]);
    final book = await db.priceBook();
    final [usual] = usualPrices(sights: book.sights, groceryId: butter, shop: book.sights.first.shop, today: book.day);
    expect((book.shops[usual.shop], usual.days, usual.trust), ('Rewe', 2, Trust.usual));
  });
}
