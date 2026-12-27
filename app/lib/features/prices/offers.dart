import '../../data/db.dart';
import '../../data/flyers.dart';
import '../../data/prices.dart';
import '../../src/rust/api/flyer.dart';
import '../../src/rust/api/prices.dart';
import '../../src/rust/api/purchases.dart' show packsOf;
import '../food/food.dart' show amountText;
import '../food/in_shop.dart' show ShopRow, things;
import '../money/amounts.dart';
import '../tasks/labels.dart' show daysFrom;
import '../today/today.dart' show weekdayOf;
import 'prices.dart';

typedef Offers = ({FlyerBook book, PriceBook prices});

// days gilt nur für dieses Angebot, „ab Donnerstag“ ist schon eingerechnet
typedef ThingOffer = ({FlyerOffer offer, Flyer flyer, FlyerDays days, FlyerWorth worth});

// unread steht im Prospekt, der Preis war aber nicht sicher zu lesen
typedef FlyerLine = ({Flyer flyer, int found, List<String> unread, bool nothing});

typedef OffersCard = ({List<FlyerLine> flyers, List<Flyer> waiting, List<FlyerAsk> asks, String day, bool listed});

const flyerHint =
    'Öffne den Prospekt am besten auf der Webseite oder in der App des Ladens und mach davon Bildschirmfotos.';

// null, wenn kein bestätigter Prospekt da ist
Future<Offers?> loadOffers(AppDb db, DateTime now) async {
  final book = await db.flyerBook(now: now);
  return book.flyers.isEmpty ? null : (book: book, prices: await db.priceBook());
}

// alle, die noch gelten oder bald kommen, mit no die abgelehnten; das mit dem frühesten letzten Tag zuerst
List<ThingOffer> offersOf(Offers known, Grocery g, {bool no = false}) {
  final (:book, :prices) = known;
  final sights = [...prices.sights.where((s) => s.groceryId == g.id)];
  return [
    for (final (:flyer, :offers) in book.flyers)
      for (final offer in offers)
        if (readsSurely(offer) && (no ? refused(book, g, offer) : fitOf(book, g, offer) == FlyerFit.same))
          if (daysOf(flyer, offer) case final days? when days.until.compareTo(book.day) >= 0)
            (
              offer: offer,
              flyer: flyer,
              days: days,
              worth: flyerWorth(
                offer: offer,
                shopKey: flyer.shopKey!,
                days: days,
                groceryId: g.id,
                sights: sights,
                today: book.day,
              ),
            ),
  ]..sort((a, b) {
    for (final (x, y) in [(a.days.until, b.days.until), (a.days.from, b.days.from), (a.offer.raw, b.offer.raw)]) {
      if (x != y) return x.compareTo(y);
    }
    return 0;
  });
}

// „3 für 5 €“ steht nur an der Liste, wenn dort schon drei stehen
bool _enough(ShopItem row, FlyerOffer offer) {
  final packs = packsOf(amount: row.amount, unit: row.unit);
  return packs >= offer.forPacks && packs >= offer.minPacks;
}

// je Zeile der Einkaufsliste höchstens eins, das im üblichen Laden zuerst
Map<String, ThingOffer> listOffers(Offers known, List<ShopRow> list) {
  final (:book, :prices) = known;
  final usual = compareShops(list: wantedOf(list), sights: prices.sights, today: prices.day).usualShop;
  final found = <String, ThingOffer>{};
  for (final (row, g) in list) {
    if (row.doneAt != null) continue;
    final offers = [...offersOf(known, g).where((o) => _enough(row, o.offer))];
    final one = offers.where((o) => shopChain(shopKey: o.flyer.shopKey!) == usual).firstOrNull ?? offers.firstOrNull;
    if (one != null) found[row.id] = one;
  }
  return found;
}

// nur was heute in genau diesem Laden gilt; E Center hat einen anderen Prospekt als Edeka
Map<String, List<ThingOffer>> offersHere(Offers known, List<ShopRow> list, String shopKey) {
  final (:book, :prices) = known;
  final flyers = [...book.flyers.where((read) => read.flyer.shopKey == shopKey)];
  final Offers own = (book: (day: book.day, flyers: flyers, said: book.said), prices: prices);
  return {
    for (final (row, g) in list)
      if ([
            for (final o in offersOf(own, g))
              if (o.days.from.compareTo(book.day) <= 0 && _enough(row, o.offer)) o,
          ]
          case final here when here.isNotEmpty)
        row.id: here,
  };
}

Future<OffersCard> offersCard(AppDb db, DateTime now) => db.transaction(() async {
  final book = await db.flyerBook(now: now);
  final open = [for (final g in openThings(await db.shoppingList())) (g, matchesOf(book, g))];
  return (
    flyers: [for (final read in book.flyers) _lineOf(book.day, read.flyer, open)],
    waiting: [for (final read in await db.waitingFlyers()) read.flyer],
    asks: [for (final (g, matches) in open) ...asksFor(book.day, g, matches)],
    day: book.day,
    listed: open.isNotEmpty,
  );
});

FlyerLine _lineOf(String day, Flyer flyer, List<(Grocery, List<FlyerMatch>)> open) {
  var (found, nothing) = (0, true);
  final unread = <String>[];
  for (final (g, matches) in open) {
    final here = matches.where((m) => m.flyer.id == flyer.id);
    if (here.isNotEmpty) nothing = false;
    final days = [
      for (final m in here)
        if (m.fit == FlyerFit.same) (readsSurely(m.offer), daysOf(flyer, m.offer)),
    ];
    if (days.any((d) => d.$1 && d.$2 != null && d.$2!.until.compareTo(day) >= 0)) {
      found++;
    } else if (days.any((d) => !d.$1 || d.$2 == null)) {
      unread.add(g.name);
    }
  }
  return (flyer: flyer, found: found, unread: unread, nothing: nothing);
}

String _dayWord(String day, String today) => switch (daysFrom(today, day)) {
  0 => 'heute',
  > 0 && <= 6 => weekdayOf(day),
  _ => nearDay(day, today),
};

String _per(FlyerOffer offer, int cents, {required bool spoken}) {
  final money = spoken ? spokenEuros(cents) : euros(cents);
  final price = switch (offer.per) {
    FlyerPer.kilo => '$money je\u00a0Kilo',
    FlyerPer.g100 => spoken ? '$money je 100 Gramm' : '$money je\u00a0100\u00a0g',
    FlyerPer.pack || FlyerPer.other => money,
  };
  if (offer.forPacks > 1) return '${offer.forPacks}\u00a0für\u00a0$price';
  if (offer.minPacks > 1) return 'ab\u00a0${offer.minPacks}\u00a0Stück je\u00a0$price';
  return price;
}

// was gedruckt ist, mit seinem Bezug; place steht hinter dem ersten Preis
String offerPrice(FlyerOffer offer, {String place = '', bool spoken = false}) {
  final app = switch (offer.cardCents) {
    null => null,
    final cents => 'mit\u00a0App\u00a0${_per(offer, cents, spoken: spoken)}',
  };
  return switch (offer.cents) {
    null => '$app$place',
    final cents => ['${_per(offer, cents, spoken: spoken)}$place', ?app].join(', '),
  };
}

String whereText(ThingOffer one, String today, {bool spoken = false}) {
  final (:offer, :flyer, :days, worth: _) = one;
  final shop = ' bei ${flyer.shop}';
  if (days.from.compareTo(today) <= 0) {
    return offerPrice(offer, place: '$shop bis\u00a0${_dayWord(days.until, today)}', spoken: spoken);
  }
  // „ab Montag ab 2 Stück“ läse sich wie ein Versehen
  final pause = offer.minPacks > 1 ? ', ' : ' ';
  return 'ab\u00a0${_dayWord(days.from, today)}$pause${offerPrice(offer, place: shop, spoken: spoken)}';
}

String offerText(ThingOffer one, String today, {bool spoken = false}) =>
    '${one.offer.raw}, ${whereText(one, today, spoken: spoken)}';

String hereText(ThingOffer one, {bool spoken = false}) =>
    'Angebot: ${one.offer.raw}, ${offerPrice(one.offer, spoken: spoken)}';

// null heißt: Ob es billiger ist, weiß niemand
String? worthText(PriceBook prices, FlyerWorth worth, {bool spoken = false}) {
  final usual = worth.usual;
  if (usual == null) return null;
  final shop = shopOf(prices, usual.shop);
  final cents = '${spoken ? spokenEuros(usual.cents) : euros(usual.cents)}${perKilo(usual.pack)}';
  final sized = worth.sameSize ? '' : ', auf die gleiche Menge gerechnet';
  return switch (worth.verdict) {
    FlyerVerdict.cheaper => 'Billiger als sonst, meistens $cents bei $shop$sized.',
    FlyerVerdict.even => 'Etwa so viel wie bei $shop, meistens $cents$sized.',
    FlyerVerdict.dearer => 'Meistens kostet das weniger, $cents bei $shop$sized.',
    FlyerVerdict.unknown => null,
  };
}

String unsureText(FlyerWorth worth) => [
  'Ob das billiger ist, weiß ich nicht.',
  if (worth.usual != null && !worth.sameSize) 'Sonst kaufst du eine andere Größe.',
].join(' ');

// Größe und Grundpreis, leer ohne Größe
String packText(FlyerOffer offer) {
  final (size, unit) = (offer.size, offer.unit);
  if (size == null || unit == null || offer.per != FlyerPer.pack) return '';
  final per = offer.cents == null
      ? null
      : unitPrice(
          cents: (offer.cents! / offer.forPacks).round(),
          pack: PricePack(kind: PackKind.sized, size: size, unit: unit, bio: false),
        );
  return [amountText(size, unit), if (per != null) perText(per)].join(', ');
}

String flyerText(FlyerLine line, String today) {
  final Flyer(:shop, :fromDay, :untilDay) = line.flyer;
  final soon = fromDay!.compareTo(today) > 0;
  return [
    '$shop ${soon ? 'ab\u00a0${_dayWord(fromDay, today)}' : 'bis\u00a0${_dayWord(untilDay!, today)}'}',
    if (line.found > 0) '${things(line.found)} von deiner Liste',
  ].join(', ');
}

String unreadText(String? shop, String name) =>
    '$name steht im Prospekt von $shop. Den Preis konnte ich nicht sicher lesen.';
