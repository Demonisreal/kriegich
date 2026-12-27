import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/flyers.dart';
import 'package:schritt/src/rust/api/flyer.dart';
import 'package:schritt/src/rust/api/food.dart' show FoodUnit;
import 'package:schritt/src/rust/frb_generated.dart';

import 'fakes.dart';

FlyerOffer butter({
  int? cents = 149,
  double? size = 250,
  FlyerTrust trust = FlyerTrust.sure,
  String? brand = 'Kerrygold',
  DayMonth? from,
  DayMonth? until,
}) => FlyerOffer(
  raw: 'Kerrygold Original Irische Butter',
  brand: brand,
  name: 'Butter',
  cents: cents,
  forPacks: 1,
  minPacks: 1,
  per: FlyerPer.pack,
  size: size,
  unit: size == null ? null : FoodUnit.g,
  trust: trust,
  from: from,
  until: until,
);

const gouda = FlyerOffer(
  raw: 'Gouda jung',
  name: 'Gouda',
  also: 'Käse',
  cents: 129,
  forPacks: 1,
  minPacks: 1,
  per: FlyerPer.g100,
  trust: FlyerTrust.sure,
  until: DayMonth(day: 31, month: 12),
  fromWeekday: FlyerWeekday.tuesday,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    rootBundle.clear();
    db = await bareDb();
    await db.savePrefs(const SettingsCompanion(foodOn: Value(true), pricesOn: Value(true)));
  });
  tearDown(() => db.close());

  final christmas = DateTime.utc(2026, 12, 26, 11);

  Future<Grocery> listed(String name) async {
    await db.putOnList([(name: name, amount: null, unit: null, kind: GroceryKind.food, line: null)]);
    return (await db.liveGroceries()).firstWhere((g) => g.name == name);
  }

  Future<String> sure(List<FlyerOffer> offers, {String from = '2026-12-28', String until = '2027-01-02'}) async {
    final id = (await db.saveFlyerRead(null, offers: offers))!;
    await db.confirmFlyer(id, shop: 'Edeka', fromDay: from, untilDay: until);
    return id;
  }

  test('nach jeder Anfrage steht alles da, jedes Feld wie gelesen', () async {
    final offer = butter(from: const DayMonth(day: 3, month: 1));
    final id = (await db.saveFlyerRead(null, shop: 'Edeka', offers: [offer]))!;
    expect(await db.saveFlyerRead(id, fromDay: '2026-12-28', untilDay: '2027-01-02', offers: [gouda]), id);
    final (:flyer, :offers) = (await db.waitingFlyers()).single;
    expect((flyer.shop, flyer.shopKey, flyer.sureAt), ('Edeka', 'EDEKA', null));
    expect((flyer.fromDay, flyer.untilDay), ('2026-12-28', '2027-01-02'));
    expect(offers, [offer, gouda]);
    expect((await db.flyerBook(now: christmas)).flyers, isEmpty);
  });

  test('ohne Angebot entsteht kein Prospekt, in einen gelöschten kommt nichts mehr', () async {
    expect(await db.saveFlyerRead(null, shop: 'Edeka', offers: []), isNull);
    expect(await db.waitingFlyers(), isEmpty);
    final id = (await db.saveFlyerRead(null, offers: [gouda]))!;
    await db.dropFlyer(id);
    expect(await db.saveFlyerRead(id, offers: [butter()]), isNull);
    expect(await db.select(db.flyerOffers).get(), isEmpty);
  });

  test('doppelt Gelesenes steht einmal da, zwei Preise machen es unsicher und das bleibt so', () async {
    final id = (await db.saveFlyerRead(null, offers: [butter(size: null)]))!;
    await db.saveFlyerRead(id, offers: [butter()]);
    expect((await db.readFlyer(id))!.offers, [butter()]);
    await db.saveFlyerRead(id, offers: [butter(cents: 199)]);
    expect([for (final o in (await db.readFlyer(id))!.offers) o.trust], [FlyerTrust.torn]);
    await db.saveFlyerRead(id, offers: [butter()]);
    expect([for (final o in (await db.readFlyer(id))!.offers) o.trust], [FlyerTrust.torn]);
  });

  test('„Stimmt so“ gilt vor allem, was später noch gelesen wird', () async {
    final id = await sure([butter()]);
    await db.saveFlyerRead(id, shop: 'Rewe', fromDay: '2026-12-21', untilDay: '2026-12-26', offers: [gouda]);
    final (:flyer, :offers) = (await db.flyerBook(now: christmas)).flyers.single;
    expect((flyer.shop, flyer.fromDay, flyer.untilDay), ('Edeka', '2026-12-28', '2027-01-02'));
    expect(offers, hasLength(2));
    expect(await db.waitingFlyers(), isEmpty);
  });

  test('derselbe Prospekt noch einmal kommt zum ersten dazu, die neue id bleibt', () async {
    await sure([butter()]);
    final again = await sure([butter(), gouda]);
    final (:flyer, :offers) = (await db.flyerBook(now: christmas)).flyers.single;
    expect(flyer.id, again);
    expect(offers, unorderedEquals([butter(), gouda]));
    await sure([butter()], from: '2027-01-04', until: '2027-01-09');
    expect((await db.flyerBook(now: christmas)).flyers, hasLength(2));
  });

  test('am Tag nach dem letzten ist er weg, nach der Uhr in Berlin', () async {
    // auf dem Handy ist es in Tokio schon acht Stunden später
    await db.savePrefs(const SettingsCompanion(timeZone: Value('Asia/Tokyo')));
    await sure([butter()]);
    final waiting = await db.saveFlyerRead(null, untilDay: '2026-12-19', offers: [gouda]);
    expect((await db.flyerBook(now: DateTime.utc(2027, 1, 2, 22, 59))).flyers, hasLength(1));
    expect((await db.flyerBook(now: DateTime.utc(2027, 1, 2, 23))).flyers, isEmpty);
    expect([for (final f in await db.select(db.flyers).get()) f.id], [waiting]);
    expect(await db.select(db.flyerOffers).get(), hasLength(1));
  });

  test('gelöscht heißt weg, „Rückgängig“ holt alles zurück', () async {
    final id = await sure([butter(), gouda]);
    final was = await db.readFlyer(id);
    final undo = await db.dropFlyer(id);
    expect(await db.select(db.flyers).get(), isEmpty);
    expect(await db.select(db.flyerOffers).get(), isEmpty);
    await undo();
    final back = await db.readFlyer(id);
    expect(back!.flyer, was!.flyer);
    expect(back.offers, was.offers);
  });

  test('gefragt wird einmal, die Antwort lässt sich zurücknehmen', () async {
    final cheese = await listed('Käse');
    await listed('Butter');
    await listed('Zahnpasta');
    final id = (await db.saveFlyerRead(
      null,
      offers: [
        butter(cents: null, trust: FlyerTrust.unsure),
        gouda,
      ],
    ))!;
    final list = await db.flyerOnList(id);
    expect([for (final g in list.found) g.name], ['Butter']);
    expect([for (final g in list.unread) g.name], ['Butter']);
    expect([for (final a in list.asks) (a.grocery.name, a.offer.raw)], [('Käse', 'Gouda jung')]);

    final undo = await db.answerFit(cheese.id, gouda, fits: true);
    final passed = await db.flyerOnList(id);
    expect([for (final g in passed.found) g.name], unorderedEquals(['Butter', 'Käse']));
    expect(passed.asks, isEmpty);
    await undo();
    expect((await db.flyerOnList(id)).asks, hasLength(1));

    // die neue Antwort belebt dieselbe Zeile wieder
    await db.answerFit(cheese.id, gouda, fits: false);
    final no = await db.flyerOnList(id);
    expect((no.found.length, no.asks.length), (1, 0));
    expect((await db.select(db.flyerNames).getSingle()).deletedAt, isNull);
  });

  test('zweimal auf der Liste, einmal gefragt', () async {
    final cheese = await listed('Käse');
    await db.putOnList([(name: 'Käse', amount: 200, unit: FoodUnit.g, kind: GroceryKind.food, line: null)]);
    expect([for (final (_, g) in await db.shoppingList()) g.id], [cheese.id, cheese.id]);
    final id = (await db.saveFlyerRead(null, offers: [gouda]))!;
    expect((await db.flyerOnList(id)).asks, hasLength(1));
  });

  test('ein altes „Rückgängig“ lässt eine neuere Antwort stehen', () async {
    final cheese = await listed('Käse');
    final old = await db.answerFit(cheese.id, gouda, fits: true);
    final undo = await db.answerFit(cheese.id, gouda, fits: false);
    await old();
    final now = await db.select(db.flyerNames).getSingle();
    expect((now.fits, now.deletedAt), (false, null));
    await undo();
    expect((await db.select(db.flyerNames).getSingle()).fits, isTrue);
  });

  test('zurückgenommen wird wieder gefragt', () async {
    final cheese = await listed('Käse');
    final id = (await db.saveFlyerRead(null, offers: [gouda]))!;
    await db.answerFit(cheese.id, gouda, fits: false);
    expect((await db.flyerOnList(id)).asks, isEmpty);
    await db.forgetFit(cheese.id, gouda);
    expect((await db.flyerOnList(id)).asks, hasLength(1));
  });

  test('„nichts dabei“ nur mit Prospekt und offener Liste', () async {
    final id = (await db.saveFlyerRead(null, offers: [gouda]))!;
    Future<bool> nothing() async => (await db.flyerOnList(id)).nothing;
    expect(await nothing(), isFalse);
    await listed('Zahnpasta');
    expect(await nothing(), isTrue);
    final row = (await db.shoppingList()).single.$1.id;
    await db.tickItem(row, done: true);
    expect(await nothing(), isFalse);
    await db.tickItem(row, done: false);
    await db.dropFlyer(id);
    expect(await nothing(), isFalse);
  });
}
