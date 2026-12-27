import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/money.dart' show calendarDay;
import 'package:schritt/data/purchases.dart';
import 'package:schritt/data/receipts.dart';
import 'package:schritt/features/purchases/purchases.dart';
import 'package:schritt/features/today/today.dart' show daysBefore;
import 'package:schritt/src/rust/api/food.dart';
import 'package:schritt/src/rust/api/purchases.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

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
      const SettingsCompanion(foodOn: Value(true), stashOn: Value(true), shopOn: Value(true), lowOn: Value(true)),
    );
    day = await db.today();
  });
  tearDown(() => db.close());

  Future<ShopItem> put(String name, {double? amount, FoodUnit? unit, GroceryKind kind = GroceryKind.food}) async {
    await db.putOnList([(name: name, amount: amount, unit: unit, kind: kind, line: null)]);
    return (await db.shoppingList()).firstWhere((r) => r.$2.name == name && r.$1.doneAt == null).$1;
  }

  Future<List<Purchase>> live() => (db.select(db.purchases)..where((p) => p.deletedAt.isNull())).get();

  Future<Grocery> grocery(String name) async => (await db.liveGroceries()).firstWhere((g) => g.name == name);

  Future<List<(String, ShopOrigin)>> open() async => [
    for (final (s, g) in await db.shoppingList())
      if (s.doneAt == null) (g.name, s.origin),
  ];

  // so oft und so lange her gekauft
  Future<Grocery> had(String name, List<int> ago, {GroceryKind kind = GroceryKind.household}) async {
    final row = await put(name, kind: kind);
    await db.deleteItem(row.id);
    final g = await grocery(name);
    await db.setKeep(g.id, true);
    for (final n in ago) {
      await db
          .into(db.purchases)
          .insert(
            PurchasesCompanion.insert(id: newId(), groceryId: g.id, day: daysBefore(day, n), updatedAt: DateTime.now()),
          );
    }
    return g;
  }

  test('Abhaken legt genau einen Kauf an, Zurücknehmen löscht ihn', () async {
    final row = await put('Klopapier', amount: 3, unit: FoodUnit.pack, kind: GroceryKind.household);
    await db.tickItem(row.id);
    await db.tickItem(row.id);
    final bought = (await live()).single;
    expect((bought.day, bought.packs, bought.shoppingId), (day, 3, row.id));
    await db.tickItem(row.id, done: false);
    expect(await live(), isEmpty);
    await db.tickItem(row.id);
    expect(await live(), hasLength(1));
  });

  test('800 g sind eine Packung, nicht achthundert', () async {
    final row = await put('Hackfleisch', amount: 800, unit: FoodUnit.g);
    await db.tickItem(row.id);
    expect((await live()).single.packs, 1);
  });

  test('stand der Kauf schon auf einem Bon, zählt der Haken nicht ein zweites Mal', () async {
    final row = await put('Milch');
    final draft = await db.addDraft(scan([goods('MILCH', 129)], date: calendarDay(DateTime.now()), time: '12:00'));
    final line = (await db.checkPage(draft)).lines.single.line;
    await db.pickLine(draft, line.key, pickKnown(await grocery('Milch')));
    await db.enterReceipt(draft);
    final billed = (await live()).single;
    await db.tickItem(row.id);
    expect((await live()).single.shoppingId, row.id);
    await db.tickItem(row.id, done: false);
    final left = (await live()).single;
    expect((left.id, left.shoppingId, left.lineId), (billed.id, null, billed.lineId));
  });

  test('Haushalt ist von selbst „Immer da haben“, Lebensmittel nicht', () async {
    await put('Klopapier', kind: GroceryKind.household);
    await put('Brot');
    expect((await grocery('Klopapier')).keep, isTrue);
    expect((await grocery('Brot')).keep, isFalse);
  });

  test('„Zuhause“ zeigt Gekauftes, Lebensmittel nur 30 Tage lang', () async {
    expect((await db.homePage()).things, isEmpty);
    expect(homeCount((await db.homePage()).things.length), 'Noch nichts da');
    await had('Reis', [12], kind: GroceryKind.food);
    await had('Milch', [31], kind: GroceryKind.food);
    await had('Klopapier', [80]);
    expect((await db.homePage()).things.map((t) => t.grocery.name), ['Klopapier', 'Reis']);
    expect(homeCount((await db.homePage()).things.length), '2 Sachen');
  });

  test('„Leer“ nimmt es weg und setzt es auf die Liste, Rückgängig dreht beides zurück', () async {
    final g = await had('Klopapier', [12]);
    final undo = await db.usedUp(g.id);
    expect((await db.homePage()).things, isEmpty);
    expect(await open(), [('Klopapier', ShopOrigin.empty)]);
    await undo();
    expect((await db.homePage()).things.single.listed, isFalse);
    expect(await open(), isEmpty);
  });

  test('mit eigener Menge gehört die Zeile Mika, Rückgängig gibt sie an „Leer“ oder die Vermutung zurück', () async {
    for (final (name, origin) in [('Klopapier', ShopOrigin.empty), ('Deo', ShopOrigin.low)]) {
      final g = await had(name, [40, 30, 20, 10]);
      origin == ShopOrigin.empty ? await db.usedUp(g.id) : await db.listLow();
      Future<ShopItem> row() async => (await db.shoppingList()).firstWhere((r) => r.$2.id == g.id).$1;
      expect((await row()).origin, origin);
      final undo = await db.setAmount(await row(), 3, FoodUnit.pack);
      expect(((await row()).origin, (await row()).amount), (ShopOrigin.hand, 3));
      await undo();
      expect(((await row()).origin, (await row()).amount, (await row()).unit), (origin, null, null));
    }
  });

  test('„Leer“ legt keine zweite Zeile an und macht aus einer Vermutung eine Tatsache', () async {
    final g = await had('Klopapier', [40, 30, 20, 10]);
    await db.listLow();
    expect(await open(), [('Klopapier', ShopOrigin.low)]);
    final undo = await db.usedUp(g.id);
    expect(await open(), [('Klopapier', ShopOrigin.empty)]);
    // selbst noch einmal aufgeschrieben, ab dann ist es Mikas Zeile
    await db.putOnList([(name: 'Klopapier', amount: null, unit: null, kind: GroceryKind.household, line: null)]);
    expect(await open(), [('Klopapier', ShopOrigin.hand)]);
    await undo();
    expect(await open(), [('Klopapier', ShopOrigin.low)]);
  });

  group('Geht bald leer', () {
    test('kommt von selbst auf die Liste, aber nur einmal', () async {
      await had('Klopapier', [40, 30, 20, 10]);
      await db.listLow();
      await db.listLow();
      expect(await open(), [('Klopapier', ShopOrigin.low)]);
    });

    test('nicht bei zu wenigen Käufen, ohne „Immer da haben“ oder wenn es schon draufsteht', () async {
      await had('Spülmittel', [20, 10]);
      final g = await had('Zahnpasta', [40, 30, 20, 10]);
      await db.setKeep(g.id, false);
      await had('Müllbeutel', [40, 30, 20, 10]);
      await put('Müllbeutel', kind: GroceryKind.household);
      await db.listLow();
      expect(await open(), [('Müllbeutel', ShopOrigin.hand)]);
    });

    test('Schalter aus oder Essen aus: nichts kommt dazu', () async {
      await had('Klopapier', [40, 30, 20, 10]);
      await db.savePrefs(const SettingsCompanion(lowOn: Value(false)));
      await db.listLow();
      await db.savePrefs(const SettingsCompanion(lowOn: Value(true), foodOn: Value(false)));
      await db.listLow();
      expect(await open(), isEmpty);
    });

    test('„Noch genug da“ hält beim nächsten Öffnen, Rückgängig holt die Zeile zurück', () async {
      await had('Klopapier', [40, 30, 20, 10]);
      await db.listLow();
      final (row, _) = (await db.shoppingList()).single;
      final undo = await db.takeOff(row);
      await db.listLow();
      expect(await open(), isEmpty);
      await undo();
      await db.listLow();
      expect(await open(), [('Klopapier', ShopOrigin.low)]);
    });

    test('zweimal abgelehnt, dann ist bis zum nächsten Kauf Ruhe', () async {
      final g = await had('Klopapier', [40, 30, 20, 10]);
      for (final again in [true, false]) {
        await db.listLow();
        await db.takeOff((await db.shoppingList()).single.$1);
        await db.customStatement('UPDATE grocery_marks SET day = ? WHERE day = ?', [
          daysBefore(day, again ? 5 : 4),
          day,
        ]);
        await db.listLow();
        expect(await open(), again ? [('Klopapier', ShopOrigin.low)] : isEmpty);
      }
      expect((await db.homeThing(g.id))!.supply.put, isFalse);
    });

    test('dieselbe Sache von Hand dazu: eine Zeile mit der Menge, Rückgängig macht sie wieder zur Vermutung', () async {
      await had('Klopapier', [40, 30, 20, 10]);
      await db.listLow();
      final undo = await db.putOnList([
        (name: 'Klopapier', amount: 3, unit: FoodUnit.pack, kind: GroceryKind.household, line: null),
      ]);
      final (row, _) = (await db.shoppingList()).single;
      expect((row.amount, row.unit, row.origin), (3, FoodUnit.pack, ShopOrigin.hand));
      await undo!();
      final (back, _) = (await db.shoppingList()).single;
      expect((back.amount, back.unit, back.origin), (null, null, ShopOrigin.low));
    });

    test('ohne Menge dazugeschrieben ist es auch keine Vermutung mehr', () async {
      await had('Klopapier', [40, 30, 20, 10]);
      await db.listLow();
      final undo = await db.putOnList([
        (name: 'Klopapier', amount: null, unit: null, kind: GroceryKind.household, line: null),
      ]);
      expect(await open(), [('Klopapier', ShopOrigin.hand)]);
      await undo!();
      expect(await open(), [('Klopapier', ShopOrigin.low)]);
    });

    test('eine von Hand geschriebene Zeile löschen sagt nichts über den Vorrat', () async {
      await db.takeOff(await put('Brot'));
      expect(await db.select(db.groceryMarks).get(), isEmpty);
    });

    test('Abhaken einer vermuteten Zeile zählt als Kauf und beruhigt sie', () async {
      await had('Klopapier', [40, 30, 20, 10]);
      await db.listLow();
      await db.tickItem((await db.shoppingList()).single.$1.id);
      await db.listLow();
      expect(await open(), isEmpty);
      expect((await db.homePage()).things.single.bought, hasLength(5));
    });
  });

  test('ein gelöschter Kauf zählt nicht mehr mit', () async {
    final g = await had('Klopapier', [40, 30, 20, 10]);
    expect((await db.homeThing(g.id))!.supply.kind, OutlookKind.lasts);
    await db.deletePurchase((await live()).first.id);
    expect((await db.homeThing(g.id))!.supply.kind, OutlookKind.learning);
  });

  test('Rückgängig beim Hinzufügen lässt stehen, was schon gekauft ist', () async {
    final undo = await db.putOnList([(name: 'Brot', amount: null, unit: null, kind: GroceryKind.food, line: null)]);
    await db.tickItem((await db.shoppingList()).single.$1.id);
    await undo!();
    expect((await db.liveGroceries()).single.name, 'Brot');
  });

  test('ein Haken vor 04:00 zählt zum Tag davor', () async {
    final zone = noonZone();
    final now = tz.TZDateTime.now(tz.getLocation(zone));
    // die Uhr der Zone steht kurz vor dem Tagesbeginn
    await db.savePrefs(SettingsCompanion(timeZone: Value(zone), dayStartMin: Value(now.hour * 60 + now.minute + 3)));
    final before = daysBefore(now.toIso8601String().substring(0, 10), 1);
    await db.tickItem((await put('Milch')).id);
    expect((await live()).single.day, before);
  });

  test('Texte: Tage, Wochen, Monate', () {
    String ago(int n) => boughtText(daysBefore(day, n), day);
    expect(
      [ago(0), ago(1), ago(12), ago(14), ago(59), ago(60)],
      [
        'heute gekauft',
        'gestern gekauft',
        'gekauft vor 12 Tagen',
        'gekauft vor 2 Wochen',
        'gekauft vor 8 Wochen',
        'gekauft vor 2 Monaten',
      ],
    );
    HomeSupply lasts(int days) => HomeSupply(home: true, kind: OutlookKind.lasts, days: days, put: false);
    expect(supplyText(lasts(1)), 'Eine Packung hält meist etwa einen Tag.');
    expect(supplyText(lasts(21)), 'Eine Packung hält meist etwa 3 Wochen.');
    expect(
      supplyText(const HomeSupply(home: true, kind: OutlookKind.learning, more: 1, put: false)),
      'Noch ein Kauf, dann kann ich etwas dazu sagen.',
    );
    expect(
      supplyText(const HomeSupply(home: true, kind: OutlookKind.learning, more: 1, put: false), days: 4),
      'Das braucht noch ein paar Wochen.',
    );
  });
}
