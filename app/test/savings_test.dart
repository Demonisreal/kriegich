import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/gifts.dart';
import 'package:schritt/data/money.dart';
import 'package:schritt/data/receipts.dart';
import 'package:schritt/data/same_payment.dart';
import 'package:schritt/data/savings.dart';
import 'package:schritt/data/savings_tables.dart';
import 'package:schritt/features/gifts/gifts.dart' show wishText;
import 'package:schritt/features/savings/savings.dart';
import 'package:schritt/src/rust/api/money.dart';
import 'package:schritt/src/rust/api/savings.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';

const SameSpend _bon = (spend: 'bon', item: null, day: '2026-12-22', cents: 0, what: '');

void main() {
  late AppDb db;
  final now = DateTime(2026, 12, 22, 10);

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });

  late String stand;
  late String phones;

  Future<String> item(String title, int cents, String anchor, {MoneyFlow flow = MoneyFlow.cost, int every = 1}) =>
      db.saveMoneyItem(
        MoneyItemsCompanion(
          title: Value(title),
          flow: Value(flow),
          cents: Value(cents),
          everyMonths: Value(every),
          anchorDay: Value(anchor),
        ),
      );

  Future<String> goal(String title, int cents) async {
    final (:id, undo: _) = await db.addGoal(
      SaveGoalsCompanion(title: Value(title), cents: Value(cents), priceDay: const Value('2026-12-22')),
    );
    return id;
  }

  setUp(() async {
    db = await bareDb();
    await db.savePrefs(
      const SettingsCompanion(
        moneyOn: Value(true),
        savingsOn: Value(true),
        moneyStartDay: Value(31),
        savingsMonthCents: Value(76094),
      ),
    );
    await item('Handy', 1499, '2026-10-23');
    await item('Strom', 7800, '2026-10-28');
    await item('Miete', 52000, '2026-10-01');
    await item('Gehalt', 180000, '2026-10-31', flow: MoneyFlow.income);
    stand = await db.addBalance(DateTime(2026, 12, 20, 12), 64000);
    await db.addExpense(DateTime(2026, 12, 21, 12), 2340);
    phones = await goal('Kopfhörer', 15000);
  });
  tearDown(() => db.close());

  Future<int?> left() async => (await db.moneyPage(now)).outlook?.euros;
  Future<int> pot([String? id]) async => savePot(steps: (await db.jars()).steps, wish: id ?? phones);
  Future<SaveGoalRow> row([String? id]) async =>
      (await db.select(db.saveGoals).get()).firstWhere((g) => g.id == (id ?? phones));

  group('Topf und Kontostand', () {
    // vier Wochen vorher bar in den Topf gelegt
    Future<void> filled(int cents) => db.addStep(phones, DateTime(2026, 11, 24, 12), cents, PotWay.other);

    test('nichts zurückgelegt', () async => expect(await left(), 523));

    for (final (name, at, cents, way, booked, euros) in [
      ('20 € zurückgelegt, steckt im Stand', DateTime(2026, 12, 20, 10), 2000, PotWay.account, null, 523),
      ('dasselbe, beim Stand noch offen', DateTime(2026, 12, 20, 10), 2000, PotWay.account, false, 503),
      ('20 € nach dem Stand zurückgelegt', DateTime(2026, 12, 20, 14), 2000, PotWay.account, null, 503),
      ('dasselbe, beim Stand schon abgebucht', DateTime(2026, 12, 20, 14), 2000, PotWay.account, true, 523),
      ('20 € zurück aufs Konto', DateTime(2026, 12, 22, 9), -2000, PotWay.account, null, 543),
      ('dasselbe, steckt schon im Stand', DateTime(2026, 12, 20, 15), -2000, PotWay.account, true, 523),
      ('20 € bar ausgegeben', DateTime(2026, 12, 22, 9), -2000, PotWay.other, null, 523),
      ('20 € bar dazugelegt', DateTime(2026, 12, 22, 9), 2000, PotWay.other, null, 523),
    ]) {
      test(name, () async {
        await filled(4000);
        final undo = await db.addStep(
          phones,
          at,
          cents,
          way,
          answer: booked == null ? null : (stand: stand, done: booked),
        );
        expect(await left(), euros);
        expect(await pot(), 4000 + cents);
        await undo();
        expect((await left(), await pot()), (523, 4000));
      });
    }

    test('gekauft, 40 € davon aus dem Topf', () async {
      await filled(4000);
      final undo = await db.buyGoal(await row(), now, 15000, fromPot: 4000);
      expect((await left(), await pot()), (413, 0));
      final bought = await row();
      expect((bought.state, bought.doneDay, bought.paidCents), (GoalState.bought, '2026-12-22', 15000));
      await undo();
      expect((await left(), await pot(), (await row()).state), (523, 4000, GoalState.open));
      expect((await row()).spendId, isNull);
    });

    test('für 40 € gekauft, ganz aus dem Topf', () async {
      await filled(4000);
      await db.buyGoal(await row(), now, 4000, fromPot: 4000);
      expect(await left(), 523);
    });

    test('der nächste Stand zieht Zurückgelegtes nicht noch einmal ab', () async {
      await db.addStep(phones, DateTime(2026, 12, 20, 14), 2000, PotWay.account);
      expect(await left(), 503);
      await db.addBalance(DateTime(2026, 12, 22, 9), 59660);
      final page = await db.moneyPage(now);
      expect(page.saved, isEmpty);
      expect(page.outlook?.euros, 503);
    });

    test('zählt auch bei ausgeschaltetem Bereich und für gelöschte Wünsche', () async {
      await db.addStep(phones, DateTime(2026, 12, 21, 14), 2000, PotWay.account);
      await db.savePrefs(const SettingsCompanion(savingsOn: Value(false)));
      await db.deleteGoal(phones);
      expect(await left(), 503);
      final page = await db.savingsPage(now);
      expect(page.open, isEmpty);
      expect(page.left, [(goalId: phones, title: 'Kopfhörer', cents: 2000)]);
    });

    test('umgelegt ist ein Schritt, beide Töpfe stimmen', () async {
      final bike = await goal('Fahrrad', 60000);
      await filled(4000);
      final undo = await db.addStep(phones, now, -4000, PotWay.transfer, to: bike);
      expect((await pot(), await pot(bike), await left()), (0, 4000, 523));
      expect((await db.goalSteps(bike)).single.other, 'Kopfhörer');
      await undo();
      expect((await pot(), await pot(bike)), (4000, 0));
    });
  });

  group('Dieselbe Zahlung', () {
    Future<String> receipt(int cents, {String day = '2026-12-22', int minute = 540}) async {
      final id = newId();
      await db
          .into(db.receipts)
          .insert(
            ReceiptsCompanion.insert(
              id: id,
              shop: 'Elektromarkt',
              shopKey: 'elektromarkt',
              day: day,
              timeMin: Value(minute),
              totalCents: cents,
              updatedAt: now,
            ),
          );
      return id;
    }

    for (final pot in [0, 4000]) {
      test('der Bon steht schon da, Topf $pot', () async {
        if (pot > 0) await db.addStep(phones, DateTime(2026, 11, 24, 12), pot, PotWay.other);
        final paid = await receipt(15000);
        expect(await left(), 373);
        final same = await db.sameInMoney(15000, '2026-12-22');
        expect(same?.spend, paid);
        final undo = await db.buyGoal(await row(), now, 15000, fromPot: pot, same: same);
        expect(await left(), 373 + pot ~/ 100);
        expect((await db.expensesFrom('2026-12-22')), isEmpty);
        // vergeben, ein zweiter Wunsch bekommt ihn nicht
        expect(await db.sameInMoney(15000, '2026-12-22'), isNull);
        await undo();
        expect(await left(), 373);
      });
    }

    test('was im Tankbuch steht, ist vergeben', () async {
      final paid = await receipt(15000);
      await db.customStatement("INSERT INTO cars (id, updated_at) VALUES ('kombi', '2026-12-22T08:00:00.000Z')");
      await db.customStatement(
        'INSERT INTO car_log (id, car_id, kind, day, spend_id, updated_at) '
        "VALUES ('voll', 'kombi', 'repair', '2026-12-22', '$paid', '2026-12-22T08:00:00.000Z')",
      );
      expect(await db.sameInMoney(15000, '2026-12-22'), isNull);
    });

    test('ein fester Posten: keine Ausgabe und kein Griff in den Topf', () async {
      await db.addStep(phones, DateTime(2026, 11, 24, 12), 4000, PotWay.other);
      await item('Rate', 15000, '2026-12-23');
      final before = await left();
      final same = await db.sameInMoney(15000, '2026-12-22');
      expect((same?.spend, same?.day), (null, '2026-12-23'));
      await db.buyGoal(await row(), now, 15000, same: same);
      expect((await left(), await pot()), (before, 4000));
      expect((await db.savingsPage(now)).left.single.cents, 4000);
    });
  });

  group('Zahlung gelöscht', () {
    Future<String> bought() async {
      await db.addStep(phones, DateTime(2026, 11, 24, 12), 4000, PotWay.other);
      await db.buyGoal(await row(), now, 15000, fromPot: 4000);
      return (await row()).spendId!;
    }

    Future<Future<void> Function()> drop(String id) async {
      final back = await db.letPaymentGo(id);
      await db.deleteExpense(id);
      return () async {
        await db.deleteExpense(id, deleted: false);
        await back();
      };
    }

    test('noch nicht gebucht: das Geld ist wieder im Topf', () async {
      final undo = await drop(await bought());
      expect((await pot(), await left()), (4000, 523));
      await undo();
      expect((await pot(), await left()), (0, 413));
    });

    test('schon im Stand: der Topf bleibt leer', () async {
      final paid = await bought();
      await db.addBalance(DateTime(2026, 12, 22, 12), 50000);
      final later = DateTime(2026, 12, 22, 13);
      final before = (await db.moneyPage(later)).outlook?.euros;
      final undo = await drop(paid);
      expect(await pot(), 0);
      expect((await db.moneyPage(later)).outlook?.euros, before);
      await undo();
      expect((await db.goalSteps(phones)).first.step.way, PotWay.purchase);
    });

    test('zwei Wünsche auf einem Bon: gebucht bleiben beide Töpfe leer', () async {
      final bike = await goal('Fahrrad', 60000);
      await db.addStep(phones, DateTime(2026, 11, 24, 12), 4000, PotWay.other);
      await db.addStep(bike, DateTime(2026, 11, 24, 12), 3000, PotWay.other);
      await db
          .into(db.receipts)
          .insert(
            ReceiptsCompanion.insert(
              id: 'bon',
              shop: 'Elektromarkt',
              shopKey: 'elektromarkt',
              day: '2026-12-22',
              timeMin: const Value(480),
              totalCents: 21000,
              updatedAt: now,
            ),
          );
      await db.buyGoal(await row(), now, 15000, fromPot: 4000, same: _bon);
      await db.buyGoal(await row(bike), now, 6000, fromPot: 3000, same: _bon);
      expect(await left(), 523 - 210 + 70);
      await db.addBalance(DateTime(2026, 12, 22, 12), 50000);
      final undo = await db.deleteReceipt('bon');
      expect((await pot(), await pot(bike)), (0, 0));
      await undo();
      final ways = [
        for (final s in (await db.jars()).steps)
          if (s.payment != null) s.wish,
      ];
      expect(ways, unorderedEquals([phones, bike]));
    });

    test('ein Bon gibt den Anteil ebenso frei', () async {
      await db.addStep(phones, DateTime(2026, 11, 24, 12), 4000, PotWay.other);
      await db
          .into(db.receipts)
          .insert(
            ReceiptsCompanion.insert(
              id: 'bon',
              shop: 'Elektromarkt',
              shopKey: 'elektromarkt',
              day: '2026-12-22',
              timeMin: const Value(480),
              totalCents: 3500,
              updatedAt: now,
            ),
          );
      await db.buyGoal(await row(), now, 3500, fromPot: 4000, same: _bon);
      // nie mehr als die Zahlung
      expect(await pot(), 500);
      final undo = await db.deleteReceipt('bon');
      expect(await pot(), 4000);
      await undo();
      expect(await pot(), 500);
    });
  });

  group('Wann bezahlbar', () {
    Future<String?> says([int at = 0]) async {
      final page = await db.savingsPage(now);
      return timeText(page, page.open[at]);
    }

    test('ohne und mit Versicherung', () async {
      expect(await says(), 'Das ist jetzt drin.');
      await item('Autoversicherung', 62000, '2026-01-01', every: 12);
      expect(await says(), 'Bezahlbar etwa Ende\u00a0Januar. Vorher geht noch ab: Autoversicherung, 620\u00a0€.');
    });

    test('heute gekauft: dieselbe Zahl wie in „Geld“', () async {
      await item('Autoversicherung', 62000, '2026-01-01', every: 12);
      final page = await db.savingsPage(now);
      expect(page.money.outlook?.euros, 523);
      expect(buyTexts(buyToday(page, phones)!, page), [
        'Bis 30.\u00a0Dezember bleiben ungefähr 373\u00a0€ statt 523\u00a0€.',
        'Bis Ende\u00a0Januar fehlen dann etwa 61\u00a0€. Vorher geht noch ab: Autoversicherung, 620\u00a0€.',
      ]);
    });

    test('zwei Wünsche der Reihe nach, der Kauf verschiebt den anderen nur im Text', () async {
      await item('Autoversicherung', 62000, '2026-01-01', every: 12);
      final bike = await goal('Fahrrad', 60000);
      await db.addStep(phones, DateTime(2026, 11, 24, 12), 4000, PotWay.other);
      await db.addStep(bike, DateTime(2026, 11, 24, 12), 10000, PotWay.other);
      expect(await says(0), startsWith('Bezahlbar etwa Ende\u00a0Januar.'));
      expect(await says(1), startsWith('Bezahlbar etwa Ende\u00a0Februar.'));
      final page = await db.savingsPage(now);
      expect(
        buyTexts(buyToday(page, bike)!, page),
        contains('Kopfhörer: dann etwa Ende\u00a0Februar statt Ende\u00a0Januar.'),
      );
    });

    test('was fehlt, gilt für alle und steht einmal da', () async {
      Future<Lack?> lack() async => lackOf(await db.savingsPage(now));
      expect(await lack(), isNull);
      await db.savePrefs(const SettingsCompanion(moneyOn: Value(false)));
      expect(await lack(), Lack.money);
      await db.savePrefs(const SettingsCompanion(moneyOn: Value(true)));
      await db.deleteBalance(stand);
      expect(await lack(), Lack.balance);
      await db.addBalance(DateTime(2026, 11, 21, 12), 64000);
      expect(lackOf(await db.savingsPage(DateTime(2026, 12, 22, 10))), isNull);
      expect(lackOf(await db.savingsPage(DateTime(2026, 12, 23, 10))), Lack.oldBalance);
      // der Topf reicht, dafür braucht es keinen Kontostand
      await db.addStep(phones, DateTime(2026, 11, 24, 12), 15000, PotWay.other);
      final full = await db.savingsPage(DateTime(2026, 12, 23, 10));
      expect((lackOf(full), timeText(full, full.open.single)), (null, 'Das ist jetzt drin.'));
    });

    test('kein Eingang, dann ein kaputter Tag', () async {
      for (final m in await db.liveMoneyItems()) {
        if (m.flow == MoneyFlow.income) await db.deleteMoneyItem(m.id);
      }
      expect(lackOf(await db.savingsPage(now)), Lack.income);
      await item('Kaputt', 100, '2026-02-31');
      expect(lackOf(await db.savingsPage(now)), Lack.rule);
    });

    test('ohne eigene Zahl und mit zu wenigen Ständen fragt die Seite', () async {
      await db.savePrefs(const SettingsCompanion(savingsMonthCents: Value(null)));
      final page = await db.savingsPage(now);
      expect((page.daily, asksMonth(page), timeText(page, page.open.single)), (null, true, null));
      expect(buyTexts(buyToday(page, phones)!, page), hasLength(1));
    });

    test('mit vier Ständen gilt der Tageswert daraus, die eigene Zahl geht vor', () async {
      await db.savePrefs(const SettingsCompanion(savingsMonthCents: Value(null)));
      for (final m in await db.liveMoneyItems()) {
        if (m.flow == MoneyFlow.cost) await db.deleteMoneyItem(m.id);
      }
      // nur Eingänge: zwischen den Ständen gehen 19, 25 und 29 € am Tag weg
      await db.deleteBalance(stand);
      for (final (at, cents) in [
        (DateTime(2026, 10, 2, 12), 500000),
        (DateTime(2026, 10, 26, 12), 454400),
        (DateTime(2026, 11, 27, 12), 554400),
        (DateTime(2026, 12, 20, 12), 667700),
      ]) {
        await db.addBalance(at, cents);
      }
      expect((await db.savingsPage(now)).daily, 2500);
      await db.savePrefs(const SettingsCompanion(savingsMonthCents: Value(90000)));
      final own = await db.savingsPage(now);
      expect((own.measured, own.daily), (2500, 2957));
    });

    test('steht ein Wunsch mit anderem auf einem Bon, zählt nur er nicht als Alltag', () async {
      await db.savePrefs(const SettingsCompanion(savingsMonthCents: Value(null)));
      await db.deleteBalance(stand);
      for (final (at, cents) in [
        (DateTime(2026, 9, 1, 12), 900000),
        (DateTime(2026, 9, 29, 12), 800000),
        (DateTime(2026, 10, 27, 12), 600000),
      ]) {
        await db.addBalance(at, cents);
      }
      final plain = (await db.savingsPage(now)).measured!;
      await db
          .into(db.receipts)
          .insert(
            ReceiptsCompanion.insert(
              id: 'bon',
              shop: 'Elektromarkt',
              shopKey: 'elektromarkt',
              day: '2026-10-10',
              timeMin: const Value(480),
              totalCents: 28000,
              updatedAt: now,
            ),
          );
      await db.changeGoal(
        phones,
        const SaveGoalsCompanion(state: Value(GoalState.bought), paidCents: Value(14000), spendId: Value('bon')),
      );
      final split = (await db.savingsPage(now)).measured!;
      await db.changeGoal(phones, const SaveGoalsCompanion(paidCents: Value(28000)));
      final whole = (await db.savingsPage(now)).measured!;
      expect(plain - split, closeTo((plain - whole) / 2, 1));
      expect(split, greaterThan(whole));
    });

    test('derselbe Monat im nächsten Jahr trägt das Jahr', () {
      expect(aboutText(const AboutDay(day: '2027-12-05', part_: MonthPart.start), '2026-12-22'), contains('2027'));
      expect(aboutText(const AboutDay(day: '2027-01-15', part_: MonthPart.middle), '2026-12-22'), 'Mitte\u00a0Januar');
    });
  });

  group('Beim Eintragen', () {
    test('nach dem Stand gefragt wird bis 3 Tage davor und am Tag selbst', () async {
      final page = await db.savingsPage(now);
      expect(
        [
          for (final day in ['2026-12-16', '2026-12-17', '2026-12-20', '2026-12-21']) standToAsk(page.stands, day)?.id,
        ],
        [null, stand, stand, null],
      );
    });

    test('wer gestern gekauft und heute erst umgelegt hat, zahlt vom Konto', () async {
      await db.addStep(phones, DateTime(2026, 12, 20, 12), 1000, PotWay.other);
      await db.addStep(phones, now, 3000, PotWay.other);
      final page = await db.savingsPage(now);
      expect((potOn(page, phones, '2026-12-21'), potOn(page, phones, '2026-12-22')), (1000, 4000));
    });

    test('ändert sich nichts, bleibt updated_at stehen', () async {
      final before = await row();
      await db.changeGoal(phones, SaveGoalsCompanion(title: Value(before.title), note: Value(before.note)));
      expect(await row(), before);
      final bike = await goal('Fahrrad', 60000);
      await goal('Sofa', 90000);
      final third = (await db.liveGoals()).last;
      await db.shiftGoal(bike, -1);
      expect([for (final g in await db.liveGoals()) g.title], ['Fahrrad', 'Kopfhörer', 'Sofa']);
      expect((await db.liveGoals()).last, third);
      await db.shiftGoal(bike, -1);
      expect([for (final g in await db.liveGoals()) g.title], ['Fahrrad', 'Kopfhörer', 'Sofa']);
    });

    test('Kachel nennt nur die Zahl', () async {
      expect(await savingsStatus(db), '1 Wunsch');
      await goal('Fahrrad', 60000);
      expect(await savingsStatus(db), '2 Wünsche');
      await db.savePrefs(const SettingsCompanion(savingsOn: Value(false)));
      expect(await savingsStatus(db), 'Aus');
    });

    test('Geschenke teilen weder Preis noch Zurückgelegtes', () async {
      final id = await db.saveGift(const GiftsCompanion(what: Value('Kopfhörer'), note: Value('schwarz')));
      expect((await db.giftWishes()).single.id, id);
      await db.changeGoal(phones, SaveGoalsCompanion(giftId: Value(id)));
      await db.addStep(phones, now, 4000, PotWay.other);
      expect(await db.giftWishes(), isEmpty);
      expect(wishText(await db.liveGifts()), 'Meine Wünsche:\nKopfhörer, schwarz');
    });
  });

  test('Link nur mit https', () {
    expect(linkOf('example.org/rad'), 'https://example.org/rad');
    expect(linkOf(' https://example.org '), 'https://example.org');
    for (final bad in ['http://example.org', 'intent://x.y', 'kein Link', '']) {
      expect(linkOf(bad), isNull, reason: bad);
    }
  });
}
