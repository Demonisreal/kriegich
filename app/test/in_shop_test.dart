import 'package:drift/drift.dart' show OrderingTerm, Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/prices.dart';
import 'package:schritt/data/receipts.dart';
import 'package:schritt/data/shops.dart';
import 'package:schritt/features/food/food.dart';
import 'package:schritt/features/food/in_shop.dart';
import 'package:schritt/features/money/amounts.dart' show euros;
import 'package:schritt/features/purchases/purchases.dart' show shops;
import 'package:schritt/src/rust/api/food.dart';
import 'package:schritt/src/rust/api/shop.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'receipt_samples.dart' as bon;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  // mittags am heutigen App-Tag, die Datenbank rundet auf Sekunden
  late DateTime at;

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
    at = DateTime.parse('${await db.today()} 12:00');
  });
  tearDown(() => db.close());

  Future<(ShopItem, Grocery)> put(String name, {GroceryKind kind = GroceryKind.food}) async {
    await db.putOnList([(name: name, amount: null, unit: null, kind: kind, line: null)]);
    return (await db.shoppingList()).firstWhere((r) => r.$2.name == name);
  }

  Future<void> tickedAt(String id, DateTime when) =>
      (db.update(db.shopping)..where((s) => s.id.equals(id))).write(ShoppingCompanion(doneAt: Value(when)));

  group('Läden', () {
    test('derselbe Laden, egal wie getippt; der letzte steht vorn', () async {
      final rewe = await db.enterShop('Rewe', at);
      final lidl = await db.enterShop('Lidl', at.add(const Duration(hours: 1)));
      expect([for (final s in await db.liveShops()) s.name], ['Lidl', 'Rewe']);
      final again = await db.enterShop(' REWE ', at.add(const Duration(hours: 2)));
      expect((again.id, again.name), (rewe.id, 'Rewe'));
      expect([for (final s in await db.liveShops()) s.id], [rewe.id, lidl.id]);
    });

    test('Vorschläge: eigene zuerst, danach die üblichen, keiner doppelt', () async {
      expect(shopChoices(const []), shops);
      await db.enterShop('Bäcker am Markt', at);
      await db.enterShop('REWE', at.add(const Duration(minutes: 1)));
      expect(shopChoices(await db.liveShops()), [
        'REWE', 'Bäcker am Markt', 'Edeka', 'Aldi', 'Lidl', 'dm', 'Rossmann', //
      ]);
    });

    test('Läden von Bons kommen dazu, höchstens drei, kein üblicher doppelt', () async {
      await db.enterShop('Bäcker am Markt', at);
      final billed = ['REWE', 'KAUFLAND', 'BÄCKER AM MARKT', 'Hofladen', 'KAUFLAND', 'Metro', 'Globus'];
      expect(shopChoices(await db.liveShops(), billed: billed), [
        'Bäcker am Markt', 'KAUFLAND', 'Hofladen', ...shops, //
      ]);
    });

    test('dm und Rossmann beginnen mit der Drogerie', () {
      for (final name in ['dm', 'dm-drogerie markt', 'ROSSMANN']) {
        expect(isDrugstore(name), isTrue, reason: name);
      }
      for (final name in ['Rewe', 'Edeka', 'Admiral', 'Aldi Süd']) {
        expect(isDrugstore(name), isFalse, reason: name);
      }
    });

    test('nach dem Wegwischen geht es drei Stunden lang im selben Laden weiter', () async {
      final (milk, _) = await put('Milch');
      final rewe = await db.enterShop('Rewe', at);
      expect(await db.shopStillOpen(at.add(const Duration(minutes: 5))), isNull);
      await tickedAt(milk.id, at.add(const Duration(minutes: 10)));
      expect((await db.shopStillOpen(at.add(const Duration(hours: 3, minutes: 9))))?.id, rewe.id);
      expect(await db.shopStillOpen(at.add(const Duration(hours: 3, minutes: 10))), isNull);
    });

    test('nach „Fertig“ fragt es wieder, Haken von davor zählen nicht', () async {
      final (milk, _) = await put('Milch');
      await tickedAt(milk.id, at.subtract(const Duration(minutes: 1)));
      final rewe = await db.enterShop('Rewe', at);
      expect(await db.shopStillOpen(at.add(const Duration(minutes: 5))), isNull);
      await tickedAt(milk.id, at.add(const Duration(minutes: 1)));
      await db.leaveShop(rewe.id, at.add(const Duration(minutes: 20)));
      expect(await db.shopStillOpen(at.add(const Duration(minutes: 21))), isNull);
      expect((await db.liveShops()).first.id, rewe.id);
    });

    test('nach „Fertig“ fragt es auch dann, wenn später auf der Liste etwas abgehakt wird', () async {
      final (milk, _) = await put('Milch');
      final rewe = await db.enterShop('Rewe', at);
      await db.leaveShop(rewe.id, at.add(const Duration(minutes: 20)));
      await tickedAt(milk.id, at.add(const Duration(minutes: 60)));
      expect(await db.shopStillOpen(at.add(const Duration(minutes: 61))), isNull);
      // noch einmal hinein zählt wieder
      await db.enterShop('Rewe', at.add(const Duration(minutes: 70)));
      await tickedAt(milk.id, at.add(const Duration(minutes: 75)));
      expect((await db.shopStillOpen(at.add(const Duration(minutes: 76))))?.id, rewe.id);
    });
  });

  group('Gänge', () {
    test('eigene Reihenfolge je Laden, Rückgängig', () async {
      final rewe = await db.enterShop('Rewe', at);
      final lidl = await db.enterShop('Lidl', at);
      expect(aislesOf(rewe).first, Aisle.produce);
      final undo = await db.sortAisles(rewe.id, [Aisle.bread, ...aislesOf(rewe).where((a) => a != Aisle.bread)]);
      Future<Shop> read(String id) async => (await db.liveShops()).firstWhere((s) => s.id == id);
      expect(aislesOf(await read(rewe.id)).take(3), [Aisle.bread, Aisle.produce, Aisle.chilled]);
      expect(aislesOf(await read(lidl.id)).first, Aisle.produce);
      await undo();
      expect(aislesOf(await read(rewe.id)).first, Aisle.produce);
    });

    test('ein unbekannter Gang aus einer neueren Fassung stört nicht', () async {
      final rewe = await db.enterShop('Rewe', at);
      await db.customStatement("UPDATE shops SET aisles = '[\"theke\",\"frozen\"]'");
      final order = aislesOf((await db.liveShops()).single);
      expect((rewe.id, order.first, order.length), (rewe.id, Aisle.frozen, 12));
    });

    test('„Anderer Gang“ gilt für die Sache, Rückgängig holt die Vorgabe zurück', () async {
      final ideas = await loadFoodIdeas();
      final (_, milk) = await put('Milch');
      expect(ideas.aisleOf(milk), Aisle.chilled);
      final undo = await db.setAisle(milk.id, Aisle.drinks);
      Future<Grocery> read() async => (await db.liveGroceries()).firstWhere((g) => g.id == milk.id);
      expect(ideas.aisleOf(await read()), Aisle.drinks);
      await undo();
      expect((await read()).aisle, isNull);
    });

    test('jeder Name aus de.json hat genau einen Gang', () async {
      final ideas = await loadFoodIdeas();
      final listed = [
        for (final names in ideas.aisles.values)
          for (final n in names) nameKey(name: n),
      ];
      expect(listed.toSet(), hasLength(listed.length));
      final named = {
        ...ideas.food,
        ...ideas.household,
        for (final d in ideas.dishes)
          for (final line in d.ingredients) ingredientLine(line: line).name,
      };
      expect([
        for (final n in named)
          if (!listed.contains(nameKey(name: n))) n,
      ], isEmpty);
    });

    test('Unbekanntes: Haushalt zum Haushalt, der Rest zu Sonstiges', () async {
      final ideas = await loadFoodIdeas();
      final (_, sponge) = await put('Schwämme', kind: GroceryKind.household);
      final (_, dates) = await put('Datteln');
      expect((ideas.aisleOf(sponge), ideas.aisleOf(dates)), (Aisle.household, Aisle.other));
    });
  });

  group('Gelernte Reihenfolge', () {
    const walk = [Aisle.bread, Aisle.chilled, Aisle.produce];
    DateTime ago(int days) => at.subtract(Duration(days: days));
    Future<Shop> read(String id) async => (await db.liveShops()).firstWhere((s) => s.id == id);
    Future<List<ShopTick>> ticks() =>
        (db.select(db.shopTicks)
              ..where((t) => t.deletedAt.isNull())
              ..orderBy([(t) => OrderingTerm.asc(t.at)]))
            .get();

    Future<Shop> rewe({int walks = 2}) async {
      final shop = await db.enterShop('Rewe', at);
      for (var i = walks; i > 0; i--) {
        await walkedBefore(db, shop, ago(i * 7), walk);
      }
      return shop;
    }

    test('jeder Haken steht mit seinem Gang da, zurückgenommen ist genau dieser weg', () async {
      final (milk, _) = await put('Milch');
      final (butter, _) = await put('Butter');
      final (bread, _) = await put('Brot');
      final shop = await db.enterShop('Rewe', at);
      await db.tickInShop(shop, milk.id, Aisle.chilled);
      await db.tickInShop(shop, bread.id, Aisle.bread);
      await db.tickInShop(shop, butter.id, Aisle.chilled);
      expect([for (final t in await ticks()) t.aisle], [Aisle.chilled, Aisle.bread, Aisle.chilled]);
      expect({for (final t in await ticks()) (t.shopId, t.visit)}, hasLength(1));

      await db.tickInShop(shop, milk.id, Aisle.chilled, done: false);
      expect([for (final t in await ticks()) t.aisle], [Aisle.bread, Aisle.chilled]);
      expect(
        {
          for (final (row, g) in await db.shoppingList())
            if (row.doneAt == null) g.name,
        },
        {'Milch'},
      );
      await db.tickInShop(shop, milk.id, Aisle.chilled);
      expect([for (final t in await ticks()) t.aisle], [Aisle.bread, Aisle.chilled, Aisle.chilled]);
      // auch nach einem Neustart ist es derselbe Einkauf
      await db.tickInShop(await read(shop.id), bread.id, Aisle.bread, done: false);
      expect(await ticks(), hasLength(2));
    });

    test('scheitert der Haken im Laden, ist auch die Liste noch offen', () async {
      final (milk, _) = await put('Milch');
      final shop = await db.enterShop('Rewe', at);
      await db.customStatement(
        "CREATE TRIGGER voll BEFORE INSERT ON shop_ticks BEGIN SELECT RAISE(ABORT, 'voll'); END",
      );
      await expectLater(db.tickInShop(shop, milk.id, Aisle.chilled), throwsA(anything));
      expect((await db.shoppingList()).single.$1.doneAt, isNull);
    });

    test('nach zwei gleichen Einkäufen kommt die Frage, nach einem nicht', () async {
      expect(await betterOrder(db, await rewe(walks: 1)), isNull);
      final shop = await db.enterShop('Lidl', at);
      await walkedBefore(db, shop, ago(14), walk);
      await walkedBefore(db, shop, ago(7), walk);
      final way = (await betterOrder(db, shop))!;
      expect(way.text, 'Du gehst hier zuerst zum Brot. Gänge so sortieren?');
      // was er nicht besucht hat, bleibt hinter dem Gang, der davor stand
      expect(way.order.take(3), [Aisle.bread, Aisle.chilled, Aisle.meat]);
      expect(way.order.reversed.take(2), [Aisle.other, Aisle.produce]);
      expect(way.order.toSet(), Aisle.values.toSet());
    });

    test('der laufende Einkauf und andere Läden zählen nicht', () async {
      final shop = await rewe(walks: 1);
      await walkedBefore(db, shop, shop.usedAt!, walk);
      final lidl = await db.enterShop('Lidl', at);
      await walkedBefore(db, lidl, ago(3), walk);
      expect(await betterOrder(db, shop), isNull);
      expect(await betterOrder(db, lidl), isNull);
    });

    test('weicht erst ein späterer Gang ab, nennt die Frage beide', () async {
      final shop = await db.enterShop('Rewe', at);
      for (final days in [14, 7]) {
        await walkedBefore(db, shop, ago(days), [Aisle.produce, Aisle.frozen, Aisle.bread]);
      }
      expect(
        (await betterOrder(db, shop))!.text,
        'Du gehst hier erst zum Tiefkühlregal, dann zum Brot. Gänge so sortieren?',
      );
    });

    test('jeder Gang außer Sonstiges hat eine Form für die Frage', () async {
      final shop = await db.enterShop('Rewe', at);
      final order = aislesOf(shop);
      for (final first in order.skip(1).where((a) => a != Aisle.other)) {
        await db.delete(db.shopTicks).go();
        for (final days in [14, 7]) {
          await walkedBefore(db, shop, ago(days), [first, ...order.where((a) => a != first).take(2)]);
        }
        expect((await betterOrder(db, shop))!.text, startsWith('Du gehst hier zuerst zu'), reason: first.name);
      }
    });

    test('nach „So sortieren“ ist Ruhe, Rückgängig bringt Reihenfolge und Frage zurück', () async {
      final shop = await rewe();
      final way = (await betterOrder(db, shop))!;
      final undo = await db.sortAisles(shop.id, way.order);
      expect(aislesOf(await read(shop.id)), way.order);
      expect(await betterOrder(db, await read(shop.id)), isNull);
      await undo();
      expect(aislesOf(await read(shop.id)).first, Aisle.produce);
      expect((await betterOrder(db, await read(shop.id)))!.order, way.order);
    });

    test('wer selbst sortiert, wird nicht gleich wieder gefragt; der laufende Einkauf zählt weiter', () async {
      final shop = await rewe();
      await walkedBefore(db, shop, shop.usedAt!, walk);
      await db.sortAisles(shop.id, [Aisle.frozen, ...aislesOf(shop).where((a) => a != Aisle.frozen)]);
      expect(await betterOrder(db, await read(shop.id)), isNull);
      expect(await ticks(), hasLength(3));
      final next = await db.enterShop('Rewe', at.add(const Duration(days: 7)));
      expect(await betterOrder(db, next), isNull);
      await walkedBefore(db, next, next.usedAt!, walk);
      expect(await betterOrder(db, await db.enterShop('Rewe', at.add(const Duration(days: 14)))), isNotNull);
    });

    test('„Nein danke“ gilt für diese beiden Gänge und diesen Laden, auch nach anderen Hinweisen', () async {
      final shop = await rewe();
      await db.keepOrder(shop.id, (await betterOrder(db, shop))!.swap);
      await db.dismissHint(await db.today(), 'irgendwas');
      expect(await betterOrder(db, shop), isNull);
      // anderer Weg weiter hinten, aber derselbe Satz
      for (final days in [4, 3]) {
        await walkedBefore(db, shop, ago(days), [...walk.take(2), Aisle.frozen, Aisle.produce]);
      }
      expect(await betterOrder(db, shop), isNull);
      for (final days in [2, 1]) {
        await walkedBefore(db, shop, ago(days), [Aisle.frozen, Aisle.bread, Aisle.produce]);
      }
      expect((await betterOrder(db, shop))!.text, 'Du gehst hier zuerst zum Tiefkühlregal. Gänge so sortieren?');
      final lidl = await db.enterShop('Lidl', at);
      await walkedBefore(db, lidl, ago(14), walk);
      await walkedBefore(db, lidl, ago(7), walk);
      expect(await betterOrder(db, lidl), isNotNull);
    });

    test('nach 90 Tagen räumt die App die Haken weg, ohne dass es als Eintrag zählt', () async {
      final shop = await db.enterShop('Rewe', at);
      await walkedBefore(db, shop, ago(91), walk);
      await walkedBefore(db, shop, ago(89), walk);
      final before = {for (final t in await db.select(db.shopTicks).get()) t.id: t.updatedAt};
      await db.clearOldTicks(at);
      expect({for (final t in await ticks()) t.visit}, {ago(89).toUtc().toIso8601String()});
      expect({for (final t in await db.select(db.shopTicks).get()) t.id: t.updatedAt}, before);
      expect(await betterOrder(db, shop), isNull);
    });
  });

  test('Ladenansicht: nach Gang, Abgehaktes bleibt stehen, Früheres liegt im Wagen', () async {
    final ideas = await loadFoodIdeas();
    for (final name in ['Tiefkühlpizza', 'Milch', 'Datteln', 'Brot', 'Butter']) {
      await put(name);
    }
    Future<ShopView> view({Set<String> cart = const {}, Set<String> missing = const {}}) async => shopView(
      await db.shoppingList(),
      ideas: ideas,
      order: aisleOrder(saved: const [], drugstore: false),
      since: at,
      cart: cart,
      missing: missing,
    );
    List<(Aisle, List<String>)> named(ShopView v) => [
      for (final a in v.aisles) (a.aisle, [for (final r in a.rows) r.$2.name]),
    ];
    final idOf = {for (final (row, g) in await db.shoppingList()) g.name: row.id};
    const full = [
      (Aisle.bread, ['Brot']),
      (Aisle.chilled, ['Milch', 'Butter']),
      (Aisle.frozen, ['Tiefkühlpizza']),
      (Aisle.other, ['Datteln']),
    ];
    void same(ShopView v) => expect(named(v).toString(), full.toString());

    var now = await view();
    same(now);
    expect((now.at, now.open, now.ticked), (Aisle.bread, 5, 0));

    await tickedAt(idOf['Brot']!, at.add(const Duration(minutes: 1)));
    await tickedAt(idOf['Butter']!, at.add(const Duration(minutes: 2)));
    now = await view();
    same(now);
    expect((now.at, now.open, now.ticked), (Aisle.chilled, 3, 2));

    now = await view(cart: {idOf['Brot']!});
    expect([for (final r in now.cart) r.$2.name], ['Brot']);
    expect(now.aisles.first.aisle, Aisle.chilled);
    expect(now.ticked, 2);

    now = await view(missing: {idOf['Milch']!});
    same(now);
    expect((now.at, now.open), (Aisle.frozen, 2));

    // ein zurückgenommener Haken holt die Sache aus dem Wagen
    await db.tickItem(idOf['Brot']!, done: false);
    same(await view(cart: {idOf['Brot']!}));

    // was vor diesem Laden abgehakt war, gehört nicht hierher
    await tickedAt(idOf['Brot']!, at.subtract(const Duration(hours: 1)));
    now = await view();
    expect((now.aisles.first.aisle, now.cart.length, now.ticked), (Aisle.chilled, 0, 1));
  });

  test('Kachel und Fertig', () async {
    expect(await shopStatus(db), 'Nichts offen');
    final (milk, _) = await put('Milch');
    expect(await shopStatus(db), '1 Sache');
    await put('Brot');
    expect(await shopStatus(db), '2 Sachen');
    await db.tickItem(milk.id);
    expect(await shopStatus(db), '1 Sache');
    // der Schalter „Im Laden“ nimmt nur den Knopf weg, die Liste geht weiter
    await db.savePrefs(const SettingsCompanion(shopOn: Value(false)));
    expect(await shopStatus(db), '1 Sache');
    await db.savePrefs(const SettingsCompanion(shopOn: Value(true), foodOn: Value(false)));
    expect(await shopStatus(db), 'Aus');
    expect(boughtLine(1), 'Eingekauft: 1 Sache.');
    expect(boughtLine(9), 'Eingekauft: 9 Sachen.');
  });

  group('Preise', () {
    Future<(int, bool)?> priceIn(Shop shop, String groceryId) async {
      final price = priceOf(await db.knownPrices(), groceryId, shop);
      return price == null ? null : (price.cents, price.here);
    }

    Future<void> scanned(List<Map<String, dynamic>> lines, {String shop = 'REWE', int? total}) async {
      final id = await db.addDraft(bon.scan(lines, shop: shop, date: await db.today(), time: '00:01', total: total));
      for (final l in (await db.checkPage(id)).lines.where((l) => l.pick == null)) {
        final there = (await db.liveGroceries()).where((g) => g.name == l.line.guess).firstOrNull;
        if (there != null) await db.pickLine(id, l.key, pickKnown(there));
      }
      await db.enterReceipt(id);
    }

    test('von Hand: der zuletzt getippte gilt, Rückgängig holt den alten', () async {
      final (_, milk) = await put('Milch');
      final rewe = await db.enterShop('Rewe', at);
      final lidl = await db.enterShop('Lidl', at);
      expect(await priceIn(rewe, milk.id), isNull);
      final first = await db.notePrice(milk.id, rewe.id, 189);
      expect(await priceIn(rewe, milk.id), (189, true));
      expect(await priceIn(lidl, milk.id), (189, false));
      final second = await db.notePrice(milk.id, rewe.id, 179);
      expect(await priceIn(rewe, milk.id), (179, true));
      expect(await db.select(db.shelfPrices).get(), hasLength(1));
      await second();
      expect(await priceIn(rewe, milk.id), (189, true));
      await first();
      expect(await priceIn(rewe, milk.id), isNull);
    });

    test('am selben Tag gilt der getippte Preis, auch wenn der Bon höher ist', () async {
      final (_, milk) = await put('Milch');
      final rewe = await db.enterShop('Rewe', at);
      await db.notePrice(milk.id, rewe.id, 119);
      final id = await db.addDraft(
        bon.scan(
          [bon.goods('MILCH', 149, guess: 'Milch')],
          date: await db.today(),
          time: '12:00',
        ),
      );
      for (final l in (await db.checkPage(id)).lines) {
        await db.pickLine(id, l.key, pickKnown(milk));
      }
      await db.enterReceipt(id);
      expect(await priceIn(rewe, milk.id), (119, true));
    });

    test('vom Bon: je Packung, ohne Rabatt und Pfand', () async {
      final (_, milk) = await put('Milch');
      final (_, water) = await put('Wasser');
      final rewe = await db.enterShop('Rewe', at);
      await scanned([
        bon.goods('MILCH', 258, guess: 'Milch', qty: 2, each: 129),
        {'raw': 'RABATT', 'kind': 'discount', 'cents': -30, 'for_line': 0},
        bon.goods('WASSER', 79, guess: 'Wasser'),
        {'raw': 'PFAND', 'kind': 'deposit', 'cents': 25, 'for_line': 2},
      ]);
      expect(await priceIn(rewe, milk.id), (129, true));
      expect(await priceIn(rewe, water.id), (79, true));
    });

    test('geschwärzt oder unklar: der Bon lehrt keinen falschen Preis', () async {
      final (_, milk) = await put('Milch');
      final (_, cheese) = await put('Käse');
      final rewe = await db.enterShop('Rewe', at);
      await scanned([bon.goods('MILCH', 129, guess: 'Milch')], total: 724);
      expect(await priceIn(rewe, milk.id), isNull);
      await scanned([
        bon.goods('MILCH', 139, guess: 'Milch'),
        bon.goods('KAESE', 259, guess: 'Käse', qty: 2, each: 199),
      ]);
      expect(await priceIn(rewe, cheese.id), isNull);
      expect(await priceIn(rewe, milk.id), (139, true));
    });

    test('was unten steht', () {
      String text(int cents, int missing, {int things = 3, bool priced = true}) => cartText(
        CartTotal(cents: cents, missing: missing),
        things: things,
        priced: priced,
      );
      expect(text(1314, 0), 'Im Wagen ungefähr ${euros(1314)}');
      expect(text(1314, 1), 'Im Wagen mindestens ${euros(1314)}, 1 Preis fehlt');
      expect(text(1314, 2), 'Im Wagen mindestens ${euros(1314)}, 2 Preise fehlen');
      expect(text(0, 1, things: 1), 'Im Wagen fehlt noch der Preis.');
      expect(text(0, 3), 'Im Wagen fehlen noch alle Preise.');
      expect(text(0, 0, things: 0), 'Im Wagen noch nichts.');
      expect(text(0, 0, things: 0, priced: false), 'Noch keine Preise. Trag einen ein, dann läuft die Summe mit.');
    });
  });
}
