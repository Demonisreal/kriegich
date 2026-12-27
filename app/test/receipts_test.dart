import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/fridge.dart';
import 'package:schritt/data/money.dart';
import 'package:schritt/data/purchases.dart';
import 'package:schritt/data/receipts.dart';
import 'package:schritt/data/stash.dart';
import 'package:schritt/features/settings/export.dart' show exportJsonText;
import 'package:schritt/features/today/today.dart' show daysBefore;
import 'package:schritt/src/rust/api/receipt.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'receipt_samples.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  late String day;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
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
      ),
    );
    day = calendarDay(DateTime.now());
  });
  tearDown(() => db.close());

  Future<List<Purchase>> live() => (db.select(db.purchases)..where((p) => p.deletedAt.isNull())).get();

  Future<List<ReceiptName>> learned() => (db.select(db.receiptNames)..where((n) => n.deletedAt.isNull())).get();

  Future<Map<String, int>> bought() async {
    final names = {for (final g in await db.liveGroceries()) g.id: g.name};
    return {for (final p in await live()) names[p.groceryId]!: p.packs};
  }

  Future<String> draft([List<Map<String, dynamic>>? lines]) =>
      db.addDraft(scan(lines ?? weekly(), date: day, time: '12:00'));

  // alle offenen Waren so nennen, wie der Server rät
  Future<void> pickAll(String id) async {
    for (final l in (await db.checkPage(id)).lines) {
      if (l.line.kind == LineKind.goods && l.name == null) {
        await db.pickLine(id, l.key, pickNew(l.line.guess!, household: l.line.household));
      }
    }
  }

  Future<String> entered([List<Map<String, dynamic>>? lines]) async {
    final id = await draft(lines);
    await pickAll(id);
    return (await db.enterReceipt(id)).id;
  }

  // alles, was ein Rückgängig wiederherstellen muss
  Future<List<Object>> state() async => [
    await live(),
    await db.liveGroceries(),
    await learned(),
    await db.liveReceipts(),
    await db.stashed(),
    [
      for (final d in await db.openDrafts())
        for (final l in (await db.checkPage(d.id)).lines) (d.id, l.key, l.line.raw, l.line.forLine, l.pick),
    ],
  ].map((rows) => '$rows'.replaceAll(RegExp(r'updatedAt: [^,)]*'), '')).toList();

  // jede Tabelle samt Gelöschtem, dazu der Export
  Future<void> nowhere(String text) async {
    for (final table in db.allTables) {
      final rows = await db.customSelect('SELECT * FROM ${table.actualTableName}').get();
      expect(
        '${rows.map((r) => r.data)}'.toLowerCase(),
        isNot(contains(text.toLowerCase())),
        reason: table.actualTableName,
      );
    }
    expect((await exportJsonText(db)).toLowerCase(), isNot(contains(text.toLowerCase())));
  }

  group('ein Medikament, das der Server nicht erkannt hat', () {
    List<Map<String, dynamic>> lines() => [
      goods('BROT', 199, guess: 'Brot'),
      goods('NASENSPRAY 20ML', 299, guess: 'Nasenspray'),
      {'raw': 'RABATT NASENSPRAY', 'kind': 'discount', 'cents': -30, 'for_line': 1},
    ];

    Future<ReceiptLine> spray(String receipt) async =>
        (await db.receiptPage(receipt))!.lines.firstWhere((l) => l.raw == 'NASENSPRAY 20ML');

    test('eingetragen, später weggelassen: nirgends mehr, Rückgängig holt alles', () async {
      final receipt = await entered(lines());
      final before = await state();
      final undo = await db.dropLine(await spray(receipt));
      await nowhere('nasenspray');
      expect(await bought(), {'Brot': 1});
      await undo();
      expect(await state(), before);
    });

    // über „Schon zuhause“ weggelegt, der Name steht dort noch einmal
    Future<Undo> shelve(String receipt) async => db.putAway(
      StashItemsCompanion(
        kind: const Value(StashKind.thing),
        name: const Value('Nasenspray'),
        groceryId: Value((await spray(receipt)).groceryId),
        place: const Value(StashPlace.bedside),
      ),
    );

    test('im Vorrat weggelegt: auch dort nicht mehr, Rückgängig holt alles', () async {
      final receipt = await entered(lines());
      await shelve(receipt);
      final before = await state();
      final undo = await db.dropLine(await spray(receipt));
      await nowhere('nasenspray');
      expect(await db.stashed(), isEmpty);
      await undo();
      expect(await state(), before);
      expect((await db.stashed()).single.item.name, 'Nasenspray');
    });

    test('steht auch in der Runde am Kühlschrank: sofort weg samt Ideen, Rückgängig holt beides', () async {
      final receipt = await entered(lines());
      final things = [
        const FridgeThing(id: 'foto', name: 'nasenspray', seen: true),
        const FridgeThing(id: 'brot', name: 'Brot', first: true),
        FridgeThing(id: 'spray', name: 'Spray', groceryId: (await spray(receipt)).groceryId),
      ];
      await db.saveFridgeRound(things, ideas: const Value('[{"name":"Brot mit Nasenspray"}]'));
      final undo = await db.dropLine(await spray(receipt));
      await nowhere('nasenspray');
      expect([for (final t in (await db.fridgeRound())!.things) (t.name, t.first)], [('Brot', true)]);
      await undo();
      final back = (await db.fridgeRound())!;
      expect({for (final t in back.things) t.name}, {'Brot', 'nasenspray', 'Spray'});
      expect(back.ideas, contains('Nasenspray'));
    });

    test('ist die Runde inzwischen vorbei, holt Rückgängig sie nicht zurück', () async {
      final receipt = await entered(lines());
      await db.saveFridgeRound(const [FridgeThing(id: 'foto', name: 'Nasenspray', seen: true)]);
      final undo = await db.dropLine(await spray(receipt));
      await db.delete(db.fridgeRounds).go();
      await undo();
      expect(await db.fridgeRound(), isNull);
    });

    test('schon wieder aus dem Vorrat genommen: der Name bleibt auch dort nicht liegen', () async {
      final receipt = await entered(lines());
      await (await shelve(receipt))();
      await db.dropLine(await spray(receipt));
      await nowhere('nasenspray');
    });

    // was ein Rückgängig auch noch zurückholen muss
    Future<List<Object>> all() async => [
      ...await state(),
      for (final (row, g) in await db.shoppingList()) '${g.name} ${row.origin.name}',
      for (final m in await db.select(db.meals).get()) '${m.name} ${m.stashId} ${m.stashTook} ${m.deletedAt == null}',
    ];

    for (final (from, list) in [
      ('„Leer“', (String food) async => db.usedUp(food)),
      (
        'die Vermutung',
        (String food) => db
            .into(db.shopping)
            .insert(
              ShoppingCompanion.insert(id: newId(), groceryId: food, origin: ShopOrigin.low, updatedAt: DateTime.now()),
            ),
      ),
      (
        '„Leer“ nach der Vermutung',
        (String food) async {
          await db
              .into(db.shopping)
              .insert(
                ShoppingCompanion.insert(
                  id: newId(),
                  groceryId: food,
                  origin: ShopOrigin.low,
                  updatedAt: DateTime.now(),
                ),
              );
          await db.usedUp(food);
        },
      ),
    ]) {
      test('durch $from auf der Liste und im Vorrat: nirgends mehr, Rückgängig holt alles', () async {
        final receipt = await entered(lines());
        await shelve(receipt);
        await list((await spray(receipt)).groceryId!);
        final before = await all();
        final undo = await db.dropLine(await spray(receipt));
        await nowhere('nasenspray');
        expect(await db.shoppingList(), isEmpty);
        await undo();
        expect(await all(), before);
      });
    }

    test('selbst auf die Liste geschrieben: diese Zeile bleibt, auch nach „Leer“, im Vorrat ist es weg', () async {
      final receipt = await entered(lines());
      await shelve(receipt);
      final food = (await spray(receipt)).groceryId!;
      await db.usedUp(food);
      await db.putOnList([(name: 'Nasenspray', amount: null, unit: null, kind: GroceryKind.food, line: null)]);
      final before = await all();
      final undo = await db.dropLine(await spray(receipt));
      expect((await db.shoppingList()).single.$2.name, 'Nasenspray');
      expect('${await db.select(db.stashItems).get()}', isNot(contains('Nasenspray')));
      await undo();
      expect(await all(), before);
    });

    test('aus dem Vorrat gegessen: die Mahlzeit bleibt, ohne den Namen, Rückgängig holt ihn', () async {
      final receipt = await entered(lines());
      final food = (await spray(receipt)).groceryId!;
      await db.putAway(
        StashItemsCompanion(
          kind: const Value(StashKind.food),
          name: const Value('Nasenspray'),
          groceryId: Value(food),
          place: const Value(StashPlace.pantry),
        ),
      );
      final item = (await db.stashed()).single.item.id;
      await db.eatStashed(item);
      final gone = await db.eatStashed(item);
      await gone.undo();
      final own = await db.saveMeal(MealsCompanion(day: Value(day), name: const Value('Suppe')));
      final before = await all();
      final undo = await db.dropLine(await spray(receipt));
      await nowhere('nasenspray');
      final eaten = await db.liveMeals();
      expect({for (final m in eaten) m.name}, {'Aus dem Vorrat', 'Suppe'});
      expect(eaten.where((m) => m.id == own), hasLength(1));
      await undo();
      expect(await all(), before);
    });

    test('die letzte gezählte Portion gegessen: Löschen der Mahlzeit holt keine namenlose Zeile zurück', () async {
      final receipt = await entered(lines());
      final food = (await spray(receipt)).groceryId!;
      await db.putAway(
        StashItemsCompanion(
          kind: const Value(StashKind.food),
          name: const Value('Nasenspray'),
          groceryId: Value(food),
          place: const Value(StashPlace.pantry),
        ),
      );
      final bill = (await db.select(db.purchases).get()).firstWhere((p) => p.groceryId == food);
      await db.deletePurchase(bill.id);
      await db.eatStashed((await db.stashed()).single.item.id);
      await db.dropLine(await spray(receipt));
      await nowhere('nasenspray');
      await db.deleteMeal((await db.liveMeals()).single.id);
      expect(await db.stashed(), isEmpty);
    });

    test('verworfen: nirgends mehr, Rückgängig holt den Entwurf mit der Auswahl', () async {
      final id = await draft(lines());
      await pickAll(id);
      final before = await state();
      final undo = await db.deleteDraft(id);
      await nowhere('nasenspray');
      expect(await db.openDrafts(), isEmpty);
      await undo();
      expect(await state(), before);
    });

    test('eingetragen, zurückgenommen, im Entwurf weggelassen: nirgends mehr', () async {
      final id = await draft(lines());
      await pickAll(id);
      final (id: _, :undo) = await db.enterReceipt(id);
      await undo();
      final page = await db.checkPage(id);
      final before = await state();
      final back = await db.dropDraftLine(id, page.lines.firstWhere((l) => l.key.startsWith('NASENSPRAY')));
      await nowhere('nasenspray');
      expect((await db.checkPage(id)).lines.single.name, 'Brot');
      await back();
      expect(await state(), before);
    });

    test('Laden danach geändert, in zwei Läden gelernt, noch ein Entwurf offen: nirgends mehr', () async {
      final first = await entered(lines());
      await db.fixReceipt((await db.liveReceipts()).single, (shop: 'dm', day: day, totalCents: 468));
      final other = await db.addDraft(scan(lines(), shop: 'Aldi', date: day, number: '8'));
      await pickAll(other);
      await db.enterReceipt(other);
      await db.addDraft(scan(lines(), shop: 'Lidl', date: day, number: '9'));
      final before = await state();
      final undo = await db.dropLine(await spray(first));
      await nowhere('nasenspray');
      await undo();
      expect(await state(), before);
    });

    test('Bon gelöscht: seine Zeilen und der Laden bleiben nicht liegen', () async {
      await db.deleteReceipt(await entered(lines()));
      for (final table in ['receipts', 'receipt_lines']) {
        final rows = '${(await db.customSelect('SELECT * FROM $table').get()).map((r) => r.data)}';
        expect(rows, isNot(contains('NASENSPRAY')));
        expect(rows, isNot(contains('REWE')));
      }
    });
  });

  test('der Rabatt auf ein erkanntes Medikament kommt auch nicht in die Datenbank', () async {
    await draft([
      goods('BROT', 199),
      medicine('IBUPROFEN 400', 399),
      {'raw': 'RABATT IBUPROFEN', 'kind': 'discount', 'cents': -40, 'for_line': 1},
      medicine('IBUPROFEN 200', 299),
      {'raw': '10% IBUPROFEN', 'kind': 'discount', 'cents': -29},
      {'raw': 'COUPON', 'kind': 'discount', 'cents': -500},
    ]);
    await nowhere('ibuprofen');
    final page = await db.checkPage((await db.openDrafts()).single.id);
    expect((page.dropped, page.lines.map((l) => l.line.raw).join(' ')), (2, 'BROT COUPON'));
  });

  test('Entwürfe bleiben auf dem Gerät', () async {
    await draft();
    expect(await exportJsonText(db), isNot(contains('receipt_drafts')));
  });

  test('zwei unlesbare Zeilen: jede hat ihre eigene Wahl', () async {
    final id = await draft([
      goods('', 99),
      goods('BROT', 199, guess: 'Brot'),
      goods('', 349),
      {'raw': '', 'kind': 'deposit', 'cents': 25},
    ]);
    await db.pickLine(id, (await db.checkPage(id)).lines.first.key, pickNew('Milch', household: false));
    expect((await db.checkPage(id)).lines.map((l) => l.name), ['Milch', null, null, null]);
    final undo = await db.dropDraftLine(id, (await db.checkPage(id)).lines[2]);
    final left = await db.checkPage(id);
    expect((left.lines.map((l) => l.line.cents).join(' '), left.dropped), ('99 199', 1));
    expect(left.lines.first.name, 'Milch');
    await undo();
    expect((await db.checkPage(id)).lines, hasLength(4));
    await db.enterReceipt(id);
    expect(await bought(), {'Milch': 1});
  });

  test('ein unbrauchbarer Bon scheitert beim Ablegen und sperrt die anderen nicht', () async {
    await draft();
    for (final broken in [
      '{"lines":[{"raw":"BROT","kind":"goods","cents":"1,29"}]}',
      '{"lines":[{"raw":"BROT","kind":"goods","cents":1.29}]}',
      '{"shop":7,"lines":[]}',
      'kein JSON',
    ]) {
      await expectLater(db.addDraft(broken), throwsA(anything), reason: broken);
    }
    expect(await db.openDrafts(), hasLength(1));
  });

  test('ein eingetragener Bon nimmt „geht wohl bald leer“ von der Liste, von Hand Geschriebenes bleibt', () async {
    final id = await draft();
    await pickAll(id);
    await db.enterReceipt(id);
    for (final g in await db.liveGroceries()) {
      await db
          .into(db.shopping)
          .insert(
            ShoppingCompanion.insert(
              id: newId(),
              groceryId: g.id,
              origin: g.name == 'Milch' ? ShopOrigin.hand : ShopOrigin.low,
              updatedAt: DateTime.now(),
            ),
          );
    }
    Future<List<String>> open() async => [for (final (_, g) in await db.shoppingList()) g.name]..sort();
    expect(await open(), ['Klopapier', 'Milch', 'Nudeln']);
    final next = await db.addDraft(scan(weekly(), date: day, time: '20:00', number: '12'));
    final (id: _, :undo) = await db.enterReceipt(next);
    expect(await open(), ['Milch']);
    await undo();
    expect(await open(), ['Klopapier', 'Milch', 'Nudeln']);
  });

  test('steht der Einkauf schon von Hand bei den Ausgaben, sagt es der Entwurf', () async {
    final id = await draft();
    expect((await db.checkPage(id)).paid, isNull);
    await db.addExpense(DateTime.parse('${daysBefore(day, 2)} 12:00'), 381);
    await db.addExpense(DateTime.parse('${daysBefore(day, 1)} 12:00'), 380);
    expect((await db.checkPage(id)).paid, isNull);
    await db.addExpense(DateTime.parse('${daysBefore(day, 1)} 12:00'), 381);
    expect((await db.checkPage(id)).paid?.day, daysBefore(day, 1));
    await db.savePrefs(const SettingsCompanion(moneyOn: Value(false)));
    expect((await db.checkPage(id)).paid, isNull);
  });

  group('spätes Rückgängig', () {
    test('nach dem Weglassen gewählte Zeilen bleiben gewählt', () async {
      final id = await draft([goods('NASENSPRAY', 299), goods('BROT', 199, guess: 'Brot')]);
      final undo = await db.dropDraftLine(id, (await db.checkPage(id)).lines.first);
      await pickAll(id);
      await undo();
      expect((await db.checkPage(id)).lines.map((l) => (l.line.raw, l.name)), [('NASENSPRAY', null), ('BROT', 'Brot')]);
    });

    test('eine neuere Wahl derselben Zeile bleibt', () async {
      final id = await draft([goods('BROT', 199)]);
      final undo = await db.pickLine(id, 'BROT', pickNew('Brot', household: false));
      await db.pickLine(id, 'BROT', skipLine);
      await undo();
      expect((await db.checkPage(id)).lines.single.pick, skipLine);
    });

    test('Haken nach dem Eintragen zurückgenommen: der Kauf lebt nicht wieder auf', () async {
      await db.putOnList([(name: 'Milch', amount: null, unit: null, kind: GroceryKind.food, line: null)]);
      final row = (await db.shoppingList()).single.$1;
      await db.tickItem(row.id);
      final id = await draft([goods('MILCH', 129, guess: 'Milch')]);
      await pickAll(id);
      final (id: _, :undo) = await db.enterReceipt(id);
      await db.tickItem(row.id, done: false);
      expect(await live(), hasLength(1));
      await undo();
      expect(await live(), isEmpty);
    });

    test('nach dem Eintragen abgehakt: der Haken bleibt ein Kauf', () async {
      final id = await draft([goods('MILCH', 129, guess: 'Milch')]);
      await pickAll(id);
      final (id: _, :undo) = await db.enterReceipt(id);
      await db.putOnList([(name: 'Milch', amount: null, unit: null, kind: GroceryKind.food, line: null)]);
      final row = (await db.shoppingList()).single.$1;
      await db.tickItem(row.id);
      await undo();
      final left = (await live()).single;
      expect((left.shoppingId, left.lineId), (row.id, null));
    });
  });

  test('Eintragen legt Bon, Lebensmittel und Käufe an und merkt sich die Namen', () async {
    final id = await entered();
    expect(await bought(), {'Milch': 2, 'Klopapier': 1, 'Nudeln': 1});
    final page = (await db.receiptPage(id))!;
    expect((page.receipt.shop, page.receipt.day, page.receipt.totalCents, page.lines.length), ('REWE', day, 381, 5));
    expect(await db.openDrafts(), isEmpty);
    expect((await db.liveGroceries()).where((g) => g.keep).single.name, 'Klopapier');
    // der nächste Bon aus dem Laden kennt alles
    final next = await db.checkPage(await db.addDraft(scan(weekly(), date: day, number: '4712', time: '19:00')));
    expect(next.lines.where((l) => l.line.kind == LineKind.goods).map((l) => l.match), everyElement(MatchKind.known));
  });

  test('Rückgängig nach dem Eintragen stellt alles wieder her', () async {
    final id = await draft();
    await pickAll(id);
    final before = await state();
    final (id: _, :undo) = await db.enterReceipt(id);
    expect(await live(), hasLength(3));
    await undo();
    expect(await state(), before);
  });

  test('Abgehaktes wird mit dem Bon verbunden, nicht doppelt gezählt', () async {
    await db.putOnList([(name: 'Milch', amount: null, unit: null, kind: GroceryKind.food, line: null)]);
    await db.tickItem((await db.shoppingList()).single.$1.id);
    final id = await draft();
    final milk = (await db.liveGroceries()).single;
    await db.pickLine(id, (await db.checkPage(id)).lines.first.key, pickKnown(milk));
    await pickAll(id);
    final (id: receipt, :undo) = await db.enterReceipt(id);
    final row = (await live()).where((p) => p.groceryId == milk.id).single;
    expect((row.packs, row.shoppingId != null, row.lineId != null), (2, true, true));
    await db.deleteReceipt(receipt);
    final left = (await live()).single;
    expect((left.groceryId, left.lineId), (milk.id, null));
    await undo();
  });

  test('ein Medikament steht weder im Entwurf noch auf dem Bon', () async {
    final id = await draft([
      medicine('IBUPROFEN 400', 399),
      goods('MILCH', 129, guess: 'Milch'),
      goods('BROT', 199, guess: 'Brot'),
      {'raw': 'RABATT', 'kind': 'discount', 'cents': -30, 'for_line': 1},
    ]);
    final page = await db.checkPage(id);
    expect(page.dropped, 1);
    expect(page.lines.map((l) => l.line.raw), isNot(contains('IBUPROFEN 400')));
    // der Rabatt gehört weiter zur Milch
    expect(page.lines.firstWhere((l) => l.line.kind == LineKind.discount).line.forLine, 0);
    await pickAll(id);
    await db.enterReceipt(id);
    for (final table in ['receipt_drafts', 'receipt_lines', 'receipt_names', 'groceries', 'receipts']) {
      final rows = await db.customSelect('SELECT * FROM $table').get();
      expect('${rows.map((r) => r.data)}', isNot(contains('IBUPROFEN')), reason: table);
    }
  });

  test('von Hand als Medikament entfernt: Text weg, auch aus dem Gelernten, Rückgängig holt ihn', () async {
    final lines = [goods('NASENSPRAY', 299, guess: 'Nasenspray'), goods('BROT', 199, guess: 'Brot')];
    final receipt = await entered(lines);
    final row = (await db.receiptPage(receipt))!.lines.first;
    final before = await state();
    final undo = await db.dropLine(row);
    for (final table in ['receipt_lines', 'receipt_names']) {
      final rows = await db.customSelect('SELECT * FROM $table').get();
      expect('${rows.map((r) => r.data)}', isNot(contains('NASENSPRAY')), reason: table);
    }
    expect(await bought(), {'Brot': 1});
    expect((await db.liveGroceries()).map((g) => g.name), ['Brot']);
    await undo();
    expect(await state(), before);

    final id = await db.addDraft(scan(lines, date: day, number: '5'));
    final back = await db.dropDraftLine(id, (await db.checkPage(id)).lines.first);
    final page = await db.checkPage(id);
    expect((page.lines.single.line.raw, page.dropped), ('BROT', 1));
    expect((await db.openDrafts()).single.answer, isNot(contains('NASENSPRAY')));
    await back();
    expect((await db.checkPage(id)).lines, hasLength(2));
  });

  test('„Nicht merken“ legt keinen Kauf an und fragt beim nächsten Mal nicht', () async {
    final id = await draft([goods('TRAGETASCHE', 20)]);
    await db.pickLine(id, (await db.checkPage(id)).lines.single.key, skipLine);
    await db.enterReceipt(id);
    expect(await live(), isEmpty);
    expect(await db.liveGroceries(), isEmpty);
    final next = await db.checkPage(await db.addDraft(scan([goods('TRAGETASCHE', 20)], date: day, number: '9')));
    expect(next.lines.single.match, MatchKind.skip);
  });

  test('offene Zeilen werden gespeichert, aber nicht gelernt', () async {
    await db.enterReceipt(await draft([goods('XY 77', 120)]));
    expect(await learned(), isEmpty);
    expect(await live(), isEmpty);
    expect((await db.receiptPage((await db.liveReceipts()).single.id))!.lines.single.raw, 'XY 77');
  });

  test('zweimal dasselbe in zwei Zeilen: einmal zuordnen, beides gekauft, Rückgängig', () async {
    final id = await draft([goods('MILCH', 129, guess: 'Milch'), goods('MILCH', 129, guess: 'Milch')]);
    await pickAll(id);
    final before = await state();
    final (id: _, :undo) = await db.enterReceipt(id);
    expect((await db.liveGroceries()).single.name, 'Milch');
    expect((await live()).fold(0, (sum, p) => sum + p.packs), 2);
    await undo();
    expect(await state(), before);
  });

  test('derselbe Bon wird erkannt, ein anderer vom selben Tag nicht', () async {
    await entered();
    expect((await db.checkPage(await draft())).twin!.sure, isTrue);
    final other = await db.addDraft(scan([goods('BROT', 199)], date: day, time: '08:00', number: '1'));
    expect((await db.checkPage(other)).twin, isNull);
  });

  test('Löschen nimmt die Käufe des Bons mit und Rückgängig bringt alles zurück', () async {
    final id = await entered();
    final before = await state();
    final undo = await db.deleteReceipt(id);
    expect(await live(), isEmpty);
    expect(await db.liveReceipts(), isEmpty);
    await undo();
    expect(await state(), before);
  });

  test('Zuordnung und Tag ändern: der Kauf wandert mit', () async {
    final id = await entered([goods('MILCH', 129, guess: 'Milch')]);
    final before = await state();
    final undo = await db.assignLine((await db.receiptPage(id))!.lines.single, pickNew('Hafermilch', household: false));
    expect(await bought(), {'Hafermilch': 1});
    expect((await learned()).single.groceryId, (await live()).single.groceryId);
    await undo();
    expect(await bought(), {'Milch': 1});
    expect((await state()).first, before.first);

    final yesterday = daysBefore(day, 1);
    final receipt = (await db.liveReceipts()).single;
    final back = await db.fixReceipt(receipt, (shop: 'dm', day: yesterday, totalCents: 150));
    expect((await live()).single.day, yesterday);
    expect(((await db.liveReceipts()).single.shop, (await db.liveReceipts()).single.totalCents), ('dm', 150));
    await back();
    expect((await live()).single.day, day);
    expect((await db.liveReceipts()).single.shop, 'REWE');
  });

  test('ein Bon nach Mitternacht zählt als Kauf zum Tag davor', () async {
    final id = await db.addDraft(
      scan(
        [goods('BROT', 199, guess: 'Brot')],
        date: day,
        time: '01:30',
      ),
    );
    await pickAll(id);
    await db.enterReceipt(id);
    expect((await live()).single.day, daysBefore(day, 1));
    expect((await db.liveReceipts()).single.day, day);
  });

  test('ohne Laden, Tag und Summe bleibt der Entwurf prüfbar', () async {
    final id = await db.addDraft('{"readable":true,"lines":[{"raw":"BROT","kind":"goods","cents":199}]}');
    final page = await db.checkPage(id);
    expect((page.shop, page.day.day, page.day.printed, page.totalCents), ('', day, false, null));
    final undo = await db.fixDraft(id, (shop: 'Aldi', day: daysBefore(day, 2), totalCents: 199));
    final fixed = await db.checkPage(id);
    expect((fixed.shop, fixed.day.day, fixed.totalCents), ('Aldi', daysBefore(day, 2), 199));
    await undo();
    expect((await db.checkPage(id)).totalCents, isNull);
  });

  test('scheitert das Eintragen, bleibt der Entwurf und sonst nichts', () async {
    final id = await draft();
    await pickAll(id);
    final before = await state();
    await db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON purchases BEGIN SELECT RAISE(ABORT, 'voll'); END");
    await expectLater(db.enterReceipt(id), throwsA(anything));
    expect(await state(), before);
  });

  group('Übrig', () {
    final now = DateTime(2026, 12, 22, 10);
    Future<String> bill(String on, {String? time = '12:00', String number = '1'}) async {
      final id = await db.addDraft(
        scan([goods('BROT', 1000)], date: on, time: time, number: number),
        at: now,
      );
      return (await db.enterReceipt(id)).id;
    }

    Future<int?> left() async => (await db.moneyPage(now)).outlook!.euros?.toInt();

    test('ein Bon nach dem Stand zählt einmal, gelöscht nicht mehr', () async {
      await db.addBalance(DateTime(2026, 12, 20, 12), 64000);
      final before = (await left())!;
      await bill('2026-12-19', number: '7');
      expect(await left(), before);
      final id = await bill('2026-12-21');
      expect(await left(), before - 10);
      final row = (await db.moneyPage(now)).spent.single;
      expect((row.what, row.cents, row.receipt), ('REWE', 1000, true));
      expect(await db.expensesFrom('2026-01-01'), isEmpty);
      await db.deleteReceipt(id);
      expect(await left(), before);
    });

    test('ein Bon ohne Uhrzeit vom Tag des Stands zählt mit, „Übrig“ ist nie zu hoch', () async {
      await db.addBalance(DateTime(2026, 12, 21, 13), 64000);
      final before = (await left())!;
      final id = await bill('2026-12-21', time: null);
      expect(await left(), before - 10);
      // steht er beim nächsten Stand schon auf dem Konto, zählt er nicht noch einmal
      await db.addBalance(DateTime(2026, 12, 21, 20), 64000, doneSpends: [id]);
      expect(await left(), before);
    });

    test('noch nicht abgebucht zählt über den Stand hinweg mit, abgebucht nicht', () async {
      final id = await bill('2026-12-21');
      final open = await db.addBalance(DateTime(2026, 12, 22, 9), 64000, openSpends: [id]);
      final less = (await left())!;
      await db.deleteBalance(open);
      await db.addBalance(DateTime(2026, 12, 22, 9), 64000, doneSpends: [id]);
      expect(await left(), less + 10);
    });
  });
}
