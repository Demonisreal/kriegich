import 'dart:convert';

import 'package:drift/drift.dart';

import '../src/rust/api/receipt.dart' show shopKey;
import '../src/rust/api/shop.dart';
import 'db.dart';
import 'money.dart' show Undo;

// so lange geht es nach dem letzten Haken ohne Nachfrage im selben Laden weiter
const _visit = Duration(hours: 3);

const _keepTicks = Duration(days: 90);

String _visitOf(Shop shop) => shop.usedAt!.toUtc().toIso8601String();

String _kept(String shopId, (Aisle, Aisle) swap) => 'gaenge:$shopId:${swap.$1.name},${swap.$2.name}';

extension ShopsDb on AppDb {
  // der zuletzt benutzte zuerst
  Future<List<Shop>> liveShops() =>
      (select(shops)
            ..where((s) => s.deletedAt.isNull())
            ..orderBy([(s) => OrderingTerm.desc(s.usedAt), (s) => OrderingTerm.asc(s.id)]))
          .get();

  Future<Shop> _shop(String id) => (select(shops)..where((s) => s.id.equals(id))).getSingle();

  Future<void> _setShop(String id, ShopsCompanion change) =>
      (update(shops)..where((s) => s.id.equals(id))).write(change.copyWith(updatedAt: Value(DateTime.now())));

  Future<Shop> enterShop(String name, DateTime now) => transaction(() async {
    final key = shopKey(shop: name);
    final known = (await liveShops()).where((s) => shopKey(shop: s.name) == key).firstOrNull;
    final id = known?.id ?? newId();
    if (known == null) {
      await into(shops)
          .insert(ShopsCompanion.insert(id: id, name: name.trim(), usedAt: Value(now), updatedAt: DateTime.now()));
    } else {
      await _setShop(id, ShopsCompanion(usedAt: Value(now), leftAt: const Value(null)));
    }
    return _shop(id);
  });

  // null heißt: nach dem Laden fragen
  Future<Shop?> shopStillOpen(DateTime now) => transaction(() async {
    final shop = (await liveShops()).firstOrNull;
    if (shop == null || shop.leftAt != null) return null;
    // hakt die andere Person etwas ab, steht Mika deshalb nicht im Laden
    final theirs = {for (final r in await (select(pairItems)..where((r) => r.theirTick)).get()) ?r.localId};
    final own = (await shoppingList()).where((line) => !theirs.contains(line.$1.id));
    final last = [for (final (row, _) in own) ?row.doneAt]
        .fold<DateTime?>(null, (last, at) => last == null || at.isAfter(last) ? at : last);
    return last != null && last.isAfter(shop.usedAt!) && now.difference(last) < _visit ? shop : null;
  });

  Future<void> leaveShop(String id, DateTime now) => _setShop(id, ShopsCompanion(leftAt: Value(now)));

  Future<Undo> sortAisles(String id, List<Aisle> order) => transaction(() async {
    final shop = await _shop(id);
    // frühere Einkäufe zählen danach nicht mehr, sonst käme zur eigenen Reihenfolge gleich wieder die Frage
    final past = await (select(
      shopTicks,
    )..where((t) => t.shopId.equals(id) & t.deletedAt.isNull() & t.visit.equals(_visitOf(shop)).not())).get();
    final ids = [for (final t in past) t.id];
    Future<void> set(String aisles, {required bool forget}) => transaction(() async {
      final now = DateTime.now();
      await _setShop(id, ShopsCompanion(aisles: Value(aisles)));
      await (update(shopTicks)..where((t) => t.id.isIn(ids))).write(
        ShopTicksCompanion(deletedAt: Value(forget ? now : null), updatedAt: Value(now)),
      );
    });
    await set(jsonEncode([for (final a in order) a.name]), forget: true);
    return () => set(shop.aisles, forget: false);
  });

  // der Haken trägt die ID der Zeile, so nimmt ein zweiter Tipp genau ihn zurück
  Future<void> tickInShop(Shop shop, String rowId, Aisle aisle, {bool done = true}) => transaction(() async {
    await tickItem(rowId, done: done);
    final now = DateTime.now();
    if (!done) {
      await (update(
        shopTicks,
      )..where((t) => t.id.equals(rowId))).write(ShopTicksCompanion(deletedAt: Value(now), updatedAt: Value(now)));
      return;
    }
    await into(shopTicks).insertOnConflictUpdate(
      ShopTicksCompanion.insert(
        id: rowId,
        shopId: shop.id,
        visit: _visitOf(shop),
        aisle: aisle,
        at: now,
        updatedAt: now,
        deletedAt: const Value(null),
      ),
    );
  });

  // je früherem Einkauf die Gänge in der Folge der Haken, der älteste zuerst
  Future<List<List<Aisle>>> pastWalks(Shop shop) async {
    final ticks = select(shopTicks)
      ..where((t) => t.shopId.equals(shop.id) & t.deletedAt.isNull() & t.visit.equals(_visitOf(shop)).not())
      ..orderBy([(t) => OrderingTerm.asc(t.visit), (t) => OrderingTerm.asc(t.at)]);
    final walks = <String, List<Aisle>>{};
    for (final t in await ticks.get()) {
      (walks[t.visit] ??= []).add(t.aisle);
    }
    return [...walks.values];
  }

  // „Nein danke“ zu genau dieser Reihenfolge
  Future<void> keepOrder(String shopId, (Aisle, Aisle) swap) =>
      into(hintsDismissed)
          .insertOnConflictUpdate(HintsDismissedCompanion.insert(day: '9999-12-31', what: _kept(shopId, swap)));

  Future<bool> orderKept(String shopId, (Aisle, Aisle) swap) async =>
      (await (select(hintsDismissed)..where((h) => h.what.equals(_kept(shopId, swap)))).get()).isNotEmpty;

  // ohne updatedAt, sonst zählte das Aufräumen beim Einspielen als letzter Eintrag
  Future<void> clearOldTicks(DateTime now) =>
      (update(shopTicks)..where((t) => t.deletedAt.isNull() & t.at.isSmallerThanValue(now.subtract(_keepTicks)))).write(
        ShopTicksCompanion(deletedAt: Value(now)),
      );

  Future<Undo> setAisle(String groceryId, Aisle? aisle) => transaction(() async {
    final was = (await (select(groceries)..where((g) => g.id.equals(groceryId))).getSingle()).aisle;
    Future<void> set(Aisle? to) => (update(groceries)..where((g) => g.id.equals(groceryId))).write(
      GroceriesCompanion(aisle: Value(to), updatedAt: Value(DateTime.now())),
    );
    await set(aisle);
    return () => set(was);
  });
}
