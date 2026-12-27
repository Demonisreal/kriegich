import 'package:drift/drift.dart';

import '../data/db.dart';
import '../data/money.dart' show Undo;
import '../data/old_names.dart';
import '../data/purchases.dart';
import '../src/rust/api/food.dart';
import '../src/rust/api/pair.dart';
import '../sync/sealer.dart';
import 'ledger.dart';

typedef _Own = (ShopItem, Grocery);

// die Tabelle, aus der die gemeinsamen IDs entstehen; auf beiden Handys dieselbe
const _itemIds = 'item';

const _guessed = {ShopOrigin.low, ShopOrigin.empty};

// was ist der Stand wert: eine lesbare Zeile, sonst null
PairItem? itemIn(String? body) => body == null ? null : pairRead(body: body).item;

bool _sameThing(PairItem a, PairItem b) => nameKey(name: a.name) == nameKey(name: b.name) && a.unit == b.unit;

// own: der eigene Stand, zu dem nur die Antwort fehlte; body null: drüben gelöscht
typedef Came = ({String id, int version, String? body, bool own});

// die offenen Zeilen, einmal gelesen für alles, was in einer Transaktion ankommt
class _Board {
  _Board(this.linked, this.open);

  final Set<String> linked;
  final Map<String, _Own> open;

  int get together => open.keys.where(linked.contains).length;
}

// verbindet Datensätze mit Zeilen der Einkaufsliste; jede Methode läuft in einer Transaktion
class SharedList {
  SharedList(this.db, this.ledger, this._sealer);

  final AppDb db;
  final PairLedger ledger;
  final Sealer _sealer;
  // je Zeile der letzte gemeinsame Stand, für ein Rückgängig, nachdem das Löschen schon draußen ist
  final _last = <String, String>{};

  Future<Map<String, _Own>> _ownRows(Iterable<String> ids) async => {
    for (final r in await (db.select(db.shopping).join([
      innerJoin(db.groceries, db.groceries.id.equalsExp(db.shopping.groceryId)),
    ])..where(db.shopping.id.isIn(ids))).get())
      r.readTable(db.shopping).id: (r.readTable(db.shopping), r.readTable(db.groceries)),
  };

  Future<List<_Own>> _open() async => [
    for (final (row, g) in await db.shoppingList())
      if (row.doneAt == null) (row, g),
  ];

  Future<Set<String>> _linked() async => {for (final row in await ledger.rows()) ?row.localId};

  Future<_Board> _look() async => _Board(await _linked(), {for (final own in await _open()) own.$1.id: own});

  Future<void> _touch(_Board board, String id) async {
    final own = (await _ownRows([id]))[id];
    if (own == null || own.$1.deletedAt != null || own.$1.doneAt != null) {
      board.open.remove(id);
    } else {
      board.open[id] = own;
    }
  }

  Future<void> _write(String id, ShoppingCompanion change) =>
      (db.update(db.shopping)..where((s) => s.id.equals(id))).write(change.copyWith(updatedAt: Value(DateTime.now())));

  // Name und Art kommen aus dem Datensatz, die eigene Einordnung geht nie von selbst hinaus
  PairItemRow _gathered(PairItemRow row, _Own? own) {
    if (row.localId == null) return row;
    if (row.mine ?? row.base case final stand?) _last[row.localId!] = stand;
    if (own == null) return row.own(row.base).on(null);
    final (item, _) = own;
    if (item.deletedAt != null) return row.own(null);
    final known = itemIn(row.mine ?? row.base ?? _last[row.localId]);
    // nach einem Neustart fehlt der gemeinsame Name, der eigene geht nicht von selbst hinaus
    if (known == null) return row.on(null);
    final now = row.own(
      pairItemBody(
        item: PairItem(
          name: known.name,
          amount: item.amount,
          unit: item.unit,
          done: item.doneAt != null,
          household: known.household,
        ),
      ),
    );
    return item.doneAt == null && row.theirTick ? now.ticked(byThem: false) : now;
  }

  // zieht nach, was sich an gemeinsamen Zeilen getan hat; andere Zeilen liest es nicht
  Future<List<PairItemRow>> gather() async {
    final rows = await ledger.rows();
    final own = await _ownRows([for (final row in rows) ?row.localId]);
    return [for (final row in rows) await _keep(row, _gathered(row, own[row.localId]))];
  }

  Future<PairItemRow> _keep(PairItemRow was, PairItemRow now) async {
    if (was.mine != now.mine || was.localId != now.localId || was.theirTick != now.theirTick) await ledger.put(now);
    return now;
  }

  Future<void> take(Iterable<Came> page, {required bool sameHome}) async {
    final board = await _look();
    for (final came in page) {
      await _take(board, came, sameHome: sameHome);
    }
  }

  Future<void> _take(_Board board, Came came, {required bool sameHome}) async {
    final (:id, :version, :body, :own) = came;
    final kept = await ledger.row(id);
    // eine ältere Fassung kann nur ein alter Stand vom Server sein
    if (kept != null && version <= kept.version) return;
    final theirs = body == null ? null : pairRead(body: body);
    if (theirs != null && theirs.item == null) {
      // Aufgaben, Ziele und alles Neuere bleiben liegen, wie sie kamen
      return ledger.put((await ledger.fresh(id)).at(version: version, base: theirs.body, mine: theirs.body));
    }
    final row = kept == null
        ? await ledger.fresh(id)
        : _gathered(kept, kept.localId == null ? null : (await _ownRows([kept.localId!]))[kept.localId]);
    final known = [row.base, row.mine].every((stand) => stand == null || itemIn(stand) != null);
    if (own && kept != null) return ledger.put(row.at(version: version, base: theirs?.body, mine: row.mine));
    // dazwischen kann sie abgehakt und neu aufgeschrieben sein, dann lieber einmal zu viel auf der Liste
    final again =
        kept != null && version > kept.version + 1 && theirs?.item?.done == false && (itemIn(row.mine)?.done ?? true);
    final merged = known && !again ? pairMerge(base: row.base, mine: row.mine, theirs: theirs?.body) : theirs?.body;
    final shown = await _show(
      board,
      row.at(version: version, base: theirs?.body, mine: merged),
      sameHome: sameHome,
      link: kept == null || kept.localId == null && !kept.apart,
    );
    if (shown.localId case final line?) {
      board.linked.add(line);
      await _touch(board, line);
    }
    await ledger.put(shown);
  }

  // bringt die eigene Zeile auf den Stand von mine
  Future<PairItemRow> _show(_Board board, PairItemRow row, {required bool sameHome, required bool link}) async {
    final own = row.localId == null ? null : (await _ownRows([row.localId!]))[row.localId];
    final live = own != null && own.$1.deletedAt == null;
    final item = itemIn(row.mine);
    if (item == null) {
      if (live) {
        await db.deleteItem(own.$1.id);
        await db.dropUnused([own.$2.id]);
      }
      return row;
    }
    if (!live) return _arrive(board, row.localId == null ? row : row.on(null), item, link: link);
    final (line, g) = own;
    if (line.doneAt != null && !item.done) {
      final way = pairReopen(buys: await db.buysOf(line.id), theirBuy: row.theirBuy, today: await db.today());
      if (way == Reopen.newRow) return row.on(await _insert(g.id, item));
      await db.tickItem(line.id, done: false);
    }
    if (line.amount != item.amount || line.unit != item.unit) await _setAmount(line, g, item);
    if (line.doneAt == null && item.done) {
      return row.ticked(byThem: true, buy: await db.takeTheirTick(line, sameHome: sameHome));
    }
    return item.done ? row : row.ticked(byThem: false);
  }

  // „Klopapier“ ohne Menge ist drüben eine Packung und bleibt hier, wie es dasteht
  Future<void> _setAmount(ShopItem line, Grocery g, PairItem item) async {
    final same = pairItemBody(
      item: PairItem(name: item.name, amount: line.amount, unit: line.unit, done: item.done, household: item.household),
    );
    if (same == pairItemBody(item: item)) return;
    await _write(line.id, ShoppingCompanion(amount: Value(item.amount), unit: Value(item.unit)));
  }

  Future<String> _insert(String groceryId, PairItem item) async {
    final id = newId();
    await db
        .into(db.shopping)
        .insert(
          ShoppingCompanion.insert(
            id: id,
            groceryId: groceryId,
            amount: Value(item.amount),
            unit: Value(item.unit),
            origin: ShopOrigin.hand,
            updatedAt: DateTime.now(),
          ),
        );
    return id;
  }

  // keep: nur was man selbst aufschreibt, soll im Haushalt immer da sein
  Future<Grocery> _food(
    String name,
    FoodUnit? unit,
    GroceryKind kind, {
    required bool keep,
    required Set<String> listed,
  }) async {
    final known = foodNamed(await db.liveGroceries(), name, unit, open: listed);
    if (known != null) return known;
    return db
        .into(db.groceries)
        .insertReturning(
          GroceriesCompanion.insert(
            id: newId(),
            name: name,
            kind: kind,
            keep: Value(keep && kind == GroceryKind.household),
            updatedAt: DateTime.now(),
          ),
        );
  }

  PairItem _itemOf(ShopItem row, Grocery g) => PairItem(
    name: g.name,
    amount: row.amount,
    unit: row.unit,
    done: false,
    household: g.kind == GroceryKind.household,
  );

  // hier geht nie etwas hinaus: mine bleibt der Stand des anderen
  // link nur, solange hier noch keine Zeile dazu stand, sonst hinge wieder daran, was „Nur für mich“ ist
  Future<PairItemRow> _arrive(_Board board, PairItemRow row, PairItem item, {required bool link}) async {
    final arrival = pairArrive(
      theirs: item,
      open: [
        for (final (own, g) in board.open.values)
          if (link && !board.linked.contains(own.id)) OpenItem(id: own.id, item: _itemOf(own, g)),
      ],
      together: board.together,
    );
    switch (arrival.to) {
      case Arrived.link:
        final (line, g) = board.open[arrival.id]!;
        await _setAmount(line, g, item);
        // als Vermutung oder Zutat nähme die App sie von selbst wieder weg, und drüben wäre sie gelöscht
        await _write(line.id, const ShoppingCompanion(origin: Value(ShopOrigin.hand)));
        return row.on(line.id);
      case Arrived.new_:
        final kind = item.household ? GroceryKind.household : GroceryKind.food;
        final g = await _food(
          item.name,
          item.unit,
          kind,
          keep: false,
          listed: {for (final (_, g) in board.open.values) g.id},
        );
        return row.on(await _insert(g.id, item));
      case Arrived.later || Arrived.skip:
        return row;
    }
  }

  // was beim Holen keinen Platz fand; false: es fehlt immer noch etwas
  Future<bool> settle() async {
    final board = await _look();
    var room = true;
    for (final row in await ledger.rows()) {
      if (row.localId != null || row.due) continue;
      final item = itemIn(row.mine);
      if (item == null || item.done) continue;
      if (!room) return false;
      final placed = await _arrive(board, row, item, link: !row.apart);
      if (placed.localId == null) {
        room = false;
      } else {
        board.linked.add(placed.localId!);
        await _touch(board, placed.localId!);
        await ledger.put(placed);
      }
    }
    return room;
  }

  // nur auf Tipp; over: so viele hatten keinen Platz mehr
  Future<({int over, Undo undo})> share(Uint8List key, Iterable<String> ids) async {
    final board = await _look();
    var spare = pairMaxRows() - board.together;
    var over = 0;
    final linked = board.linked;
    final back = <Undo>[];
    for (final id in ids) {
      if (linked.contains(id)) continue;
      final own = (await _ownRows([id]))[id];
      if (own == null || own.$1.deletedAt != null || own.$1.doneAt != null) continue;
      final (line, g) = own;
      final item = _itemOf(line, g);
      final body = pairItemBody(item: item);
      if (body == null) continue;
      final shown = itemIn(body)!;
      final recordId = _sealer.keyId(key, _itemIds, pairIdParts(item: shown)!);
      final before = await ledger.row(recordId);
      final there = before?.localId == null ? null : (await _ownRows([before!.localId!]))[before.localId];
      final kept = before == null ? null : _gathered(before, there);
      final open = there != null && there.$1.deletedAt == null && there.$1.doneAt == null;
      final twin = [
        if (open) there,
        for (final other in board.open.values)
          if (linked.contains(other.$1.id) && other.$1.groceryId == line.groceryId) other,
      ].where((other) => _stands(other, shown)).firstOrNull;
      if (twin != null) {
        back.add(await _fold(twin.$1, line));
        continue;
      }
      if (spare <= 0) {
        over++;
        continue;
      }
      final foreign = kept != null && kept.mine != null && itemIn(kept.mine) == null;
      // der eigene Haken muss erst noch hinaus, sonst schlösse ein älterer von drüben den neuen Wunsch
      final ticked = kept != null && kept.version > 0 && kept.due && (itemIn(kept.mine)?.done ?? false);
      final row = open || foreign || ticked ? await ledger.fresh(newId()) : kept ?? await ledger.fresh(recordId);
      final waits = itemIn(row.mine);
      // drüben steht sie schon offen und fand hier keinen Platz, dann gilt die größere Menge
      final mine = waits == null || waits.done ? body : pairMerge(mine: body, theirs: row.mine)!;
      await _setAmount(line, g, itemIn(mine)!);
      await _write(id, const ShoppingCompanion(origin: Value(ShopOrigin.hand)));
      await ledger.put(row.own(mine).on(id));
      back.add(() async {
        await unshare(id);
        await _write(
          id,
          ShoppingCompanion(amount: Value(line.amount), unit: Value(line.unit), origin: Value(line.origin)),
        );
      });
      spare--;
    }
    return (
      over: over,
      undo: () => db.transaction(() async {
        for (final undo in back.reversed) {
          await undo();
        }
      }),
    );
  }

  // im Haushalt ist „ohne Menge“ drüben eine Packung
  bool _stands(_Own own, PairItem shown) {
    final item = itemIn(pairItemBody(item: _itemOf(own.$1, own.$2)));
    return item != null && _sameThing(item, shown);
  }

  // steht dieselbe Sache schon gemeinsam da, wird sie dort mehr
  Future<Undo> _fold(ShopItem into, ShopItem line) async {
    final more = line.amount;
    // im Haushalt zählt „ohne Menge“ als eine Packung
    final sum = more == null ? into.amount : (into.amount ?? 1) + more;
    if (more != null) await _write(into.id, ShoppingCompanion(amount: Value(sum), unit: Value(line.unit)));
    await db.deleteItem(line.id);
    return () async {
      await db.deleteItem(line.id, deleted: false);
      final now = (await _ownRows([into.id]))[into.id]?.$1;
      if (more == null || now?.amount == null) return;
      if (now!.amount == sum) {
        return _write(into.id, ShoppingCompanion(amount: Value(into.amount), unit: Value(into.unit)));
      }
      // drüben wurde die Menge geändert, dann geht nur das eigene wieder ab
      if (now.unit == line.unit && now.amount! > more) {
        await _write(into.id, ShoppingCompanion(amount: Value(now.amount! - more)));
      }
    };
  }

  // die Zeile bleibt hier, drüben verschwindet sie
  Future<Undo> unshare(String id) async {
    final row = await ledger.linkedTo(id);
    if (row == null) return () async {};
    await ledger.put(row.own(null).on(null));
    return () async {
      final kept = await ledger.row(row.id);
      final line = (await _ownRows([id]))[id];
      if (kept == null || line == null || await ledger.linkedTo(id) != null) return;
      final other = kept.localId == null ? null : (await _ownRows([kept.localId!]))[kept.localId];
      final now = _gathered(kept, other);
      // mit dem gemeinsamen Namen, der eigene kann anders lauten
      var mine = row.mine ?? row.base;
      if (now.mine case final theirs?) {
        mine = pairMerge(mine: mine, theirs: theirs);
        await _setAmount(line.$1, line.$2, itemIn(mine)!);
      }
      // was von drüben inzwischen daneben stand, ist jetzt wieder diese Zeile
      if (other != null && other.$1.deletedAt == null && other.$1.doneAt == null) {
        await db.deleteItem(other.$1.id);
        await db.dropUnused([other.$2.id]);
      }
      await ledger.put(now.own(mine).on(id));
    };
  }

  // aufgeschrieben mit „Gemeinsam“; null: steht schon da
  Future<({Undo undo, bool over})?> add(
    Uint8List key,
    String name, {
    double? amount,
    FoodUnit? unit,
    required GroceryKind kind,
  }) async {
    final lines = await _open();
    final g = await _food(name, unit, kind, keep: true, listed: {for (final (_, food) in lines) food.id});
    final linked = await _linked();
    final open = [
      for (final (row, food) in lines)
        if (food.id == g.id) row,
    ];
    final there = open.where((row) => linked.contains(row.id)).toList();
    if (amount == null && there.isNotEmpty) return null;
    // die Vermutung wird zur richtigen Zeile, statt daneben stehen zu bleiben
    final guess = open.where((row) => !linked.contains(row.id) && _guessed.contains(row.origin)).firstOrNull;
    final id =
        guess?.id ??
        await _insert(g.id, PairItem(name: name, amount: amount, unit: unit, done: false, household: false));
    if (guess != null) await _write(id, ShoppingCompanion(amount: Value(amount), unit: Value(unit)));
    final shared = await share(key, [id]);
    return (
      over: shared.over > 0,
      undo: () => db.transaction(() async {
        await shared.undo();
        if (guess == null) {
          await db.deleteItem(id);
          return db.dropUnused([g.id]);
        }
        await _write(
          id,
          ShoppingCompanion(
            amount: Value(guess.amount),
            unit: Value(guess.unit),
            origin: Value(guess.origin),
            deletedAt: const Value(null),
          ),
        );
      }),
    );
  }
}
