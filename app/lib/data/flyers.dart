import 'package:drift/drift.dart';

import '../src/rust/api/flyer.dart';
import '../src/rust/api/food.dart' show nameKey;
import '../src/rust/api/receipt.dart' show shopKey;
import '../src/rust/api/tag.dart' show dayAt;
import 'db.dart';
import 'money.dart' show Undo;

typedef ReadFlyer = ({Flyer flyer, List<FlyerOffer> offers});

// „Ist ‚Gouda jung‘ für dich Käse?“
typedef FlyerAsk = ({Grocery grocery, FlyerOffer offer});

// bei unread ist kein Preis sicher; nothing heißt: Es war etwas offen, und auch nichts Unsicheres könnte passen
typedef FlyerOnList = ({List<Grocery> found, List<Grocery> unread, List<FlyerAsk> asks, bool nothing});

typedef FlyerMatch = ({Flyer flyer, FlyerOffer offer, FlyerFit fit});

// bestätigte Prospekte, die noch nicht vorbei sind; said sind Mikas Antworten zu Name und Lebensmittel
typedef FlyerBook = ({String day, List<ReadFlyer> flyers, Map<(String, String), bool> said});

// der Laden richtet sich weder nach dem App-Tag noch nach der Zeitzone des Handys
String flyerToday([DateTime? now]) =>
    dayAt(atMs: (now ?? DateTime.now()).millisecondsSinceEpoch, timeZone: 'Europe/Berlin', dayStartMin: 0);

// ein Preis davon darf an die Liste
bool readsSurely(FlyerOffer offer) => offer.trust == FlyerTrust.sure || offer.trust == FlyerTrust.noVerdict;

// jede Sache der Liste fragt danach
final _names = Expando<String>();
String _nameOf(FlyerOffer offer) => _names[offer] ??= nameKey(name: '${offer.brand ?? ''} ${offer.name}');

FlyerFit fitOf(FlyerBook book, Grocery grocery, FlyerOffer offer) =>
    flyerFits(thing: grocery.name, offer: offer, said: book.said[(_nameOf(offer), grocery.id)]);

bool refused(FlyerBook book, Grocery grocery, FlyerOffer offer) => book.said[(_nameOf(offer), grocery.id)] == false;

// was zur Sache passt oder passen könnte, auch Unsicheres
List<FlyerMatch> matchesOf(FlyerBook book, Grocery grocery) => [
  for (final (:flyer, :offers) in book.flyers)
    for (final offer in offers)
      if (fitOf(book, grocery, offer) case final fit when fit != FlyerFit.no) (flyer: flyer, offer: offer, fit: fit),
];

// wann genau dieses Angebot gilt; null, wenn das Gedruckte nicht in den Zeitraum passt
FlyerDays? daysOf(Flyer flyer, FlyerOffer offer) => switch ((flyer.fromDay, flyer.untilDay)) {
  (final from?, final until?) => flyerOfferDays(
    offer: offer,
    flyer: FlyerDays(from: from, until: until),
  ),
  _ => null,
};

// ein Name nur einmal, auch wenn es ihn in zwei Größen gibt; ohne sicheren Preis hülfe die Antwort nichts
List<FlyerAsk> asksFor(String day, Grocery grocery, List<FlyerMatch> matches) {
  final asked = <String>{};
  bool counts(Flyer flyer, FlyerOffer offer) =>
      readsSurely(offer) &&
      // vor „Stimmt so“ fehlen die Tage vielleicht noch
      (flyer.sureAt == null || (daysOf(flyer, offer)?.until.compareTo(day) ?? -1) >= 0);
  return [
    for (final (:flyer, :offer, :fit) in matches)
      if (fit == FlyerFit.ask && counts(flyer, offer) && asked.add(_nameOf(offer))) (grocery: grocery, offer: offer),
  ];
}

// eine Sache kann zweimal dastehen, einmal in Gramm und einmal in Packungen
Iterable<Grocery> openThings(List<(ShopItem, Grocery)> list) => {
  for (final (row, g) in list)
    if (row.doneAt == null) g.id: g,
}.values;

extension FlyersDb on AppDb {
  // shop und Tage gelten nur, bis Mika „Stimmt so“ getippt hat
  Future<String?> saveFlyerRead(
    String? flyerId, {
    String? shop,
    String? fromDay,
    String? untilDay,
    required List<FlyerOffer> offers,
  }) => transaction(() async {
    final now = DateTime.now();
    final was = flyerId == null ? null : await _flyer(flyerId);
    // inzwischen gelöscht
    if (flyerId != null && was == null) return null;
    if (was == null && offers.isEmpty) return null;
    final id = was?.id ?? newId();
    final head = FlyersCompanion(
      shop: Value.absentIfNull(shop),
      shopKey: Value.absentIfNull(shop == null ? null : shopKey(shop: shop)),
      fromDay: Value.absentIfNull(fromDay),
      untilDay: Value.absentIfNull(untilDay),
      updatedAt: Value(now),
    );
    if (was == null) {
      await into(flyers).insert(head.copyWith(id: Value(id), createdAt: Value(now)));
    } else if (was.sureAt == null) {
      await (update(flyers)..where((f) => f.id.equals(id))).write(head);
    }
    for (final offer in offers) {
      await into(flyerOffers).insert(_rowOf(id, offer));
    }
    await _mergeOffers(id);
    return id;
  });

  // „Stimmt so“, auch später mit einem anderen Zeitraum; false, wenn der Prospekt inzwischen gelöscht ist
  Future<bool> confirmFlyer(String id, {required String shop, required String fromDay, required String untilDay}) =>
      transaction(() async {
        if (await _flyer(id) == null) return false;
        final now = DateTime.now();
        final key = shopKey(shop: shop);
        // derselbe Prospekt noch einmal eingelesen
        final twins =
            await (select(flyers)..where(
                  (f) =>
                      f.id.equals(id).not() &
                      f.sureAt.isNotNull() &
                      f.shopKey.equals(key) &
                      f.fromDay.equals(fromDay) &
                      f.untilDay.equals(untilDay),
                ))
                .get();
        for (final twin in twins) {
          await (update(
            flyerOffers,
          )..where((o) => o.flyerId.equals(twin.id))).write(FlyerOffersCompanion(flyerId: Value(id)));
          await (delete(flyers)..where((f) => f.id.equals(twin.id))).go();
        }
        await (update(flyers)..where((f) => f.id.equals(id))).write(
          FlyersCompanion(
            shop: Value(shop.trim()),
            shopKey: Value(key),
            fromDay: Value(fromDay),
            untilDay: Value(untilDay),
            sureAt: Value(now),
            updatedAt: Value(now),
          ),
        );
        if (twins.isNotEmpty) await _mergeOffers(id);
        return true;
      });

  // die Zeilen sind wirklich weg, „Rückgängig“ schreibt sie neu
  Future<Undo> dropFlyer(String id) => transaction(() async {
    final flyer = await _flyer(id);
    if (flyer == null) return () async {};
    final offers = await _offers(id).get();
    await _deleteFlyers([id]);
    return () => transaction(() async {
      await into(flyers).insert(flyer);
      for (final offer in offers) {
        await into(flyerOffers).insert(offer);
      }
    });
  });

  // noch ohne „Stimmt so“, der älteste zuerst
  Future<List<ReadFlyer>> waitingFlyers() => transaction(
    () async => _withOffers(
      await (select(flyers)
            ..where((f) => f.sureAt.isNull())
            ..orderBy([(f) => OrderingTerm.asc(f.id)]))
          .get(),
    ),
  );

  Future<ReadFlyer?> readFlyer(String id) =>
      transaction(() async => (await _withOffers([?await _flyer(id)])).firstOrNull);

  // was von der offenen Einkaufsliste drinsteht und was noch zu fragen ist, auch vor „Stimmt so“
  Future<FlyerOnList> flyerOnList(String id, {DateTime? now}) => transaction(() async {
    final read = await readFlyer(id);
    final found = <Grocery>[], unread = <Grocery>[], asks = <FlyerAsk>[];
    if (read == null) return (found: found, unread: unread, asks: asks, nothing: false);
    final book = (day: flyerToday(now), flyers: [read], said: await _flyerSaid());
    final open = openThings(await shoppingList());
    var nothing = open.isNotEmpty;
    for (final grocery in open) {
      final matches = matchesOf(book, grocery);
      if (matches.isNotEmpty) nothing = false;
      final same = [
        for (final m in matches)
          if (m.fit == FlyerFit.same) m.offer,
      ];
      if (same.isNotEmpty) {
        found.add(grocery);
        if (!same.any(readsSurely)) unread.add(grocery);
      }
      asks.addAll(asksFor(book.day, grocery, matches));
    }
    return (found: found, unread: unread, asks: asks, nothing: nothing);
  });

  // „Passt“ und „Passt nicht“
  Future<Undo> answerFit(String groceryId, FlyerOffer offer, {required bool fits}) => transaction(() async {
    final key = _nameOf(offer);
    final row = select(flyerNames)..where((n) => n.nameKey.equals(key) & n.groceryId.equals(groceryId));
    final was = await row.getSingleOrNull();
    final now = DateTime.now();
    final answer = FlyerNamesCompanion(fits: Value(fits), updatedAt: Value(now), deletedAt: const Value(null));
    final id = was?.id ?? newId();
    Future<void> write(FlyerNamesCompanion name) => (update(flyerNames)..where((n) => n.id.equals(id))).write(name);
    if (was == null) {
      await into(flyerNames).insert(answer.copyWith(id: Value(id), nameKey: Value(key), groceryId: Value(groceryId)));
    } else {
      await write(answer);
    }
    return () => transaction(() async {
      final now = await row.getSingleOrNull();
      if (now?.fits != fits || now?.deletedAt != null) return;
      final gone = Value(DateTime.now());
      await write(
        was == null
            ? FlyerNamesCompanion(deletedAt: gone, updatedAt: gone)
            : FlyerNamesCompanion(fits: Value(was.fits), deletedAt: Value(was.deletedAt), updatedAt: gone),
      );
    });
  });

  Future<void> forgetFit(String groceryId, FlyerOffer offer) {
    final gone = Value(DateTime.now());
    return (update(flyerNames)
          ..where((n) => n.nameKey.equals(_nameOf(offer)) & n.groceryId.equals(groceryId) & n.deletedAt.isNull()))
        .write(FlyerNamesCompanion(deletedAt: gone, updatedAt: gone));
  }

  Future<FlyerBook> flyerBook({DateTime? now}) => transaction(() async {
    final day = flyerToday(now);
    await dropOldFlyers(now: now);
    final sure = select(flyers)
      ..where((f) => f.sureAt.isNotNull())
      ..orderBy([(f) => OrderingTerm.asc(f.untilDay), (f) => OrderingTerm.asc(f.id)]);
    return (day: day, flyers: await _withOffers(await sure.get()), said: await _flyerSaid());
  });

  // ohne „Stimmt so“ bleibt einer liegen, bis Mika ihn bestätigt oder löscht
  Future<void> dropOldFlyers({DateTime? now}) => transaction(() async {
    final old = select(flyers)..where((f) => f.sureAt.isNotNull() & f.untilDay.isSmallerThanValue(flyerToday(now)));
    final ids = [for (final f in await old.get()) f.id];
    // sonst meldete sich foodChanges bei jedem Laden
    if (ids.isNotEmpty) await _deleteFlyers(ids);
  });

  Future<Flyer?> _flyer(String id) => (select(flyers)..where((f) => f.id.equals(id))).getSingleOrNull();

  SimpleSelectStatement<$FlyerOffersTable, FlyerOfferRow> _offers(String id) => select(flyerOffers)
    ..where((o) => o.flyerId.equals(id))
    ..orderBy([(o) => OrderingTerm.asc(o.id)]);

  Future<List<ReadFlyer>> _withOffers(List<Flyer> read) async => [
    for (final flyer in read) (flyer: flyer, offers: [for (final o in await _offers(flyer.id).get()) _offerOf(o)]),
  ];

  Future<void> _deleteFlyers(List<String> ids) async {
    await (delete(flyerOffers)..where((o) => o.flyerId.isIn(ids))).go();
    await (delete(flyers)..where((f) => f.id.isIn(ids))).go();
  }

  Future<Map<(String, String), bool>> _flyerSaid() async => {
    for (final n in await (select(flyerNames)..where((n) => n.deletedAt.isNull())).get())
      (n.nameKey, n.groceryId): n.fits,
  };

  Future<void> _mergeOffers(String id) async {
    final rows = await _offers(id).get();
    final kept = {
      for (final k in flyerMerge(offers: [for (final o in rows) _offerOf(o)])) k.index: k.trust,
    };
    for (final (i, row) in rows.indexed) {
      final trust = kept[i];
      if (trust == row.trust) continue;
      if (trust == null) {
        await delete(flyerOffers).delete(row);
      } else {
        await update(flyerOffers).replace(row.copyWith(trust: trust));
      }
    }
  }
}

String? _monthDay(DayMonth? printed) =>
    printed == null ? null : '${'${printed.month}'.padLeft(2, '0')}-${'${printed.day}'.padLeft(2, '0')}';

DayMonth? _printed(String? monthDay) => monthDay == null
    ? null
    : DayMonth(day: int.parse(monthDay.substring(3)), month: int.parse(monthDay.substring(0, 2)));

FlyerOfferRow _rowOf(String flyerId, FlyerOffer offer) => FlyerOfferRow(
  id: newId(),
  flyerId: flyerId,
  raw: offer.raw,
  brand: offer.brand,
  name: offer.name,
  also: offer.also,
  cents: offer.cents,
  cardCents: offer.cardCents,
  forPacks: offer.forPacks,
  minPacks: offer.minPacks,
  per: offer.per,
  size: offer.size,
  unit: offer.unit,
  trust: offer.trust,
  fromDay: _monthDay(offer.from),
  untilDay: _monthDay(offer.until),
  fromWeekday: offer.fromWeekday,
);

FlyerOffer _offerOf(FlyerOfferRow row) => FlyerOffer(
  raw: row.raw,
  brand: row.brand,
  name: row.name,
  also: row.also,
  cents: row.cents,
  cardCents: row.cardCents,
  forPacks: row.forPacks,
  minPacks: row.minPacks,
  per: row.per,
  size: row.size,
  unit: row.unit,
  trust: row.trust,
  from: _printed(row.fromDay),
  until: _printed(row.untilDay),
  fromWeekday: row.fromWeekday,
);
