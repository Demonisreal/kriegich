import 'dart:convert';

import '../../data/db.dart';
import '../../data/prices.dart';
import '../../data/shops.dart';
import '../../src/rust/api/receipt.dart' show shopKey;
import '../../src/rust/api/shop.dart';
import '../money/amounts.dart' show euros;
import '../purchases/purchases.dart' show shops;
import 'food.dart';

const shoppingHeading = 'Einkaufsliste';
const shopHeading = 'Im Laden';
const shopOff = 'Aus heißt: kein Knopf „Im Laden“ auf der Einkaufsliste. Die Liste selbst bleibt.';

const aisleNames = {
  Aisle.produce: 'Obst und Gemüse',
  Aisle.bread: 'Brot',
  Aisle.chilled: 'Kühlregal',
  Aisle.meat: 'Fleisch und Wurst',
  Aisle.pantry: 'Vorräte',
  Aisle.breakfast: 'Frühstück',
  Aisle.snacks: 'Süßes und Snacks',
  Aisle.drinks: 'Getränke',
  Aisle.drugstore: 'Drogerie',
  Aisle.household: 'Haushalt',
  Aisle.frozen: 'Tiefkühl',
  Aisle.other: 'Sonstiges',
};

// Sonstiges sortiert niemand um
const _towards = {
  Aisle.produce: 'zu Obst und Gemüse',
  Aisle.bread: 'zum Brot',
  Aisle.chilled: 'zum Kühlregal',
  Aisle.meat: 'zu Fleisch und Wurst',
  Aisle.pantry: 'zu den Vorräten',
  Aisle.breakfast: 'zum Frühstücksregal',
  Aisle.snacks: 'zu Süßem und Snacks',
  Aisle.drinks: 'zu den Getränken',
  Aisle.drugstore: 'zur Drogerie',
  Aisle.household: 'zum Haushaltsregal',
  Aisle.frozen: 'zum Tiefkühlregal',
};

const _ownShops = 6;
const _billShops = 3;

typedef ShopRow = (ShopItem, Grocery);

// at ist der oberste Gang, in dem noch etwas offen ist; ticked zählt nur diesen Einkauf
typedef ShopView = ({
  List<({Aisle aisle, List<ShopRow> rows})> aisles,
  List<ShopRow> cart,
  Aisle? at,
  int open,
  int ticked,
});

// Abgehaktes bleibt an seinem Platz, damit unter dem Finger nichts wegrutscht; in den Wagen kommt nur, was in cart steht
ShopView shopView(
  List<ShopRow> list, {
  required FoodIdeas ideas,
  required List<Aisle> order,
  required DateTime since,
  required Set<String> cart,
  required Set<String> missing,
}) {
  final here = [
    for (final row in list)
      if (row.$1.doneAt case final done when done == null || !done.isBefore(since)) row,
  ]..sort((a, b) => a.$1.id.compareTo(b.$1.id));
  bool ticked(ShopRow row) => row.$1.doneAt != null;
  bool inCart(ShopRow row) => ticked(row) && cart.contains(row.$1.id);
  bool open(ShopRow row) => !ticked(row) && !missing.contains(row.$1.id);
  final byAisle = <Aisle, List<ShopRow>>{};
  for (final row in here.where((r) => !inCart(r))) {
    (byAisle[ideas.aisleOf(row.$2)] ??= []).add(row);
  }
  final aisles = [
    for (final aisle in order)
      if (byAisle[aisle] case final rows?) (aisle: aisle, rows: rows),
  ];
  return (
    aisles: aisles,
    cart: [...here.where(inCart)],
    at: aisles.where((a) => a.rows.any(open)).firstOrNull?.aisle,
    open: here.where(open).length,
    ticked: here.where(ticked).length,
  );
}

// billed sind die Läden auf den Bons, der neueste zuerst
List<String> shopChoices(List<Shop> own, {List<String> billed = const []}) {
  final names = <String, String>{for (final s in own.take(_ownShops)) shopKey(shop: s.name): s.name};
  final usual = {for (final n in shops) shopKey(shop: n): n};
  final others = [
    for (final n in billed)
      if (shopKey(shop: n) case final key when key.isNotEmpty && !usual.containsKey(key)) (key, n),
  ];
  for (final (key, n) in others.take(_billShops)) {
    names.putIfAbsent(key, () => n);
  }
  usual.forEach((key, n) => names.putIfAbsent(key, () => n));
  return [...names.values];
}

// was eine Packung hier kostet, sonst woanders; null, wenn es keinen Preis gibt
ShelfPriceAt? priceOf(KnownPrices prices, String groceryId, Shop shop) => priceAt(
  seen: prices.seen[groceryId] ?? const [],
  groceryId: groceryId,
  shopKey: shopKey(shop: shop.name),
  today: prices.day,
);

String fromShop(KnownPrices prices, ShelfPriceAt price) => 'bei ${prices.shops[price.shopKey]}';

String cartText(CartTotal cart, {required int things, required bool priced}) => switch (cart) {
  _ when !priced => 'Noch keine Preise. Trag einen ein, dann läuft die Summe mit.',
  _ when things == 0 => 'Im Wagen noch nichts.',
  CartTotal(cents: 0, missing: 1) => 'Im Wagen fehlt noch der Preis.',
  CartTotal(cents: 0) => 'Im Wagen fehlen noch alle Preise.',
  CartTotal(:final cents, missing: 0) => 'Im Wagen ungefähr ${euros(cents)}',
  CartTotal(:final cents, missing: 1) => 'Im Wagen mindestens ${euros(cents)}, 1 Preis fehlt',
  CartTotal(:final cents, :final missing) => 'Im Wagen mindestens ${euros(cents)}, $missing Preise fehlen',
};

bool isDrugstore(String name) =>
    shopKey(shop: name).split(' ').any(const {'DM', 'ROSSMANN', 'DROGERIE', 'DROGERIEMARKT'}.contains);

List<Aisle> aislesOf(Shop shop) {
  final known = Aisle.values.asNameMap();
  return aisleOrder(
    saved: [for (final name in jsonDecode(shop.aisles) as List) ?known[name]],
    drugstore: isDrugstore(shop.name),
  );
}

// swap sind die beiden Gänge aus der Frage
typedef BetterOrder = ({List<Aisle> order, (Aisle, Aisle) swap, String text});

// null heißt: nichts zu fragen
Future<BetterOrder?> betterOrder(AppDb db, Shop shop) async {
  final now = aislesOf(shop);
  final order = walked(visits: await db.pastWalks(shop), order: now);
  if (order == null) return null;
  // an der ersten Abweichung stehen immer zwei Gänge, in denen er war
  final i = order.indexed.firstWhere((o) => o.$2 != now[o.$1]).$1;
  final swap = (order[i], now[i]);
  if (await db.orderKept(shop.id, swap)) return null;
  final first = _towards[order[i]]!;
  final way = i == 0 ? 'zuerst $first' : 'erst $first, dann ${_towards[now[i]]!}';
  return (order: order, swap: swap, text: 'Du gehst hier $way. Gänge so sortieren?');
}

String things(int n) => n == 1 ? '1 Sache' : '$n Sachen';

String boughtLine(int n) => 'Eingekauft: ${things(n)}.';

// Stand der Kachel
Future<String> shopStatus(AppDb db) async {
  if (!(await db.prefs()).foodOn) return 'Aus';
  return switch ((await db.shoppingList()).where((r) => r.$1.doneAt == null).length) {
    0 => 'Nichts offen',
    final n => things(n),
  };
}
