import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/fridge.dart' show neverFoods;
import '../../data/prices.dart';
import '../../data/purchases.dart';
import '../../data/receipts.dart';
import '../../src/rust/api/food.dart' show nameKey;
import '../../src/rust/api/fridge.dart' show neverFood;
import '../../src/rust/api/motivation.dart' show standing;
import '../../src/rust/api/prices.dart';
import '../../src/rust/api/purchases.dart' show packsOf;
import '../../src/rust/api/receipt.dart' show LineKind;
import '../../src/rust/api/week.dart';
import '../food/food.dart' show amountText;
import '../food/in_shop.dart' show things;
import '../money/amounts.dart';
import '../savings/savings.dart' show roughly;
import '../today/today.dart' show daysBefore, monthNames, motivationInput;

const pricesHeading = 'Preise';
const pricesOff =
    'Aus heißt: kein Vergleich und keine Angebote auf der Einkaufsliste und keine Seite „Preise“. '
    'Deine Bons bleiben gespeichert.';

const noPrices = 'Lies einen Bon ein oder trag im Laden einen Preis ein. Dann merke ich mir, was die Sachen kosten.';

const noBillPrices = 'Von deinen Bons kenne ich noch keinen Preis.';
const namelessBills = 'Tipp auf einem Bon eine Zeile an und wähl, was es ist.';
const unevenBills = 'Bons, deren Summe nicht aufgeht, kann ich für Preise nicht nutzen.';

const _looked = 10;
const _yearDays = 365;
// darunter vergleicht Rust nicht
const _leastThings = 3;

// calm heißt: kein zweiter Laden, egal was er spart
typedef ListPrices = ({List<Wanted> wanted, Comparison all, List<SecondShop> second, bool calm});

typedef PricesPage = ({
  Setting prefs,
  PriceBook book,
  Map<String, String> names,
  // Schlüssel zum Suchen und die Sache
  List<(String, Grocery)> foods,
  List<Grocery> often,
  SizedCount sized,
  bool billed,
  // Zeilen ohne Sache
  bool nameless,
  // Bons, deren Summe nicht aufgeht
  bool uneven,
  // null, wenn sich nichts ausrechnen ließ
  ListPrices? list,
  List<PriceChange> changes,
});

bool pricesShown(Setting prefs) => prefs.foodOn && prefs.pricesOn;

Future<String> pricesStatus(AppDb db) async =>
    pricesShown(await db.prefs()) ? priceCount(sizedCount(sights: (await db.priceBook()).sights)) : 'Aus';

String priceCount(SizedCount sized) => switch (sized.all) {
  0 => 'Noch keine Preise',
  final n => things(n),
};

List<Wanted> wantedOf(List<(ShopItem, Grocery)> list) => [
  for (final (row, g) in list)
    if (row.doneAt == null && g.deletedAt == null)
      Wanted(
        groceryId: g.id,
        packs: packsOf(amount: row.amount, unit: row.unit),
      ),
];

Future<PricesPage> pricesPage(AppDb db) async {
  final (prefs, book, foods, often, bills, list) = await db.transaction(() async {
    final book = await db.priceBook();
    return (
      await db.prefs(),
      book,
      await db.liveGroceries(),
      await db.mostBought(),
      await db.liveReceipts(from: daysBefore(book.day, _yearDays)),
      await db.shoppingList(),
    );
  });
  final never = neverFoods(prefs);
  final byName = {for (final g in foods) g.name: g};
  final sums = await _sums(db, prefs, book, wantedOf(list));
  return (
    prefs: prefs,
    book: book,
    names: {for (final g in foods) g.id: g.name},
    foods: [for (final g in foods) (nameKey(name: g.name), g)],
    often: [
      for (final name in often)
        if (!neverFood(name: name, never: never)) ?byName[name],
    ].take(_looked).toList(),
    sized: sizedCount(sights: book.sights),
    billed: bills.isNotEmpty,
    nameless: book.lines.any((bill) => bill.any((l) => l.kind == LineKind.goods && l.groceryId == null)),
    uneven: bills.indexed.any((b) {
      final lines = book.lines[b.$1];
      return lines.isNotEmpty && lines.fold(0, (sum, l) => sum + l.cents) != b.$2.totalCents;
    }),
    list: sums?.$1,
    changes: sums?.$2 ?? const [],
  );
}

// Nachschlagen geht auch, wenn das hier scheitert
Future<(ListPrices, List<PriceChange>)?> _sums(AppDb db, Setting prefs, PriceBook book, List<Wanted> wanted) async {
  try {
    final sights = book.sights;
    final today = book.day;
    final moods = await db.moodsBetween(daysBefore(today, 7), today);
    final load = loadFrom(drive: [for (final m in moods) ?m.drive].lastOrNull);
    final facts = await motivationInput(db, today);
    final quiet = facts != null && (await standing(input: facts)).quietToday;
    return (
      (
        wanted: wanted,
        all: compareShops(list: wanted, sights: sights, today: today),
        second: secondShops(
          list: wanted,
          sights: sights,
          load: load,
          quiet: quiet,
          leastCents: prefs.secondShopCents,
          today: today,
        ),
        calm: quiet || load == Load.little,
      ),
      priceChanges(sights: sights, today: today),
    );
  } catch (e) {
    logCause('Preise nicht ausgerechnet', e);
    return null;
  }
}

String shopOf(PriceBook book, String key) => book.shops[key] ?? key;

bool _judged(ShopVs vs) => switch (vs.verdict) {
  ShopVerdict.cheaper || ShopVerdict.dearer || ShopVerdict.even => true,
  ShopVerdict.moving || ShopVerdict.unknown => false,
};

// jedes Urteil sagt zuerst, für wie viele Sachen es gilt
String versusText(PriceBook book, Comparison all, ShopVs vs) {
  final (other, usual) = (shopOf(book, vs.shop), shopOf(book, all.usualShop!));
  final both = 'Für ${vs.counted.length} von ${all.of} Sachen kenne ich beide Preise.';
  return switch (vs.verdict) {
    ShopVerdict.cheaper => '$both Dafür ist $other etwa ${roughly(vs.lessCents)} günstiger als $usual.',
    ShopVerdict.dearer => '$both Dafür ist $other etwa ${roughly(vs.lessCents.abs())} teurer als $usual.',
    ShopVerdict.even => '$both $other und $usual nehmen sich dafür nicht viel.',
    ShopVerdict.moving => '$other und $usual: weiß ich noch nicht. Die Preise haben sich zuletzt geändert.',
    ShopVerdict.unknown when vs.counted.isEmpty =>
      '$other und $usual: weiß ich noch nicht. Ich kenne noch bei keiner Sache beide Preise.',
    ShopVerdict.unknown =>
      '$other und $usual: weiß ich noch nicht. '
          'Ich kenne beide Preise erst für ${vs.counted.length} von ${all.of} Sachen.',
  };
}

String secondText(SecondShop second, Map<String, String> names) {
  final known = [for (final id in second.things) ?names[id]];
  final more = known.length - 3;
  return 'Nur dafür hin: ${known.take(3).join(', ')}${more > 0 ? ' und $more weitere' : ''}, '
      'zusammen etwa ${roughly(second.lessCents)} weniger.';
}

// was statt eines Vergleichs dasteht
String? listNote(PriceBook book, Comparison all) => switch (all) {
  Comparison(of: 0) => 'Die Einkaufsliste ist leer.',
  Comparison(of: < _leastThings) => 'Für so eine kurze Liste vergleiche ich nicht.',
  Comparison(usualShop: null) => 'Zum Vergleichen brauche ich einen Kassenbon aus den letzten Monaten.',
  Comparison(others: [], :final usualShop?) => 'Preise kenne ich bisher nur von ${shopOf(book, usualShop)}.',
  _ => null,
};

bool oneShopDo(ListPrices list) =>
    list.all.of > 0 && (list.calm || list.second.isEmpty && list.all.others.any(_judged));

// die Zeile auf der Einkaufsliste, null heißt: keine
Future<String?> shoppingLine(AppDb db, List<(ShopItem, Grocery)> list) async {
  final book = await db.priceBook();
  final all = compareShops(list: wantedOf(list), sights: book.sights, today: book.day);
  return switch (all.others.where((vs) => vs.verdict == ShopVerdict.cheaper).toList()) {
    [] => null,
    [final one] => versusText(book, all, one),
    _ => 'Für diese Liste kenne ich Preise aus ${all.others.where(_judged).length + 1} Läden.',
  };
}

String skipText(SkipReason why) => switch (why) {
  SkipReason.noPrice => 'Kein Preis',
  SkipReason.old => 'Preis zu alt',
  SkipReason.noSize => 'Größe unbekannt',
  SkipReason.once => 'Erst einmal gesehen',
  SkipReason.unsure => 'Preise schwanken',
  SkipReason.otherKind => 'Einmal Bio, einmal nicht',
  SkipReason.otherSize => 'Andere Größe',
};

String perKilo(PricePack pack) => pack.kind == PackKind.loose ? '\u00a0je\u00a0Kilo' : '';

String monthIn(String day, String today) {
  final [year, month, _] = day.split('-');
  // sonst steht „im“ allein am Zeilenende
  return ['im', monthNames[int.parse(month) - 1], if (!today.startsWith(year)) year].join('\u00a0');
}

String sizeText(PricePack pack) =>
    [if (pack.kind == PackKind.sized) amountText(pack.size, pack.unit), if (pack.bio) 'Bio'].join(' ');

({String text, String spoken, bool dearer}) changeText(PricesPage page, PriceChange change) {
  final day = page.book.day;
  final what = [
    page.names[change.groceryId]!,
    if (sizeText(change.pack) case final size when size.isNotEmpty) size,
    'bei',
    shopOf(page.book, change.shop),
  ].join(' ');
  final before = monthIn(change.beforeDay, day);
  final kilo = perKilo(change.pack);
  final dearer = change.nowCents > change.beforeCents;
  return (
    text: '$what: jetzt ${euros(change.nowCents)}$kilo, $before ${euros(change.beforeCents)}.',
    spoken:
        '$what, ${dearer ? 'teurer' : 'günstiger'}, '
        'jetzt ${spokenEuros(change.nowCents)}$kilo, $before ${spokenEuros(change.beforeCents)}',
    dearer: dearer,
  );
}

String usualText(PriceBook book, UsualPrice price) {
  final shop = shopOf(book, price.shop);
  final cents = '${euros(price.cents)}${perKilo(price.pack)}';
  return switch (price.trust) {
    Trust.usual => '$shop, meistens $cents',
    Trust.once => '$shop, erst einmal gesehen: $cents',
    Trust.unsure => '$shop, zuletzt $cents. Die Preise schwanken noch zu stark.',
    Trust.old => '$shop, ${monthIn(price.lastDay, book.day)} $cents. Zum Vergleichen ist mir das zu alt.',
  };
}

String perText(UnitPrice per) =>
    '${euros(per.cents)}\u00a0je\u00a0${switch (per.per) {
      Per.kilo => 'Kilo',
      Per.litre => 'Liter',
      Per.piece => 'Stück',
    }}';

String lastText(PriceBook book, UsualPrice price) {
  final day = nearDay(price.lastDay, book.day);
  final per = price.pack.kind == PackKind.loose ? null : unitPrice(cents: price.cents, pack: price.pack);
  final parts = [
    price.trust == Trust.once ? 'Am $day' : 'Zuletzt am $day',
    if (sizeText(price.pack) case final size when size.isNotEmpty) size,
    // bei einem Liter oder einem Stück stünde der Preis zweimal da
    if (per != null && per.cents != price.cents) perText(per),
  ].join(', ');
  return price.pack.kind == PackKind.unsized ? '$parts. Die Größe kenne ich nicht.' : parts;
}

// was der getippte Text meint, Anfänge zuerst
List<Grocery> lookUp(List<(String, Grocery)> foods, String typed) {
  final key = nameKey(name: typed);
  if (key.isEmpty) return const [];
  final hits = [
    for (final (name, g) in foods)
      if (name.contains(key)) (name.startsWith(key) ? 0 : 1, g),
  ]..sort((a, b) => a.$1 != b.$1 ? a.$1 - b.$1 : a.$2.name.compareTo(b.$2.name));
  return [for (final (_, g) in hits.take(_looked)) g];
}

String sizedText(SizedCount sized) =>
    'Bei ${sized.known} von ${sized.all} Sachen kenne ich die Größe. Nur die kann ich vergleichen.';
