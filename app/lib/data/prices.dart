import 'package:drift/drift.dart';

import '../features/today/today.dart' show daysBefore;
import '../src/rust/api/food.dart' show NamedFood, nameKey;
import '../src/rust/api/prices.dart';
import '../src/rust/api/receipt.dart' show shopKey;
import '../src/rust/api/shop.dart';
import 'db.dart';
import 'money.dart' show Undo;
import 'receipts.dart';
import 'shops.dart';

// wie FRESH_DAYS in shop.rs, ältere Preise zählen dort nicht
const _priceDays = 180;
// so weit schaut priceChanges zurück
const _yearDays = 365;

// seen je Lebensmittel, shops macht aus dem Schlüssel wieder einen Namen
typedef KnownPrices = ({Map<String, List<SeenPrice>> seen, Map<String, String> shops, String day});

// bill und line aus Sight zeigen in lines, typed in shelf; shops macht aus Sight.shop wieder einen Namen
typedef PriceBook = ({
  List<Sight> sights,
  // „Stimmt nicht“, zählen nirgends
  List<Sight> rejected,
  List<List<ReceiptLine>> lines,
  List<ShelfPrice> shelf,
  Map<String, String> shops,
  String day,
});

// null bei einem Preis vom Regal
ReceiptLine? lineOf(PriceBook book, Sight sight) => _lineOf(book.lines, sight);

ReceiptLine? _lineOf(List<List<ReceiptLine>> lines, Sight sight) =>
    sight.typed == null ? lines[sight.bill!][sight.line!] : null;

extension PricesDb on AppDb {
  Future<KnownPrices> knownPrices() => transaction(() async {
    final own = {for (final s in await liveShops()) s.id: s};
    final receipts = await liveReceipts();
    final seen = <String, List<SeenPrice>>{};
    void add(SeenPrice s) => (seen[s.groceryId] ??= []).add(s);
    for (final p in await _shelf(own)) {
      add(_seen(p, own));
    }
    for (final bill in _bills(receipts, await _lines(receipts))) {
      billPrices(bill: bill).forEach(add);
    }
    return (
      seen: seen,
      shops: {
        for (final r in receipts) r.shopKey: r.shop,
        for (final s in own.values) shopKey(shop: s.name): s.name,
      },
      day: await today(),
    );
  });

  Future<PriceBook> priceBook() => transaction(() async {
    final day = await today();
    final own = {for (final s in await liveShops()) s.id: s};
    final receipts = await liveReceipts(from: daysBefore(day, _yearDays));
    final lines = await _lines(receipts);
    final shelf = await _shelf(own);
    final shops = <String, String>{};
    // von einer Kette gilt der kürzeste Name
    void name(String key, String shop) =>
        shops.update(shopChain(shopKey: key), (n) => shop.length < n.length ? shop : n, ifAbsent: () => shop);
    for (final r in receipts) {
      name(r.shopKey, r.shop);
    }
    for (final s in own.values) {
      name(shopKey(shop: s.name), s.name);
    }
    final all = sights(bills: _bills(receipts, lines, rejected: true), typed: [for (final p in shelf) _seen(p, own)]);
    bool wrong(Sight s) => _lineOf(lines, s)?.wrong ?? false;
    return (
      sights: [...all.where((s) => !wrong(s))],
      rejected: [...all.where(wrong)],
      lines: lines,
      shelf: shelf,
      shops: shops,
      day: day,
    );
  });

  // „Stimmt nicht“, der Preis zählt danach nirgends mehr
  Future<Undo> rejectPrice(PriceBook book, Sight sight) async {
    if (lineOf(book, sight) case final line?) {
      await setWrong(line, true);
      return () => setWrong(line, false);
    }
    final id = book.shelf[sight.typed!].id;
    await _setShelf(id, ShelfPricesCompanion(deletedAt: Value(DateTime.now())));
    return () => _setShelf(id, const ShelfPricesCompanion(deletedAt: Value(null)));
  }

  Future<void> setWrong(ReceiptLine line, bool wrong) => (update(receiptLines)..where((l) => l.id.equals(line.id)))
      .write(ReceiptLinesCompanion(wrong: Value(wrong), updatedAt: Value(DateTime.now())));

  Future<void> _setShelf(String id, ShelfPricesCompanion price) =>
      (update(shelfPrices)..where((p) => p.id.equals(id))).write(price.copyWith(updatedAt: Value(DateTime.now())));

  Future<List<ShelfPrice>> _shelf(Map<String, Shop> own) =>
      (select(shelfPrices)..where((p) => p.deletedAt.isNull() & p.shopId.isIn(own.keys))).get();

  SeenPrice _seen(ShelfPrice p, Map<String, Shop> own) => SeenPrice(
    groceryId: p.groceryId,
    shopKey: shopKey(shop: own[p.shopId]!.name),
    day: p.day,
    cents: p.cents,
    typed: true,
  );

  // je Bon, in derselben Reihenfolge
  Future<List<List<ReceiptLine>>> _lines(List<Receipt> receipts) async {
    final lines = {for (final r in receipts) r.id: <ReceiptLine>[]};
    final rows = select(receiptLines)..where((l) => l.deletedAt.isNull() & l.receiptId.isIn(lines.keys));
    for (final l in await rows.get()) {
      lines[l.receiptId]!.add(l);
    }
    return [...lines.values];
  }

  List<Bill> _bills(List<Receipt> receipts, List<List<ReceiptLine>> lines, {bool rejected = false}) => [
    for (final (i, r) in receipts.indexed)
      Bill(
        shopKey: r.shopKey,
        day: r.day,
        totalCents: r.totalCents,
        lines: [
          for (final l in lines[i])
            BillLine(
              raw: l.raw,
              kind: l.kind,
              groceryId: l.groceryId,
              packs: l.packs,
              weightG: l.weightG,
              cents: l.cents,
              check: l.unclear || l.wrong && !rejected,
            ),
        ],
      ),
  ];

  // eine Portion, null, solange zu viele Preise fehlen
  Future<DishCost?> costOf(Dish dish) => transaction(() async {
    final own = {for (final s in await liveShops()) s.id: s};
    final parts = [
      for (final p in await dishParts(dish.id, hidden: true))
        CostPart(name: p.name, groceryId: p.groceryId, amount: p.amount, unit: p.unit, grams: p.grams),
    ];
    if (parts.isEmpty) return null;
    final day = await today();
    final receipts = await liveReceipts(from: daysBefore(day, _priceDays));
    final sizes = select(barcodes)
      ..where((b) => b.deletedAt.isNull() & b.packAmount.isNotNull() & b.packUnit.isNotNull());
    return dishCost(
      parts: parts,
      foods: [for (final g in await liveGroceries()) NamedFood(groceryId: g.id, name: g.name)],
      bills: _bills(receipts, await _lines(receipts)),
      typed: [for (final p in await _shelf(own)) _seen(p, own)],
      packs: [
        for (final b in await sizes.get()) PackSize(groceryId: b.groceryId, size: b.packAmount!, unit: b.packUnit!),
      ],
      servings: dish.servings,
      today: day,
    );
  });

  // am selben Tag im selben Laden gilt der zuletzt getippte
  Future<Undo> notePrice(String groceryId, String shopId, int cents) => transaction(() async {
    final day = await today();
    final was =
        await (select(shelfPrices)..where(
              (p) => p.groceryId.equals(groceryId) & p.shopId.equals(shopId) & p.day.equals(day) & p.deletedAt.isNull(),
            ))
            .get();
    if (was.firstOrNull case final old?) {
      await _setShelf(old.id, ShelfPricesCompanion(cents: Value(cents)));
      return () => _setShelf(old.id, ShelfPricesCompanion(cents: Value(old.cents)));
    }
    final id = newId();
    await into(shelfPrices).insert(
      ShelfPricesCompanion.insert(
        id: id,
        groceryId: groceryId,
        shopId: shopId,
        cents: cents,
        day: day,
        updatedAt: DateTime.now(),
      ),
    );
    return () => _setShelf(id, ShelfPricesCompanion(deletedAt: Value(DateTime.now())));
  });

  // für einen Preis von zuhause aus: Sache und Laden dürfen neu sein, ein Einkauf beginnt dabei nicht
  Future<Undo> notePriceIn(
    String food,
    String shop,
    int cents, {
    GroceryKind kind = GroceryKind.food,
  }) => transaction(() async {
    final now = DateTime.now();
    final made = [newId(), newId()];
    var foodId = (await liveGroceries()).where((g) => nameKey(name: g.name) == nameKey(name: food)).lastOrNull?.id;
    if (foodId == null) {
      await into(groceries)
          .insert(GroceriesCompanion.insert(id: foodId = made.first, name: food.trim(), kind: kind, updatedAt: now));
    }
    var shopId = (await liveShops()).where((s) => shopKey(shop: s.name) == shopKey(shop: shop)).firstOrNull?.id;
    if (shopId == null) {
      await into(shops)
          .insert(ShopsCompanion.insert(id: shopId = made.last, name: shop.trim(), leftAt: Value(now), updatedAt: now));
    }
    final undo = await notePrice(foodId, shopId, cents);
    return () => transaction(() async {
      await undo();
      await dropUnused(made);
      final gone = DateTime.now();
      final priced = selectOnly(shelfPrices)
        ..addColumns([shelfPrices.shopId])
        ..where(shelfPrices.deletedAt.isNull());
      // ein Einkauf dort hat usedAt gesetzt
      await (update(shops)..where((s) => s.id.isIn(made) & s.usedAt.isNull() & s.id.isNotInQuery(priced))).write(
        ShopsCompanion(deletedAt: Value(gone), updatedAt: Value(gone)),
      );
    });
  });
}
