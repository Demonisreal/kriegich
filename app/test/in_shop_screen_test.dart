import 'dart:async';

import 'package:drift/drift.dart' show ApplyInterceptor, QueryExecutor, QueryInterceptor, Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/services.dart' show MethodCall, rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/prices.dart';
import 'package:schritt/data/shops.dart';
import 'package:schritt/features/food/aisle_order_screen.dart';
import 'package:schritt/features/food/food.dart' show foodOff;
import 'package:schritt/features/food/in_shop.dart';
import 'package:schritt/features/food/in_shop_screen.dart';
import 'package:schritt/features/food/shopping_screen.dart';
import 'package:schritt/features/money/amounts.dart' show euros;
import 'package:schritt/features/shell/suggestions.dart' show MarkedChip;
import 'package:schritt/features/today/track.dart' show CheckRing;
import 'package:schritt/src/rust/api/food.dart';
import 'package:schritt/src/rust/api/shop.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';

// auf dem Handy liegt die Datenbank in einem eigenen Isolate und antwortet erst Bilder später
class _Slow extends QueryInterceptor {
  Completer<void>? gate;
  String on = 'FROM "shopping"';

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) async {
    if (statement.contains(on)) await gate?.future;
    return super.runSelect(executor, statement, args);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  // was am Kanal für den Bildschirm ankam
  final kept = <Object?>[];

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });
  setUp(() async {
    rootBundle.clear();
    kept.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(screenChannel, (
      MethodCall call,
    ) async {
      kept.add(call.arguments);
      return null;
    });
    db = await bareDb();
    await db.savePrefs(
      const SettingsCompanion(
        foodOn: Value(true),
        stashOn: Value(true),
        shopOn: Value(true),
        lowOn: Value(true),
        onboarded: Value(true),
      ),
    );
  });
  tearDown(() => db.close());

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

  Future<T> ask<T>(WidgetTester tester, Future<T> Function() query) async => (await tester.runAsync(query)) as T;

  Future<void> block(WidgetTester tester, String table, [String on = 'UPDATE']) => tester.runAsync(
    () => db.customStatement("CREATE TRIGGER voll BEFORE $on ON $table BEGIN SELECT RAISE(ABORT, 'voll'); END"),
  );
  Future<void> unblock(WidgetTester tester) => tester.runAsync(() => db.customStatement('DROP TRIGGER voll'));

  Future<void> show(
    WidgetTester tester,
    Widget page,
    Finder ready, {
    double scale = 1,
    Brightness look = Brightness.light,
    Size size = const Size(360, 1600),
    TextScaler? scaler,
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
        builder: (context, page) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: scaler),
          child: RepaintBoundary(key: pictureFrame, child: page),
        ),
        home: page,
      ),
    );
    await until(tester, () => seen(ready));
  }

  Future<void> put(String name, {double? amount, FoodUnit? unit, GroceryKind kind = GroceryKind.food}) =>
      db.putOnList([(name: name, amount: amount, unit: unit, kind: kind, line: null)]);

  Future<void> weekly() async {
    await put('Tiefkühlpizza', amount: 2, unit: FoodUnit.pack);
    await put('Milch');
    await put('Datteln');
    await put('Brot');
    await put('Butter');
  }

  Future<bool> open(WidgetTester tester, String name) async =>
      (await ask(tester, db.shoppingList)).firstWhere((r) => r.$2.name == name).$1.doneAt == null;

  Finder ring(String name) => find.descendant(
    of: find.ancestor(of: find.text(name), matching: find.byType(InkWell)).first,
    matching: find.byType(CheckRing),
  );

  Future<Shop> enter(
    WidgetTester tester, {
    String name = 'Rewe',
    double scale = 1,
    Brightness look = Brightness.light,
    Size size = const Size(360, 1600),
  }) async {
    final shop = await ask(tester, () => db.enterShop(name, DateTime.now().subtract(const Duration(minutes: 1))));
    await show(
      tester,
      InShopScreen(db: db, shop: shop),
      find.text(name),
      scale: scale,
      look: look,
      size: size,
    );
    await until(tester, () => seen(find.byType(CheckRing)));
    return shop;
  }

  group('Einkaufsliste', () {
    Finder amount(String name) =>
        find.byWidgetPredicate((w) => w is Text && (w.semanticsLabel?.endsWith('Menge von $name ändern') ?? false));

    testWidgets('die Menge steht unter dem Namen, bei normaler Schrift wird keine Zeile höher', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(() async {
        await weekly();
        await put('Spülmaschinentabs', kind: GroceryKind.household);
      });
      for (final scaler in const [TextScaler.noScaling, TextScaler.linear(2), AndroidScaler(1.3), AndroidScaler(2)]) {
        await show(
          tester,
          ShoppingScreen(db: db),
          find.text('Brot'),
          size: const Size(360, 1600),
          scaler: scaler,
        );
        for (final name in ['Tiefkühlpizza', 'Milch', 'Datteln', 'Brot', 'Butter', 'Spülmaschinentabs']) {
          final under = tester.getRect(find.ancestor(of: amount(name), matching: find.byType(TextButton)));
          expect(under.top, greaterThanOrEqualTo(tester.getRect(find.text(name)).bottom), reason: '$name $scaler');
          if (scaler == TextScaler.noScaling) {
            expect(tester.renderObject<RenderParagraph>(find.text(name)).size.height, lessThan(32), reason: name);
          }
        }
        double top(String name) => tester.getTopLeft(find.text(name)).dy;
        if (scaler == TextScaler.noScaling) expect(top('Brot') - top('Datteln'), lessThan(72));
        expect(tester.widget<Text>(amount('Tiefkühlpizza')).data, '2\u00a0Packungen');
        expect(tester.widget<Text>(amount('Milch')).data, 'Menge');
        expect(tester.takeException(), isNull, reason: '$scaler');
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await takePicture(tester, 'liste-360-$scaler');
      }
      semantics.dispose();
    });

    testWidgets('Menge ändern mit Rückgängig, der Tipp auf die Zeile hakt weiter ab', (tester) async {
      await tester.runAsync(() async {
        await put('Mehl', amount: 250, unit: FoodUnit.g);
        await put('Klopapier', kind: GroceryKind.household);
      });
      Future<(double?, FoodUnit?)> stored(String name) async {
        final row = (await ask(tester, db.shoppingList)).firstWhere((r) => r.$2.name == name).$1;
        return (row.amount, row.unit);
      }

      await show(tester, ShoppingScreen(db: db), find.text('Mehl'));
      await tap(tester, amount('Mehl'));
      await tap(tester, find.byTooltip('Mehr'));
      await takePicture(tester, 'einkaufen_menge');
      await tap(tester, find.text('Fertig'));
      expect(await stored('Mehl'), (300, FoodUnit.g));
      expect(find.text('Mehl: 300\u00a0g'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      expect(await stored('Mehl'), (250, FoodUnit.g));

      await tap(tester, amount('Klopapier'));
      await tap(tester, find.byTooltip('Mehr'));
      await tap(tester, find.byTooltip('Mehr'));
      await tap(tester, find.text('Fertig'));
      expect(await stored('Klopapier'), (2, FoodUnit.pack));
      await takePicture(tester, 'einkaufen_liste');
      // die Sperre gegen den Doppeltipp misst echte Zeit
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1100)));
      await tap(tester, find.text('Klopapier').first);
      await until(tester, () => !seen(amount('Klopapier')));
      expect(await open(tester, 'Klopapier'), isFalse);
      expect((await ask(tester, () => db.select(db.purchases).get())).single.packs, 2);
    });

    testWidgets('Menge: speichern scheitert, danach steht die alte da', (tester) async {
      await tester.runAsync(() => put('Mehl', amount: 250, unit: FoodUnit.g));
      await show(tester, ShoppingScreen(db: db), find.text('Mehl'), scale: 2);
      expect(tester.getTopLeft(amount('Mehl')).dy, greaterThan(tester.getBottomLeft(find.text('Mehl')).dy));
      await takePicture(tester, 'einkaufen_liste_gross');
      await tap(tester, amount('Mehl'));
      expect(tester.takeException(), isNull);
      await tap(tester, find.byTooltip('Weniger'));
      await block(tester, 'shopping');
      await tap(tester, find.text('Fertig'));
      expect(find.text(notSaved), findsOneWidget);
      expect((await ask(tester, db.shoppingList)).single.$1.amount, 250);
    });

    testWidgets('„Oft gebraucht“ beginnt mit dem, was am häufigsten gekauft wurde', (tester) async {
      await tester.runAsync(() async {
        for (final name in ['Datteln', 'Hafermilch', 'Datteln']) {
          await put(name);
          final row = (await db.shoppingList()).firstWhere((r) => r.$1.doneAt == null).$1;
          await db.tickItem(row.id);
        }
      });
      await show(tester, ShoppingScreen(db: db), find.text('Oft gebraucht'), size: const Size(360, 2600));
      final chips = [for (final c in tester.widgetList<MarkedChip>(find.byType(MarkedChip))) c.text];
      expect(chips.take(3), ['Datteln', 'Hafermilch', 'Brot']);
      expect(chips, containsAll(['Deo', 'Backpapier', 'Alufolie']));
      expect(chips.toSet(), hasLength(chips.length));
      await takePicture(tester, 'einkaufen_oft');
    });

    testWidgets('ein Name mit Zahl vorn bleibt als Vorschlag, wie er ist', (tester) async {
      await tester.runAsync(() async {
        await put('4 Käse Pizza');
        await db.tickItem((await db.shoppingList()).single.$1.id);
      });
      await show(tester, ShoppingScreen(db: db), find.text('Oft gebraucht'), size: const Size(360, 2600));
      await tap(tester, find.widgetWithText(MarkedChip, '4 Käse Pizza'));
      final rows = await ask(tester, db.shoppingList);
      expect([for (final (_, g) in rows) g.name], ['4 Käse Pizza', '4 Käse Pizza']);
      expect(rows.every((r) => r.$1.amount == null), isTrue);
      expect(find.text('Auf der Liste: 4 Käse Pizza'), findsOneWidget);
    });

    testWidgets('„Im Laden“: Laden wählen, abhaken, „Fertig“ sagt die Zahl', (tester) async {
      await tester.runAsync(weekly);
      await show(tester, ShoppingScreen(db: db), find.text('Im Laden'));
      await tap(tester, find.text('Im Laden'));
      await until(tester, () => seen(find.text('In welchem Laden bist du?')));
      await tap(tester, find.text('Liste öffnen'));
      expect(find.text('Tipp den Laden an oder schreib ihn auf.'), findsOneWidget);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Rewe'));
      await tap(tester, find.text('Liste öffnen'));
      await until(tester, () => seen(find.text('Noch 5 Sachen')));
      // die Datenbank kennt nur ganze Sekunden
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1100)));
      await tap(tester, find.text('Brot').last);
      await tap(tester, find.text('Milch'));
      await until(tester, () => seen(find.text('Noch 3 Sachen')));
      await tap(tester, find.text('Fertig'));
      await until(tester, () => !seen(find.byType(InShopScreen)));
      expect(find.text('Eingekauft: 2 Sachen.'), findsOneWidget);
      expect(await open(tester, 'Butter'), isTrue);
    });

    testWidgets('die erste Zeile klebt nicht unter „Im Laden“', (tester) async {
      await tester.runAsync(weekly);
      await show(tester, ShoppingScreen(db: db), find.text('Im Laden'));
      final button = tester.getRect(find.widgetWithText(FilledButton, 'Im Laden'));
      final first = [for (final e in find.byType(Text).evaluate()) tester.getRect(find.byWidget(e.widget))]
          .where((r) => r.top >= button.bottom)
          .map((r) => r.top)
          .reduce((a, b) => a < b ? a : b);
      expect(first - button.bottom, greaterThanOrEqualTo(20));
    });

    testWidgets('leere Liste oder Bereich aus: kein „Im Laden“', (tester) async {
      await show(tester, ShoppingScreen(db: db), find.text('Die Liste ist leer.'));
      expect(find.text('Im Laden'), findsNothing);
      await tester.runAsync(() async {
        await put('Milch');
        await db.savePrefs(const SettingsCompanion(shopOn: Value(false)));
      });
      await show(tester, ShoppingScreen(db: db), find.text('Milch'));
      expect(find.widgetWithText(FilledButton, 'Im Laden'), findsNothing);
    });

    testWidgets('der letzte Laden ist vorgewählt, nach einem Haken geht es ohne Nachfrage weiter', (tester) async {
      await tester.runAsync(() async {
        await weekly();
        await db.enterShop('Bäcker am Markt', DateTime.now().subtract(const Duration(minutes: 5)));
      });
      await show(tester, ShoppingScreen(db: db), find.text('Im Laden'));
      await tap(tester, find.text('Im Laden'));
      await until(tester, () => seen(find.text('In welchem Laden bist du?')));
      expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Bäcker am Markt')).selected, isTrue);
      await tester.runAsync(() async => db.tickItem((await db.shoppingList()).first.$1.id));
      await show(tester, ShoppingScreen(db: db), find.text('Im Laden'));
      await tap(tester, find.text('Im Laden'));
      await until(tester, () => seen(find.byType(InShopScreen)));
      expect(find.text('Bäcker am Markt'), findsOneWidget);
    });

    testWidgets('lässt sich der Laden nicht speichern, bleibt der Name stehen', (tester) async {
      await tester.runAsync(weekly);
      await show(tester, ShoppingScreen(db: db), find.text('Im Laden'));
      await tap(tester, find.text('Im Laden'));
      await tester.enterText(find.byType(TextField).last, 'Hofladen');
      await block(tester, 'shops', 'INSERT');
      await tap(tester, find.text('Liste öffnen'));
      await until(tester, () => seen(find.text(notSaved)));
      expect(find.text('Hofladen'), findsOneWidget);
      await unblock(tester);
      await tap(tester, find.text('Liste öffnen'));
      await until(tester, () => seen(find.byType(InShopScreen)));
    });
  });

  group('Im Laden', () {
    testWidgets('abhaken verschiebt keine Zeile, noch ein Tipp nimmt den Haken zurück', (tester) async {
      await tester.runAsync(weekly);
      await enter(tester);
      const names = ['Brot', 'Milch', 'Butter', 'Tiefkühlpizza', 'Datteln'];
      List<double> tops() => [for (final n in names) tester.getTopLeft(find.text(n).last).dy];
      final before = tops();
      expect(before, [...before]..sort());
      final foot = tester.getTopLeft(find.text('Fertig'));
      await tap(tester, find.text('Milch'));
      await tap(tester, find.text('Brot').last);
      await until(tester, () => seen(find.text('Noch 3 Sachen')));
      expect(tops(), before);
      expect(find.text('Im Wagen'), findsNothing);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 600)));
      await tap(tester, ring('Milch'));
      await until(tester, () => seen(find.text('Noch 4 Sachen')));
      expect(tops(), before);
      expect(tester.getTopLeft(find.text('Fertig')), foot);
      expect(await open(tester, 'Milch'), isTrue);
    });

    testWidgets('zwei schnelle Tipps auf verschiedene Zeilen zählen beide, ein Doppeltipp einmal', (tester) async {
      await tester.runAsync(weekly);
      await enter(tester);
      await tester.tap(find.text('Milch'));
      await tester.tap(find.text('Butter'));
      await tester.tap(find.text('Butter'));
      await until(tester, () => seen(find.text('Noch 3 Sachen')));
      expect(await open(tester, 'Butter'), isFalse);
      expect(await open(tester, 'Milch'), isFalse);
    });

    testWidgets('beim nächsten Öffnen liegt Abgehaktes im Wagen, ein Tipp holt es in seinen Gang zurück', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await weekly();
        await db.enterShop('Rewe', DateTime.now().subtract(const Duration(minutes: 1)));
        final rows = await db.shoppingList();
        await db.tickItem(rows.firstWhere((r) => r.$2.name == 'Milch').$1.id);
      });
      final shop = (await ask(tester, db.liveShops)).single;
      await show(tester, InShopScreen(db: db, shop: shop), find.text('Im Wagen'));
      double top(String word) => tester.getTopLeft(find.text(word).last).dy;
      expect(top('Milch'), greaterThan(top('Im Wagen')));
      await tap(tester, find.text('Milch'));
      await until(tester, () => !seen(find.text('Im Wagen')));
      expect(top('Milch'), lessThan(top('Tiefkühl')));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 600)));
      await tester.pump(const Duration(milliseconds: 500));
      // wieder abgehakt bleibt sie dort, wo sie jetzt steht
      final place = top('Milch');
      await tap(tester, find.text('Milch'));
      await until(tester, () => seen(find.text('Noch 4 Sachen')));
      expect(top('Milch'), place);
    });

    testWidgets('alles abgehakt', (tester) async {
      await tester.runAsync(() => put('Milch'));
      await enter(tester);
      await tap(tester, find.text('Milch'));
      await until(tester, () => seen(find.text('Alles im Wagen.')));
    });

    testWidgets('scheitert der Haken, bleibt die Zeile offen und ein zweiter Tipp geht', (tester) async {
      await tester.runAsync(weekly);
      await enter(tester);
      await block(tester, 'shopping');
      await tap(tester, find.text('Milch'));
      await until(tester, () => seen(find.text(notSaved)));
      expect(find.text('Noch 5 Sachen'), findsOneWidget);
      await unblock(tester);
      await tap(tester, find.text('Milch'));
      await until(tester, () => seen(find.text('Noch 4 Sachen')));
    });

    testWidgets('„Mehr“: anderer Gang mit Rückgängig, „Gibt es hier nicht“ und zurück', (tester) async {
      await tester.runAsync(() async {
        await put('Milch');
        await put('Datteln');
      });
      await enter(tester);
      await tap(tester, find.byTooltip('Mehr zu Datteln'));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Süßes und Snacks'));
      await until(tester, () => seen(find.text('Datteln steht jetzt bei Süßes und Snacks.')));
      await until(tester, () => !seen(find.text('Sonstiges')));
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.text('Sonstiges')));

      await tap(tester, find.byTooltip('Mehr zu Datteln'));
      await tap(tester, find.text('Gibt es hier nicht'));
      await until(tester, () => seen(find.text('Noch 1 Sache')));
      expect(find.text('gibt es hier nicht'), findsOneWidget);
      await tap(tester, find.text('Milch'));
      await until(tester, () => seen(find.text('Alles andere ist im Wagen.')));
      expect(await open(tester, 'Datteln'), isTrue);
      await tap(tester, find.byTooltip('Mehr zu Datteln'));
      await tap(tester, find.text('Gibt es hier doch'));
      await until(tester, () => seen(find.text('Noch 1 Sache')));
    });

    testWidgets('nichts offen: „Etwas dazuschreiben“ führt zum Feld der Liste', (tester) async {
      await tester.runAsync(() => put('Milch'));
      await show(tester, ShoppingScreen(db: db), find.text('Im Laden'));
      await tester.runAsync(() => db.enterShop('Rewe', DateTime.now()));
      await tap(tester, find.text('Im Laden'));
      await tap(tester, find.text('Liste öffnen'));
      await until(tester, () => seen(find.byType(InShopScreen)));
      await tester.runAsync(() async => db.deleteItem((await db.shoppingList()).single.$1.id));
      await until(tester, () => seen(find.text('Auf der Liste steht nichts.')));
      expect(find.text('Fertig'), findsNothing);
      await tap(tester, find.text('Etwas dazuschreiben'));
      await until(tester, () => !seen(find.byType(InShopScreen)));
      await settle(tester);
      expect(tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus, isTrue);
    });

    testWidgets('der Bildschirm bleibt an, solange die Ansicht offen ist', (tester) async {
      await tester.runAsync(weekly);
      await enter(tester);
      expect(kept, [true]);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
      expect(kept, [true, false]);
    });

    testWidgets('zurück und gleich wieder hinein: das Ende der alten Ansicht schaltet ihn nicht aus', (tester) async {
      await tester.runAsync(weekly);
      final shop = await enter(tester);
      final nav = tester.state<NavigatorState>(find.byType(Navigator));
      void enterAgain() => unawaited(
        nav.pushReplacement<void, void>(
          MaterialPageRoute(
            builder: (_) => InShopScreen(db: db, shop: shop),
          ),
        ),
      );
      enterAgain();
      await settle(tester);
      expect(find.byType(InShopScreen), findsOneWidget);
      expect(kept.last, isTrue);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
      expect(kept.last, isFalse);
    });

    testWidgets('dm beginnt mit der Drogerie, „Anderer Laden“ wechselt', (tester) async {
      await tester.runAsync(() async {
        await put('Brot');
        await put('Zahnpasta', kind: GroceryKind.household);
      });
      await enter(tester, name: 'dm');
      double top(String word) => tester.getTopLeft(find.text(word).last).dy;
      expect(top('Zahnpasta'), lessThan(top('Brot')));
      await tap(tester, find.text('Anderer Laden'));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Lidl'));
      await tap(tester, find.text('Liste öffnen'));
      await until(tester, () => seen(find.text('Lidl')));
      expect(top('Zahnpasta'), greaterThan(top('Brot')));
    });
  });

  group('Solange die Datenbank noch liest', () {
    late _Slow slow;

    Future<void> start(WidgetTester tester) async {
      slow = _Slow();
      await tester.runAsync(() async {
        await db.close();
        db = AppDb(NativeDatabase.memory().interceptWith(slow));
        await db.savePrefs(const SettingsCompanion(foodOn: Value(true), onboarded: Value(true)));
        await weekly();
      });
      await enter(tester);
    }

    // zurück aus dem Hintergrund, die Abfrage hängt
    Future<void> resume(WidgetTester tester) async {
      slow.gate = Completer();
      for (final to in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
        tester.binding.handleAppLifecycleStateChanged(to);
      }
      for (final to in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        tester.binding.handleAppLifecycleStateChanged(to);
      }
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      tester.view.physicalSize = const Size(420, 1600);
      await tester.pump();
    }

    testWidgets('bleibt die Liste stehen, und ein Haken geht nicht verloren', (tester) async {
      await start(tester);
      await resume(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('Noch 5 Sachen'), findsOneWidget);
      await tester.tap(find.text('Milch'));
      await tester.pump();
      expect(tester.takeException(), isNull);
      slow.gate!.complete();
      slow.gate = null;
      await until(tester, () => seen(find.text('Noch 4 Sachen')));
      expect(await open(tester, 'Milch'), isFalse);
    });

    testWidgets('steht der Haken da, bevor die Angebote gelesen sind', (tester) async {
      await start(tester);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(pricesOn: Value(true))));
      await settle(tester);
      slow
        ..on = 'FROM "flyers"'
        ..gate = Completer();
      await tester.tap(find.text('Milch'));
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump(const Duration(milliseconds: 20));
      }
      final ticked = seen(find.text('Noch 4 Sachen'));
      slow.gate!.complete();
      slow.gate = null;
      await settle(tester);
      expect(ticked, isTrue);
      expect(await open(tester, 'Milch'), isFalse);
    });

    testWidgets('scheitert das Lesen, steht die Liste weiter da und der nächste Haken räumt auf', (tester) async {
      await start(tester);
      await tap(tester, find.text('Brot').last);
      await until(tester, () => seen(find.text('Noch 4 Sachen')));
      expect(find.text('Im Wagen'), findsNothing);
      await resume(tester);
      slow.gate!.completeError(StateError('Platte weg'));
      slow.gate = null;
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('Noch 4 Sachen'), findsOneWidget);
      await tap(tester, find.text('Milch'));
      await until(tester, () => seen(find.text('Noch 3 Sachen')));
      expect(find.text('Im Wagen'), findsOneWidget);
    });

    testWidgets('nach „Anderer Laden“ steht die Liste schon da', (tester) async {
      await start(tester);
      await tap(tester, find.text('Brot').last);
      await tap(tester, find.text('Anderer Laden'));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Lidl'));
      slow.gate = Completer();
      await tester.tap(find.text('Liste öffnen'));
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(tester.takeException(), isNull);
      expect(find.widgetWithText(AppBar, 'Lidl'), findsOneWidget);
      expect(find.text('Butter'), findsOneWidget);
      slow.gate!.complete();
      slow.gate = null;
      await until(tester, () => seen(find.text('Noch 4 Sachen')));
    });
  });

  testWidgets('derselbe Laden noch einmal bestätigt: der Einkauf geht weiter', (tester) async {
    await tester.runAsync(weekly);
    await enter(tester);
    await tap(tester, find.text('Milch'));
    await tap(tester, find.byTooltip('Mehr zu Datteln'));
    await tap(tester, find.text('Gibt es hier nicht'));
    await until(tester, () => seen(find.text('Noch 3 Sachen')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1100)));
    await tap(tester, find.text('Anderer Laden'));
    await tap(tester, find.text('Liste öffnen'));
    await until(tester, () => !seen(find.text('In welchem Laden bist du?')));
    expect(find.text('Milch'), findsOneWidget);
    expect(find.text('gibt es hier nicht'), findsOneWidget);
    expect(find.text('Noch 3 Sachen'), findsOneWidget);
  });

  testWidgets('das Einzige gibt es hier nicht: im Wagen liegt nichts', (tester) async {
    await tester.runAsync(() => put('Datteln'));
    await enter(tester);
    await tap(tester, find.byTooltip('Mehr zu Datteln'));
    await tap(tester, find.text('Gibt es hier nicht'));
    await until(tester, () => seen(find.text('Hier ist nichts mehr offen.')));
    expect(find.textContaining('im Wagen'), findsNothing);
  });

  testWidgets('TalkBack: erst der Haken, dann „Mehr“; der Gang, der dran ist, hat ein Zeichen', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.runAsync(weekly);
    await enter(tester);
    final spoken = [
      for (final n in tester.semantics.simulatedAccessibilityTraversal())
        '${n.label}${n.tooltip}'.replaceAll('\n', ' '),
    ];
    int at(String words) => spoken.indexWhere((s) => s.contains(words));
    final order = [
      for (final s in ['Brot abhaken', 'Mehr zu Brot', 'Milch abhaken', 'Mehr zu Milch', 'Butter abhaken']) at(s),
    ];
    expect(order, [...order]..sort());
    expect(order, everyElement(isNonNegative));
    expect(find.bySemanticsLabel(RegExp('Brot\nhier geht es weiter')), findsOneWidget);
    expect(find.byIcon(Icons.place_rounded), findsOneWidget);
    await tap(tester, find.text('Brot').last);
    await until(tester, () => seen(find.bySemanticsLabel(RegExp('Kühlregal\nhier geht es weiter'))));
    expect(find.byIcon(Icons.place_rounded), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('Bereich aus: die Seite zeigt den Schalter, die Liste bleibt', (tester) async {
    await tester.runAsync(() async {
      await put('Milch');
      await db.savePrefs(const SettingsCompanion(shopOn: Value(false)));
    });
    await show(tester, ShoppingScreen(db: db), find.text('Milch'));
    expect(find.text(shopOff), findsOneWidget);
    await takePicture(tester, 'einkaufen-aus');
    await tap(tester, find.byType(Switch));
    await until(tester, () => seen(find.widgetWithText(FilledButton, 'Im Laden')));
    expect(find.text(shopOff), findsNothing);
    // ohne „Essen“ gäbe es auch kein Einkaufen
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(foodOn: Value(false))));
    await show(tester, ShoppingScreen(db: db), find.text(foodOff));
    expect(find.byType(Switch), findsOneWidget);
    await tap(tester, find.byType(Switch));
    await until(tester, () => !seen(find.byType(Switch)));
  });

  group('Gelernte Reihenfolge', () {
    const asked = 'Du gehst hier erst zum Kühlregal, dann zum Brot. Gänge so sortieren?';

    Future<Shop> usual(WidgetTester tester) async {
      await tester.runAsync(() async {
        await weekly();
        final shop = await db.enterShop('Rewe', DateTime.now());
        for (final days in [14, 7]) {
          await walkedBefore(db, shop, DateTime.now().subtract(Duration(days: days)), [
            Aisle.chilled, Aisle.bread, Aisle.frozen, //
          ]);
        }
      });
      return enter(tester);
    }

    double top(WidgetTester tester, String word) => tester.getTopLeft(find.text(word).last).dy;

    testWidgets('„So sortieren“ stellt die Gänge um, Rückgängig bringt die Frage wieder', (tester) async {
      await usual(tester);
      expect(find.text(asked), findsOneWidget);
      expect(top(tester, 'Milch'), greaterThan(top(tester, 'Brot')));
      await tap(tester, find.text('So sortieren'));
      await until(tester, () => !seen(find.text(asked)));
      expect(find.text('Neue Reihenfolge für Rewe.'), findsOneWidget);
      expect(top(tester, 'Milch'), lessThan(top(tester, 'Brot')));
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.text(asked)));
      expect(top(tester, 'Milch'), greaterThan(top(tester, 'Brot')));
    });

    testWidgets('„Nein danke“ lässt alles, wie es ist, auch beim nächsten Mal', (tester) async {
      await usual(tester);
      await tap(tester, find.text('Nein danke'));
      await until(tester, () => !seen(find.text(asked)));
      expect(top(tester, 'Milch'), greaterThan(top(tester, 'Brot')));
      await enter(tester);
      expect(find.text(asked), findsNothing);
    });

    testWidgets('scheitert das Sortieren, bleibt die Frage stehen und geht beim zweiten Mal', (tester) async {
      await usual(tester);
      await block(tester, 'shops');
      await tap(tester, find.text('So sortieren'));
      await until(tester, () => seen(find.text(notSaved)));
      expect(find.text(asked), findsOneWidget);
      await unblock(tester);
      await tap(tester, find.text('So sortieren'));
      await until(tester, () => !seen(find.text(asked)));
    });

    testWidgets('abhaken schreibt den Weg mit, die Frage rührt sich dabei nicht', (tester) async {
      await usual(tester);
      final milk = top(tester, 'Milch');
      await tap(tester, find.text('Milch'));
      await until(tester, () => seen(find.text('Noch 4 Sachen')));
      expect((find.text(asked).evaluate().length, top(tester, 'Milch')), (1, milk));
      final last = await ask(tester, () => db.select(db.shopTicks).get());
      expect([for (final t in last.skip(6)) t.aisle], [Aisle.chilled]);
    });
  });

  group('Gänge sortieren', () {
    testWidgets('nach oben, gleich gespeichert, Rückgängig; Sonstiges fehlt in der Liste', (tester) async {
      final shop = await ask(tester, () => db.enterShop('Rewe', DateTime.now()));
      await show(tester, AisleOrderScreen(db: db, shop: shop), find.text('Brot'));
      expect(find.text('Sonstiges'), findsNothing);
      await tap(tester, find.byTooltip('Brot weiter nach oben'));
      Future<List<Aisle>> saved() async => aislesOf((await ask(tester, db.liveShops)).single);
      expect((await saved()).take(2), [Aisle.bread, Aisle.produce]);
      double top(String word) => tester.getTopLeft(find.text(word).last).dy;
      expect(top('Brot'), lessThan(top('Obst und Gemüse')));
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => top('Brot') > top('Obst und Gemüse'));
      expect((await saved()).first, Aisle.produce);
    });

    testWidgets('mit dem Griff ziehen; scheitert es, steht die alte Reihenfolge wieder da', (tester) async {
      final shop = await ask(tester, () => db.enterShop('Rewe', DateTime.now()));
      await show(tester, AisleOrderScreen(db: db, shop: shop), find.text('Brot'));
      double top(String word) => tester.getTopLeft(find.text(word).last).dy;
      Future<void> drag() async {
        final from = tester.getCenter(find.byIcon(Icons.drag_handle_rounded).first);
        final finger = await tester.startGesture(from);
        await tester.pump(const Duration(milliseconds: 100));
        for (var i = 0; i < 8; i++) {
          await finger.moveBy(const Offset(0, 10));
          await tester.pump(const Duration(milliseconds: 50));
        }
        await finger.up();
        await settle(tester);
      }

      await block(tester, 'shops');
      await drag();
      await until(tester, () => seen(find.text(notSaved)));
      expect(top('Obst und Gemüse'), lessThan(top('Brot')));
      await unblock(tester);
      await drag();
      await until(tester, () => top('Obst und Gemüse') > top('Brot'));
      expect(aislesOf((await ask(tester, db.liveShops)).single).first, Aisle.bread);
    });
  });

  group('Preise', () {
    Finder priceOn(String name) => find.descendant(
      of: find.ancestor(of: find.text(name), matching: find.byType(InkWell)).first,
      matching: find.byType(TextButton),
    );

    Finder reads(String name, String price) => find.descendant(of: priceOn(name), matching: find.text(price));

    testWidgets('eintragen: die Summe läuft mit und sagt, was fehlt', (tester) async {
      await tester.runAsync(weekly);
      await enter(tester);
      expect(find.text('Noch keine Preise. Trag einen ein, dann läuft die Summe mit.'), findsOneWidget);
      await tap(tester, priceOn('Tiefkühlpizza'));
      await tap(tester, find.text('Speichern'));
      expect(find.text('Schreib den Preis so: 1,89'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '2,49');
      await tap(tester, find.text('Speichern'));
      await until(tester, () => seen(reads('Tiefkühlpizza', '${euros(249)} je Packung')));
      expect(find.text('Im Wagen noch nichts.'), findsOneWidget);
      await tap(tester, find.text('Tiefkühlpizza'));
      await until(tester, () => seen(find.text('Im Wagen ungefähr ${euros(498)}')));
      await tap(tester, find.text('Milch'));
      await until(tester, () => seen(find.text('Im Wagen mindestens ${euros(498)}, 1 Preis fehlt')));
    });

    testWidgets('Zurück fragt, bevor ein getippter Preis weg ist', (tester) async {
      await tester.runAsync(weekly);
      await enter(tester);
      await tap(tester, priceOn('Milch'));
      await tester.enterText(find.byType(TextField), '1,29');
      await tester.pump();
      await tester.binding.handlePopRoute();
      await settled(tester, db);
      await tap(tester, find.text('Weiter bearbeiten'));
      expect(find.text('1,29'), findsOneWidget);
    });

    testWidgets('Rückgängig nimmt den Preis weg', (tester) async {
      await tester.runAsync(weekly);
      await enter(tester);
      await tap(tester, priceOn('Milch'));
      await tester.enterText(find.byType(TextField), '1,29');
      await tap(tester, find.text('Speichern'));
      await until(tester, () => seen(reads('Milch', euros(129))));
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(reads('Milch', 'Preis eintragen')));
    });

    testWidgets('ein Preis aus einem anderen Laden sagt, woher er ist', (tester) async {
      await tester.runAsync(() async {
        await weekly();
        final lidl = await db.enterShop('Lidl', DateTime.now().subtract(const Duration(minutes: 9)));
        final milk = (await db.shoppingList()).firstWhere((r) => r.$2.name == 'Milch').$2;
        await db.notePrice(milk.id, lidl.id, 119);
      });
      await enter(tester);
      expect(reads('Milch', '${euros(119)} bei Lidl'), findsOneWidget);
      await tap(tester, priceOn('Milch'));
      expect(find.text('${euros(119)} bei Lidl.'), findsOneWidget);
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, isEmpty);
    });

    testWidgets('lässt sich der Preis nicht speichern, bleibt er stehen', (tester) async {
      await tester.runAsync(weekly);
      await enter(tester);
      await tap(tester, priceOn('Milch'));
      await tester.enterText(find.byType(TextField), '1,29');
      await block(tester, 'shelf_prices', 'INSERT');
      await tap(tester, find.text('Speichern'));
      await until(tester, () => seen(find.text(notSaved)));
      expect(find.text('1,29'), findsOneWidget);
      await unblock(tester);
      await tap(tester, find.text('Speichern'));
      await until(tester, () => seen(reads('Milch', euros(129))));
    });
  });

  testWidgets('Tippflächen, Kontrast und 200 % Schrift', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.runAsync(() async {
      await weekly();
      await put('Klopapier', amount: 2, unit: FoodUnit.pack, kind: GroceryKind.household);
      await put('Laktosefreie fettarme Milch in der großen Vorratspackung');
      await put('Äpfel');
      final lidl = await db.enterShop('Lidl', DateTime.now().subtract(const Duration(minutes: 9)));
      final rewe = await db.enterShop('Rewe', DateTime.now().subtract(const Duration(minutes: 8)));
      for (final days in [14, 7]) {
        await walkedBefore(db, rewe, DateTime.now().subtract(Duration(days: days)), [
          Aisle.produce, Aisle.frozen, Aisle.bread, //
        ]);
      }
      for (final (_, g) in await db.shoppingList()) {
        if (g.name == 'Klopapier') await db.notePrice(g.id, lidl.id, 379);
        if (g.name == 'Äpfel' || g.name.startsWith('Tief')) await db.notePrice(g.id, rewe.id, 249);
      }
    });
    Future<void> check(String picture) async {
      expect(tester.takeException(), isNull, reason: picture);
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await takePicture(tester, picture);
    }

    for (final look in Brightness.values) {
      for (final scale in [1.0, 2.0]) {
        final name = '${look.name}-$scale';
        final size = Size(360, 915 * (scale == 1 ? 1 : 1.8));
        await show(
          tester,
          ShoppingScreen(db: db),
          find.text('Im Laden'),
          look: look,
          scale: scale,
          size: size,
        );
        await check('liste-$name');
        await tap(tester, find.text('Im Laden'));
        await until(tester, () => seen(find.text('In welchem Laden bist du?')));
        await check('laden-waehlen-$name');
        final shop = await enter(tester, look: look, scale: scale, size: size);
        if (await open(tester, 'Äpfel')) await tap(tester, find.text('Äpfel'));
        await tap(tester, find.byTooltip('Mehr zu Brot'));
        await until(tester, () => seen(find.text('Gibt es hier nicht')));
        await check('mehr-$name');
        await tap(tester, find.text('Gibt es hier nicht'));
        await check('im-laden-$name');
        await tester.drag(find.byType(ListView), const Offset(0, 3000));
        await tester.pumpAndSettle();
        expect(find.text('Nein danke'), findsOneWidget);
        await check('im-laden-frage-$name');
        await tap(tester, find.textContaining('bei Lidl').first);
        await until(tester, () => seen(find.text('Speichern')));
        await check('preis-$name');
        await show(
          tester,
          AisleOrderScreen(db: db, shop: shop),
          find.text('Brot'),
          look: look,
          scale: scale,
          size: size,
        );
        await check('gaenge-$name');
        await tester.runAsync(() => db.leaveShop(shop.id, DateTime.now()));
      }
    }
    semantics.dispose();
  });
}
