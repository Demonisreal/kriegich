import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/purchases.dart';
import 'package:schritt/features/food/share_list.dart';
import 'package:schritt/features/food/shopping_screen.dart';
import 'package:schritt/src/rust/api/food.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  final sent = <String>[];
  String? copied;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });
  setUp(() async {
    rootBundle.clear();
    sent.clear();
    copied = null;
    db = await bareDb();
    await db.savePrefs(
      const SettingsCompanion(foodOn: Value(true), stashOn: Value(true), shopOn: Value(true), onboarded: Value(true)),
    );
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('dev.fluttercommunity.plus/share'), (call) async {
      sent.add((call.arguments as Map)['text'] as String);
      return 'ok';
    });
    messenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => switch (call.method) {
        'Clipboard.getData' => copied == null ? null : {'text': copied},
        _ => null,
      },
    );
  });
  tearDown(() => db.close());

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  bool seen(Finder f) => f.evaluate().isNotEmpty;

  Future<void> until(WidgetTester tester, Finder f) async {
    for (var i = 0; i < 30 && !seen(f); i++) {
      await settle(tester);
    }
    expect(f, findsWidgets);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await settle(tester);
  }

  Future<void> show(
    WidgetTester tester, {
    double scale = 1,
    Brightness look = Brightness.light,
    Size size = const Size(360, 1400),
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
        home: ShoppingScreen(db: db),
      ),
    );
    await until(tester, find.text('Text einfügen'));
  }

  Future<void> put(String name, {double? amount, FoodUnit? unit, GroceryKind kind = GroceryKind.food}) =>
      db.putOnList([(name: name, amount: amount, unit: unit, kind: kind, line: null)]);

  Future<void> sample() async {
    await put('Milch', amount: 2000, unit: FoodUnit.ml);
    await put('Brot');
    await put('Klopapier', kind: GroceryKind.household);
    await put('Zahnpasta', kind: GroceryKind.household);
    for (final (row, g) in await db.shoppingList()) {
      if (g.name != 'Klopapier' && g.name != 'Zahnpasta') continue;
      await db.deleteItem(row.id);
      g.name == 'Zahnpasta' ? await db.usedUp(g.id) : null;
      if (g.name == 'Klopapier') {
        await db
            .into(db.shopping)
            .insert(
              ShoppingCompanion.insert(id: newId(), groceryId: g.id, origin: ShopOrigin.low, updatedAt: DateTime.now()),
            );
      }
    }
  }

  bool? ticked(WidgetTester tester, String name) =>
      tester.widget<CheckboxListTile>(find.widgetWithText(CheckboxListTile, name)).value;

  testWidgets('Vermutetes und „Leer“ gehen nur mit eigenem Haken hinaus', (tester) async {
    await tester.runAsync(sample);
    await show(tester);
    await tap(tester, find.text('Liste schicken'));
    expect(
      [
        for (final name in ['Milch', 'Brot', 'Klopapier', 'Zahnpasta']) ticked(tester, name),
      ],
      [true, true, false, false],
    );
    await tap(tester, find.widgetWithText(CheckboxListTile, 'Klopapier'));
    await tap(tester, find.text('3 Sachen schicken'));
    expect(sent.single.split('\n')..sort(), ['- 2 l Milch', '- Brot', '- Klopapier', 'Einkaufsliste:']);
  });

  testWidgets('ohne offene Sache fehlt der Knopf, ohne Haken schickt er nichts', (tester) async {
    await show(tester);
    expect(find.text('Liste schicken'), findsNothing);
    await tester.runAsync(() => put('Brot'));
    await until(tester, find.text('Liste schicken'));
    await tap(tester, find.text('Liste schicken'));
    await tap(tester, find.widgetWithText(CheckboxListTile, 'Brot'));
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Nichts angehakt')).onPressed, isNull);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(sent, isEmpty);
  });

  testWidgets('die eigene Liste kommt ergänzt zurück, doppelt zählt nichts', (tester) async {
    await tester.runAsync(sample);
    copied = 'Einkaufsliste:\n- 2 l Milch\n- Brot\n- 6 Eier\n- Klopapier';
    await show(tester);
    await tap(tester, find.text('Text einfügen'));
    await until(tester, find.text('Das steht darin'));
    expect(
      [
        for (final name in ['Milch', 'Eier']) ticked(tester, name),
      ],
      [false, true],
    );
    expect(find.textContaining('steht schon auf der Liste'), findsNWidgets(2));
    await tap(tester, find.text('2 Sachen aufschreiben'));
    await until(tester, find.text('Auf der Liste: 2 Sachen'));
    final amounts = {
      for (final (row, g) in (await tester.runAsync(db.shoppingList))!) g.name: (row.amount, row.origin),
    };
    expect(amounts['Milch'], (2000, ShopOrigin.hand));
    expect(amounts['Eier'], (6, ShopOrigin.hand));
    expect(amounts['Klopapier'], (null, ShopOrigin.hand));
    await tap(tester, find.text('Rückgängig'));
    await settle(tester);
    expect((await tester.runAsync(db.shoppingList))!.map((r) => r.$2.name), isNot(contains('Eier')));
  });

  testWidgets('41 Zeilen, nur Überschrift, Link, leere Zwischenablage', (tester) async {
    await show(tester, size: const Size(360, 4000));
    await tap(tester, find.text('Text einfügen'));
    expect(find.text('Kopier zuerst den Text und komm dann hierher zurück.'), findsOneWidget);
    for (final text in ['Einkaufsliste:', '- Milch\nhttps://kochen.example/suppe']) {
      copied = text;
      await tap(tester, find.text('Text einfügen'));
      expect(find.text(nothingInside), findsOneWidget, reason: text);
      await tester.pumpAndSettle(const Duration(seconds: 5));
    }
    copied = [for (var i = 1; i <= 41; i++) '- Sache $i'].join('\n');
    await tap(tester, find.text('Text einfügen'));
    await until(tester, find.text('Das ist ein langer Text. Hier stehen die ersten 40 Zeilen.'));
    expect(find.text('40 Sachen aufschreiben'), findsOneWidget);
    expect(find.text('Sache 41'), findsNothing);
  });

  testWidgets('scheitert das Speichern, bleibt das Blatt mit den Haken offen', (tester) async {
    copied = '- Brot';
    await show(tester);
    await tap(tester, find.text('Text einfügen'));
    await until(tester, find.text('1 Sache aufschreiben'));
    await tester.runAsync(
      () => db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON shopping BEGIN SELECT RAISE(ABORT, 'voll'); END"),
    );
    await tap(tester, find.text('1 Sache aufschreiben'));
    await until(tester, find.text(notSaved));
    await tester.runAsync(() => db.customStatement('DROP TRIGGER voll'));
    await tap(tester, find.text('1 Sache aufschreiben'));
    await until(tester, find.text('Auf der Liste: 1 Sache'));
  });

  for (final (name, look, scale) in [
    ('hell', Brightness.light, 1.0),
    ('dunkel', Brightness.dark, 1.0),
    ('gross', Brightness.light, 2.0),
  ]) {
    testWidgets('Tippflächen und Kontraste, $name', (tester) async {
      final semantics = tester.ensureSemantics();
      Future<void> check(String at) async {
        expect(tester.takeException(), isNull, reason: at);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline), reason: at);
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline), reason: at);
        await expectLater(tester, meetsGuideline(textContrastGuideline), reason: at);
        await takePicture(tester, 'liste_schicken/$name/$at');
      }

      await tester.runAsync(sample);
      copied = 'Einkaufsliste:\n- 2 l Milch\n- 6 Eier\n- Toastbrot mit Körnern und ohne Zucker aus dem Angebot\n- Käse';
      await show(tester, look: look, scale: scale, size: Size(360, scale == 1 ? 800 : 1500));
      await tester.ensureVisible(find.text('Text einfügen'));
      await tester.pumpAndSettle();
      await check('seite');
      await tap(tester, find.text('Liste schicken'));
      await check('schicken');
      await tester.binding.handlePopRoute();
      await settle(tester);
      await tap(tester, find.text('Text einfügen'));
      await until(tester, find.text('Das steht darin'));
      await check('uebernehmen');
      semantics.dispose();
    });
  }
}
