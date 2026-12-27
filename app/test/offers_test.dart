import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/flyers.dart';
import 'package:schritt/data/shops.dart';
import 'package:schritt/features/food/in_shop_screen.dart';
import 'package:schritt/features/food/shopping_screen.dart';
import 'package:schritt/features/prices/flyer_card.dart';
import 'package:schritt/features/prices/offers.dart';
import 'package:schritt/features/prices/prices.dart';
import 'package:schritt/features/prices/prices_screen.dart';
import 'package:schritt/features/prices/thing_prices.dart';
import 'package:schritt/features/today/today.dart' show daysBefore;
import 'package:schritt/src/rust/api/flyer.dart';
import 'package:schritt/src/rust/api/food.dart' show FoodUnit;
import 'package:schritt/src/rust/api/receipt.dart' show LineKind, shopKey;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'keystore.dart';
import 'pictures.dart';

FlyerOffer offer(
  String raw,
  String name, {
  String? also,
  int? cents,
  int? card,
  int forPacks = 1,
  int minPacks = 1,
  FlyerPer per = FlyerPer.pack,
  double? size,
  FlyerTrust trust = FlyerTrust.sure,
  FlyerWeekday? weekday,
}) => FlyerOffer(
  raw: raw,
  name: name,
  also: also,
  cents: cents,
  cardCents: card,
  forPacks: forPacks,
  minPacks: minPacks,
  per: per,
  size: size,
  unit: size == null ? null : FoodUnit.g,
  trust: trust,
  fromWeekday: weekday,
);

final butter = offer('Kerrygold Original Irische Butter', 'Butter', cents: 149, size: 250);

String plain(String text) => text.replaceAll('\u00a0', ' ');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DatedDb db;
  late Keystore store;
  // ein Montag, der Prospekt gilt bis Samstag
  const day = '2026-12-28';
  DateTime now() => DateTime.utc(2026, 12, 28, 11);

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });
  setUp(() async {
    rootBundle.clear();
    store = Keystore()..plugIn();
    db = await dbOn(day);
    await db.savePrefs(const SettingsCompanion(foodOn: Value(true), pricesOn: Value(true), shopOn: Value(true)));
  });
  tearDown(() async {
    store.unplug();
    await db.close();
  });

  Future<void> listed(List<(String, double?)> names) => db.putOnList([
    for (final (name, packs) in names)
      (name: name, amount: packs, unit: packs == null ? null : FoodUnit.pack, kind: GroceryKind.food, line: null),
  ]);

  Future<Grocery> food(String name) async => (await db.liveGroceries()).firstWhere((g) => g.name == name);

  Future<String> flyer(
    List<FlyerOffer> offers, {
    String shop = 'Edeka',
    String from = day,
    String until = '2027-01-02',
  }) async {
    final id = (await db.saveFlyerRead(null, offers: offers))!;
    await db.confirmFlyer(id, shop: shop, fromDay: from, untilDay: until);
    return id;
  }

  Future<void> bought(String shop, int cents, List<int> ago) async {
    final id = (await food('Butter')).id;
    for (final n in ago) {
      final bill = newId();
      await db
          .into(db.receipts)
          .insert(
            ReceiptsCompanion.insert(
              id: bill,
              shop: shop,
              shopKey: shopKey(shop: shop),
              day: daysBefore(day, n),
              totalCents: cents,
              updatedAt: now(),
            ),
          );
      await db
          .into(db.receiptLines)
          .insert(
            ReceiptLinesCompanion.insert(
              id: newId(),
              receiptId: bill,
              position: 0,
              raw: 'BUTTER 250G',
              kind: LineKind.goods,
              groceryId: Value(id),
              cents: cents,
              updatedAt: now(),
            ),
          );
    }
  }

  Future<void> usual() async {
    await bought('Rewe', 229, [3, 10, 20, 30]);
    await bought('Aldi', 199, [5, 15]);
  }

  // was an der Liste steht, je Sache Angebot und Urteil
  Future<Map<String, (String, String?)>> onList() async {
    final known = await loadOffers(db, now());
    if (known == null) return const {};
    final list = await db.shoppingList();
    final offers = listOffers(known, list);
    return {
      for (final (row, g) in list)
        if (offers[row.id] case final one?)
          g.name: (
            plain(offerText(one, known.book.day)),
            switch (worthText(known.prices, one.worth)) {
              final worth? => plain(worth),
              null => null,
            },
          ),
    };
  }

  group('Zeile an der Liste', () {
    test('gedruckter Name, Preis mit Bezug, Laden und letzter Tag', () async {
      await listed([('Butter', 3), ('Hackfleisch', null), ('Gouda', null), ('Nudeln', 2), ('Joghurt', 3)]);
      await flyer([
        butter,
        offer('Rinderhackfleisch', 'Hackfleisch', cents: 1290, per: FlyerPer.kilo),
        offer('Gouda jung', 'Gouda', cents: 129, per: FlyerPer.g100),
        offer('Hartweizennudeln', 'Nudeln', cents: 149, minPacks: 2, size: 500),
        offer('Joghurt mild', 'Joghurt', cents: 500, forPacks: 3, size: 500),
      ]);
      expect((await onList()).map((name, line) => MapEntry(name, line.$1)), {
        'Butter': 'Kerrygold Original Irische Butter, 1,49 € bei Edeka bis Samstag',
        'Hackfleisch': 'Rinderhackfleisch, 12,90 € je Kilo bei Edeka bis Samstag',
        'Gouda': 'Gouda jung, 1,29 € je 100 g bei Edeka bis Samstag',
        'Nudeln': 'Hartweizennudeln, ab 2 Stück je 1,49 € bei Edeka bis Samstag',
        'Joghurt': 'Joghurt mild, 3 für 5,00 € bei Edeka bis Samstag',
      });
    });

    test('mit App stehen beide Preise da, sonst nur der eine', () async {
      await listed([('Butter', null), ('Milch', null)]);
      await flyer([
        offer('Irische Butter', 'Butter', cents: 179, card: 149, size: 250),
        offer('Frische Milch', 'Milch', card: 99),
      ]);
      expect((await onList()).values.map((l) => l.$1), [
        'Irische Butter, 1,79 € bei Edeka bis Samstag, mit App 1,49 €',
        'Frische Milch, mit App 0,99 € bei Edeka bis Samstag',
      ]);
    });

    test('ab 2 Stück und „3 für 5 €“ fehlen bei einer Packung', () async {
      await listed([('Nudeln', null), ('Joghurt', 2)]);
      await flyer([
        offer('Hartweizennudeln', 'Nudeln', cents: 149, minPacks: 2),
        offer('Joghurt mild', 'Joghurt', cents: 500, forPacks: 3),
      ]);
      expect(await onList(), isEmpty);
    });

    test('Kommendes sagt ab wann, heute heißt heute, sonst steht das Datum da', () async {
      await listed([('Butter', null), ('Milch', null), ('Quark', null), ('Senf', null)]);
      await flyer([butter], from: '2026-12-31');
      await flyer([offer('Frische Milch', 'Milch', cents: 99)], from: '2026-12-22', until: day);
      await flyer([offer('Speisequark', 'Quark', cents: 89)], until: '2027-01-09');
      await flyer([offer('Senf scharf', 'Senf', cents: 79)], from: '2027-01-04', until: '2027-01-09');
      expect((await onList()).values.map((l) => l.$1), [
        'Kerrygold Original Irische Butter, ab Donnerstag 1,49 € bei Edeka',
        'Frische Milch, 0,99 € bei Edeka bis heute',
        'Speisequark, 0,89 € bei Edeka bis 9. Januar',
        'Senf scharf, ab 4. Januar 0,79 € bei Edeka',
      ]);
    });

    test('Unsicheres, Unpassendes, Abgehaktes und Vorbeies fehlen', () async {
      await listed([('Butter', null), ('Käse', null), ('Milch', null), ('Quark', null)]);
      await db.tickItem((await db.shoppingList()).firstWhere((r) => r.$2.name == 'Milch').$1.id, done: true);
      await flyer([
        offer('Butter angeschnitten', 'Butter', cents: 19, trust: FlyerTrust.unsure),
        offer('Kräuterbutter', 'Kräuterbutter', cents: 99),
        offer('Gouda jung', 'Gouda', also: 'Käse', cents: 129, per: FlyerPer.g100),
        offer('Frische Milch', 'Milch', cents: 99),
        // „ab Montag“ gibt es in einem Zeitraum von zwei Wochen zweimal
        offer('Speisequark', 'Quark', cents: 89, weekday: FlyerWeekday.monday),
      ], until: '2027-01-09');
      await flyer([butter], from: '2026-12-21', until: '2026-12-27');
      expect(await onList(), isEmpty);
    });

    test('mehrere Läden: der übliche zuerst, sonst der frühere letzte Tag', () async {
      await listed([('Butter', null)]);
      await flyer([butter], shop: 'Lidl', until: '2026-12-30');
      await flyer([butter]);
      expect((await onList())['Butter']!.$1, endsWith('bei Lidl bis Mittwoch'));
      await bought('Edeka', 229, [3, 10, 20]);
      expect((await onList())['Butter']!.$1, endsWith('bei Edeka bis Samstag'));
    });

    for (final (cents, size, worth) in [
      (149, 250.0, 'Billiger als sonst, meistens 1,99 € bei Aldi.'),
      (189, 250.0, 'Etwa so viel wie bei Aldi, meistens 1,99 €.'),
      (219, 250.0, 'Meistens kostet das weniger, 1,99 € bei Aldi.'),
      (139, 200.0, 'Billiger als sonst, meistens 1,99 € bei Aldi, auf die gleiche Menge gerechnet.'),
      (299, 500.0, null),
      (49, 250.0, null),
    ]) {
      test('$cents Cent für ${size.round()} g: ${worth ?? 'kein Urteil'}', () async {
        await listed([('Butter', null)]);
        await usual();
        await flyer([offer('Irische Butter', 'Butter', cents: cents, size: size)]);
        expect((await onList())['Butter']!.$2, worth);
      });
    }
  });

  Future<void> show(WidgetTester tester, Widget page, {double scale = 1, Brightness look = Brightness.light}) async {
    tester.view.physicalSize = Size(1080, scale > 1 ? 9000 : 4800);
    tester.view.devicePixelRatio = 3;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        debugShowCheckedModeBanner: false,
        theme: buildTheme(look),
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: page,
      ),
    );
    await settled(tester, db);
    await settled(tester, db);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await settled(tester, db);
    await settled(tester, db);
  }

  Finder line(String text) => find.byWidgetPredicate((w) => w is Text && w.data != null && plain(w.data!) == text);
  Finder has(String text) => find.byWidgetPredicate((w) => w is Text && plain(w.data ?? '').contains(text));
  Finder spoken(String text) => find.bySemanticsLabel(RegExp('^${RegExp.escape(text).replaceAll(' ', '[ \u00a0]')}'));

  List<String> words(WidgetTester tester) => [for (final t in tester.widgetList<Text>(find.byType(Text))) t.data ?? ''];

  // die Seite soll Mika nicht werben
  void calm(WidgetTester tester) {
    for (final text in words(tester)) {
      expect(text.toLowerCase(), isNot(matches(RegExp('spar|nur noch|schnell|%'))), reason: text);
    }
  }

  final many = [
    offer('Kerrygold Original Irische Butter', 'Butter', cents: 179, card: 149, size: 250),
    offer('Rinderhackfleisch', 'Hackfleisch', cents: 1290, per: FlyerPer.kilo),
    offer('Hartweizennudeln', 'Nudeln', cents: 149, minPacks: 2, size: 500),
    offer('Joghurt mild', 'Joghurt', cents: 500, forPacks: 3, size: 500),
    offer('Gouda jung', 'Gouda', also: 'Käse', cents: 129, per: FlyerPer.g100),
    offer('Speisequark', 'Quark', trust: FlyerTrust.unsure, cents: 12),
  ];
  Future<void> manyListed() =>
      listed([('Butter', null), ('Hackfleisch', null), ('Nudeln', 2), ('Joghurt', 3), ('Käse', null), ('Quark', null)]);

  for (final (name, scale, look) in [
    ('hell', 1.0, Brightness.light),
    ('dunkel', 1.0, Brightness.dark),
    ('200', 2.0, Brightness.light),
  ]) {
    testWidgets('Einkaufsliste, $name', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(() async {
        await manyListed();
        await usual();
        await flyer(many);
      });
      await show(
        tester,
        ShoppingScreen(db: db, now: now),
        scale: scale,
        look: look,
      );
      expect(line('Kerrygold Original Irische Butter, 1,79 € bei Edeka bis Samstag, mit App 1,49 €'), findsOneWidget);
      expect(line('Billiger als sonst, meistens 1,99 € bei Aldi.'), findsOneWidget);
      for (final price in ['12,90 € je Kilo', 'ab 2 Stück je 1,49 €', '3 für 5,00 €']) {
        expect(has(price), findsOneWidget, reason: price);
      }
      expect(has('Gouda'), findsNothing);
      expect(has('0,12'), findsNothing);
      expect(
        spoken(
          'Butter, im Angebot: Kerrygold Original Irische Butter, 1 Euro 79 bei Edeka bis Samstag, mit App 1 Euro 49',
        ),
        findsOneWidget,
      );
      calm(tester);
      expect(tester.takeException(), isNull);
      await takePicture(tester, 'liste-$name');
      semantics.dispose();
    });

    testWidgets('Seite „Preise“, $name', (tester) async {
      await tester.runAsync(() async {
        await manyListed();
        await usual();
        await flyer(many);
        await flyer(
          [offer('Shampoo mild', 'Shampoo', cents: 149)],
          shop: 'Rossmann',
          from: '2027-01-04',
          until: '2027-01-09',
        );
        await db.saveFlyerRead(null, shop: 'Lidl', offers: [butter]);
      });
      await show(
        tester,
        PricesScreen(db: db, now: now),
        scale: scale,
        look: look,
      );
      expect(line('Edeka bis Samstag, 4 Sachen von deiner Liste'), findsOneWidget);
      expect(line('Rossmann ab 4. Januar'), findsOneWidget);
      expect(line('Quark steht im Prospekt von Edeka. Den Preis konnte ich nicht sicher lesen.'), findsOneWidget);
      expect(line('Ein Prospekt wartet noch.'), findsOneWidget);
      expect(line('Ist „Gouda jung“ für dich Käse?'), findsOneWidget);
      calm(tester);
      expect(tester.takeException(), isNull);
      await takePicture(tester, 'preise-$name');
    });

    testWidgets('Blatt einer Sache, $name', (tester) async {
      await tester.runAsync(() async {
        await manyListed();
        await usual();
        await flyer(many);
        await flyer(
          [offer('Deutsche Markenbutter', 'Butter', cents: 299, size: 500)],
          shop: 'Lidl',
          until: '2027-01-09',
        );
      });
      await show(
        tester,
        ShoppingScreen(db: db, now: now),
        scale: scale,
        look: look,
      );
      await tap(tester, has('mit App 1,49 €'));
      expect(find.byType(ThingPrices), findsOneWidget);
      expect(line('1,79 € bei Edeka bis Samstag, mit App 1,49 €'), findsOneWidget);
      expect(line('250 g, 7,16 € je Kilo'), findsOneWidget);
      expect(line('Den kleineren Preis gibt es nur mit App, Karte oder Coupon.'), findsOneWidget);
      expect(line('Ob das billiger ist, weiß ich nicht. Sonst kaufst du eine andere Größe.'), findsOneWidget);
      calm(tester);
      expect(tester.takeException(), isNull);
      await takePicture(tester, 'blatt-$name');
    });
  }

  testWidgets('im Blatt stehen auch Preise mit Bezug und solche ab mehreren Packungen', (tester) async {
    await tester.runAsync(() async {
      await listed([('Hackfleisch', null), ('Nudeln', null), ('Joghurt', null)]);
      await flyer(many);
    });
    for (final (name, price) in [
      ('Hackfleisch', '12,90 € je Kilo bei Edeka bis Samstag'),
      ('Nudeln', 'ab 2 Stück je 1,49 € bei Edeka bis Samstag'),
      ('Joghurt', '3 für 5,00 € bei Edeka bis Samstag'),
    ]) {
      final g = (await tester.runAsync(() => food(name)))!;
      await show(
        tester,
        Scaffold(
          body: ThingPrices(db: db, food: g, now: now),
        ),
      );
      expect(line(price), findsOneWidget, reason: name);
    }
  });

  testWidgets('TalkBack kann die Angebotszeile öffnen', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.runAsync(() async {
      await listed([('Butter', null)]);
      await flyer([butter]);
    });
    await show(tester, ShoppingScreen(db: db, now: now));
    tester.semantics.tap(find.semantics.byLabel(RegExp('^Butter, im Angebot')));
    await settled(tester, db);
    await settled(tester, db);
    expect(find.byType(ThingPrices), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('nach dem Blatt bleibt die Tastatur zu', (tester) async {
    await tester.runAsync(() async {
      await listed([('Butter', null)]);
      await flyer([butter]);
    });
    await show(tester, ShoppingScreen(db: db, now: now));
    await tester.showKeyboard(find.byType(TextField));
    await tap(tester, has('bei Edeka'));
    expect(find.byType(ThingPrices), findsOneWidget);
    Navigator.pop(tester.element(find.byType(ThingPrices)));
    await settled(tester, db);
    expect(tester.testTextInput.isVisible, isFalse);
  });

  testWidgets('„Passt nicht“ im Blatt nimmt die Zeile von der Liste, „Rückgängig“ bringt sie wieder', (tester) async {
    await tester.runAsync(() async {
      await listed([('Butter', null)]);
      await flyer([butter]);
    });
    await show(tester, ShoppingScreen(db: db, now: now));
    await tap(tester, has('bei Edeka'));
    await tap(tester, find.text('Passt nicht'));
    expect(find.text('Rückgängig'), findsOneWidget);
    expect((await tester.runAsync(onList))!, isEmpty);
    await tap(tester, find.text('Rückgängig'));
    expect((await tester.runAsync(onList))!, hasLength(1));
  });

  testWidgets('ein altes „Passt nicht“ steht im Blatt ganz unten und lässt sich dort zurücknehmen', (tester) async {
    final g = (await tester.runAsync(() async {
      await listed([('Butter', null)]);
      await usual();
      await flyer([
        butter,
        offer('Deutsche Markenbutter', 'Markenbutter', cents: 139, size: 250),
        offer('Butter angeschnitten', 'Butterrest', cents: 19, trust: FlyerTrust.unsure),
      ]);
      await flyer([offer('Bergbutter', 'Bergbutter', cents: 159)], from: '2026-12-21', until: '2026-12-27');
      final g = await food('Butter');
      for (final o in [butter, offer('', 'Butterrest'), offer('', 'Bergbutter')]) {
        await db.answerFit(g.id, o, fits: false);
      }
      return g;
    }))!;
    await show(
      tester,
      Scaffold(
        body: ThingPrices(db: db, food: g, now: now),
      ),
    );
    // Unsicheres und Vorbeies kommt auch hier nicht vor
    expect(find.text('Rückgängig'), findsOneWidget);
    expect(find.text('Angebote'), findsNothing);
    double top(Finder f) => tester.getTopLeft(f).dy;
    expect(top(line('Kerrygold Original Irische Butter')), greaterThan(top(has('Rewe'))));
    await takePicture(tester, 'blatt-abgelehnt');
    await tap(tester, find.text('Rückgängig'));
    expect(find.text('Rückgängig'), findsNothing);
    expect(find.text('Angebote'), findsOneWidget);
    expect((await tester.runAsync(onList))!, hasLength(1));
  });

  testWidgets('eine Antwort auf „Preise“ gilt sofort, höchstens drei Fragen', (tester) async {
    await tester.runAsync(() async {
      await listed([('Käse', null)]);
      await flyer([
        for (final name in ['Gouda', 'Emmentaler', 'Edamer', 'Tilsiter'])
          offer('$name jung', name, also: 'Käse', cents: 129, per: FlyerPer.g100),
      ]);
    });
    await show(tester, PricesScreen(db: db, now: now));
    expect(find.text('Passt'), findsNWidgets(3));
    expect(line('Edeka bis Samstag'), findsOneWidget);
    await tap(tester, find.text('Passt').first);
    expect(find.text('Passt'), findsNWidgets(2));
    expect(line('Edeka bis Samstag, 1 Sache von deiner Liste'), findsOneWidget);
    await tap(tester, find.text('Rückgängig'));
    expect(find.text('Passt'), findsNWidgets(3));
  });

  testWidgets('Prospekt löschen liegt hinter „Mehr“ und lässt sich zurücknehmen', (tester) async {
    await tester.runAsync(() async {
      await listed([('Senf', null)]);
      await flyer([butter]);
    });
    await show(tester, PricesScreen(db: db, now: now));
    expect(line('Von deiner Liste ist hier nichts dabei.'), findsOneWidget);
    expect(find.text('Prospekt löschen'), findsNothing);
    await tap(tester, find.text('Mehr'));
    await tap(tester, find.text('Prospekt löschen'));
    expect(find.text('Angebote'), findsNothing);
    await tap(tester, find.text('Rückgängig'));
    expect(line('Edeka bis Samstag'), findsOneWidget);
  });

  testWidgets('die Karte ohne Prospekt sagt, wie es geht, ein wartender lässt sich ansehen', (tester) async {
    final seen = <String>[];
    Future<void> card() async {
      final offers = (await tester.runAsync(() => offersCard(db, now())))!;
      await show(
        tester,
        Scaffold(
          body: FlyerCard(db: db, offers: offers, onRead: () => seen.add('neu'), onLook: seen.add),
        ),
      );
    }

    await card();
    expect(line(flyerHint), findsOneWidget);
    await tap(tester, find.text('Prospekt einlesen'));
    final id = (await tester.runAsync(() => db.saveFlyerRead(null, shop: 'Edeka', offers: [butter])))!;
    await card();
    expect(line(flyerHint), findsNothing);
    await tap(tester, find.text('Ansehen'));
    expect(seen, ['neu', id]);
    await takePicture(tester, 'karte-wartet');
  });

  testWidgets('„nichts dabei“ steht nicht da, wenn etwas Unsicheres passen könnte', (tester) async {
    late String id;
    await tester.runAsync(() async {
      await listed([('Käse', null)]);
      id = await flyer([offer('Gouda jung', 'Gouda', also: 'Käse', cents: 129, trust: FlyerTrust.unsure)]);
    });
    await show(tester, PricesScreen(db: db, now: now));
    expect(line('Edeka bis Samstag'), findsOneWidget);
    expect(has('nichts dabei'), findsNothing);
    final read = (await tester.runAsync(() => db.flyerOnList(id)))!;
    expect(read.asks, isEmpty);
    expect(read.nothing, isFalse);
  });

  group('Im Laden', () {
    Future<void> enter(WidgetTester tester, String name, {double scale = 1, Brightness look = Brightness.light}) async {
      final shop = (await tester.runAsync(() => db.enterShop(name, DateTime.now())))!;
      await show(
        tester,
        InShopScreen(db: db, shop: shop, now: now),
        scale: scale,
        look: look,
      );
    }

    for (final (name, scale, look) in [
      ('hell', 1.0, Brightness.light),
      ('dunkel', 1.0, Brightness.dark),
      ('200', 2.0, Brightness.light),
    ]) {
      testWidgets('nur Angebote von hier, die heute gelten, $name', (tester) async {
        final semantics = tester.ensureSemantics();
        await tester.runAsync(() async {
          await manyListed();
          await flyer(many);
          await flyer([offer('Deutsche Markenbutter', 'Butter', cents: 139)], shop: 'Lidl');
          await flyer([offer('Bergbutter', 'Butter', cents: 159)], from: '2026-12-31');
        });
        await enter(tester, 'Edeka', scale: scale, look: look);
        for (final text in [
          'Angebot: Kerrygold Original Irische Butter, 1,79 €, mit App 1,49 €',
          'Angebot: Rinderhackfleisch, 12,90 € je Kilo',
          'Angebot: Hartweizennudeln, ab 2 Stück je 1,49 €',
          'Angebot: Joghurt mild, 3 für 5,00 €',
        ]) {
          expect(line(text), findsOneWidget, reason: text);
        }
        expect(has('Angebot:'), findsNWidgets(4));
        expect(spoken('Butter, im Angebot: Kerrygold Original Irische Butter, 1 Euro 79'), findsOneWidget);
        calm(tester);
        expect(tester.takeException(), isNull);
        await takePicture(tester, 'laden-$name');
        semantics.dispose();
      });
    }

    testWidgets('E Center zeigt nichts von Edeka, die Summe im Wagen kennt kein Angebot', (tester) async {
      await tester.runAsync(() async {
        await listed([('Butter', null)]);
        await flyer([butter]);
      });
      await enter(tester, 'E Center');
      expect(has('Angebot:'), findsNothing);

      await enter(tester, 'Edeka');
      expect(has('Angebot:'), findsOneWidget);
      final sum = find.text('Noch keine Preise. Trag einen ein, dann läuft die Summe mit.');
      expect(sum, findsOneWidget);
      await tap(tester, find.text('Butter'));
      expect(sum, findsOneWidget);
      // nach dem Haken rutscht nichts
      expect(has('Angebot:'), findsOneWidget);
    });
  });

  testWidgets('Preise aus: nichts davon', (tester) async {
    await tester.runAsync(() async {
      await listed([('Butter', null)]);
      await flyer([butter]);
      await db.savePrefs(const SettingsCompanion(pricesOn: Value(false)));
    });
    await show(tester, ShoppingScreen(db: db, now: now));
    expect(find.text('Butter'), findsWidgets);
    expect(has('Edeka'), findsNothing);
    await show(tester, PricesScreen(db: db, now: now));
    expect(find.text('Angebote'), findsNothing);
    expect(line(pricesOff), findsOneWidget);
    final shop = (await tester.runAsync(() => db.enterShop('Edeka', DateTime.now())))!;
    await show(tester, InShopScreen(db: db, shop: shop, now: now));
    expect(has('Angebot:'), findsNothing);
  });

  test('Angebote kommen nie unter die gewöhnlichen Preise', () async {
    await listed([('Butter', null)]);
    await usual();
    final before = (await pricesPage(db)).book.sights;
    await flyer([butter]);
    final page = await pricesPage(db);
    expect(page.book.sights, before);
    expect(page.sized.all, 1);
  });
}
