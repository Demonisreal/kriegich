import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/car.dart';
import 'package:schritt/data/car_tables.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/money.dart';
import 'package:schritt/data/receipts.dart';
import 'package:schritt/data/same_payment.dart';
import 'package:schritt/data/savings.dart';
import 'package:schritt/data/savings_tables.dart';
import 'package:schritt/src/rust/api/money.dart';
import 'package:schritt/src/rust/api/savings.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'receipt_samples.dart';

void main() {
  late AppDb db;
  late String phones;
  final now = DateTime(2026, 12, 22, 10);

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  Future<String> goal(String title) async => (await db.addGoal(
    SaveGoalsCompanion(title: Value(title), cents: const Value(15000), priceDay: const Value('2026-12-22')),
  )).id;
  Future<void> item(String title, int cents, String anchor, MoneyFlow flow) => db.saveMoneyItem(
    MoneyItemsCompanion(title: Value(title), flow: Value(flow), cents: Value(cents), anchorDay: Value(anchor)),
  );
  setUp(() async {
    db = await bareDb();
    await db.savePrefs(const SettingsCompanion(moneyOn: Value(true), savingsOn: Value(true), moneyStartDay: Value(31)));
    await item('Miete', 52000, '2026-10-01', MoneyFlow.cost);
    await item('Gehalt', 180000, '2026-10-31', MoneyFlow.income);
    await db.addBalance(DateTime(2026, 12, 20, 12), 64000);
    phones = await goal('Kopfhörer');
  });
  tearDown(() => db.close());

  Future<SaveGoalRow> row(String id) async => (await db.select(db.saveGoals).get()).firstWhere((g) => g.id == id);
  Future<int?> left([DateTime? at]) async => (await db.moneyPage(at ?? now)).outlook?.euros;
  Future<int> pot([String? id]) async => savePot(steps: (await db.jars()).steps, wish: id ?? phones);
  Future<String> draft() => db.addDraft(scan([goods('KOPFHOERER', 15000)], date: '2026-12-22', time: '09:30'));

  // was auf dem Konto bleibt, auf den Cent; „Übrig“ zeigt davon ganze Euro
  Future<int> account([DateTime? at]) async {
    final page = await db.moneyPage(at ?? now);
    final counted = page.outlook!.counted;
    final moves = saveMoves(steps: (await db.jars()).steps);
    final cents = [
      for (final s in page.spent) s.cents,
      for (final m in moves)
        if (counted.contains(m.id)) m.cents,
    ].fold(page.stand!.cents, (sum, c) => sum - c);
    expect(page.outlook!.euros, cents ~/ 100, reason: '„Übrig“');
    return cents;
  }

  Future<String> bon(Map<String, int> lines) => db.addDraft(
    scan(
      [for (final MapEntry(key: raw, value: cents) in lines.entries) goods(raw, cents)],
      date: '2026-12-22',
      time: '09:30',
    ),
  );
  const alone = {'KOPFHOERER': 14999};
  const withCoffee = {'KAFFEE': 350, 'KOPFHOERER': 14999, 'BATTERIEN': 479};

  for (final moneyOn in [true, false]) {
    for (final share in [0, 4001]) {
      for (final lines in [alone, withCoffee]) {
        final total = lines.values.fold(0, (sum, c) => sum + c);
        final kind = '„Geld“ an: $moneyOn, Topf $share, ${lines.length} Zeilen';

        Future<void> fill() async {
          if (share > 0) await db.addStep(phones, DateTime(2026, 11, 24, 12), share, PotWay.other);
          await db.savePrefs(SettingsCompanion(moneyOn: Value(moneyOn)));
        }

        // gefragt wird, wie es gerade eingestellt ist, gerechnet mit „Geld“ an
        Future<(int, int)> sums() async {
          await db.savePrefs(const SettingsCompanion(moneyOn: Value(true)));
          final sums = (await account(), await pot());
          await db.savePrefs(SettingsCompanion(moneyOn: Value(moneyOn)));
          return sums;
        }

        test('Wunsch, dann Bon: $kind', () async {
          await fill();
          await db.buyGoal(await row(phones), now, 14999, fromPot: share);
          final spend = (await row(phones)).spendId!;
          final before = (64000 - 14999 + share, 0);
          expect(await sums(), before);
          final id = await bon(lines);
          final there = (await db.checkPage(id)).there.single;
          expect((there.spend.id, there.car), (spend, false));
          final (id: receipt, :undo) = await db.enterReceipt(id, replaces: {spend});
          expect((await row(phones)).spendId, receipt);
          expect(await sums(), (64000 - total + share, 0));
          await undo();
          expect((await row(phones)).spendId, spend);
          expect(await sums(), before);
        });

        test('Bon, dann Wunsch: $kind', () async {
          await fill();
          final (id: receipt, undo: _) = await db.enterReceipt(await bon(lines));
          expect(await sums(), (64000 - total, share));
          final same = await db.sameInMoney(14999, '2026-12-22');
          expect((same?.spend, same?.cents), (receipt, total));
          final undo = await db.buyGoal(await row(phones), now, 14999, fromPot: share, same: same);
          expect(await sums(), (64000 - total + share, 0));
          // die Kopfhörer sind vergeben, der Kaffee nicht
          expect(await db.sameInMoney(14999, '2026-12-22'), isNull);
          expect((await db.sameInMoney(350, '2026-12-22'))?.spend, lines.length > 1 ? receipt : null);
          await undo();
          expect(await sums(), (64000 - total, share));
          expect((await db.sameInMoney(14999, '2026-12-22'))?.spend, receipt);
        });
      }
    }
  }

  for (final share in [0, 4000]) {
    for (final booked in [null, true, false]) {
      test('gekauft, dann Bon: Topf $share, neuer Stand gebucht=$booked', () async {
        if (share > 0) await db.addStep(phones, DateTime(2026, 11, 24, 12), share, PotWay.other);
        final start = await left();
        await db.buyGoal(await row(phones), now, 15000, fromPot: share);
        final spend = (await row(phones)).spendId!;
        var at = now;
        if (booked != null) {
          at = DateTime(2026, 12, 22, 13);
          await db.addBalance(DateTime(2026, 12, 22, 12), 50000);
          if (!booked) {
            final stand = (await db.lastBalance())!;
            await (db.update(
              db.balances,
            )..where((b) => b.id.equals(stand.id))).write(BalancesCompanion(openDues: Value('[{"spend":"$spend"}]')));
          }
        }
        final before = (await left(at), await pot());
        if (booked == null) expect(before.$1, start! - (15000 - share) ~/ 100);
        final id = await draft();
        final there = (await db.checkPage(id)).there.single;
        expect((there.spend.id, there.car), (spend, false));
        final (id: receipt, :undo) = await db.enterReceipt(id, replaces: {spend});
        expect((await row(phones)).spendId, receipt);
        expect((await left(at), await pot()), before, reason: 'ersetzt');
        await undo();
        expect((await row(phones)).spendId, spend);
        expect((await left(at), await pot()), before, reason: 'Rückgängig');
      });
    }
  }

  test('ohne Ja zählt beides', () async {
    await db.buyGoal(await row(phones), now, 15000);
    final before = await left();
    await db.enterReceipt(await draft());
    expect(await left(), before! - 150);
  });

  test('ersetzt, dann Bon gelöscht: Topf wieder voll', () async {
    await db.addStep(phones, DateTime(2026, 11, 24, 12), 4000, PotWay.other);
    final start = await left();
    await db.buyGoal(await row(phones), now, 15000, fromPot: 4000);
    final (id: receipt, undo: _) = await db.enterReceipt(await draft(), replaces: {(await row(phones)).spendId!});
    final undo = await db.deleteReceipt(receipt);
    expect((await left(), await pot()), (start, 4000));
    await undo();
    expect((await left(), await pot()), (start! - 110, 0));
  });

  test('gelöschter Wunsch: seine Zahlung bleibt vergeben, der Bon findet sie', () async {
    await db.buyGoal(await row(phones), now, 15000);
    await db.deleteGoal(phones);
    expect(await db.sameInMoney(15000, '2026-12-22'), isNull);
    expect((await db.checkPage(await draft())).there, hasLength(1));
  });

  test('„Geld“ aus: der Bon fragt trotzdem, danach zählt der Kauf einmal', () async {
    final start = await left();
    await db.savePrefs(const SettingsCompanion(moneyOn: Value(false)));
    await db.buyGoal(await row(phones), now, 15000);
    final id = await draft();
    final there = (await db.checkPage(id)).there.single;
    await db.enterReceipt(id, replaces: {there.spend.id});
    await db.savePrefs(const SettingsCompanion(moneyOn: Value(true)));
    expect(await left(), start! - 150);
  });

  for (final bonFirst in [true, false]) {
    test('zwei Wünsche und Milch auf einem Bon, Bon zuerst: $bonFirst', () async {
      final bag = await goal('Tasche');
      await db.addStep(phones, DateTime(2026, 11, 24, 12), 4001, PotWay.other);
      await db.addStep(bag, DateTime(2026, 11, 24, 12), 3000, PotWay.other);
      const lines = {'KOPFHOERER': 14999, 'TASCHE': 5995, 'MILCH': 129};
      Future<(int, int, int)> sums() async => (await account(), await pot(), await pot(bag));
      Future<Undo> buy(String id, int cents, int share) async =>
          db.buyGoal(await row(id), now, cents, fromPot: share, same: await db.sameInMoney(cents, '2026-12-22'));
      late final String receipt;
      const all = (64000 - 21123 + 7001, 0, 0);
      if (bonFirst) {
        receipt = (await db.enterReceipt(await bon(lines))).id;
        final undoPhones = await buy(phones, 14999, 4001);
        final undoBag = await buy(bag, 5995, 3000);
        expect(await db.expensesFrom(''), isEmpty);
        expect(await sums(), all);
        await undoBag();
        expect(await sums(), (64000 - 21123 + 4001, 0, 3000));
        await undoPhones();
        expect(await sums(), (64000 - 21123, 4001, 3000));
        await buy(phones, 14999, 4001);
        await buy(bag, 5995, 3000);
      } else {
        await buy(phones, 14999, 4001);
        await buy(bag, 5995, 3000);
        const before = (64000 - 14999 - 5995 + 7001, 0, 0);
        expect(await sums(), before);
        final first = await bon(lines);
        final paid = {for (final p in (await db.checkPage(first)).there) p.spend.id};
        expect(paid, hasLength(2));
        await (await db.enterReceipt(first, replaces: paid)).undo();
        expect(await sums(), before);
        final again = await bon(lines);
        receipt = (await db.enterReceipt(again, replaces: paid)).id;
      }
      expect(await sums(), all);

      // noch offen: gelöscht gibt der Bon beide Töpfe frei
      await (await db.deleteReceipt(receipt))();
      expect(await sums(), all);
      // gebucht: das Geld ist weg, beide bleiben leer
      await db.addBalance(DateTime(2026, 12, 22, 12), 50000);
      final undo = await db.deleteReceipt(receipt);
      expect((await pot(), await pot(bag)), (0, 0));
      await undo();
      expect((await pot(), await pot(bag)), (0, 0));
    });
  }

  group('Rabatt auf der Ware und noch ein Kaffee', () {
    Future<Undo> wish(int cents, SameSpend? same) async => db.buyGoal(await row(phones), now, cents, same: same);
    Future<Undo> tank(int cents, SameSpend? same) => db.putCarEntry(
      CarLogCompanion(kind: const Value(CarEntry.fuel), cents: Value(cents)),
      at: now,
      spendName: 'Tanken',
      same: same,
    );

    Future<int?> booked() async =>
        (await db.select(db.carLog).getSingleOrNull())?.cents ?? (await row(phones)).paidCents;

    for (final (name, enter, full, off, coffee) in [
      ('Wunsch', wish, 15999, 2000, 350),
      ('Tanken', tank, 6239, 200, 250),
    ]) {
      Future<String> receipt() => db.addDraft(
        scan(
          [
            goods('WARE', full),
            {'raw': 'RABATT', 'kind': 'discount', 'cents': -off, 'for_line': 0},
            goods('KAFFEE', coffee),
          ],
          date: '2026-12-22',
          time: '09:30',
        ),
      );
      final total = full - off + coffee;

      for (final cents in [full - off, full]) {
        final kind = '$name, ${cents == full ? 'ohne' : 'mit'} Rabatt getippt';

        test('$kind: Bon zuerst', () async {
          final (:id, undo: _) = await db.enterReceipt(await receipt());
          final same = await db.sameInMoney(cents, '2026-12-22');
          expect((same?.spend, same?.cents), (id, total));
          final undo = await enter(cents, same);
          expect(await account(), 64000 - total);
          expect(await db.sameInMoney(full - off, '2026-12-22'), isNull);
          expect(await db.sameInMoney(full, '2026-12-22'), isNull);
          expect((await db.sameInMoney(coffee, '2026-12-22'))?.spend, id);
          await undo();
          expect(await account(), 64000 - total);
          expect((await db.sameInMoney(cents, '2026-12-22'))?.spend, id);
        });

        test('$kind: Bon zuletzt', () async {
          await enter(cents, null);
          final draft = await receipt();
          final there = (await db.checkPage(draft)).there;
          expect(there.map((p) => p.spend.cents), [cents]);
          final (id: _, :undo) = await db.enterReceipt(draft, replaces: {there.single.spend.id});
          expect(await account(), 64000 - total);
          expect(await booked(), full - off);
          await undo();
          expect(await account(), 64000 - cents);
          expect(await booked(), cents);
        });
      }
    }

    test('der Topf zahlt den Wunsch ganz, aber nicht den Kaffee', () async {
      await db.addStep(phones, DateTime(2026, 11, 24, 12), 15999, PotWay.other);
      await db.buyGoal(await row(phones), now, 15999, fromPot: 15999);
      expect((await account(), await pot()), (64000, 0));
      final draft = await db.addDraft(
        scan([
          goods('KOPFHOERER', 15999),
          {'raw': 'RABATT', 'kind': 'discount', 'cents': -2000, 'for_line': 0},
          goods('KAFFEE', 350),
        ], date: '2026-12-22'),
      );
      final paid = (await db.checkPage(draft)).there.single.spend.id;
      final (id: _, :undo) = await db.enterReceipt(draft, replaces: {paid});
      expect((await account(), await pot()), (64000 - 350, 2000));
      await undo();
      expect((await account(), await pot()), (64000, 0));
    });

    test('zwei Waren, eine kostet mit Rabatt so viel wie die andere ohne', () async {
      final bag = await goal('Tasche');
      await db.buyGoal(await row(phones), now, 2000);
      await db.buyGoal(await row(bag), now, 1800);
      final draft = await db.addDraft(
        scan([
          goods('KOPFHOERER', 2000),
          goods('TASCHE', 2000),
          {'raw': 'RABATT', 'kind': 'discount', 'cents': -200, 'for_line': 1},
          goods('KAFFEE', 350),
        ], date: '2026-12-22'),
      );
      final there = (await db.checkPage(draft)).there;
      expect(there.map((p) => p.spend.cents), [2000, 1800]);
      final (:id, undo: _) = await db.enterReceipt(draft, replaces: {for (final p in there) p.spend.id});
      expect(await account(), 64000 - 4150);
      expect(await db.sameInMoney(2000, '2026-12-22'), isNull);
      expect(await db.sameInMoney(1800, '2026-12-22'), isNull);
      expect((await db.sameInMoney(350, '2026-12-22'))?.spend, id);
    });
  });

  test('Tag des Bons danach vor den Stand berichtigt: er zählt nicht mehr', () async {
    await db.buyGoal(await row(phones), DateTime(2026, 12, 21, 10), 15000);
    final draft = await bon({'KOPFHOERER': 15000});
    final was = (await db.lastBalance())!;
    final (:id, undo: _) = await db.enterReceipt(draft, replaces: {(await row(phones)).spendId!});
    expect(await account(), 64000 - 15000);
    expect(await db.lastBalance(), was);
    final receipt = await (db.select(db.receipts)..where((r) => r.id.equals(id))).getSingle();
    final undo = await db.fixReceipt(receipt, (shop: receipt.shop, day: '2026-12-18', totalCents: 15000));
    expect(await account(), 64000);
    await undo();
    expect(await account(), 64000 - 15000);
  });

  group('Doch noch offen', () {
    Future<(int, int)> sums() async => (await account(), await pot());

    test('vertippt: alles zurück, der zweite Kauf stimmt auf den Cent', () async {
      await db.addStep(phones, DateTime(2026, 11, 24, 12), 4000, PotWay.other);
      await db.buyGoal(await row(phones), now, 51000, fromPot: 4000);
      expect(await sums(), (17000, 0));
      final (:stays, :undo) = await db.reopenGoal(await row(phones));
      expect(stays, isFalse);
      expect(await sums(), (64000, 4000));
      final open = await row(phones);
      expect((open.state, open.doneDay, open.paidCents, open.spendId), (GoalState.open, null, null, null));
      await undo();
      expect(await sums(), (17000, 0));
      expect((await row(phones)).paidCents, 51000);
      await db.reopenGoal(await row(phones));
      await db.buyGoal(await row(phones), now, 15000, fromPot: 4000);
      expect(await sums(), (53000, 0));
      expect(await db.expensesFrom(''), hasLength(1));
    });

    test('die Antwort zum Stand gilt nur für den ersten Kauf', () async {
      final stand = (await db.lastBalance())!;
      final day = DateTime(2026, 12, 20, 14);
      await db.buyGoal(await row(phones), day, 51000, answer: (stand: stand.id, done: true));
      expect(await account(), 64000);
      await db.reopenGoal(await row(phones));
      await db.buyGoal(await row(phones), now, 15000);
      expect(await account(), 64000 - 15000);
    });

    test('ein Bon bleibt in „Geld“, seine Zeile ist wieder frei', () async {
      await db.addStep(phones, DateTime(2026, 11, 24, 12), 4000, PotWay.other);
      final (:id, undo: _) = await db.enterReceipt(await bon(withCoffee));
      await db.buyGoal(await row(phones), now, 14999, fromPot: 4000, same: await db.sameInMoney(14999, '2026-12-22'));
      expect(await sums(), (64000 - 15828 + 4000, 0));
      final (:stays, :undo) = await db.reopenGoal(await row(phones));
      expect(stays, isTrue);
      expect(await sums(), (64000 - 15828, 4000));
      expect((await db.sameInMoney(14999, '2026-12-22'))?.spend, id);
      await undo();
      expect(await sums(), (64000 - 15828 + 4000, 0));
    });

    test('kam der Bon erst nach dem Kauf, bleibt er ebenso', () async {
      await db.buyGoal(await row(phones), now, 14999);
      await db.enterReceipt(await bon(withCoffee), replaces: {phones});
      expect((await db.reopenGoal(await row(phones))).stays, isTrue);
      expect(await account(), 64000 - 15828);
    });
  });
}
