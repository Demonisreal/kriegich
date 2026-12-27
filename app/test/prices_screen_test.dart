import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show ApplyInterceptor, QueryExecutor, QueryInterceptor, Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show BaseHandler, ExternalLibrary, SyncTask;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/pair_tables.dart' show PairState;
import 'package:schritt/data/prices.dart';
import 'package:schritt/data/shops.dart';
import 'package:schritt/features/food/shopping_screen.dart';
import 'package:schritt/features/prices/prices.dart';
import 'package:schritt/features/prices/prices_screen.dart';
import 'package:schritt/features/purchases/receipt_screen.dart';
import 'package:schritt/features/purchases/receipts_screen.dart';
import 'package:schritt/features/purchases/send_screen.dart';
import 'package:schritt/features/settings/area_row.dart';
import 'package:schritt/features/shell/camera_screen.dart' show PhotoKit;
import 'package:schritt/features/shell/suggestions.dart';
import 'package:schritt/features/today/today.dart' show daysBefore;
import 'package:schritt/src/rust/api/food.dart' show FoodUnit, nameKey;
import 'package:schritt/src/rust/api/prices.dart';
import 'package:schritt/src/rust/api/receipt.dart' show LineKind, shopKey;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/sync/account.dart';
import 'package:schritt/sync/api.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'ai_server.dart';
import 'fakes.dart';
import 'keystore.dart';
import 'pictures.dart';

typedef Goods = (String raw, String food, int cents, {int? weightG});

final measuring = Platform.environment['MESSEN'] != null;

// was über die Brücke ging
class _Calls extends BaseHandler {
  final names = <String>[];

  @override
  S executeSync<S, E extends Object, WireSyncType>(SyncTask<S, E, WireSyncType> task) {
    names.add(task.constMeta.debugName);
    return super.executeSync(task);
  }
}

// hält das Lesen der Regalpreise an, das tut nur der Vergleich
class _Slow extends QueryInterceptor {
  final gate = Completer<void>();

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) async {
    if (statement.contains('FROM "shelf_prices"')) await gate.future;
    return super.runSelect(executor, statement, args);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DatedDb db;
  late Keystore store;
  const day = '2026-12-20';
  final calls = _Calls();

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(
      handler: calls,
      externalLibrary: ExternalLibrary.open('../target/${measuring ? 'release' : 'debug'}/libapp_bridge.so'),
    );
    await loadFonts(always: true);
  });
  setUp(() async {
    rootBundle.clear();
    store = Keystore()..plugIn();
    db = await dbOn(day);
    await db.savePrefs(const SettingsCompanion(foodOn: Value(true), receiptsOn: Value(true), pricesOn: Value(true)));
  });
  tearDown(() async {
    store.unplug();
    await db.close();
  });

  Future<String> food(String name) async {
    final known = (await db.liveGroceries()).where((g) => g.name == name).firstOrNull;
    if (known != null) return known.id;
    final id = newId();
    await db
        .into(db.groceries)
        .insert(GroceriesCompanion.insert(id: id, name: name, kind: GroceryKind.food, updatedAt: DateTime(2026)));
    return id;
  }

  Future<void> listed(List<String> names) => db.putOnList([
    for (final name in names) (name: name, amount: null, unit: null, kind: GroceryKind.food, line: null),
  ]);

  Future<String> bought(String shop, int ago, List<Goods> goods, {int covered = 0}) async {
    final id = newId();
    await db
        .into(db.receipts)
        .insert(
          ReceiptsCompanion.insert(
            id: id,
            shop: shop,
            shopKey: shopKey(shop: shop),
            day: daysBefore(day, ago),
            totalCents: goods.fold(covered, (sum, g) => sum + g.$3),
            updatedAt: DateTime(2026),
          ),
        );
    for (final (i, (raw, name, cents, :weightG)) in goods.indexed) {
      await db
          .into(db.receiptLines)
          .insert(
            ReceiptLinesCompanion.insert(
              id: '$id-$i',
              receiptId: id,
              position: i,
              raw: raw,
              kind: LineKind.goods,
              groceryId: Value(await food(name)),
              cents: cents,
              weightG: Value(weightG),
              updatedAt: DateTime(2026),
            ),
          );
    }
    return id;
  }

  const things = ['Butter', 'Milch', 'Nudeln', 'Waschmittel', 'Zahnpasta', 'Shampoo'];
  const raws = {
    'Butter': 'BUTTER 250G',
    'Milch': 'MILCH 1L',
    'Nudeln': 'NUDELN 500G',
    'Waschmittel': 'WASCHMITTEL 1L',
    'Zahnpasta': 'ZAHNPASTA 75ML',
    'Shampoo': 'SHAMPOO 300ML',
  };
  const rewe = {'Butter': 229, 'Milch': 119, 'Nudeln': 99, 'Waschmittel': 599, 'Zahnpasta': 149, 'Shampoo': 249};
  const aldi = {'Butter': 199, 'Milch': 105, 'Nudeln': 79, 'Waschmittel': 399, 'Zahnpasta': 95};

  Future<void> twice(String shop, Map<String, int> prices, {List<int> ago = const [2, 20]}) async {
    for (final n in ago) {
      await bought(shop, n, [for (final e in prices.entries) (raws[e.key]!, e.key, e.value, weightG: null)]);
    }
  }

  Future<void> twoShops() async {
    await listed(things);
    await twice('Rewe', rewe, ago: [3, 10, 20, 30, 40]);
    await twice('Aldi', aldi);
  }

  Future<void> drive(int n) => db
      .into(db.moods)
      .insert(MoodsCompanion.insert(id: newId(), day: day, drive: Value(n), updatedAt: DateTime(2026)));

  ReceiptAi ai() => (
    account: Account(
      ApiClient(Uri.parse('https://sicherung.example/'), client: () => MockClient(AiServer().call)),
      pauses: const [],
    ),
    photos: PhotoKit(waker: FakeWaker(), lens: PhotoLens.new),
  );

  Future<void> show(
    WidgetTester tester, {
    Widget? page,
    double scale = 1,
    double height = 2400,
    Brightness look = Brightness.light,
    bool wait = true,
  }) async {
    tester.view.physicalSize = Size(1080, height * 3);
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
        home: page ?? PricesScreen(db: db, now: () => DateTime(2026, 12, 20, 12)),
      ),
    );
    if (wait) await settled(tester, db);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await settled(tester, db);
  }

  Future<void> write(WidgetTester tester, String label, String text) async {
    await tester.enterText(
      find.descendant(
        of: find.byWidgetPredicate((w) => w is Semantics && w.properties.label == label),
        matching: find.byType(TextField),
      ),
      text,
    );
    await tester.pump();
  }

  Finder chip(String word) => find.widgetWithText(MarkedChip, word);
  Finder has(String text) => find.textContaining(text);
  // Tage und Mengen halten mit geschützten Leerzeichen zusammen
  Finder line(String text) =>
      find.byWidgetPredicate((w) => w is Text && w.data?.replaceAll('\u00a0', ' ') == text.replaceAll('\u00a0', ' '));

  Future<void> open(WidgetTester tester, String name) async {
    if (chip(name).evaluate().isEmpty) {
      await tester.enterText(find.byType(TextField), name);
      await tester.pump();
    }
    await tap(tester, chip(name));
  }

  group('Zustände', () {
    testWidgets('lädt: Kopf und Suchfeld stehen, kein Ladekreis', (tester) async {
      await show(tester, wait: false);
      expect(find.text('Preise'), findsOneWidget);
      expect(find.byType(TextField), findsOneWidget);
      expect(find.byType(ProgressIndicator), findsNothing);
      await settled(tester, db);
    });

    testWidgets('kein Bon, kein Preis: eintragen geht immer, einlesen nur angemeldet und mit Schalter', (tester) async {
      await show(tester);
      expect(find.text(noPrices), findsOneWidget);
      expect(find.text('Noch keine Preise'), findsOneWidget);
      expect(find.text(unevenBills), findsNothing);
      expect(find.text('Zu den Bons'), findsNothing);
      expect(find.text('Bon einlesen'), findsNothing);
      expect(find.text('Preis eintragen'), findsOneWidget);

      await show(
        tester,
        page: PricesScreen(db: db, ai: ai()),
      );
      expect(find.text('Bon einlesen'), findsNothing);
      store.entries['sync_refresh'] = 'r0';
      await show(
        tester,
        page: PricesScreen(db: db, ai: ai()),
      );
      expect(find.text('Bon einlesen'), findsOneWidget);
      await takePicture(tester, 'leer');
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(receiptsOn: Value(false))));
      await show(
        tester,
        page: PricesScreen(db: db, ai: ai()),
      );
      expect(find.text('Bon einlesen'), findsNothing);
    });

    testWidgets('nur Bons, deren Summe nicht aufgeht', (tester) async {
      await tester.runAsync(() => bought('Rewe', 3, [('BUTTER 250G', 'Butter', 229, weightG: null)], covered: 500));
      await show(tester);
      expect(find.text(noPrices), findsNothing);
      expect(find.text(noBillPrices), findsOneWidget);
      expect(find.text(unevenBills), findsOneWidget);
      expect(find.text(namelessBills), findsNothing);
    });

    testWidgets('Bon ohne eine Zuordnung: die Seite sagt, was fehlt, und führt hin', (tester) async {
      await tester.runAsync(() async {
        await bought('Rewe', 3, [('BUTTER 250G', 'Butter', 229, weightG: null)]);
        await db.update(db.receiptLines).write(const ReceiptLinesCompanion(groceryId: Value(null)));
      });
      await show(tester);
      expect(find.text(noPrices), findsNothing);
      expect(find.text(noBillPrices), findsOneWidget);
      expect(find.text(namelessBills), findsOneWidget);
      expect(find.text(unevenBills), findsNothing);
      await takePicture(tester, 'nicht-zugeordnet');
      await tap(tester, find.text('Zu den Bons'));
      expect(find.byType(ReceiptsScreen), findsOneWidget);
    });

    testWidgets('Rechnen schlägt fehl: Nachschlagen bleibt', (tester) async {
      await tester.runAsync(() async {
        await twoShops();
        await db.customStatement('ALTER TABLE moods RENAME TO weg');
      });
      await show(tester);
      expect(find.text('Das ließ sich gerade nicht ausrechnen.'), findsOneWidget);
      await open(tester, 'Butter');
      expect(find.text('Rewe, meistens 2,29\u00a0€'), findsOneWidget);
    });

    testWidgets('Laden schlägt fehl, „Noch mal versuchen“ hilft', (tester) async {
      await tester.runAsync(() async {
        await twoShops();
        await db.customStatement('ALTER TABLE receipts RENAME TO weg');
      });
      await show(tester);
      expect(find.text('Noch mal versuchen'), findsOneWidget);
      await tester.runAsync(() => db.customStatement('ALTER TABLE weg RENAME TO receipts'));
      await tap(tester, find.text('Noch mal versuchen'));
      expect(find.text('6 Sachen'), findsOneWidget);
    });

    testWidgets('Bereich aus: die Seite zeigt den Schalter', (tester) async {
      await tester.runAsync(() async {
        await twoShops();
        await db.savePrefs(const SettingsCompanion(pricesOn: Value(false)));
      });
      expect(await tester.runAsync(() => pricesStatus(db)), 'Aus');
      await show(tester);
      expect(find.text('Aus'), findsOneWidget);
      expect(find.text('Deine Liste'), findsNothing);
      await tap(tester, find.byType(AreaRow));
      expect(find.text('Deine Liste'), findsOneWidget);
      expect(await tester.runAsync(() => pricesStatus(db)), '6 Sachen');
    });
  });

  group('Blatt einer Sache', () {
    testWidgets('ohne Preis', (tester) async {
      await tester.runAsync(() async {
        await twoShops();
        await food('Honig');
      });
      await show(tester);
      await open(tester, 'Honig');
      expect(find.text('Was das kostet, weiß ich noch nicht.'), findsOneWidget);
      expect(find.text('Preis eintragen'), findsOneWidget);
    });

    testWidgets('jede Lage hat ihren Satz', (tester) async {
      await tester.runAsync(() async {
        Goods butter(int cents, [String raw = 'BUTTER 250G']) => (raw, 'Butter', cents, weightG: null);
        await bought('Rewe', 1, [butter(229), ('TOMATEN', 'Tomaten', 124, weightG: 500)]);
        await bought('Rewe', 9, [butter(229), ('TOMATEN', 'Tomaten', 124, weightG: 500)]);
        await bought('Aldi', 5, [butter(199, 'BUTTER')]);
        await bought('Lidl', 4, [butter(159)]);
        await bought('Lidl', 8, [butter(259)]);
        await bought('Edeka', 245, [butter(219)]);
        await bought('Penny', 350, [butter(209)]);
      });
      await show(tester);
      await open(tester, 'Butter');
      for (final said in [
        'Rewe, meistens 2,29\u00a0€',
        'Zuletzt am 19. Dezember, 250\u00a0g, 9,16\u00a0€ je Kilo',
        'Aldi, erst einmal gesehen: 1,99\u00a0€',
        'Am 15. Dezember. Die Größe kenne ich nicht.',
        'Lidl, zuletzt 1,59\u00a0€. Die Preise schwanken noch zu stark.',
        'Edeka, im April 2,19\u00a0€. Zum Vergleichen ist mir das zu alt.',
        'Penny, im Januar 2,09\u00a0€. Zum Vergleichen ist mir das zu alt.',
      ]) {
        expect(line(said), findsOneWidget, reason: said);
      }
      await takePicture(tester, 'blatt');
      await tester.binding.handlePopRoute();
      await settled(tester, db);
      await open(tester, 'Tomaten');
      expect(line('Rewe, meistens 2,48 € je Kilo'), findsOneWidget);
      expect(line('Zuletzt am 19. Dezember'), findsOneWidget);
    });

    testWidgets('zwei Größen: die jüngere steht da, die andere hinter „Mehr“', (tester) async {
      await tester.runAsync(() async {
        await bought('Rewe', 1, [('BUTTER 250G', 'Butter', 229, weightG: null)]);
        await bought('Rewe', 9, [('BUTTER 500G', 'Butter', 419, weightG: null)]);
      });
      await show(tester);
      await open(tester, 'Butter');
      expect(has('500\u00a0g'), findsNothing);
      await tap(tester, find.text('Mehr'));
      expect(has('500\u00a0g'), findsOneWidget);
      await tap(tester, find.text('Weniger'));
      expect(has('500\u00a0g'), findsNothing);
    });

    testWidgets('„Stimmt nicht“ zählt den Preis nicht mehr, „Rückgängig“ holt ihn zurück', (tester) async {
      await tester.runAsync(() => bought('Rewe', 1, [('BUTTER 250G', 'Butter', 2290, weightG: null)]));
      await show(tester);
      await open(tester, 'Butter');
      await tap(tester, find.text('Mehr'));
      expect(line('19. Dezember, 22,90 €'), findsOneWidget);
      await tap(tester, find.text('Stimmt nicht'));
      expect(find.text('Rewe: weiß ich noch nicht.'), findsOneWidget);
      expect((await tester.runAsync(db.priceBook))!.sights, isEmpty);
      await takePicture(tester, 'stimmt-nicht');
      await tap(tester, find.text('Rückgängig'));
      expect(find.text('Rewe, erst einmal gesehen: 22,90\u00a0€'), findsOneWidget);
      expect((await tester.runAsync(db.priceBook))!.sights.single.cents, 2290);
    });

    testWidgets('abgelehnt bleibt nach dem Schließen durchgestrichen stehen und lässt sich zurückholen', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      late String bill;
      await tester.runAsync(() async {
        bill = await bought('Rewe', 1, [('BUTTER 250G', 'Butter', 2290, weightG: null)]);
        final book = await db.priceBook();
        await db.rejectPrice(book, book.sights.single);
      });
      await show(tester);
      expect(find.text(noBillPrices), findsNothing);
      expect(has('Bei 0 von'), findsNothing);
      await open(tester, 'Butter');
      expect(find.text('Rewe: weiß ich noch nicht.'), findsOneWidget);
      await tap(tester, find.text('Mehr'));
      expect(tester.widget<Text>(line('19. Dezember, 22,90 €')).style!.decoration, TextDecoration.lineThrough);
      expect(find.bySemanticsLabel(RegExp('zählt nicht mehr')), findsOneWidget);
      expect(find.text('Stimmt nicht'), findsNothing);
      await takePicture(tester, 'abgelehnt-wieder-offen');
      await tap(tester, find.text('Rückgängig'));
      expect(find.text('Rewe, erst einmal gesehen: 22,90\u00a0€'), findsOneWidget);
      expect(find.text('Stimmt nicht'), findsOneWidget);

      Future<List<String>> onBill() async {
        await show(
          tester,
          page: ReceiptScreen(db: db, id: bill, now: () => DateTime(2026, 12, 20, 12)),
        );
        return [for (final t in tester.widgetList<Text>(find.byType(Text))) ?t.data];
      }

      final before = await onBill();
      await tester.runAsync(() async {
        final book = await db.priceBook();
        await db.rejectPrice(book, book.sights.single);
      });
      expect(await onBill(), before);
      semantics.dispose();
    });

    testWidgets('lässt sich „Stimmt nicht“ nicht speichern, steht es im Blatt', (tester) async {
      await tester.runAsync(() async {
        await bought('Rewe', 1, [('BUTTER 250G', 'Butter', 229, weightG: null)]);
        await db.customStatement(
          "CREATE TRIGGER voll BEFORE UPDATE ON receipt_lines BEGIN SELECT RAISE(ABORT, 'voll'); END",
        );
      });
      await show(tester);
      await open(tester, 'Butter');
      await tap(tester, find.text('Mehr'));
      await tap(tester, find.text('Stimmt nicht'));
      expect(find.text(notSaved), findsOneWidget);
      expect(find.text('Stimmt nicht'), findsOneWidget);
    });

    testWidgets('„Zum Bon“ öffnet den Bon', (tester) async {
      await tester.runAsync(() => bought('Rewe', 1, [('BUTTER 250G', 'Butter', 229, weightG: null)]));
      await show(tester);
      await open(tester, 'Butter');
      await tap(tester, find.text('Mehr'));
      await tap(tester, find.text('Zum Bon'));
      expect(find.byType(ReceiptScreen), findsOneWidget);
    });

    testWidgets('ab dem elften Kauf stehen die älteren hinter einem Knopf', (tester) async {
      await tester.runAsync(() async {
        for (var i = 1; i <= 12; i++) {
          await bought('Rewe', i, [('BUTTER 250G', 'Butter', 229, weightG: null)]);
        }
      });
      await show(tester);
      await open(tester, 'Butter');
      await tap(tester, find.text('Mehr'));
      expect(find.text('Stimmt nicht'), findsNWidgets(10));
      await tap(tester, find.text('Ältere Käufe'));
      expect(find.text('Stimmt nicht'), findsNWidgets(12));
    });
  });

  group('Preis eintragen', () {
    testWidgets('aus dem Blatt, in einem neuen Laden, mit Rückgängig; ein Einkauf beginnt dabei nicht', (tester) async {
      await tester.runAsync(twoShops);
      await show(tester);
      await open(tester, 'Butter');
      await tap(tester, find.text('Preis eintragen'));
      await tap(tester, find.text('Speichern'));
      expect(find.text('Tipp den Laden an oder schreib ihn auf.'), findsOneWidget);
      await write(tester, 'Anderer Laden', 'Hofladen');
      expect(find.text('Schreib den Preis so: 1,89'), findsOneWidget);
      await write(tester, 'Preis für eine Packung in Euro', '3,20');
      await takePicture(tester, 'eintragen');
      await tap(tester, find.text('Speichern'));
      expect(find.text('Butter bei Hofladen: 3,20\u00a0€'), findsOneWidget);
      await tester.runAsync(() async {
        await db.tickItem((await db.shoppingList()).first.$1.id, done: true);
        expect(await db.shopStillOpen(DateTime.now()), isNull);
        expect((await db.priceBook()).sights.where((s) => s.typed != null).single.cents, 320);
      });
      await tap(tester, find.text('Rückgängig'));
      await tester.runAsync(() async {
        expect((await db.priceBook()).sights.where((s) => s.typed != null), isEmpty);
        expect(await db.liveShops(), isEmpty);
        expect((await db.liveGroceries()).where((g) => g.name == 'Butter'), hasLength(1));
      });
    });

    testWidgets('Rückgängig lässt stehen, was inzwischen benutzt wird', (tester) async {
      await tester.runAsync(() async {
        await twoShops();
        final listedSince = await db.notePriceIn('Honig', 'Hofladen', 449);
        await listed(['Honig']);
        await listedSince();
        expect([for (final g in await db.liveGroceries()) g.name], contains('Honig'));
        expect(await db.liveShops(), isEmpty);

        final pricedSince = await db.notePriceIn('Senf', 'Hofladen', 199);
        await db.notePriceIn('Senf', 'Aldi', 149);
        await db.notePriceIn('Butter', 'Hofladen', 320);
        await pricedSince();
        expect([for (final g in await db.liveGroceries()) g.name], contains('Senf'));
        expect({for (final s in await db.liveShops()) s.name}, {'Aldi', 'Hofladen'});

        final visitedSince = await db.notePriceIn('Butter', 'Tante Emma', 320);
        await db.enterShop('Tante Emma', DateTime(2026, 12, 20, 12));
        await visitedSince();
        expect([for (final s in await db.liveShops()) s.name], contains('Tante Emma'));
      });
      await show(tester);
      await tap(tester, find.text('Alle Sachen ansehen'));
      expect(find.text('Honig'), findsWidgets);
    });

    testWidgets('eine gelöschte Sache auf der Liste hält „Alle Sachen ansehen“ nicht auf', (tester) async {
      await tester.runAsync(() async {
        await twoShops();
        await (db.update(
          db.groceries,
        )..where((g) => g.name.equals('Shampoo'))).write(GroceriesCompanion(deletedAt: Value(DateTime(2026))));
      });
      await show(tester);
      await tap(tester, find.text('Alle Sachen ansehen'));
      expect(tester.takeException(), isNull);
      expect(find.text('Butter'), findsWidgets);
      expect(find.text('Shampoo'), findsNothing);
    });

    testWidgets('auf der leeren Seite auch die Sache, mit Vorschlägen zum Antippen', (tester) async {
      await show(tester);
      await tap(tester, find.text('Preis eintragen'));
      expect(find.byType(PickChip).evaluate().length, greaterThan(10));
      await tap(tester, find.text('Speichern'));
      expect(find.text('Tipp die Sache an oder schreib sie auf.'), findsOneWidget);
      await write(tester, 'Andere Sache', 'Honig');
      await tap(tester, find.widgetWithText(PickChip, 'Aldi'));
      await write(tester, 'Preis für eine Packung in Euro', '4,49');
      await tap(tester, find.text('Speichern'));
      expect(find.text('Honig bei Aldi: 4,49\u00a0€'), findsOneWidget);
      expect(find.text('1 Sache'), findsOneWidget);
      expect(find.text('Bei 0 von 1 Sachen kenne ich die Größe. Nur die kann ich vergleichen.'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      expect(find.text(noPrices), findsOneWidget);
      expect(await tester.runAsync(db.liveGroceries), isEmpty);
    });
  });

  group('Deine Liste', () {
    testWidgets('günstiger, mit Extraweg, Einstellung und allen Sachen', (tester) async {
      await tester.runAsync(twoShops);
      await show(tester);
      expect(
        find.text('Für 5 von 6 Sachen kenne ich beide Preise. Dafür ist Aldi etwa 3\u00a0€ günstiger als Rewe.'),
        findsOneWidget,
      );
      expect(find.text('Ein Laden reicht.'), findsOneWidget);

      await tap(tester, find.text('Ab wann lohnt sich ein zweiter Laden?'));
      await tap(tester, find.widgetWithText(PickChip, '3\u00a0€'));
      await tap(tester, find.text('Speichern'));
      expect(find.text('Gemerkt: ab 3\u00a0€'), findsOneWidget);
      expect(
        find.text('Nur dafür hin: Waschmittel, Zahnpasta, Butter und 2 weitere, zusammen etwa 3\u00a0€ weniger.'),
        findsOneWidget,
      );
      expect(find.text('Ein Laden reicht.'), findsNothing);
      await takePicture(tester, 'liste');

      await tap(tester, find.text('Alle Sachen ansehen'));
      expect(find.text('Aldi und Rewe'), findsOneWidget);
      expect(find.text('5,99\u00a0€'), findsOneWidget);
      expect(find.text('3,99\u00a0€'), findsOneWidget);
      expect(find.text('Kein Preis'), findsOneWidget);
      expect(find.text('Pfand und Rabatte sind nicht dabei.'), findsOneWidget);
      await takePicture(tester, 'alle-sachen');
      await tester.binding.handlePopRoute();
      await settled(tester, db);

      await tap(tester, find.text('Ab wann lohnt sich ein zweiter Laden?'));
      await tap(tester, find.widgetWithText(PickChip, 'Nie'));
      await tap(tester, find.text('Speichern'));
      expect(find.text('Gemerkt: nie'), findsOneWidget);
      expect(has('Nur dafür hin'), findsNothing);
      expect(find.text('Ein Laden reicht.'), findsOneWidget);
    });

    for (final (name, prepare) in [
      ('Antrieb 2', () => drive(2)),
      ('„Heute geht nichts“', () async => db.addTokenEvent(TokenKind.quiet, forDay: day, onDay: day)),
    ]) {
      testWidgets('$name: nie ein zweiter Laden', (tester) async {
        await tester.runAsync(() async {
          await db.savePrefs(const SettingsCompanion(secondShopCents: Value(300)));
          await db.setGoal(1, daysBefore(day, 30));
          await twoShops();
          await prepare();
        });
        await show(tester);
        expect(has('günstiger als Rewe'), findsOneWidget);
        expect(has('Nur dafür hin'), findsNothing);
        expect(find.text('Ein Laden reicht.'), findsOneWidget);
      });
    }

    testWidgets('teurer, kaum ein Unterschied, wechselnd, zu wenig bekannt', (tester) async {
      await tester.runAsync(() async {
        await listed(things);
        await twice('Rewe', rewe, ago: [3, 10, 20, 30]);
        await twice('Edeka', {for (final e in rewe.entries) e.key: e.value + 50});
        await twice('Kaufland', {for (final e in rewe.entries) e.key: e.value - 5});
        await twice('Lidl', {'Butter': 209, 'Milch': 109});
        // meistens billiger, beim letzten Mal nicht mehr
        await twice('Netto', {'Butter': 179, 'Waschmittel': 459, 'Shampoo': 194}, ago: [30, 40]);
        await twice('Netto', rewe, ago: [1]);
      });
      await show(tester);
      for (final line in [
        'Für 6 von 6 Sachen kenne ich beide Preise. Dafür ist Edeka etwa 3\u00a0€ teurer als Rewe.',
        'Für 6 von 6 Sachen kenne ich beide Preise. Kaufland und Rewe nehmen sich dafür nicht viel.',
        'Lidl und Rewe: weiß ich noch nicht. Ich kenne beide Preise erst für 2 von 6 Sachen.',
        'Netto und Rewe: weiß ich noch nicht. Die Preise haben sich zuletzt geändert.',
      ]) {
        expect(find.text(line), findsOneWidget, reason: line);
      }
      final tops = [
        for (final s in ['Edeka', 'Kaufland', 'Lidl', 'Netto']) tester.getTopLeft(has('$s ')).dy,
      ];
      expect(tops, [...tops]..sort());
      for (final text in tester.widgetList<Text>(find.byType(Text))) {
        final line = text.data ?? '';
        if (RegExp('günstiger als|teurer als|nehmen sich').hasMatch(line)) {
          expect(line, matches(r'^Für \d+ von \d+ Sachen kenne ich beide Preise\. '));
        }
      }
    });

    testWidgets('nur ein Laden, kurze Liste, leere Liste', (tester) async {
      await tester.runAsync(() async {
        await listed(things);
        await twice('Rewe', rewe);
      });
      await show(tester);
      expect(find.text('Preise kenne ich bisher nur von Rewe.'), findsOneWidget);
      expect(find.text('Ein Laden reicht.'), findsNothing);
      await tester.runAsync(() async {
        for (final (row, _) in (await db.shoppingList()).skip(2)) {
          await db.tickItem(row.id, done: true);
        }
      });
      await settled(tester, db);
      expect(find.text('Für so eine kurze Liste vergleiche ich nicht.'), findsOneWidget);
      await tester.runAsync(() async {
        for (final (row, _) in await db.shoppingList()) {
          await db.tickItem(row.id, done: true);
        }
      });
      await settled(tester, db);
      expect(find.text('Die Einkaufsliste ist leer.'), findsOneWidget);
      await tap(tester, find.text('Zur Einkaufsliste'));
      expect(find.byType(ShoppingScreen), findsOneWidget);
    });

    testWidgets('nur Preise von Hand: der Bon fehlt', (tester) async {
      await tester.runAsync(() async {
        await listed(things);
        await db.notePriceIn('Butter', 'Rewe', 229);
      });
      await show(tester);
      expect(find.text('Zum Vergleichen brauche ich einen Kassenbon aus den letzten Monaten.'), findsOneWidget);
    });
  });

  testWidgets('„Hat sich geändert“ nennt früher und jetzt, ohne Farbe, und schweigt sonst', (tester) async {
    await tester.runAsync(twoShops);
    await show(tester);
    expect(find.text('Hat sich geändert'), findsNothing);

    await tester.runAsync(() async {
      for (final (ago, cents) in [(2, 299), (9, 299), (70, 249), (80, 249)]) {
        await bought('Penny', ago, [('BUTTER 250G', 'Butter', cents, weightG: null)]);
      }
      for (final (ago, cents) in [(2, 149), (9, 149), (360, 199), (355, 199)]) {
        await bought('Penny', ago, [('TOMATEN', 'Tomaten', cents, weightG: 1000)]);
      }
    });
    await show(tester);
    expect(find.text('Hat sich geändert'), findsOneWidget);
    expect(line('Butter 250 g bei Penny: jetzt 2,99 €, im Oktober 2,49 €.'), findsOneWidget);
    expect(line('Tomaten bei Penny: jetzt 1,49 € je Kilo, im Dezember 2025 1,99 €.'), findsOneWidget);
    final words = [
      for (final w in ['teurer', 'günstiger']) tester.widget<Text>(find.text(w)).style!.color,
    ];
    expect(words.toSet(), hasLength(1));
    expect(
      find.bySemanticsLabel('Butter 250\u00a0g bei Penny, teurer, jetzt 2 Euro 99, im\u00a0Oktober 2 Euro 49'),
      findsOneWidget,
    );
  });

  testWidgets('Nachschlagen: Oft Gekauftes ohne das, was Mika nie isst, und die Suche', (tester) async {
    await tester.runAsync(() async {
      await twoShops();
      for (final name in ['Butter', 'Honig', 'Senf']) {
        await db
            .into(db.purchases)
            .insert(
              PurchasesCompanion.insert(id: newId(), groceryId: await food(name), day: day, updatedAt: DateTime(2026)),
            );
      }
      await db.savePrefs(const SettingsCompanion(foodNever: Value('["Senf"]')));
    });
    await show(tester);
    expect(chip('Butter'), findsOneWidget);
    expect(chip('Honig'), findsOneWidget);
    expect(chip('Senf'), findsNothing);
    expect(find.text('Bei 6 von 6 Sachen kenne ich die Größe. Nur die kann ich vergleichen.'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'wasch');
    await tester.pump();
    expect(chip('Waschmittel'), findsOneWidget);
    expect(chip('Butter'), findsNothing);
    await tester.enterText(find.byType(TextField), 'Quark');
    await tester.pump();
    expect(find.text('Das kenne ich noch nicht.'), findsOneWidget);
  });

  testWidgets('gerechnet wird beim Laden, nicht beim Tippen und Aufklappen', (tester) async {
    await tester.runAsync(twoShops);
    await show(tester);
    calls.names.clear();
    for (final typed in ['b', 'bu', 'but']) {
      await tester.enterText(find.byType(TextField), typed);
      await tester.pump();
    }
    expect(calls.names.toSet(), {'name_key'});
    expect(calls.names, hasLength(lessThanOrEqualTo(6)));
    await tap(tester, chip('Butter'));
    calls.names.clear();
    await tester.tap(find.text('Mehr').first);
    await tester.pump();
    expect(find.text('Einzelne Käufe'), findsOneWidget);
    // unit_price rechnet nur eine Packung um
    expect(calls.names.toSet().intersection({'sights', 'sized_count', 'usual_prices', 'compare_shops'}), isEmpty);
  });

  group('Zeile auf der Einkaufsliste', () {
    const one = 'Für 5 von 6 Sachen kenne ich beide Preise. Dafür ist Aldi etwa 3\u00a0€ günstiger als Rewe.';
    Future<void> list(WidgetTester tester) => show(tester, page: ShoppingScreen(db: db));

    testWidgets('ein günstigerer Laden, der Tipp öffnet die Seite; mit Schalter aus fehlt sie', (tester) async {
      await tester.runAsync(twoShops);
      await list(tester);
      expect(find.text(one), findsOneWidget);
      await takePicture(tester, 'einkaufsliste');
      await tap(tester, find.text(one));
      expect(find.byType(PricesScreen), findsOneWidget);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(pricesOn: Value(false))));
      await list(tester);
      expect(has('kenne ich'), findsNothing);
      expect(find.text('Butter'), findsWidgets);
    });

    testWidgets('eine gemeinsame Zeile zählt mit, eine eigene daneben ist keine weitere Sache', (tester) async {
      await tester.runAsync(() async {
        await twoShops();
        final butter = (await db.shoppingList()).firstWhere((own) => own.$2.name == 'Butter').$1.id;
        final now = DateTime(2026);
        await db
            .into(db.pairs)
            .insert(PairsCompanion.insert(id: 'v', label: '', place: 1, state: PairState.open, updatedAt: now));
        await db.into(db.pairItems).insert(PairItemsCompanion.insert(id: 'b', pairId: 'v', localId: Value(butter)));
      });
      await list(tester);
      expect(find.text(one), findsOneWidget);
      await tester.runAsync(
        () => db.putOnList([(name: 'Butter', amount: 2, unit: FoodUnit.pack, kind: GroceryKind.food, line: null)]),
      );
      await list(tester);
      final butter = (await tester.runAsync(db.shoppingList))!.where((own) => own.$2.name == 'Butter');
      expect(butter, hasLength(2));
      expect(has('Für 5 von 6 Sachen kenne ich beide Preise.'), findsOneWidget);
    });

    testWidgets('die Liste wartet nicht auf den Vergleich', (tester) async {
      final slow = _Slow();
      await tester.runAsync(() async {
        await db.close();
        db = DatedDb(NativeDatabase.memory().interceptWith(slow))..day = day;
        await db.savePrefs(const SettingsCompanion(foodOn: Value(true), pricesOn: Value(true)));
        await twoShops();
      });
      // settled wartete auf die angehaltene Datenbank
      Future<void> until(Finder f) async {
        for (var i = 0; i < 100 && f.evaluate().isEmpty; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
          await tester.pump();
        }
      }

      await show(tester, page: ShoppingScreen(db: db), wait: false);
      await until(find.text('Butter'));
      expect(find.text('Butter'), findsWidgets);
      expect(find.text(one), findsNothing);
      slow.gate.complete();
      await until(find.text(one));
      expect(find.text(one), findsOneWidget);
    });

    testWidgets('zwei günstigere Läden: keine Empfehlung', (tester) async {
      await tester.runAsync(() async {
        await twoShops();
        await twice('Lidl', aldi);
      });
      await list(tester);
      expect(find.text('Für diese Liste kenne ich Preise aus 3 Läden.'), findsOneWidget);
      expect(has('günstiger'), findsNothing);
    });

    testWidgets('kein günstigerer Laden: keine Zeile, und ein Fehler hält die Liste nicht auf', (tester) async {
      await tester.runAsync(() async {
        await listed(things);
        await twice('Rewe', rewe, ago: [3, 10, 20]);
        await twice('Edeka', {for (final e in rewe.entries) e.key: e.value + 50});
      });
      await list(tester);
      expect(has('kenne ich'), findsNothing);
      await tester.runAsync(() => db.customStatement('ALTER TABLE shelf_prices RENAME TO weg'));
      await list(tester);
      expect(find.text('Butter'), findsWidgets);
    });
  });

  // cargo build --release -p app_bridge, dann MESSEN=1 flutter test test/prices_screen_test.dart --name '300 Bons'
  testWidgets('300 Bons zu 20 Zeilen', skip: !measuring, (tester) async {
    await tester.runAsync(() async {
      final foods = [for (var i = 0; i < 80; i++) await food('Sache $i')];
      await db.batch((b) {
        for (var i = 0; i < 300; i++) {
          final shop = ['Rewe', 'Aldi', 'Lidl'][i % 3];
          b.insert(
            db.receipts,
            ReceiptsCompanion.insert(
              id: 'b$i',
              shop: shop,
              shopKey: shopKey(shop: shop),
              day: daysBefore(day, 1 + i),
              totalCents: 20 * 199,
              updatedAt: DateTime(2026),
            ),
          );
          for (var at = 0; at < 20; at++) {
            final n = (i * 7 + at) % foods.length;
            b.insert(
              db.receiptLines,
              ReceiptLinesCompanion.insert(
                id: 'b$i-$at',
                receiptId: 'b$i',
                position: at,
                raw: 'SACHE $n 500G',
                kind: LineKind.goods,
                groceryId: Value(foods[n]),
                cents: 199,
                updatedAt: DateTime(2026),
              ),
            );
          }
        }
      });
      await listed([for (var i = 0; i < 20; i++) 'Sache $i']);
      final list = await db.shoppingList();
      final book = await db.priceBook();
      final id = foods.first;
      final mine = [...book.sights.where((s) => s.groceryId == id)];
      final foodsNow = await db.liveGroceries();
      final page = await pricesPage(db);

      Future<void> time(String what, FutureOr<void> Function() run) async {
        final took = <int>[];
        for (var i = 0; i < 15; i++) {
          final watch = Stopwatch()..start();
          await run();
          took.add(watch.elapsedMicroseconds);
        }
        // die ersten Läufe wärmen nur auf
        final late = took.sublist(5)..sort();
        stdout.writeln('$what: ${(late[5] / 1000).toStringAsFixed(1)} ms');
      }

      stdout.writeln('${book.sights.length} Preise');
      await time('ein Buchstabe vorher', () {
        sizedCount(sights: book.sights);
        sizedCount(sights: book.sights);
        for (final g in foodsNow) {
          nameKey(name: g.name);
        }
      });
      await time('ein Buchstabe nachher', () => lookUp(page.foods, 'sache 1'));
      await time('Blatt vorher, je Aufbau mit drei Läden', () {
        for (final shop in ['REWE', 'ALDI', 'LIDL']) {
          usualPrices(sights: book.sights, groceryId: id, shop: shop, today: day);
        }
      });
      await time('Blatt nachher, einmal je Laden der Daten', () {
        for (final shop in ['REWE', 'ALDI', 'LIDL']) {
          usualPrices(sights: mine, groceryId: id, shop: shop, today: day);
        }
      });
      await time('priceBook', db.priceBook);
      await time('Vergleich', () {
        compareShops(list: wantedOf(list), sights: book.sights, today: day);
      });
      await time('Zeile auf der Einkaufsliste', () => shoppingLine(db, list));
      await time('ganze Seite', () => pricesPage(db));
    });
  });

  test('kein Text urteilt über den Einkauf', () {
    for (final file in Directory('lib/features/prices').listSync().whereType<File>()) {
      // beides gilt den Bildern, nicht dem Einkauf
      final code = file
          .readAsStringSync()
          .replaceAll('Das sind zu viele auf einmal.', '')
          .replaceAll('Da steht zu viel auf einmal.', '');
      for (final word in ['gespart', 'zu viel', 'hättest', 'am günstigsten', 'Ersparnis']) {
        expect(code, isNot(contains(word)), reason: file.path);
      }
    }
  });

  for (final (look, scale) in [
    (Brightness.light, 1.0),
    (Brightness.dark, 1.0),
    (Brightness.light, 2.0),
    (Brightness.dark, 2.0),
  ]) {
    testWidgets('360 dp, ${look.name}, ${(scale * 100).round()} %: nichts läuft über, alles lesbar und treffbar', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await twoShops();
        await db.savePrefs(const SettingsCompanion(secondShopCents: Value(300), shopOn: Value(true)));
        for (final (ago, cents) in [(2, 299), (9, 299), (70, 249), (80, 249)]) {
          await bought('Penny', ago, [('BUTTER 250G', 'Butter', cents, weightG: null)]);
        }
        for (final name in things) {
          await db
              .into(db.purchases)
              .insert(
                PurchasesCompanion.insert(
                  id: newId(),
                  groceryId: await food(name),
                  day: day,
                  updatedAt: DateTime(2026),
                ),
              );
        }
      });
      final shot = '${look.name}-${(scale * 100).round()}';
      final semantics = tester.ensureSemantics();
      Future<void> check(String name) async {
        expect(tester.takeException(), isNull, reason: name);
        await expectLater(tester, meetsGuideline(textContrastGuideline), reason: name);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline), reason: name);
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline), reason: name);
        await takePicture(tester, '$shot-$name');
      }

      await show(tester, look: look, scale: scale, height: scale == 1 ? 1300 : 2900);
      await check('seite');
      await tap(tester, find.text('Alle Sachen ansehen'));
      await check('alle-sachen');
      await tester.binding.handlePopRoute();
      await settled(tester, db);
      await tap(tester, find.text('Ab wann lohnt sich ein zweiter Laden?'));
      await check('zweiter-laden');
      await tester.binding.handlePopRoute();
      await settled(tester, db);
      await tap(tester, chip('Butter'));
      await tap(tester, find.text('Mehr').last);
      await check('blatt');
      await tap(tester, find.text('Preis eintragen'));
      await check('eintragen');
      await show(
        tester,
        page: ShoppingScreen(db: db),
        look: look,
        scale: scale,
        height: 900,
      );
      await check('einkaufsliste');
      semantics.dispose();
    });
  }
}
