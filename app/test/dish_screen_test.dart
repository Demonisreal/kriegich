import 'dart:async';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/food/dish_editor.dart';
import 'package:schritt/features/food/dish_screen.dart';
import 'package:schritt/features/food/food.dart';
import 'package:schritt/features/food/meal_sheet.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/src/rust/api/food.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';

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
    await db.savePrefs(const SettingsCompanion(foodOn: Value(true), stashOn: Value(true), onboarded: Value(true)));
    day = await db.today();
  });
  tearDown(() => db.close());

  const goulash =
      '500 g Rindfleisch\n3 Zwiebeln\n1 Prise Kümmel\n1 TL Paprikapulver\n2 x 400 g Tomaten\nSalz\netwas Öl';

  Future<Dish> dish([String lines = goulash, int servings = 2, String name = 'Gulasch']) async => db.dish(
    await db.saveDish(
      DishesCompanion(name: Value(name), effort: const Value(Effort.cook), servings: Value(servings)),
      lines,
    ),
  );

  Future<T> read<T>(WidgetTester tester, Future<T> Function() from) async => (await tester.runAsync(from)) as T;

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  bool seen(Finder f) => f.evaluate().isNotEmpty;

  Future<void> until(WidgetTester tester, bool Function() there, [String? why]) async {
    for (var i = 0; i < 30 && !there(); i++) {
      await settle(tester);
    }
    expect(there(), isTrue, reason: why);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await settle(tester);
  }

  // so lange ist der Knopf nach einem Tipp gesperrt
  Future<void> pause(WidgetTester tester) =>
      tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1050)));

  Future<void> open(
    WidgetTester tester,
    Dish dish, {
    double scale = 1,
    Brightness look = Brightness.light,
    Size size = const Size(360, 1600),
    Widget? page,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        debugShowCheckedModeBanner: false,
        theme: buildTheme(look),
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => page ?? DishScreen(db: db, live: ValueNotifier<Today?>(null), dish: dish),
                ),
              ),
              child: const Text('Öffnen'),
            ),
          ),
        ),
      ),
    );
    await tap(tester, find.text('Öffnen'));
    await settle(tester);
  }

  // samt allem, was Rückgängig zurückstellen muss
  Future<Set<(String, double?, FoodUnit?, ShopOrigin)>> list() async => {
    for (final (row, g) in await db.shoppingList()) (g.name, row.amount, row.unit, row.origin),
  };

  final put = find.text('Zutaten auf die Liste');
  final more = find.byTooltip('Eine Portion mehr');
  final less = find.byTooltip('Eine Portion weniger');

  group('umrechnen', () {
    test('rundet auf das, was sich abmessen lässt', () {
      double? of(double amount, FoodUnit unit, int from, int to) => scaledAmount(amount, unit, from: from, to: to);
      expect(of(500, FoodUnit.g, 3, 2), 335);
      expect(of(1000, FoodUnit.g, 4, 5), 1250);
      expect(of(50, FoodUnit.ml, 3, 1), 17);
      expect(of(1, FoodUnit.piece, 3, 1), .5);
      expect(of(1, FoodUnit.piece, 3, 2), .5);
      expect(of(2, FoodUnit.piece, 2, 3), 3);
      expect(of(1, FoodUnit.tsp, 3, 1), .25);
      expect(of(1, FoodUnit.tbsp, 2, 3), 1.5);
      expect(of(1, FoodUnit.pack, 4, 1), .5);
      // nie auf nichts
      expect(of(1, FoodUnit.g, 100, 1), .5);
    });

    test('eine Prise bleibt eine, ohne Menge bleibt ohne, gleiche Portionen lassen alles stehen', () {
      expect(scaledAmount(1, FoodUnit.pinch, from: 2, to: 6), 1);
      expect(scaledAmount(null, null, from: 2, to: 6), isNull);
      expect(scaledAmount(33.3, FoodUnit.g, from: 3, to: 3), 33.3);
    });
  });

  testWidgets('mehr Portionen: die Mengen rechnen mit, das Rezept bleibt', (tester) async {
    final d = await read(tester, dish);
    await open(tester, d);
    expect(find.text('für 2 Portionen'), findsOneWidget);
    expect(find.text('500 g Rindfleisch'), findsOneWidget);
    expect(find.textContaining('Umgerechnet'), findsNothing);
    await tap(tester, more);
    expect(find.text('750\u00a0g Rindfleisch'), findsOneWidget);
    expect(find.text('4,5 Zwiebeln'), findsOneWidget);
    expect(find.text('1,5\u00a0TL Paprikapulver'), findsOneWidget);
    for (final same in ['1 Prise Kümmel', '2 x 400 g Tomaten', 'Salz', 'etwas Öl']) {
      expect(find.text(same), findsOneWidget, reason: same);
    }
    expect(find.text('Umgerechnet. Im Rezept bleibt es bei 2 Portionen.'), findsOneWidget);
    expect(find.text('Nicht umgerechnet: 2 x 400 g Tomaten.'), findsOneWidget);
    expect(find.textContaining('kcal'), findsNothing);
    expect(find.textContaining('Kalorien'), findsNothing);
    expect((await read(tester, () => db.dish(d.id))).servings, 2);
    expect((await read(tester, () => db.dishLines(d.id))).first.raw, '500 g Rindfleisch');
  });

  testWidgets('Bereiche rechnen an beiden Enden, ausgeschriebene Mengen nennt der Hinweis', (tester) async {
    final d = await read(
      tester,
      () => dish('2–3 Eier\n200-300 g Reis\n0,5 bis 1 kg Mehl\neine Zwiebel\nhalbe Gurke\nein paar Oliven\nSalz', 1),
    );
    await open(tester, d);
    expect(find.textContaining('Nicht umgerechnet'), findsNothing);
    await tap(tester, more);
    for (final line in ['4–6 Eier', '400–600\u00a0g Reis', '1–2\u00a0kg Mehl', 'eine Zwiebel', 'Salz']) {
      expect(find.text(line), findsOneWidget, reason: line);
    }
    expect(find.text('Nicht umgerechnet: eine Zwiebel, halbe Gurke.'), findsOneWidget);
    await tap(tester, put);
    await until(tester, () => seen(find.text('Steht auf der Liste')));
    // im Laden gilt weiter das kleinere Ende
    expect({for (final (name, amount, _, _) in await read(tester, list)) (name, amount)}, contains(('Eier', 4.0)));
  });

  testWidgets('steht das Gericht im Plan, gilt es dort als aufgeschrieben, Rückgängig auch dafür', (tester) async {
    final d = await read(tester, () => dish('500 g Rindfleisch'));
    await tester.runAsync(() async {
      for (final ahead in [-1, 2, 5]) {
        await db.planDish(daysBefore(day, -ahead), d.id);
      }
    });
    Future<List<bool>> listed() async => [
      for (final (row, _) in await read(tester, () => db.planBetween(daysBefore(day, 1), daysBefore(day, -9))))
        row.listedAt != null,
    ];
    await open(tester, d);
    await tap(tester, put);
    await until(tester, () => seen(find.text('Steht auf der Liste')));
    expect(await listed(), [false, true, false]);
    await tap(tester, find.text('Rückgängig'));
    await until(tester, () => seen(put));
    expect(await listed(), [false, false, false]);
    expect(await read(tester, list), isEmpty);
  });

  testWidgets('eine Zutat abgehakt oder gelöscht: für den Rest erst fragen', (tester) async {
    final d = await read(tester, () => dish('500 g Rindfleisch\n3 Zwiebeln\nSalz'));
    for (final gone in [db.tickItem, db.deleteItem]) {
      await open(tester, d);
      await tap(tester, put);
      await until(tester, () => seen(find.text('Steht auf der Liste')));
      await pause(tester);
      await tester.runAsync(() async {
        await gone((await db.shoppingList()).firstWhere((r) => r.$2.name == 'Zwiebeln').$1.id);
      });
      await until(tester, () => seen(put));
      final before = await read(tester, list);
      await tap(tester, put);
      expect(find.text('Ein Teil steht schon auf der Liste. Dazu kämen alle Mengen für 2 Portionen.'), findsOneWidget);
      await tap(tester, find.text('Nein'));
      expect(await read(tester, list), before);
      await tap(tester, put);
      await tap(tester, find.text('Alles dazu'));
      await until(tester, () => seen(find.text('Steht auf der Liste')));
      expect({for (final r in await read(tester, list)) r.$1: r.$2}, containsPair('Rindfleisch', 1000));
      await tester.runAsync(() async {
        for (final (row, _) in await db.shoppingList()) {
          await db.deleteItem(row.id);
        }
      });
    }
  });

  testWidgets('steht nur eine Zutat ohne Menge schon da, verdoppelt sich nichts: keine Frage', (tester) async {
    final d = await read(tester, () => dish('500 g Rindfleisch\nSalz'));
    await tester.runAsync(
      () => db.putOnList([(name: 'Salz', amount: null, unit: null, kind: GroceryKind.food, line: null)]),
    );
    await open(tester, d);
    await tap(tester, put);
    await until(tester, () => seen(find.text('Steht auf der Liste')));
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('auf die Liste mit den umgerechneten Mengen, Rückgängig stellt alles wieder her', (tester) async {
    final d = await read(tester, () => dish('500 g Rindfleisch\n1 Zwiebel\n1 Zwiebel\n1 Prise Kümmel\nSalz', 3));
    // schon da: einmal von Hand, einmal vermutet, einmal als „Leer“
    await tester.runAsync(() async {
      await db.putOnList([
        (name: 'Rindfleisch', amount: 200, unit: FoodUnit.g, kind: GroceryKind.food, line: null),
        (name: 'Salz', amount: null, unit: null, kind: GroceryKind.food, line: null),
        (name: 'Brot', amount: null, unit: null, kind: GroceryKind.food, line: null),
      ]);
      final salt = (await db.shoppingList()).firstWhere((r) => r.$2.name == 'Salz').$1;
      await (db.update(
        db.shopping,
      )..where((s) => s.id.equals(salt.id))).write(const ShoppingCompanion(origin: Value(ShopOrigin.empty)));
    });
    final before = await read(tester, list);
    expect(before.map((r) => r.$4), contains(ShopOrigin.empty));
    await open(tester, d);
    await tap(tester, less);
    // das Rindfleisch steht schon da
    await tap(tester, put);
    final all = find.text('Alles dazu');
    await tester.tap(all);
    await tester.tap(all, warnIfMissed: false);
    await until(tester, () => seen(find.text('Steht auf der Liste')));
    expect(find.text('Auf der Liste: Zutaten für Gulasch'), findsOneWidget);
    expect(
      {for (final (name, amount, _, _) in await read(tester, list)) (name, amount)},
      {('Rindfleisch', 535.0), ('Zwiebel', 1.0), ('Kümmel', 1.0), ('Salz', null), ('Brot', null)},
    );
    await tap(tester, find.text('Rückgängig'));
    await until(tester, () => seen(put));
    expect(await read(tester, list), before);
  });

  testWidgets('steht schon da: erst fragen, „Nein“ ändert nichts, „Noch mal dazu“ zählt zusammen', (tester) async {
    final d = await read(tester, () => dish('500 g Rindfleisch\nSalz'));
    await open(tester, d);
    await tap(tester, put);
    await until(tester, () => seen(find.text('Steht auf der Liste')));
    await pause(tester);
    await tap(tester, more);
    await tap(tester, find.text('Steht auf der Liste'));
    expect(
      find.text(
        'Die Zutaten für Gulasch stehen schon auf der Liste. Dazu kämen noch einmal die Mengen für 3 Portionen.',
      ),
      findsOneWidget,
    );
    await tap(tester, find.text('Nein'));
    expect((await read(tester, list)).map((r) => r.$2), [500, null]);

    // auch neu geöffnet weiß die Seite es noch
    await open(tester, d);
    await tap(tester, find.text('Steht auf der Liste'));
    await tap(tester, find.text('Noch mal dazu'));
    expect({for (final r in await read(tester, list)) r.$2}, {1000, null});
    await tap(tester, find.text('Rückgängig'));
    expect({for (final r in await read(tester, list)) r.$2}, {500, null});

    // eingekauft: dann darf es ohne Frage wieder drauf
    await tester.runAsync(() async {
      for (final (row, _) in await db.shoppingList()) {
        await db.tickItem(row.id);
      }
    });
    await until(tester, () => seen(put));
  });

  testWidgets('steht aus Version 23 noch „Dosen Tomaten“ als Stück da: auch dann erst fragen', (tester) async {
    await tester.runAsync(
      () =>
          db.putOnList([(name: 'Dosen Tomaten', amount: 2, unit: FoodUnit.piece, kind: GroceryKind.food, line: null)]),
    );
    final d = await read(tester, () => dish('2 Dosen Tomaten', 3));
    await open(tester, d);
    await tap(tester, find.text('Steht auf der Liste'));
    await tap(tester, find.text('Noch mal dazu'));
    await until(tester, () => seen(find.text('Auf der Liste: Zutaten für Gulasch')));
    expect(await read(tester, list), {('Dosen Tomaten', 4.0, FoodUnit.pack, ShopOrigin.hand)});
  });

  testWidgets('nur Sachen ohne Menge, alles schon da: ein Satz, nichts doppelt', (tester) async {
    final d = await read(tester, () => dish('Salz\nÖl'));
    await tester.runAsync(
      () => db.putOnList([
        for (final name in ['Salz', 'Öl']) (name: name, amount: null, unit: null, kind: GroceryKind.food, line: null),
      ]),
    );
    await open(tester, d);
    await tap(tester, find.text('Steht auf der Liste'));
    expect(find.text('Steht alles schon auf der Liste.'), findsOneWidget);
    expect(await read(tester, list), hasLength(2));
  });

  testWidgets('zwei schnelle Tipps tragen nur einmal ein', (tester) async {
    final d = await read(tester, () => dish('500 g Rindfleisch'));
    await open(tester, d);
    await tester.tap(put);
    await tester.tap(put, warnIfMissed: false);
    await until(tester, () => seen(find.text('Steht auf der Liste')));
    expect((await read(tester, list)).single.$2, 500);
  });

  testWidgets('scheitert es, steht nichts halb da und der nächste Tipp geht', (tester) async {
    final d = await read(tester, dish);
    await open(tester, d);
    await tester.runAsync(
      () => db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON shopping BEGIN SELECT RAISE(ABORT, 'voll'); END"),
    );
    await tap(tester, put);
    await until(tester, () => seen(find.text(notSaved)));
    expect(await read(tester, list), isEmpty);
    expect(await read(tester, db.liveGroceries), isEmpty);
    await tester.runAsync(() => db.customStatement('DROP TRIGGER voll'));
    await tap(tester, put);
    await until(tester, () => seen(find.text('Steht auf der Liste')));
  });

  testWidgets('„Gekocht“ nach dem Umrechnen: der Topf hat so viele Portionen', (tester) async {
    final d = await read(tester, () => dish('500 g Rindfleisch\nSalz'));
    await open(tester, d);
    await tap(tester, more);
    await tap(tester, more);
    await tap(tester, find.text('Gekocht'));
    await until(tester, () => seen(find.byType(MealSheet)));
    final pot = (await read(tester, () => db.potsBetween(day, day))).single;
    expect(pot.servings, 4);
    expect([for (final p in potParts(pot)) p.amount], [1000, null]);
  });

  testWidgets('mit Kalorien: die Summe rechnet mit, je Portion bleibt', (tester) async {
    final d = await read(tester, () => dish('400 g Kartoffeln'));
    await tester.runAsync(() async {
      await db.savePrefs(const SettingsCompanion(kcalOn: Value(true)));
      await db.pickKcal(LineSpot((await db.dishLines(d.id)).single.id), kcal100: const Value(75));
    });
    await open(tester, d);
    expect(find.text('Zusammen etwa 300\u00a0kcal, je Portion etwa 150\u00a0kcal.'), findsOneWidget);
    await tap(tester, more);
    expect(find.text('600\u00a0g Kartoffeln'), findsOneWidget);
    expect(find.text('Zusammen etwa 450\u00a0kcal, je Portion etwa 150\u00a0kcal.'), findsOneWidget);
  });

  group('Editor', () {
    // hinter dieser Transaktion wartet jedes Schreiben
    Future<Completer<void>> hold(WidgetTester tester) => read(tester, () async {
      final begun = Completer<void>(), go = Completer<void>();
      unawaited(
        db.transaction(() async {
          await db.customSelect('SELECT 1').get();
          begun.complete();
          await go.future;
        }),
      );
      await begun.future;
      return go;
    });

    // ohne Blick in die Datenbank, der hinge hinter dem Speichern fest
    Future<void> release(WidgetTester tester, Completer<void> go) async {
      go.complete();
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
    }

    testWidgets('Zurück mitten im Speichern: er bleibt zu und fragt nicht', (tester) async {
      final d = await read(tester, dish);
      final lines = await read(tester, () => db.dishLines(d.id));
      await open(
        tester,
        d,
        page: DishEditor(db: db, dish: d, lines: lines),
      );
      await tester.enterText(find.byType(TextField).first, 'Rindergulasch');
      await tester.pump();
      final go = await hold(tester);
      await tester.tap(find.text('Speichern'));
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(DishEditor), findsOneWidget);
      await release(tester, go);
      await until(tester, () => !seen(find.byType(DishEditor)));
      expect((await read(tester, () => db.dish(d.id))).name, 'Rindergulasch');
    });

    testWidgets('auch beim Löschen ohne Änderung', (tester) async {
      final d = await read(tester, dish);
      final lines = await read(tester, () => db.dishLines(d.id));
      await open(
        tester,
        d,
        page: DishEditor(db: db, dish: d, lines: lines),
      );
      final go = await hold(tester);
      await tester.tap(find.text('Gericht löschen'));
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(DishEditor), findsOneWidget);
      await release(tester, go);
      await until(tester, () => !seen(find.byType(DishEditor)));
      expect(await read(tester, db.liveDishes), isEmpty);
    });

    testWidgets('scheitert es, geht Zurück wieder und fragt', (tester) async {
      final d = await read(tester, dish);
      await open(
        tester,
        d,
        page: DishEditor(db: db, dish: d),
      );
      await tester.runAsync(
        () => db.customStatement("CREATE TRIGGER voll BEFORE UPDATE ON dishes BEGIN SELECT RAISE(ABORT, 'voll'); END"),
      );
      await tester.enterText(find.byType(TextField).first, 'Rindergulasch');
      await tap(tester, find.text('Speichern'));
      await until(tester, () => seen(find.text(notSaved)));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Änderungen verwerfen?'), findsOneWidget);
    });
  });

  testWidgets('Tippflächen, Kontrast, 200 % und lange Namen', (tester) async {
    final semantics = tester.ensureSemantics();
    final d = await read(
      tester,
      () => dish('$goulash\n1,5 kg vorwiegend festkochende Kartoffeln vom Wochenmarkt', 2, 'Gulasch mit Kartoffeln'),
    );
    for (final look in Brightness.values) {
      for (final scale in [1.0, 2.0]) {
        await open(tester, d, look: look, scale: scale, size: Size(360, 1000 * scale));
        await tap(tester, more);
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await takePicture(tester, 'gericht-${look.name}-$scale');
      }
    }
    semantics.dispose();
  });
}
