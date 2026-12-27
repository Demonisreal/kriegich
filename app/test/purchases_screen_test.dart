import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/car.dart';
import 'package:schritt/data/car_tables.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/money.dart';
import 'package:schritt/data/purchases.dart';
import 'package:schritt/data/receipts.dart';
import 'package:schritt/features/food/shopping_screen.dart';
import 'package:schritt/features/money/money_screen.dart';
import 'package:schritt/features/purchases/check_screen.dart';
import 'package:schritt/features/purchases/home_screen.dart';
import 'package:schritt/features/purchases/purchases.dart';
import 'package:schritt/features/purchases/receipt_parts.dart';
import 'package:schritt/features/purchases/receipt_screen.dart';
import 'package:schritt/features/purchases/receipts_screen.dart';
import 'package:schritt/features/today/today.dart' show daysBefore;
import 'package:schritt/src/rust/api/food.dart';
import 'package:schritt/src/rust/api/receipt.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';
import 'receipt_samples.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  late String day;
  late String date;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });
  setUp(() async {
    rootBundle.clear();
    db = await bareDb();
    await db.savePrefs(
      const SettingsCompanion(
        foodOn: Value(true),
        stashOn: Value(true),
        shopOn: Value(true),
        lowOn: Value(true),
        moneyOn: Value(true),
        onboarded: Value(true),
      ),
    );
    day = await db.today();
    date = calendarDay(DateTime.now());
  });
  tearDown(() => db.close());

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  bool seen(Finder f) => f.evaluate().isNotEmpty;

  Future<void> until(WidgetTester tester, bool Function() there, [String? why]) async {
    for (var i = 0; i < 60 && !there(); i++) {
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

  Future<void> block(WidgetTester tester, String table, [String on = 'INSERT']) => tester.runAsync(
    () => db.customStatement("CREATE TRIGGER voll BEFORE $on ON $table BEGIN SELECT RAISE(ABORT, 'voll'); END"),
  );
  Future<void> unblock(WidgetTester tester) => tester.runAsync(() => db.customStatement('DROP TRIGGER voll'));

  Future<void> show(
    WidgetTester tester,
    Widget page,
    Finder ready, {
    double scale = 1,
    Brightness look = Brightness.light,
    Size size = const Size(412, 2400),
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
        home: page,
      ),
    );
    await until(tester, () => seen(ready));
  }

  Future<Grocery> had(String name, List<int> ago, {GroceryKind kind = GroceryKind.household, int packs = 1}) async {
    await db.putOnList([(name: name, amount: null, unit: null, kind: kind, line: null)]);
    final (row, g) = (await db.shoppingList()).firstWhere((r) => r.$2.name == name);
    await db.deleteItem(row.id);
    for (final n in ago) {
      await db
          .into(db.purchases)
          .insert(
            PurchasesCompanion.insert(
              id: newId(),
              groceryId: g.id,
              day: daysBefore(day, n),
              packs: Value(packs),
              updatedAt: DateTime.now(),
            ),
          );
    }
    return g;
  }

  Future<String> draft([List<Map<String, dynamic>>? lines, int? total]) =>
      db.addDraft(scan(lines ?? weekly(), date: date, time: '12:00', total: total));

  Future<String> entered() async {
    final id = await draft();
    for (final l in (await db.checkPage(id)).lines.where((l) => l.line.kind == LineKind.goods)) {
      await db.pickLine(id, l.key, pickNew(l.line.guess!, household: l.line.household));
    }
    return (await db.enterReceipt(id)).id;
  }

  Finder button(String word) => find.widgetWithText(TextButton, word);

  group('Zuhause', () {
    testWidgets('leer sagt, woher etwas kommt', (tester) async {
      await show(tester, HomeScreen(db: db), find.text(homeEmpty));
      expect(find.text(receiptsHeading), findsNothing);
    });

    testWidgets('„Leer“: weg, auf der Liste, Rückgängig; Doppeltipp zählt einmal', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(() => had('Klopapier', [12]));
      await show(tester, HomeScreen(db: db), find.text('gekauft vor 12 Tagen'));
      expect(find.bySemanticsLabel('Klopapier ist leer'), findsOneWidget);
      await tester.tap(button('Leer'));
      await tester.tap(button('Leer'));
      await until(tester, () => seen(find.text(homeEmpty)));
      expect(find.text('Auf der Liste: Klopapier'), findsOneWidget);
      expect(await ask(tester, db.shoppingList), hasLength(1));
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.text('Klopapier')));
      expect(await ask(tester, db.shoppingList), isEmpty);
      semantics.dispose();
    });

    testWidgets('heute Gekauftes hat kein „Leer“', (tester) async {
      await tester.runAsync(() => had('Brot', [0], kind: GroceryKind.food));
      await show(tester, HomeScreen(db: db), find.text('heute gekauft'));
      expect(button('Leer'), findsNothing);
    });

    testWidgets('scheitert das Rückgängig, wenn die Seite schon zu ist, steht es trotzdem da', (tester) async {
      await tester.runAsync(() => had('Klopapier', [12]));
      await show(
        tester,
        Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => HomeScreen(db: db))),
              child: const Text('auf'),
            ),
          ),
        ),
        find.text('auf'),
      );
      await tap(tester, find.text('auf'));
      await until(tester, () => seen(button('Leer')));
      await tap(tester, button('Leer'));
      await until(tester, () => seen(find.text('Rückgängig')));
      await tap(tester, find.byType(BackButton));
      await block(tester, 'shopping', 'UPDATE');
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.text(notSaved)));
    });

    testWidgets('scheitert „Leer“, bleibt alles und ein zweiter Tipp geht', (tester) async {
      await tester.runAsync(() => had('Klopapier', [12]));
      await show(tester, HomeScreen(db: db), find.text('Klopapier'));
      await block(tester, 'grocery_marks');
      await tap(tester, button('Leer'));
      await until(tester, () => seen(find.text(notSaved)));
      expect(find.text('Klopapier'), findsOneWidget);
      await unblock(tester);
      await tap(tester, button('Leer'));
      await until(tester, () => seen(find.text(homeEmpty)));
    });

    testWidgets('Sheet: „Immer da haben“, Kauf löschen und zurückholen', (tester) async {
      final g = await ask(tester, () => had('Klopapier', [40, 30, 20, 10]));
      await show(tester, HomeScreen(db: db), find.text('Klopapier'));
      await tap(tester, find.text('Klopapier'));
      await until(tester, () => seen(find.text('Immer da haben')));
      expect(find.text('Eine Packung hält meist etwa 10 Tage.'), findsOneWidget);
      await tap(tester, find.text('Immer da haben'));
      expect((await ask(tester, () => db.homeThing(g.id)))!.grocery.keep, isFalse);
      await tap(tester, find.byIcon(Icons.close_rounded).first);
      await until(tester, () => seen(find.text('Rückgängig')));
      expect((await ask(tester, () => db.homeThing(g.id)))!.bought, hasLength(3));
      expect(find.text('Noch ein Kauf, dann kann ich etwas dazu sagen.'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => !seen(find.text('Rückgängig')));
      expect((await ask(tester, () => db.homeThing(g.id)))!.bought, hasLength(4));
    });

    testWidgets('ist „Geht bald leer“ aus, fehlen Schalter und Schätzung', (tester) async {
      await tester.runAsync(() async {
        await had('Klopapier', [40, 30, 20, 10]);
        await db.savePrefs(const SettingsCompanion(lowOn: Value(false)));
      });
      await show(tester, HomeScreen(db: db), find.text('Klopapier'));
      await tap(tester, find.text('Klopapier'));
      await until(tester, () => seen(find.text('Letzte Käufe')));
      expect(find.text('Immer da haben'), findsNothing);
      expect(find.textContaining('hält meist'), findsNothing);
    });
  });

  group('Einkaufsliste', () {
    testWidgets('bald leer steht beim Öffnen da, „Noch genug da“ nimmt es weg', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(() => had('Klopapier', [40, 30, 20, 10]));
      await show(tester, ShoppingScreen(db: db), find.text(lowMeta));
      expect(find.bySemanticsLabel('Klopapier: noch genug da'), findsOneWidget);
      await tap(tester, button('Noch genug da'));
      await until(tester, () => !seen(find.text(lowMeta)));
      expect(find.text('Von der Liste: Klopapier'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.text(lowMeta)));
      semantics.dispose();
    });

    testWidgets('Packungen nur bei Haushalt, danach wieder eine', (tester) async {
      await show(tester, ShoppingScreen(db: db), find.byType(TextField));
      await tester.enterText(find.byType(TextField), 'Brot');
      await settle(tester);
      expect(find.text('Packungen'), findsNothing);
      await tester.enterText(find.byType(TextField), 'Klopapier');
      await until(tester, () => seen(find.text('1 Packung')));
      await tap(tester, find.byTooltip('Eine Packung mehr'));
      expect(find.text('2 Packungen'), findsOneWidget);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await until(tester, () => !seen(find.text('2 Packungen')));
      await settle(tester);
      final (row, g) = (await ask(tester, db.shoppingList)).single;
      expect((g.name, g.kind, row.amount, row.unit), ('Klopapier', GroceryKind.household, 2, FoodUnit.pack));
    });

    testWidgets('„2 Klopapier“ sind zwei Packungen, „4 Stück“ bleiben Stück', (tester) async {
      await show(tester, ShoppingScreen(db: db), find.byType(TextField));
      Future<void> type(String text) async {
        await tester.enterText(find.byType(TextField), text);
        await settle(tester);
      }

      await type('2 Klopapier');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await until(tester, () => seen(find.text('2\u00a0Packungen')));
      await type('3 müllb');
      await tap(tester, find.widgetWithText(ActionChip, 'Müllbeutel'));
      await until(tester, () => seen(find.text('3\u00a0Packungen')));
      await type('4 Stück Schwämme');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await type('5 Stück spülm');
      await tap(tester, find.widgetWithText(ActionChip, 'Spülmittel'));
      await until(tester, () => seen(find.text('5\u00a0Stück')));
      expect(find.text('4\u00a0Stück'), findsOneWidget);
      final row = (await ask(tester, db.shoppingList)).firstWhere((r) => r.$2.name == 'Klopapier').$1;
      await tester.runAsync(() => db.tickItem(row.id));
      expect((await ask(tester, () => db.homeThing(row.groceryId)))!.bought.single.packs, 2);
    });

    testWidgets('scheitert das Abhaken, bleibt die Zeile offen', (tester) async {
      await tester.runAsync(
        () => db.putOnList([(name: 'Brot', amount: null, unit: null, kind: GroceryKind.food, line: null)]),
      );
      await show(tester, ShoppingScreen(db: db), find.text('Brot'));
      await block(tester, 'purchases');
      await tap(tester, find.text('Brot').first);
      await until(tester, () => seen(find.text(notSaved)));
      expect((await ask(tester, db.shoppingList)).single.$1.doneAt, isNull);
    });

    testWidgets('Bons zum Prüfen nur, wenn welche da sind', (tester) async {
      await show(tester, ShoppingScreen(db: db), find.byType(TextField));
      expect(find.textContaining('zum Prüfen'), findsNothing);
      await tester.runAsync(draft);
      await show(tester, ShoppingScreen(db: db), find.text('1 Bon zum Prüfen'));
      await tap(tester, find.text('1 Bon zum Prüfen'));
      await until(tester, () => seen(find.text('Noch nicht eingetragen')));
    });
  });

  group('Prüfen', () {
    testWidgets('Betrag und Steuerzeichen stehen nicht im Titel, gelernt wird derselbe Name', (tester) async {
      Map<String, dynamic> tissues(String raw) => goods(raw, 297, guess: 'Taschentücher', household: true);
      final id = await ask(tester, () => draft([tissues('PAP. TASCHENT. 10ER 2,97 1')]));
      await show(tester, CheckScreen(db: db, draftId: id), find.text('PAP. TASCHENT. 10ER'));
      await tap(tester, find.text('Taschentücher'));
      await tap(tester, find.widgetWithText(FilledButton, 'Eintragen'));
      final again = await ask(tester, () => draft([tissues('PAP. TASCHENT. 10ER')], 299));
      final line = (await ask(tester, () => db.checkPage(again))).lines.single;
      expect((line.match, line.name), (MatchKind.known, 'Taschentücher'));
      expect(await ask(tester, () => db.select(db.receiptNames).get()), hasLength(1));
    });

    testWidgets('Rateversuch antippen, eintragen, Rückgängig holt den Entwurf zurück', (tester) async {
      await tester.runAsync(draft);
      await show(tester, ReceiptsScreen(db: db), find.text('REWE'));
      await tap(tester, find.text('REWE'));
      await until(tester, () => seen(find.text('0 von 3 erkannt.')));
      for (final guess in ['Milch', 'Klopapier', 'Nudeln']) {
        await tap(tester, find.widgetWithText(ChoiceChip, guess));
      }
      await until(tester, () => seen(find.text('Alle 3 erkannt.')));
      await tap(tester, find.text('Eintragen'));
      await until(tester, () => !seen(find.byType(CheckScreen)));
      expect(find.text('Eingetragen: REWE, 3,81\u00a0€'), findsOneWidget);
      expect((await ask(tester, db.homePage)).things, hasLength(3));
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.text('Noch nicht eingetragen')));
      expect((await ask(tester, db.homePage)).things, isEmpty);
    });

    testWidgets('Doppeltipp auf „Eintragen“ trägt einmal ein', (tester) async {
      final id = await ask(tester, draft);
      await show(tester, CheckScreen(db: db, draftId: id), find.text('Eintragen'));
      await tester.tap(find.text('Eintragen'));
      await tester.tap(find.text('Eintragen'), warnIfMissed: false);
      await settle(tester);
      await until(tester, () => !seen(find.byType(CheckScreen)));
      expect(await ask(tester, db.liveReceipts), hasLength(1));
    });

    testWidgets('scheitert das Eintragen, bleibt die Wahl stehen', (tester) async {
      final id = await ask(tester, draft);
      await show(tester, CheckScreen(db: db, draftId: id), find.text('Eintragen'));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Nudeln'));
      await until(tester, () => seen(find.text('1 von 3 erkannt.')));
      await block(tester, 'receipt_lines');
      await tap(tester, find.text('Eintragen'));
      await until(tester, () => seen(find.text(notSaved)));
      expect(find.text('1 von 3 erkannt.'), findsOneWidget);
      await unblock(tester);
      await tap(tester, find.text('Eintragen'));
      await until(tester, () => !seen(find.byType(CheckScreen)));
    });

    testWidgets('„Anderes“: eigener Name, Haushalt, Übernehmen', (tester) async {
      final id = await ask(tester, () => draft([goods('XY 77', 120)]));
      await show(tester, CheckScreen(db: db, draftId: id), find.text('0 von 1 erkannt.'));
      await tap(tester, find.text('Anderes'));
      await tap(tester, find.text('Übernehmen'));
      expect(find.text('Tipp noch einen Namen ein.'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Schwämme');
      await settle(tester);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Haushalt'));
      await tap(tester, find.text('Übernehmen'));
      await until(tester, () => seen(find.text('Erkannt.')));
      await tap(tester, find.text('Eintragen'));
      await until(tester, () => !seen(find.byType(CheckScreen)));
      final g = (await ask(tester, db.liveGroceries)).single;
      expect((g.name, g.kind), ('Schwämme', GroceryKind.household));
    });

    testWidgets('dieselbe Sache zweimal auf dem Bon, eine Zeile ohne lesbaren Text', (tester) async {
      final id = await ask(tester, () => draft([goods('XY 77', 120), goods('XY 77', 120), goods('', 99)]));
      await show(tester, CheckScreen(db: db, draftId: id), find.text('0 von 3 erkannt.'));
      expect(tester.takeException(), isNull);
      expect(find.text('XY 77'), findsNWidgets(2));
      expect(find.text('Nicht lesbar'), findsOneWidget);
    });

    testWidgets('„Medikament“ steht an der Zeile, Rückgängig holt sie zurück', (tester) async {
      final semantics = tester.ensureSemantics();
      final id = await ask(tester, () => draft([goods('NASENSPRAY', 299), goods('BROT', 199)]));
      await show(tester, CheckScreen(db: db, draftId: id), find.text('NASENSPRAY'));
      expect(find.bySemanticsLabel('BROT nicht merken'), findsOneWidget);
      await tap(tester, find.bySemanticsLabel('NASENSPRAY ist ein Medikament'));
      await until(tester, () => !seen(find.text('NASENSPRAY')));
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.text('NASENSPRAY')));
      await tap(tester, find.bySemanticsLabel('BROT nicht merken'));
      await until(tester, () => seen(find.text('Der Text bleibt auf dem Bon.')));
      semantics.dispose();
    });

    testWidgets('ein einziger Artikel, ein falsch gelesenes Jahr, eine Ausgabe von Hand', (tester) async {
      final id = await ask(tester, () async {
        await db.addExpense(DateTime(2009, 5, 3, 12), 199);
        return db.addDraft(scan([goods('BROT', 199, guess: 'Brot')], date: '2009-05-03'));
      });
      await show(tester, CheckScreen(db: db, draftId: id), find.textContaining('steht schon eine Ausgabe über'));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Brot'));
      await until(tester, () => seen(find.text('Erkannt.')));
      await tap(tester, find.text('Ändern'));
      await tap(tester, find.byIcon(Icons.event_rounded));
      expect(tester.takeException(), isNull);
      expect(find.byType(DatePickerDialog), findsOneWidget);
    });

    testWidgets('schon beim Auto eingetragen: „Ja, dieselbe“ ersetzt die Ausgabe, auch mit Kaffee dabei', (
      tester,
    ) async {
      final id = await ask(tester, () async {
        await db.putCarEntry(
          const CarLogCompanion(kind: Value(CarEntry.fuel), cents: Value(6239)),
          at: DateTime.now(),
          spendName: 'Tanken',
        );
        return draft([goods('SUPER E10', 6239, guess: 'Super'), goods('KAFFEE', 250, guess: 'Kaffee')], 6489);
      });
      await show(tester, CheckScreen(db: db, draftId: id), find.textContaining('Beim Auto stehen schon 62,39\u00a0€'));
      expect(find.textContaining('steht schon eine Ausgabe über'), findsNothing);
      await tap(tester, find.text('Ja, dieselbe'));
      await tap(tester, find.text('Eintragen'));
      final receipt = (await ask(tester, db.liveReceipts)).single;
      expect(await ask(tester, () => db.expensesFrom('')), isEmpty);
      final entry = (await ask(tester, () => db.select(db.carLog).get())).single;
      expect((entry.spendId, entry.cents), (receipt.id, 6239));
    });

    testWidgets('Medikament weglassen: Zeile weg, Hinweis da', (tester) async {
      final id = await ask(tester, () => draft([goods('NASENSPRAY', 299), goods('BROT', 199)]));
      await show(tester, CheckScreen(db: db, draftId: id), find.text('NASENSPRAY'));
      await tap(tester, find.text('Anderes').first);
      await tap(tester, find.text('Medikament, weglassen'));
      await until(tester, () => !seen(find.text('NASENSPRAY')));
      expect(find.text('1 Zeile nicht übernommen, sah nach einem Medikament aus.'), findsOneWidget);
      expect(find.text('Es fehlen 2,99\u00a0€ zur Summe.'), findsOneWidget);
    });

    testWidgets('ohne Summe heißt der Knopf „Summe eintragen“ und öffnet das Feld', (tester) async {
      final id = await ask(
        tester,
        () => db.addDraft('{"readable":true,"lines":[{"raw":"BROT","kind":"goods","cents":199}]}'),
      );
      await show(tester, CheckScreen(db: db, draftId: id), find.text('Summe eintragen'));
      await tap(tester, find.text('Summe eintragen'));
      await tap(tester, find.text('Lidl'));
      await tester.enterText(find.byType(TextField).first, '1,99');
      await settle(tester);
      await tap(tester, find.text('Speichern'));
      await until(tester, () => seen(find.text('Eintragen')));
      expect(find.text('Lidl'), findsOneWidget);
    });

    testWidgets('denselben Bon gibt es schon: ansehen oder verwerfen', (tester) async {
      final id = await ask(tester, () async {
        await entered();
        return draft();
      });
      await show(tester, CheckScreen(db: db, draftId: id), find.textContaining('hast du schon eingetragen.'));
      expect(find.text('Eintragen'), findsNothing);
      await tap(tester, find.text('Ansehen'));
      await until(tester, () => seen(find.byType(ReceiptScreen)));
      await tap(tester, find.byType(BackButton));
      await tap(tester, find.text('Verwerfen'));
      await until(tester, () => !seen(find.byType(CheckScreen)));
      expect(await ask(tester, db.openDrafts), isEmpty);
    });
  });

  testWidgets('alter Bon: Zeile anders zuordnen, dann löschen mit Rückgängig', (tester) async {
    await tester.runAsync(entered);
    await show(tester, ReceiptsScreen(db: db), find.text('REWE'));
    await tap(tester, find.text('REWE'));
    await until(tester, () => seen(find.text('BIO MILCH 1,5%')));
    await tap(tester, find.text('BIO MILCH 1,5%'));
    await tester.enterText(find.byType(TextField), 'Hafermilch');
    await settle(tester);
    await tap(tester, find.text('Übernehmen'));
    await until(tester, () => seen(find.text('Hafermilch')));
    await tap(tester, find.text('Bon löschen'));
    await until(tester, () => seen(find.text('Noch keine Bons.')));
    await tap(tester, find.text('Rückgängig'));
    await until(tester, () => seen(find.text('REWE')));
    expect((await ask(tester, db.homePage)).things, hasLength(3));
  });

  testWidgets('Geld: der Bon steht bei den Ausgaben, ohne Löschen, und wird beim Stand gefragt', (tester) async {
    await tester.runAsync(() async {
      await db.addBalance(DateTime.now().subtract(const Duration(days: 2)), 64000);
      await entered();
    });
    await show(
      tester,
      MoneyScreen(db: db, now: DateTime.now),
      find.text('REWE'),
      size: const Size(412, 4000),
    );
    expect(find.text('Heute · Kassenbon'), findsOneWidget);
    expect(find.byTooltip('REWE, 3 Euro 81, löschen'), findsNothing);
    await tap(tester, find.text('Kontostand eintragen'));
    final asked = find.descendant(of: find.byType(BottomSheet), matching: find.widgetWithText(SwitchListTile, 'REWE'));
    expect(tester.widget<SwitchListTile>(asked).value, isFalse);
    await tester.enterText(find.byType(TextField).first, '500');
    await tap(tester, find.text('Speichern'));
    await until(tester, () => !seen(find.byType(BottomSheet)));
    expect((await ask(tester, () => db.moneyPage(DateTime.now()))).spent, hasLength(1));
    await tap(tester, find.text('REWE'));
    await until(tester, () => seen(find.byType(ReceiptScreen)));
  });

  testWidgets('scheitert das Laden, geht es auf Tipp weiter', (tester) async {
    final (receipt, id) = await ask(tester, () async => (await entered(), await draft()));
    for (final (page, table, wanted) in [
      (HomeScreen(db: db), 'purchases', 'Klopapier'),
      (ReceiptsScreen(db: db), 'receipts', 'Eingetragen'),
      (ReceiptScreen(db: db, id: receipt), 'receipt_lines', 'Bon löschen'),
      (CheckScreen(db: db, draftId: id), 'receipt_names', 'Bon verwerfen'),
    ]) {
      await tester.runAsync(() => db.customStatement('ALTER TABLE $table RENAME TO weg'));
      await show(tester, page, find.text('Noch mal versuchen'));
      await tester.runAsync(() => db.customStatement('ALTER TABLE weg RENAME TO $table'));
      await tap(tester, find.text('Noch mal versuchen'));
      await until(tester, () => seen(find.text(wanted)), '$page');
    }
  });

  for (final (kind, look, scale) in [
    ('hell', Brightness.light, 1.0),
    ('dunkel', Brightness.dark, 1.0),
    ('200', Brightness.light, 2.0),
  ]) {
    testWidgets('jede Seite: nichts läuft über, Kontrast und Tippflächen reichen, $kind', (tester) async {
      final semantics = tester.ensureSemantics();
      Future<void> check(String name) async {
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: name);
        await takePicture(tester, 'einkauf_${name}_$kind');
        await expectLater(tester, meetsGuideline(textContrastGuideline), reason: name);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline), reason: name);
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline), reason: name);
      }

      final id = await ask(tester, () async {
        await entered();
        await had('Klopapier zum Nachfüllen aus dem großen Vorratspaket', [40, 30, 20, 10], packs: 2);
        await had('Spülmittel', [75]);
        await had('Reis', [12], kind: GroceryKind.food);
        await had('Kaffee', [1], kind: GroceryKind.food);
        await db.listLow();
        await db.putOnList([(name: 'Brot', amount: 2, unit: FoodUnit.piece, kind: GroceryKind.food, line: null)]);
        return draft([
          ...weekly(),
          goods('KAFFEE GEMAHLEN', 649, guess: 'Kaffee'),
          goods('BIO-VOLLKORN-DINKELBROT GESCHNITTEN 750G', 379),
          goods('JOGHURT NATUR', 300, guess: 'Joghurt', qty: 2, each: 129),
          medicine('IBUPROFEN 400', 399),
        ], 2094);
      });
      final size = Size(scale == 1 ? 412 : 360, scale == 1 ? 1400 : 3200);
      await show(
        tester,
        HomeScreen(db: db),
        find.text('Reis'),
        look: look,
        scale: scale,
        size: size,
      );
      await check('zuhause');
      await tap(tester, find.textContaining('zum Nachfüllen'));
      await until(tester, () => seen(find.text('Letzte Käufe')));
      await tap(tester, find.byIcon(Icons.close_rounded).first);
      // bei großer Schrift neben dem Knopf bräche der Tag mitten im Wort um
      final gone = tester.getRect(find.textContaining('Packungen').first);
      final back = tester.getRect(find.widgetWithText(TextButton, 'Rückgängig'));
      expect(back.top >= gone.bottom, scale == 2);
      await check('sache');
      await show(
        tester,
        ShoppingScreen(db: db),
        find.text(lowMeta),
        look: look,
        scale: scale,
        size: size,
      );
      await check('liste');
      await tester.enterText(find.byType(TextField), 'Müllbeutel');
      await until(tester, () => seen(find.text('1 Packung')));
      await check('packungen');
      await show(
        tester,
        CheckScreen(db: db, draftId: id),
        find.text('Bon verwerfen'),
        look: look,
        scale: scale,
        size: size,
      );
      await check('pruefen');
      await tap(tester, find.text('Anderes').last);
      await tester.enterText(find.byType(TextField), 'Bio-Brot');
      await check('zuordnen');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await show(
        tester,
        CheckScreen(db: db, draftId: id),
        find.text('Ändern'),
        look: look,
        scale: scale,
        size: size,
      );
      await tap(tester, find.text('Ändern'));
      await check('aendern');
      await show(
        tester,
        ReceiptsScreen(db: db),
        find.text('Eingetragen'),
        look: look,
        scale: scale,
        size: size,
      );
      await check('bons');
      await tap(tester, find.byType(AmountRow).last);
      await until(tester, () => seen(find.text('Bon löschen')));
      await check('bon');
      semantics.dispose();
    });
  }
}
