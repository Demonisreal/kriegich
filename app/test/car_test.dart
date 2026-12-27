import 'dart:convert';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/car.dart';
import 'package:schritt/data/car_tables.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/money.dart';
import 'package:schritt/data/receipts.dart';
import 'package:schritt/data/same_payment.dart';
import 'package:schritt/features/money/same_question.dart';
import 'package:schritt/src/rust/api/car.dart' show CarCostKind;
import 'package:schritt/src/rust/api/money.dart';
import 'package:schritt/src/rust/api/receipt.dart' show LineKind;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  final now = DateTime(2026, 12, 22, 10);

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await bareDb();
    await db.savePrefs(const SettingsCompanion(moneyOn: Value(true), carOn: Value(true)));
    await db.addBalance(DateTime(2026, 12, 20, 12), 52361);
  });
  tearDown(() => db.close());

  Future<int?> left() async => (await db.moneyPage(now)).outlook?.euros;

  // „Übrig“ zeigt ganze Euro, ohne feste Posten geht es auch auf den Cent
  Future<int> exact() async {
    final page = await db.moneyPage(now);
    final cents = page.spent.fold(page.stand!.cents, (sum, s) => sum - s.cents);
    expect(page.outlook?.euros, cents ~/ 100);
    return cents;
  }

  CarLogCompanion fill({int? cents = 6239, int? km, int? ml, bool full = true, bool gap = false}) => CarLogCompanion(
    kind: const Value(CarEntry.fuel),
    cents: Value(cents),
    km: Value(km),
    ml: Value(ml),
    full: Value(full),
    gap: Value(gap),
  );

  Future<Undo> tank(
    CarLogCompanion entry, {
    CarLogRow? before,
    DateTime? at,
    SameSpend? same,
    Set<String> wrongKm = const {},
  }) => db.putCarEntry(entry, before: before, at: at ?? now, spendName: 'Tanken', same: same, wrongKm: wrongKm);

  Future<List<CarLogRow>> log() async => db.carLogOf((await db.carNow()).id);

  Future<String> bon(String day, int cents, {int? min, List<int> lines = const []}) async {
    final id = newId();
    await db
        .into(db.receipts)
        .insert(
          ReceiptsCompanion.insert(
            id: id,
            shop: 'Tankstelle',
            shopKey: 'tankstelle',
            day: day,
            timeMin: Value(min),
            totalCents: cents,
            updatedAt: now,
          ),
        );
    for (final (i, sum) in lines.indexed) {
      await db
          .into(db.receiptLines)
          .insert(
            ReceiptLinesCompanion.insert(
              id: '$id-$i',
              receiptId: id,
              position: i,
              raw: 'Zeile $i',
              kind: LineKind.goods,
              cents: sum,
              updatedAt: now,
            ),
          );
    }
    return id;
  }

  group('Eine Füllung und „Geld“', () {
    test('62,39 € senken „Übrig“ genau einmal, ändern und löschen ziehen nach', () async {
      expect(await left(), 523);
      final undo = await tank(fill());
      expect(await left(), 461);
      expect((await db.expensesFrom('')).single.what, 'Tanken');

      final changed = await tank(fill(cents: 5000), before: (await log()).single);
      expect(await left(), 473);
      await changed();
      expect(await left(), 461);

      final gone = await db.deleteCarEntry((await log()).single);
      expect(await left(), 523);
      expect(await log(), isEmpty);
      await gone();
      expect(await left(), 461);
      await undo();
      expect(await left(), 523);
      expect(await log(), isEmpty);
    });

    test('ein anderer Tag zieht die Ausgabe mit, ohne Änderung bleibt updated_at stehen', () async {
      await tank(fill());
      final entry = (await log()).single;
      final paid = (await db.expensesFrom('')).single;
      await tank(entry.toCompanion(false), before: entry);
      expect((await log()).single, entry);
      expect((await db.expensesFrom('')).single, paid);
      await tank(entry.toCompanion(false), before: entry, at: DateTime(2026, 12, 21, 12));
      expect((await db.expensesFrom('')).single.day, '2026-12-21');
      expect((await log()).single.day, '2026-12-21');
    });

    test('Ausgabe in „Geld“ gelöscht: der Eintrag bleibt, Ändern legt keine neue an', () async {
      await tank(fill());
      final entry = (await log()).single;
      await db.deleteExpense(entry.spendId!);
      await tank(fill(cents: 7000), before: entry);
      expect((await log()).single.cents, 7000);
      expect(await db.expensesFrom(''), isEmpty);
      expect(await left(), 523);
    });

    test('Betrag erst später ergänzt: dann kommt auch die Ausgabe', () async {
      await tank(fill(cents: null, km: 41000));
      expect(await db.expensesFrom(''), isEmpty);
      final undo = await tank(fill(km: 41000), before: (await log()).single);
      expect(await left(), 461);
      await undo();
      expect((await log()).single.cents, null);
      expect(await left(), 523);
    });

    test('ein falscher Kilometerstand geht weg, die Füllung bleibt', () async {
      await tank(fill(km: 424000, ml: 34680), at: DateTime(2026, 11, 28, 12));
      final wrong = (await log()).single;
      final undo = await tank(fill(km: 43000), wrongKm: {wrong.id});
      final [_, was] = await log();
      expect((was.km, was.ml, was.cents), (null, 34680, 6239));
      await undo();
      expect((await log()).single.km, 424000);
    });
  });

  group('Dieselbe Zahlung', () {
    test('der Bon war zuerst da: verknüpfen, nichts doppelt, der Bon bleibt beim Löschen', () async {
      final receipt = await bon('2026-12-21', 6239, min: 600);
      expect(await left(), 461);
      final same = await db.sameInMoney(6239, '2026-12-22');
      expect((same?.spend, same?.day, same?.cents), (receipt, '2026-12-21', 6239));
      final undo = await tank(fill(), same: same);
      expect(await left(), 461);
      expect(await db.sameInMoney(6239, '2026-12-22'), isNull, reason: 'gehört schon zu einem Eintrag');
      await db.deleteCarEntry((await log()).single);
      expect(await left(), 461);
      await undo();
      expect(await left(), 461);
      expect((await db.liveReceipts(from: '2026-12-01')).single.id, receipt);
    });

    test('Bon mit Kaffee zuerst: auch die Benzinzeile trifft, „Übrig“ bleibt auf den Cent', () async {
      final receipt = await bon('2026-12-22', 6489, min: 500, lines: [6239, 250]);
      expect(await exact(), 45872);
      final same = await db.sameInMoney(6239, '2026-12-22');
      expect((same?.spend, same?.cents, same?.what), (receipt, 6489, 'Tankstelle'));
      final undo = await tank(fill(), same: same);
      expect(await exact(), 45872);
      expect((await log()).single.cents, 6239);
      await undo();
      expect(await exact(), 45872);
    });

    test('Tanken und Waschen auf einem Bon: jede Zeile nur einmal, die Summe dann gar nicht mehr', () async {
      final receipt = await bon('2026-12-22', 9239, min: 500, lines: [6239, 1500, 1500]);
      const wash = CarLogCompanion(kind: Value(CarEntry.wash), cents: Value(1500));
      await tank(fill(), same: await db.sameInMoney(6239, '2026-12-22'));
      expect(await db.sameInMoney(6239, '2026-12-22'), isNull);
      expect(await db.sameInMoney(9239, '2026-12-22'), isNull);
      for (var i = 0; i < 2; i++) {
        final same = await db.sameInMoney(1500, '2026-12-22');
        expect(same?.spend, receipt, reason: 'Wäsche $i');
        await tank(wash, same: same);
      }
      expect(await db.sameInMoney(1500, '2026-12-22'), isNull);
      expect(await exact(), 43122);
      final gone = await db.deleteCarEntry((await log()).firstWhere((l) => l.kind == CarEntry.wash));
      expect(await exact(), 43122);
      expect((await db.sameInMoney(1500, '2026-12-22'))?.spend, receipt);
      await gone();
      expect(await db.sameInMoney(1500, '2026-12-22'), isNull);
    });

    test('die ganze Summe beim Auto: danach ist auch keine Zeile mehr frei', () async {
      await bon('2026-12-22', 6489, min: 500, lines: [6239, 250]);
      await tank(fill(cents: 6489), same: await db.sameInMoney(6489, '2026-12-22'));
      expect(await db.sameInMoney(250, '2026-12-22'), isNull);
      expect(await exact(), 45872);
    });

    test('unbeantwortet sind es zwei Zahlungen', () async {
      await bon('2026-12-21', 6239, min: 600);
      await tank(fill());
      expect(await left(), 398);
    });

    test('der Bon kommt danach und ersetzt die Ausgabe, Rückgängig stellt beides her', () async {
      await tank(fill());
      final own = (await log()).single.spendId!;
      final receipt = await bon('2026-12-22', 6239);
      final there = await db.paidThere(6239, '2026-12-22');
      expect((there?.spend.id, there?.car), (own, true));
      expect(await left(), 398);
      final undo = await db.replaceSpend(own, receipt);
      expect(await left(), 461);
      expect((await log()).single.spendId, receipt);
      expect(await db.expensesFrom(''), isEmpty);
      await undo();
      expect((await log()).single.spendId, own);
      expect((await db.expensesFrom('')).single.id, own);
      expect(await left(), 398);
    });

    for (final booked in [true, false]) {
      test('nach einem neuen Stand, ${booked ? 'schon' : 'noch nicht'} gebucht', () async {
        await tank(fill(), at: DateTime(2026, 12, 21, 18));
        final own = (await log()).single.spendId!;
        await db.addBalance(
          DateTime(2026, 12, 22, 9),
          40000,
          openSpends: [if (!booked) own],
          doneSpends: [if (booked) own],
        );
        final whole = booked ? 400 : 337;
        expect(await left(), whole);
        final before = (await db.lastBalance())!.openDues;
        // ohne Uhrzeit läge er nach dem Stand
        final receipt = await bon('2026-12-22', 6239);
        final undo = await db.replaceSpend(own, receipt);
        expect(await left(), whole);
        expect(jsonDecode((await db.lastBalance())!.openDues), [
          {'spend': receipt, if (booked) 'done': true},
        ]);
        await undo();
        expect(jsonDecode((await db.lastBalance())!.openDues), jsonDecode(before));
        await db.deleteReceipt(receipt);
        expect(await left(), whole);
      });
    }

    test('ein fester Posten: keine zweite Zahlung', () async {
      await db.saveMoneyItem(
        const MoneyItemsCompanion(
          title: Value('Kfz-Steuer'),
          flow: Value(MoneyFlow.cost),
          cents: Value(14800),
          everyMonths: Value(12),
          anchorDay: Value('2026-12-21'),
        ),
      );
      final before = await left();
      final same = await db.sameInMoney(14800, '2026-12-22');
      expect((same?.spend, same?.what), (null, 'Kfz-Steuer'));
      await tank(fill(cents: 14800), same: same);
      expect(await db.expensesFrom(''), isEmpty);
      expect(await left(), before);
    });

    for (final linked in [true, false]) {
      test(
        'ein fester Posten, ${linked ? 'mit dem Auto verknüpft: „Im Monat“ zählt ihn einmal' : 'nicht beim Auto: der Eintrag zählt'}',
        () async {
          final id = await db.saveMoneyItem(
            MoneyItemsCompanion(
              title: const Value('Kfz-Steuer'),
              flow: const Value(MoneyFlow.cost),
              cents: const Value(14800),
              everyMonths: const Value(12),
              anchorDay: const Value('2026-12-21'),
              carId: Value(linked ? (await db.carNow()).id : null),
            ),
          );
          const tax = CarLogCompanion(kind: Value(CarEntry.other), cents: Value(14800));
          await tank(tax, same: await db.sameInMoney(14800, '2026-12-22'));
          final month = (await db.carPage(now)).month!;
          expect(
            [for (final p in month.parts) (p.kind, p.cents)],
            [(linked ? CarCostKind.fixed : CarCostKind.job, 1233)],
          );
          expect(await db.expensesFrom(''), isEmpty);
          await tank(tax.copyWith(cents: const Value(15000)), before: (await log()).single);
          expect(await db.expensesFrom(''), isEmpty);
          await db.deleteMoneyItem(id);
          expect((await db.carPage(now)).month!.total, 1250);
        },
      );
    }

    Future<void> wish(String spend, int cents) => db
        .into(db.saveGoals)
        .insert(
          SaveGoalsCompanion.insert(
            id: 'wunsch',
            title: 'Kopfhörer',
            cents: cents,
            priceDay: '2026-12-01',
            position: 0,
            spendId: Value(spend),
            updatedAt: now,
          ),
        );

    test('Bon über Auto und Wunsch: beide zeigen danach auf ihn, Rückgängig trennt sie wieder', () async {
      final spend = await db.addExpense(now, 15000, what: 'Kopfhörer');
      await wish(spend, 15000);
      await tank(fill());
      final own = (await log()).single.spendId!;
      final before = await exact();
      final there = await db.paidOnReceipt(21489, [
        for (final cents in [250, 6239, 15000, 6239]) (paid: cents, full: cents),
      ], '2026-12-22');
      expect([for (final p in there) (p.spend.id, p.car)], [(own, true), (spend, false)]);
      expect(
        thereText(there, '2026-12-22'),
        'Beim Auto stehen schon 62,39\u00a0€ vom 22.\u00a0Dezember, bei deinen Wünschen 150,00\u00a0€ vom 22.\u00a0Dezember. '
        'Ist das zusammen dieselbe Zahlung?',
      );
      final receipt = await bon('2026-12-22', 21489, min: 500, lines: [250, 6239, 15000]);
      final undo = await db.replaceSpends({own, spend}, receipt);
      expect(await exact(), 52361 - 21489);
      expect((await db.select(db.saveGoals).getSingle()).spendId, receipt);
      expect((await log()).single.spendId, receipt);
      expect(await db.sameInMoney(15000, '2026-12-22'), isNull);
      await undo();
      await db.deleteReceipt(receipt);
      expect((await db.select(db.saveGoals).getSingle()).spendId, spend);
      expect((await log()).single.spendId, own);
      expect(await exact(), before);
    });

    test('Tanken, dann der Bon, dann noch Waschen: am Ende zählt nur der Bon', () async {
      await tank(fill());
      final own = (await log()).single.spendId!;
      final receipt = await bon('2026-12-22', 7739, min: 500, lines: [6239, 1500]);
      await db.replaceSpend(own, receipt);
      final same = await db.sameInMoney(1500, '2026-12-22');
      expect(same?.spend, receipt);
      final undo = await tank(
        const CarLogCompanion(kind: Value(CarEntry.wash), cents: Value(1500)),
        same: same,
      );
      expect(await exact(), 52361 - 7739);
      await undo();
      expect(await exact(), 52361 - 7739);
    });

    test('auch ein Wunsch behält seine Zahlung', () async {
      final spend = await db.addExpense(now, 15000, what: 'Kopfhörer');
      await wish(spend, 15000);
      expect(await db.sameInMoney(15000, '2026-12-22'), isNull);
      expect((await db.paidThere(15000, '2026-12-22'))?.car, false);
      final receipt = await bon('2026-12-22', 15000, min: 700);
      await db.replaceSpend(spend, receipt);
      expect((await db.select(db.saveGoals).getSingle()).spendId, receipt);
    });

    test('„Geld“ aus: gefragt wird trotzdem, nach dem Einschalten stimmt „Übrig“', () async {
      await db.savePrefs(const SettingsCompanion(moneyOn: Value(false)));
      await tank(fill());
      final own = (await log()).single.spendId!;
      expect((await db.paidThere(6239, '2026-12-22'))?.spend.id, own);
      final receipt = await bon('2026-12-22', 6239, min: 600);
      await db.replaceSpend(own, receipt);
      await tank(fill(cents: 5000));
      await bon('2026-12-21', 1500, min: 600);
      final same = await db.sameInMoney(1500, '2026-12-22');
      expect(same, isNotNull);
      await tank(
        const CarLogCompanion(kind: Value(CarEntry.wash), cents: Value(1500)),
        same: same,
      );
      await db.savePrefs(const SettingsCompanion(moneyOn: Value(true)));
      expect(await exact(), 52361 - 6239 - 5000 - 1500);
    });
  });

  group('Rückgängig', () {
    test('holt nur zurück, was diese Änderung geändert hat', () async {
      await db.changeCar(const CarsCompanion(title: Value('Polo')));
      final rename = await db.changeCar(const CarsCompanion(title: Value('Golf')));
      await db.changeCar(const CarsCompanion(fuel: Value(CarFuel.diesel), inspection: Value('2027-03')));
      await rename();
      final car = await db.carNow();
      expect((car.title, car.fuel, car.inspection), ('Polo', CarFuel.diesel, '2027-03'));
    });

    test('ein geänderter Betrag geht zurück, die Kilometer von danach bleiben', () async {
      await tank(fill(ml: 34680));
      final undo = await tank(const CarLogCompanion(cents: Value(5000)), before: (await log()).single);
      await tank(
        const CarLogCompanion(cents: Value(5000), km: Value(42400)),
        before: (await log()).single,
      );
      await undo();
      final entry = (await log()).single;
      expect((entry.cents, entry.km, entry.ml), (6239, 42400, 34680));
      expect(await exact(), 46122);
    });
  });

  group('Seite', () {
    test('Beispiel: 6,9 im Schnitt, 6,7 zuletzt, etwa 185 € im Monat', () async {
      for (final (day, km, ml, full, gap, cents) in [
        (DateTime(2026, 10, 3, 12), 41000, 40000, true, false, 7196),
        (DateTime(2026, 10, 20, 12), 41350, 15000, false, false, 2699),
        (DateTime(2026, 11, 8, 12), 41700, 34000, true, false, 6117),
        (DateTime(2026, 11, 28, 12), 42400, 38000, true, true, 6836),
        (DateTime(2026, 12, 19, 12), 43000, 40200, true, false, 6608),
      ]) {
        await tank(
          fill(cents: cents, km: km, ml: ml, full: full, gap: gap),
          at: day,
        );
      }
      expect(await left(), 523, reason: 'alles vor dem Stand');
      for (final (kind, day, cents) in [
        (CarEntry.repair, DateTime(2026, 9, 10, 12), 24000),
        (CarEntry.inspection, DateTime(2026, 6, 2, 12), 15000),
        (CarEntry.tires, DateTime(2025, 10, 20, 12), 40000),
      ]) {
        await db.putCarEntry(
          CarLogCompanion(kind: Value(kind), cents: Value(cents)),
          at: day,
          spendName: 'Werkstatt',
        );
      }
      final car = (await db.carNow()).id;
      for (final (title, cents, anchor) in [
        ('Autoversicherung', 62000, '2026-01-01'),
        ('Kfz-Steuer', 14800, '2026-03-15'),
      ]) {
        final id = await db.saveMoneyItem(
          MoneyItemsCompanion(
            title: Value(title),
            flow: const Value(MoneyFlow.cost),
            cents: Value(cents),
            everyMonths: const Value(12),
            anchorDay: Value(anchor),
          ),
        );
        final before = await left();
        final undo = await db.linkItem(await db.moneyItem(id), car);
        expect(await left(), before);
        expect((await db.moneyItem(id)).carId, car);
        await undo();
        expect((await db.moneyItem(id)).carId, isNull);
        await db.linkItem(await db.moneyItem(id), car);
      }
      final page = await db.carPage(now);
      expect((page.usage?.averageDl, page.usage?.lastDl), (69, 67));
      expect((page.month?.about, page.month?.centsPerKm, page.month?.fixed), (18500, 24, 6400));
      expect(page.items.map((m) => m.title), ['Autoversicherung', 'Kfz-Steuer']);
      expect(page.log, hasLength(8));
    });

    test('ohne Einträge ist sie leer und legt nichts an', () async {
      final page = await db.carPage(now);
      expect((page.car, page.log.length, page.items.length), (null, 0, 0));
      expect(await db.select(db.cars).get(), isEmpty);
    });

    test('ein Eintrag mit kaputtem Tag fällt weg, die Rechnung bleibt', () async {
      await tank(fill());
      await db.customStatement("UPDATE car_log SET day = 'bald'");
      await tank(fill(cents: 5000));
      final page = await db.carPage(now);
      expect(page.usage, isNotNull);
      expect(page.month, isNotNull);
      expect(page.log.single.cents, 5000);
    });
  });

  group('TÜV', () {
    Future<void> plaque(String month) => db.changeCar(CarsCompanion(inspection: Value(month)));

    test('ab dem Ersten des Vormonats fragt „Heute“, „Später“ gibt sieben Tage Ruhe', () async {
      await plaque('2027-03');
      expect(await db.nextCarAsk(DateTime(2027, 1, 31, 10)), isNull);
      final day = DateTime(2027, 2, 1, 10);
      final ask = (await db.nextCarAsk(day))!;
      expect((ask.day, ask.over), ('2027-03-31', false));
      final undo = await db.quietCar(ask, day);
      expect(await db.nextCarAsk(DateTime(2027, 2, 7, 10)), isNull);
      expect(await db.nextCarAsk(DateTime(2027, 2, 8, 10)), isNotNull);
      await undo();
      expect(await db.nextCarAsk(day), isNotNull);
    });

    test('die Aufgabe hat drei Schritte, danach ist Ruhe bis zum Ablauf', () async {
      await plaque('2027-03');
      final undo = await db.planInspection((await db.nextCarAsk(DateTime(2027, 2, 1, 10)))!);
      final task = (await db.select(db.tasks).get()).single;
      expect(task.title, inspectionTask);
      expect(await db.steps(taskId: task.id), hasLength(3));
      expect(await db.nextCarAsk(DateTime(2027, 3, 20, 10)), isNull);
      expect(await db.plaqueToPing(DateTime(2027, 2, 1, 10)), isNull);
      await db.deleteTask(task.id);
      expect((await db.nextCarAsk(DateTime(2027, 4, 2, 10)))?.over, true);
      await undo();
      expect(await db.nextCarAsk(DateTime(2027, 2, 1, 10)), isNotNull);
    });

    test('Bereich aus: keine Frage', () async {
      await plaque('2027-03');
      await db.savePrefs(const SettingsCompanion(carOn: Value(false)));
      expect(await db.nextCarAsk(DateTime(2027, 2, 1, 10)), isNull);
    });
  });
}
