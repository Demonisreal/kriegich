import 'package:drift/drift.dart';

import '../features/today/today.dart' show daysBefore;
import '../src/rust/api/food.dart' show DishPart, FoodUnit;
import '../src/rust/api/pair.dart';
import '../src/rust/api/purchases.dart';
import 'db.dart';
import 'money.dart' show Undo;
import 'receipts.dart';

// bought ist nach Tagen sortiert, der letzte Kauf zuerst
typedef HomeThing = ({Grocery grocery, List<Purchase> bought, HomeSupply supply, bool listed});

typedef HomePage = ({String day, List<HomeThing> things, int receipts, int drafts});

extension PurchasesDb on AppDb {
  // was „Zuhause“ zeigt
  Stream<void> get homeChanges => tableUpdates(
    TableUpdateQuery.onAllTables([groceries, shopping, purchases, groceryMarks, receipts, receiptDrafts]),
  );

  Future<void> buyTicked(String shoppingId) async {
    if ((await _boughtBy(shoppingId)).isNotEmpty) return;
    final row = await (select(shopping)..where((s) => s.id.equals(shoppingId))).getSingle();
    final day = await today();
    // der Bon war schneller als der Haken
    final billed =
        await (select(purchases)
              ..where(
                (p) =>
                    p.deletedAt.isNull() &
                    p.groceryId.equals(row.groceryId) &
                    p.lineId.isNotNull() &
                    p.shoppingId.isNull() &
                    p.day.isBetweenValues(daysBefore(day, 1), daysBefore(day, -1)),
              )
              ..limit(1))
            .getSingleOrNull();
    if (billed != null) return _setPurchase(billed.id, PurchasesCompanion(shoppingId: Value(shoppingId)));
    await into(purchases).insert(
      PurchasesCompanion.insert(
        id: newId(),
        groceryId: row.groceryId,
        day: day,
        packs: Value(packsOf(amount: row.amount, unit: row.unit)),
        shoppingId: Value(shoppingId),
        updatedAt: DateTime.now(),
      ),
    );
  }

  Future<void> unbuyTicked(String shoppingId) async {
    for (final p in await _boughtBy(shoppingId)) {
      // auf dem Bon steht er trotzdem
      await _setPurchase(
        p.id,
        p.lineId == null
            ? PurchasesCompanion(deletedAt: Value(DateTime.now()))
            : const PurchasesCompanion(shoppingId: Value(null)),
      );
    }
  }

  // ein Haken vom anderen Handy; gibt den Kauf zurück, wenn einer daraus wird
  Future<String?> takeTheirTick(ShopItem row, {required bool sameHome}) => transaction(() async {
    final now = DateTime.now();
    await (update(
      shopping,
    )..where((s) => s.id.equals(row.id))).write(ShoppingCompanion(doneAt: Value(now), updatedAt: Value(now)));
    final soon = (await homeThing(row.groceryId))?.supply.put ?? false;
    switch (pairTheirTick(sameHome: sameHome, backSoon: soon)) {
      case TheirTick.buy:
        await buyTicked(row.id);
        return (await _boughtBy(row.id)).firstOrNull?.id;
      case TheirTick.enough:
        await _mark(row.groceryId, MarkKind.enough);
      case TheirTick.nothing:
    }
    return null;
  });

  Future<List<PairBuy>> buysOf(String shoppingId) async => [
    for (final p in await _boughtBy(shoppingId)) PairBuy(id: p.id, day: p.day),
  ];

  Future<List<Purchase>> _boughtBy(String shoppingId) =>
      (select(purchases)..where((p) => p.deletedAt.isNull() & p.shoppingId.equals(shoppingId))).get();

  Future<Purchase> _purchase(String id) => (select(purchases)..where((p) => p.id.equals(id))).getSingle();

  Future<void> _setPurchase(String id, PurchasesCompanion change) =>
      (update(purchases)..where((p) => p.id.equals(id))).write(change.copyWith(updatedAt: Value(DateTime.now())));

  // alles, was schon einmal gekauft wurde
  Future<List<HomeThing>> _things(String day, {String? only, Set<String> lasting = const {}}) async {
    final bought = <String, List<Purchase>>{};
    final buys = select(purchases)
      ..where((p) => p.deletedAt.isNull() & (only == null ? const Constant(true) : p.groceryId.equals(only)))
      ..orderBy([(p) => OrderingTerm.desc(p.day), (p) => OrderingTerm.desc(p.id)]);
    for (final p in await buys.get()) {
      (bought[p.groceryId] ??= []).add(p);
    }
    final marks = <String, List<MarkFact>>{};
    for (final m in await (select(groceryMarks)..where((m) => m.deletedAt.isNull())).get()) {
      (marks[m.groceryId] ??= []).add(MarkFact(day: m.day, kind: m.kind));
    }
    final open = await (select(shopping)..where((s) => s.deletedAt.isNull() & s.doneAt.isNull())).get();
    final listed = {for (final s in open) s.groceryId};
    return [
      for (final g in await liveGroceries())
        if (g.id == only || (only == null && bought.containsKey(g.id)))
          (
            grocery: g,
            bought: bought[g.id] ?? const [],
            supply: supply(
              input: SupplyInput(
                household: g.kind == GroceryKind.household || lasting.contains(g.id),
                purchases: [for (final p in bought[g.id] ?? const <Purchase>[]) BuyFact(day: p.day, packs: p.packs)],
                marks: marks[g.id] ?? const [],
                keep: g.keep,
                listed: listed.contains(g.id),
              ),
              today: day,
            ),
            listed: listed.contains(g.id),
          ),
    ];
  }

  Future<HomePage> homePage() => transaction(() async {
    final day = await today();
    final drafts = await openDrafts();
    return (
      day: day,
      things: [
        for (final t in await _things(day))
          if (t.supply.home) t,
      ],
      receipts: await receiptCount(),
      drafts: drafts.length,
    );
  });

  // die Zutaten aller Gerichte auf einmal, zum Vergleich mit „Zuhause“
  Future<List<DishPart>> allParts() => (select(ingredients)..where((i) => i.deletedAt.isNull()))
      .map((i) => DishPart(dishId: i.dishId, name: i.name, unit: i.unit, groceryId: i.groceryId))
      .get();

  // letzter Kauf je Sache im Vorrat, null ohne einen einzigen; dort liegt auch Essen länger als 30 Tage
  Future<Map<String, String?>> stillThere(Set<String> groceryIds) async {
    if (groceryIds.isEmpty) return const {};
    final bought = {
      for (final t in await _things(await today(), lasting: groceryIds))
        if (groceryIds.contains(t.grocery.id)) t.grocery.id: t,
    };
    final emptied =
        await (select(groceryMarks)
              ..where((m) => m.deletedAt.isNull() & m.kind.equalsValue(MarkKind.empty) & m.groceryId.isIn(groceryIds)))
            .map((m) => m.groceryId)
            .get();
    return {
      for (final id in groceryIds)
        if (bought[id]?.supply.home ?? !emptied.contains(id)) id: bought[id]?.bought.first.day,
    };
  }

  // am häufigsten gekauft zuerst, bei Gleichstand das zuletzt Gekaufte
  Future<List<String>> mostBought() async {
    final times = purchases.id.count();
    final rows =
        await (select(groceries).join([innerJoin(purchases, purchases.groceryId.equalsExp(groceries.id))])
              ..where(groceries.deletedAt.isNull() & purchases.deletedAt.isNull())
              ..addColumns([times, purchases.day.max()])
              ..groupBy([groceries.id])
              ..orderBy([OrderingTerm.desc(times), OrderingTerm.desc(purchases.day.max())]))
            .get();
    return [for (final r in rows) r.readTable(groceries).name];
  }

  // mit eigener Menge gehört die Zeile nicht mehr zu „Leer“ oder der Vermutung
  Future<Undo> setAmount(ShopItem row, double amount, FoodUnit? unit) async {
    Future<void> write(double? amount, FoodUnit? unit, ShopOrigin origin) =>
        (update(shopping)..where((s) => s.id.equals(row.id))).write(
          ShoppingCompanion(
            amount: Value(amount),
            unit: Value(unit),
            origin: Value(origin),
            updatedAt: Value(DateTime.now()),
          ),
        );
    await write(amount, unit, row.origin == ShopOrigin.dish ? ShopOrigin.dish : ShopOrigin.hand);
    return () => write(row.amount, row.unit, row.origin);
  }

  Future<HomeThing?> homeThing(String groceryId) =>
      transaction(() async => (await _things(await today(), only: groceryId)).firstOrNull);

  // was bald ausgeht, kommt von selbst auf die Einkaufsliste
  Future<void> listLow() => transaction(() async {
    final p = await prefs();
    if (!p.foodOn || !p.lowOn) return;
    for (final t in await _things(await today())) {
      if (t.supply.put) await _putRow(t.grocery.id, ShopOrigin.low);
    }
  });

  Future<String> _putRow(String groceryId, ShopOrigin origin) async {
    final id = newId();
    await into(shopping)
        .insert(ShoppingCompanion.insert(id: id, groceryId: groceryId, origin: origin, updatedAt: DateTime.now()));
    return id;
  }

  // „Leer“: weg von „Zuhause“ und gleich auf die Liste
  Future<Undo> usedUp(String groceryId) => transaction(() async {
    final unmark = await _mark(groceryId, MarkKind.empty);
    final open = await (select(
      shopping,
    )..where((s) => s.groceryId.equals(groceryId) & s.deletedAt.isNull() & s.doneAt.isNull())).get();
    final fresh = open.isEmpty ? await _putRow(groceryId, ShopOrigin.empty) : null;
    // „geht wohl bald leer“ stimmt jetzt nicht mehr
    final guessed = [
      for (final s in open)
        if (s.origin == ShopOrigin.low) s.id,
    ];
    await _setOrigin(guessed, ShopOrigin.empty);
    return () => transaction(() async {
      if (fresh != null) await deleteItem(fresh);
      await _setOrigin(guessed, ShopOrigin.low);
      await unmark();
    });
  });

  Future<void> _setOrigin(List<String> ids, ShopOrigin origin) => (update(
    shopping,
  )..where((s) => s.id.isIn(ids))).write(ShoppingCompanion(origin: Value(origin), updatedAt: Value(DateTime.now())));

  // ohne die Marke „noch genug da“ stünde die Sache beim nächsten Öffnen gleich wieder auf der Liste
  Future<Undo> takeOff(ShopItem row) => transaction(() async {
    await deleteItem(row.id);
    final refused =
        row.doneAt == null && (row.origin == ShopOrigin.low || ((await homeThing(row.groceryId))?.supply.put ?? false));
    final unmark = refused ? await _mark(row.groceryId, MarkKind.enough) : null;
    return () => transaction(() async {
      await deleteItem(row.id, deleted: false);
      await unmark?.call();
    });
  });

  // mit dem Bon ist es gekauft, die Vermutung gilt nicht mehr
  Future<Undo> dropLow(Set<String> groceryIds) async {
    final open = select(shopping)
      ..where((s) => s.groceryId.isIn(groceryIds) & s.deletedAt.isNull() & s.doneAt.isNull());
    final guessed = [
      for (final s in await open.get())
        if (s.origin == ShopOrigin.low) s,
    ];
    for (final s in guessed) {
      await deleteItem(s.id);
    }
    return () async {
      final listed = {for (final s in await open.get()) s.groceryId};
      for (final s in guessed) {
        if (!listed.contains(s.groceryId)) await deleteItem(s.id, deleted: false);
      }
    };
  }

  Future<Undo> _mark(String groceryId, MarkKind kind) async {
    final day = await today();
    final row = select(groceryMarks)..where((m) => m.groceryId.equals(groceryId) & m.day.equals(day));
    final was = await row.getSingleOrNull();
    final mark = GroceryMarksCompanion(
      kind: Value(kind),
      updatedAt: Value(DateTime.now()),
      deletedAt: const Value(null),
    );
    final id = was?.id ?? newId();
    if (was == null) {
      await into(groceryMarks).insert(mark.copyWith(id: Value(id), groceryId: Value(groceryId), day: Value(day)));
    } else {
      await _setMark(id, mark);
    }
    return () => _setMark(id, was?.toCompanion(false) ?? GroceryMarksCompanion(deletedAt: Value(DateTime.now())));
  }

  Future<void> _setMark(String id, GroceryMarksCompanion mark) =>
      (update(groceryMarks)..where((m) => m.id.equals(id))).write(mark.copyWith(updatedAt: Value(DateTime.now())));

  Future<void> setKeep(String groceryId, bool keep) => (update(groceries)..where((g) => g.id.equals(groceryId))).write(
    GroceriesCompanion(keep: Value(keep), updatedAt: Value(DateTime.now())),
  );

  Future<void> deletePurchase(String id, {bool deleted = true}) =>
      _setPurchase(id, PurchasesCompanion(deletedAt: Value(deleted ? DateTime.now() : null)));

  // gibt die Käufe einer Bonzeile frei: Abgehaktes bleibt gekauft, was erst der Bon angelegt hat, geht mit ihm
  Future<Undo> releaseLines(List<String> lineIds) async {
    final had = await (select(purchases)..where((p) => p.deletedAt.isNull() & p.lineId.isIn(lineIds))).get();
    for (final p in had) {
      await _setPurchase(
        p.id,
        p.shoppingId == null
            ? PurchasesCompanion(deletedAt: Value(DateTime.now()))
            : const PurchasesCompanion(lineId: Value(null)),
      );
    }
    return () async {
      for (final p in had) {
        final now = await _purchase(p.id);
        await _setPurchase(
          p.id,
          PurchasesCompanion(
            lineId: Value(p.lineId),
            // der Haken ist inzwischen zurückgenommen
            shoppingId: Value(now.deletedAt == null ? now.shoppingId : null),
            deletedAt: const Value(null),
          ),
        );
      }
    };
  }

  // ein Kauf wird mit der Zeile verbunden oder neu angelegt
  Future<Undo> buyLine(ReceiptLine line, {required String? purchaseId, required String day}) async {
    if (purchaseId == null) {
      final id = newId();
      await into(purchases).insert(
        PurchasesCompanion.insert(
          id: id,
          groceryId: line.groceryId!,
          day: day,
          packs: Value(line.packs),
          lineId: Value(line.id),
          updatedAt: DateTime.now(),
        ),
      );
      return () => releaseLines([line.id]);
    }
    final was = await _purchase(purchaseId);
    await _setPurchase(purchaseId, PurchasesCompanion(lineId: Value(line.id), packs: Value(line.packs)));
    return () async {
      await _setPurchase(purchaseId, PurchasesCompanion(packs: Value(was.packs)));
      await releaseLines([line.id]);
    };
  }
}
