import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/prices.dart';
import 'package:schritt/data/purchases.dart';
import 'package:schritt/data/receipts.dart';
import 'package:schritt/data/shops.dart';
import 'package:schritt/features/food/dish_screen.dart';
import 'package:schritt/features/food/food.dart';
import 'package:schritt/features/food/food_screen.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/features/today/track.dart';
import 'package:schritt/src/rust/api/food.dart';
import 'package:schritt/src/rust/api/shop.dart' show DishCost;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';
import 'receipt_samples.dart' as bon;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  late String day;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });
  setUp(() async {
    rootBundle.clear();
    db = await bareDb();
    await db.savePrefs(const SettingsCompanion(foodOn: Value(true), onboarded: Value(true)));
    day = await db.today();
  });
  tearDown(() => db.close());

  Future<Dish> dish(String name, String lines, {int servings = 2}) async => db.dish(
    await db.saveDish(
      DishesCompanion(name: Value(name), effort: const Value(Effort.cook), servings: Value(servings)),
      lines,
    ),
  );

  Future<void> eaten(Dish d, String on) =>
      db.saveMeal(MealsCompanion(day: Value(on), name: Value(d.name), dishId: Value(d.id)));

  Future<Grocery> grocery(String name) async => (await db.liveGroceries()).firstWhere((g) => g.name == name);

  Future<void> buy(List<String> names) async {
    await db.putOnList([
      for (final name in names) (name: name, amount: null, unit: null, kind: GroceryKind.food, line: null),
    ]);
    for (final (row, _) in await db.shoppingList()) {
      await db.tickItem(row.id);
    }
  }

  Future<void> onShelf(String name, int cents, {double? size, String code = '4006381333931'}) async {
    if (size != null) {
      await db.savePack(code, name: name, kcal100: null, source: KcalSource.own, amount: size, unit: FoodUnit.g);
    } else {
      await buy([name]);
    }
    await db.notePrice((await grocery(name)).id, (await db.enterShop('Rewe', DateTime.now())).id, cents);
  }

  Future<void> show(WidgetTester tester, Widget page, {Size size = const Size(360, 3000), double scale = 1}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        debugShowCheckedModeBanner: false,
        theme: buildTheme(Brightness.light),
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: page,
      ),
    );
    for (var i = 0; i < 4; i++) {
      await settled(tester, db);
    }
  }

  Widget food() => FoodScreen(db: db, live: ValueNotifier<Today?>(null), selected: true);
  Widget page(Dish d) => DishScreen(db: db, live: ValueNotifier<Today?>(null), dish: d);

  final rows = find.descendant(of: find.byKey(const ValueKey('ideen')), matching: find.byType(TrackRow));
  List<(String, String)> ideas(WidgetTester tester) => [
    for (final r in tester.widgetList<TrackRow>(rows)) (r.title, r.meta),
  ];

  group('Reste', () {
    testWidgets('was da ist, steht vorn, mit dem, was wohl fehlt; „Leer“ ändert es', (tester) async {
      await tester.runAsync(() async {
        await dish('Auflauf', '250 g Nudeln\n150 g Käse\n200 ml Sahne');
        await dish('Lauchnudeln', '250 g Nudeln\nLauch\nSalz');
        await dish('Reispfanne', '150 g Reis\n2 Möhren\nÖl\nSalz und Pfeffer');
        await buy(['Reis', 'Möhren', 'Nudeln']);
        // „Leer“ gilt erst ab dem Tag nach dem Kauf
        await db.update(db.purchases).write(PurchasesCompanion(day: Value(daysBefore(day, 1))));
      });
      await show(tester, food());
      expect(ideas(tester), [
        ('Reispfanne', 'Kochen\nAlles da'),
        ('Lauchnudeln', 'Kochen\nFehlt wohl: Lauch'),
        ('Auflauf', 'Kochen'),
      ]);
      await tester.runAsync(() async => db.usedUp((await grocery('Möhren')).id));
      await settled(tester, db);
      await settled(tester, db);
      expect(ideas(tester).toMap()['Reispfanne'], 'Kochen\nFehlt wohl: Möhren');
    });

    testWidgets('gestern gegessen kommt nicht, auch wenn alles da ist', (tester) async {
      await tester.runAsync(() async {
        await eaten(await dish('Reisbrei', '250 g Reis'), daysBefore(day, 1));
        await dish('Suppe', '2 Möhren');
        await buy(['Reis']);
      });
      await show(tester, food());
      expect(ideas(tester), [('Suppe', 'Kochen')]);
    });

    testWidgets('ohne „Zuhause“ und mit unlesbarem Kauf steht alles wie bisher', (tester) async {
      await tester.runAsync(() async {
        await eaten(await dish('Alt', 'Reis'), daysBefore(day, 50));
        await eaten(await dish('Neulich', 'Nudeln'), daysBefore(day, 5));
      });
      await show(tester, food());
      final before = ideas(tester);
      expect([for (final (name, _) in before) name], ['Alt', 'Neulich']);
      await tester.runAsync(() async {
        await buy(['Nudeln']);
        await db.customStatement("UPDATE purchases SET day = 'kaputt'");
      });
      await show(tester, food());
      expect(ideas(tester), before);
    });

    test('Text zu dem, was fehlt', () {
      String? text(int there, List<String> missing) => homeText(DishIdea(dishId: '', there: there, missing: missing));
      expect(text(0, []), isNull);
      expect(text(0, ['Lauch']), isNull);
      expect(text(1, ['Lauch', 'Sahne']), isNull);
      expect(text(2, []), 'Alles da');
      expect(text(2, ['Lauch', 'Sahne']), 'Fehlt wohl: Lauch und Sahne');
      expect(text(3, ['Lauch', 'Sahne', 'Reis']), 'Fehlt wohl: Lauch, Sahne und Reis');
      expect(text(4, ['Lauch', 'Sahne', 'Reis', 'Eier']), 'Fehlt wohl: Lauch, Sahne und 2 mehr');
    });
  });

  group('Kosten', () {
    testWidgets('eine Zahl je Portion, ohne Kalorien; ohne Preis fehlt die Zeile', (tester) async {
      final semantics = tester.ensureSemantics();
      final d = await tester.runAsync(() => dish('Reispfanne', '500 g Reis\n1 Packung Tiefkühlgemüse\nSalz'));
      await show(tester, page(d!));
      expect(find.textContaining('kostet'), findsNothing);
      await tester.runAsync(() async {
        await onShelf('Reis', 249, size: 1000);
        await onShelf('Tiefkühlgemüse', 199);
      });
      await show(tester, page(d));
      // 124,5 und 199 Cent für zwei
      expect(find.text('Eine Portion kostet etwa 1,60\u00a0€.'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp(r'Eine Portion kostet etwa 1 Euro 60\.')), findsOneWidget);
      expect(find.textContaining('kcal'), findsNothing);
      // je Portion bleibt es dabei, auch für mehr Leute
      await tester.tap(find.byTooltip('Eine Portion mehr'));
      await tester.pumpAndSettle();
      expect(find.text('Eine Portion kostet etwa 1,60\u00a0€.'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('Größe steht auf dem Bon, was keinen Preis hat, wird genannt', (tester) async {
      final d = await tester.runAsync(() async {
        await buy(['Nudeln', 'Hackfleisch']);
        final id = await db.addDraft(
          bon.scan(
            [bon.goods('NUDELN 500G', 100, guess: 'Nudeln'), bon.goods('HACKFL GEM 400G', 400, guess: 'Hackfleisch')],
            date: day,
            time: '00:01',
          ),
        );
        for (final l in (await db.checkPage(id)).lines.where((l) => l.pick == null)) {
          await db.pickLine(id, l.key, pickKnown(await grocery(l.line.guess!)));
        }
        await db.enterReceipt(id);
        return dish('Hacknudeln', '250 g Nudeln\n400 g Hackfleisch\nLauch');
      });
      await show(tester, page(d!));
      expect(find.text('Eine Portion kostet etwa 2,30\u00a0€, ohne Lauch.'), findsOneWidget);
    });

    test('unter anderer Zahlform gekauft, und Bons über 180 Tage bleiben ungelesen', () async {
      Future<void> receipt(String on, String number, int cents) async {
        final id = await db.addDraft(
          bon.scan(
            [bon.goods('ZWIEBELN 500G', cents, guess: 'Zwiebeln')],
            date: on,
            time: '00:01',
            number: number,
          ),
        );
        for (final l in (await db.checkPage(id)).lines.where((l) => l.pick == null)) {
          await db.pickLine(id, l.key, pickKnown(await grocery('Zwiebeln')));
        }
        await db.enterReceipt(id);
      }

      await buy(['Zwiebeln']);
      final d = await dish('Zwiebelsuppe', '1 kg Zwiebel, in Ringen');
      await receipt(daysBefore(day, 180), '1', 100);
      expect((await db.costOf(d))!.cents, 100);
      await receipt(daysBefore(day, 181), '2', 300);
      final old = (await db.liveReceipts()).last;
      expect(old.day, daysBefore(day, 181));
      await db.customStatement("UPDATE receipt_lines SET kind = 'kaputt' WHERE receipt_id = '${old.id}'");
      expect((await db.costOf(d))!.cents, 100);
    });

    testWidgets('ein unlesbarer Preis nimmt nur die Zeile weg', (tester) async {
      final d = await tester.runAsync(() async {
        await onShelf('Reis', 249, size: 1000);
        await db.customStatement("UPDATE shelf_prices SET day = 'kaputt'");
        return dish('Reis', '500 g Reis');
      });
      await show(tester, page(d!));
      expect(find.text('500 g Reis'), findsOneWidget);
      expect(find.textContaining('kostet'), findsNothing);
    });

    test('Text mit mehreren Lücken', () {
      expect(
        costText(const DishCost(cents: 210, missing: ['Butter', 'Käse', 'Senf'])),
        'Eine Portion kostet etwa 2,10\u00a0€, ohne Butter, Käse und Senf.',
      );
    });
  });

  testWidgets('320 und 412 breit, Schrift 100 und 200 %: nichts ist abgeschnitten', (tester) async {
    final semantics = tester.ensureSemantics();
    final d = await tester.runAsync(() async {
      await onShelf('Couscous', 189, size: 500);
      await onShelf('Hackfleisch', 599, size: 500, code: '96385074');
      await buy(['Couscous', 'Hackfleisch', 'Paprika', 'Gemüsebrühe']);
      const lines =
          '500 g Couscous\n500 g Hackfleisch\nPetersilie\nSalz\n2 Paprika\n1 TL Gemüsebrühe\nZitronen\nRosinen';
      await eaten(await dish('Bunter Salat', lines), daysBefore(day, 20));
      return dish('Couscous mit Hackfleisch', '500 g Couscous\n500 g Hackfleisch\nPetersilie', servings: 6);
    });
    for (final width in [320.0, 412.0]) {
      for (final scale in [1.0, 2.0]) {
        for (final (name, screen, text) in [
          ('essen', food(), 'Fehlt wohl: Petersilie, Zitronen und Rosinen'),
          ('gericht', page(d!), 'Eine Portion kostet etwa 1,30\u00a0€, ohne Petersilie.'),
        ]) {
          await show(tester, screen, size: Size(width, 1600 * scale), scale: scale);
          final where = '$name $width $scale';
          expect(tester.takeException(), isNull, reason: where);
          final line = find.textContaining(text);
          expect(line, findsOneWidget, reason: where);
          final words = tester.renderObject<RenderParagraph>(
            find.descendant(of: line, matching: find.byType(RichText)),
          );
          expect(words.didExceedMaxLines, isFalse, reason: where);
          await expectLater(tester, meetsGuideline(textContrastGuideline));
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await takePicture(tester, '$name-${width.toInt()}-$scale');
        }
      }
    }
    semantics.dispose();
  });
}

extension on List<(String, String)> {
  Map<String, String> toMap() => {for (final (name, meta) in this) name: meta};
}
