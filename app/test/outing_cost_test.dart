import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/car.dart';
import 'package:schritt/data/car_tables.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/money.dart';
import 'package:schritt/data/outing_pages.dart';
import 'package:schritt/data/outing_tables.dart';
import 'package:schritt/data/outings.dart';
import 'package:schritt/data/receipts.dart';
import 'package:schritt/data/same_payment.dart';
import 'package:schritt/data/savings.dart';
import 'package:schritt/features/money/same_question.dart';
import 'package:schritt/features/outing/outing_page_screen.dart';
import 'package:schritt/features/shell/suggestions.dart' show PickChip;
import 'package:schritt/features/trips/jam_lines.dart' show WordButton;
import 'package:schritt/src/rust/api/money.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';
import 'receipt_samples.dart';

const _day = '2026-12-26';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DatedDb db;
  late DateTime now;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });

  Future<void> planned(String id, String title) => db.planOuting(
    OutingsCompanion(
      id: Value(id),
      day: const Value(_day),
      title: Value(title),
      size: const Value(OutingSize.small),
      stayMin: const Value(90),
      driveOwn: const Value(false),
    ),
  );

  setUp(() async {
    rootBundle.clear();
    // am Tag danach
    now = DateTime(2026, 12, 27, 10);
    db = await bareDb();
    db.day = '2026-12-27';
    await db.savePrefs(const SettingsCompanion(outingsOn: Value(true), moneyOn: Value(true)));
    await db.addBalance(DateTime(2026, 12, 25, 12), 50000);
    await planned('a', 'Burg Hanstein');
  });
  tearDown(() => db.close());

  // was auf dem Konto bleibt, auf den Cent
  Future<int> account() async {
    final page = await db.moneyPage(now);
    final cents = page.spent.fold(page.stand!.cents, (sum, s) => sum - s.cents);
    expect(page.outlook!.euros, cents ~/ 100, reason: '„Übrig“');
    return cents;
  }

  Future<OutingCost?> cost([String id = 'a']) async => (await db.outingPage(id))!.cost;
  Future<String?> spend([String id = 'a']) async => (await db.outing(id))!.spendId;
  Future<Undo> pay(int cents, {String id = 'a', SameSpend? same}) => db.payOuting(id, cents, now: now, same: same);
  Future<String> draft(Map<String, int> lines) => db.addDraft(
    scan([for (final MapEntry(key: raw, value: cents) in lines.entries) goods(raw, cents)], date: _day, time: '12:30'),
  );
  const withCoffee = {'EINTRITT': 1250, 'KAFFEE': 350};

  group('Eine Ausgabe und „Geld“', () {
    test('12,50 € zählen genau einmal, ändern und löschen ziehen nach, alles geht zurück', () async {
      final undo = await pay(1250);
      final own = (await db.expensesFrom('')).single;
      expect((own.id, own.day, own.cents, own.what), ('a', _day, 1250, 'Burg Hanstein'));
      expect((await account(), await cost()), (48750, (cents: 1250, there: true)));
      expect((await db.outing('a'))!.wentAt, isNotNull);

      final changed = await pay(1999);
      expect((await account(), await cost()), (48001, (cents: 1999, there: true)));
      await changed();
      expect((await account(), await cost()), (48750, (cents: 1250, there: true)));

      final gone = await db.unpayOuting('a');
      expect((await account(), await cost(), await spend()), (50000, null, null));
      await gone();
      expect((await account(), await cost()), (48750, (cents: 1250, there: true)));

      await undo();
      expect((await account(), await cost(), await spend()), (50000, null, null));
      expect((await db.outing('a'))!.wentAt, isNull);
    });

    test('ohne Änderung bleibt updated_at stehen', () async {
      await pay(1250);
      final before = (await db.outing('a'), (await db.expensesFrom('')).single);
      await pay(1250);
      expect((await db.outing('a'), (await db.expensesFrom('')).single), before);
    });

    test('gelöscht und neu eingetragen: was zum Stand gesagt war, gilt nicht mehr', () async {
      await pay(1250);
      await db.addBalance(DateTime(2026, 12, 27, 9), 40000, doneSpends: ['a']);
      expect(await account(), 40000);
      await db.unpayOuting('a');
      await pay(900);
      expect((await db.lastBalance())!.openDues, isNot(contains('"a"')));
    });

    test('in „Geld“ gelöscht: der Betrag bleibt, Ändern legt keine neue an, Zurückholen zählt wieder', () async {
      await pay(1250);
      await db.deleteExpense('a');
      expect((await account(), await cost()), (50000, (cents: 1250, there: false)));
      final undo = await pay(1500);
      expect((await account(), await cost()), (50000, (cents: 1500, there: false)));
      expect(await db.expensesFrom(''), isEmpty);
      await undo();
      expect(await cost(), (cents: 1250, there: false));
      await db.deleteExpense('a', deleted: false);
      expect((await account(), await cost()), (48750, (cents: 1250, there: true)));
      // hier entfernt und neu eingetragen ist eine neue Ausgabe
      await db.deleteExpense('a');
      await db.unpayOuting('a');
      await pay(700);
      expect((await account(), await cost()), (49300, (cents: 700, there: true)));
    });

    test('heute gewesen zählt mit der Uhrzeit, sonst mittags', () async {
      final today = DateTime(2026, 12, 26, 17, 5);
      await db.payOuting('a', 1250, now: today);
      expect((await db.expensesFrom('')).single.at.toLocal(), today);
      await db.unpayOuting('a');
      await pay(1250);
      expect((await db.expensesFrom('')).single.at.toLocal(), DateTime(2026, 12, 26, 12));
    });

    test('scheitert das Eintragen, steht nirgends etwas', () async {
      await db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON expenses BEGIN SELECT RAISE(ABORT, 'voll'); END");
      await expectLater(pay(1250), throwsA(anything));
      final row = (await db.outing('a'))!;
      expect((row.spendId, row.wentAt), (null, null));
    });
  });

  group('Dieselbe Zahlung', () {
    for (final lines in [
      {'EINTRITT': 1250},
      withCoffee,
    ]) {
      final total = lines.values.fold(0, (sum, c) => sum + c);

      test('der Bon war zuerst da, ${lines.length} Zeilen: verknüpfen, nichts doppelt', () async {
        final (id: receipt, undo: _) = await db.enterReceipt(await draft(lines));
        final same = await db.sameInMoney(1250, _day);
        expect((same?.spend, same?.cents), (receipt, total));
        final undo = await pay(1250, same: same);
        expect(await db.expensesFrom(''), isEmpty);
        expect((await account(), await spend(), await cost()), (50000 - total, receipt, (cents: 1250, there: true)));
        // der Eintritt ist vergeben, der Kaffee nicht
        expect(await db.sameInMoney(1250, _day), isNull);
        expect((await db.sameInMoney(350, _day))?.spend, lines.length > 1 ? receipt : null);

        final changed = await pay(1200);
        expect((await account(), await cost()), (50000 - total, (cents: 1200, there: true)));
        await changed();
        final gone = await db.unpayOuting('a');
        expect((await account(), await cost()), (50000 - total, null));
        expect((await db.sameInMoney(1250, _day))?.spend, receipt);
        await gone();
        expect((await spend(), await cost()), (receipt, (cents: 1250, there: true)));

        await undo();
        expect((await account(), await cost()), (50000 - total, null));
        expect((await db.sameInMoney(1250, _day))?.spend, receipt);
      });

      test('der Bon kommt danach, ${lines.length} Zeilen: er ersetzt die Ausgabe', () async {
        await pay(1250);
        final id = await draft(lines);
        final there = (await db.checkPage(id)).there.single;
        expect((there.spend.id, there.car, there.outing), ('a', false, 'Burg Hanstein'));
        final (id: receipt, :undo) = await db.enterReceipt(id, replaces: {'a'});
        expect(await db.expensesFrom(''), isEmpty);
        expect((await account(), await spend(), await cost()), (50000 - total, receipt, (cents: 1250, there: true)));
        expect(await db.sameInMoney(1250, _day), isNull);
        expect((await db.sameInMoney(350, _day))?.spend, lines.length > 1 ? receipt : null);
        await undo();
        expect((await account(), await spend(), await cost()), (48750, 'a', (cents: 1250, there: true)));
        final again = (await db.enterReceipt(await draft(lines), replaces: {'a'})).id;
        await db.deleteReceipt(again);
        expect((await account(), await cost()), (50000, (cents: 1250, there: false)));
      });
    }

    test('Bon mit Rabatt ersetzt die Ausgabe: am Ausflug steht, was bezahlt ist', () async {
      await pay(1250);
      final id = await db.addDraft(
        scan([
          goods('EINTRITT', 1250),
          {'raw': 'RABATT', 'kind': 'discount', 'cents': -250, 'for_line': 0},
          goods('KAFFEE', 350),
        ], date: _day),
      );
      final (id: _, :undo) = await db.enterReceipt(id, replaces: {'a'});
      expect((await account(), await cost()), (48650, (cents: 1000, there: true)));
      expect((await db.sameInMoney(350, _day))?.cents, 1350);
      await undo();
      expect((await account(), await cost()), (48750, (cents: 1250, there: true)));
    });

    test('lebt die Ausgabe, gilt ihr Betrag', () async {
      await pay(1250);
      await db.changeExpense('a', at: DateTime(2026, 12, 26, 12), cents: 1999);
      expect((await account(), await cost()), (48001, (cents: 1999, there: true)));
      await db.deleteExpense('a');
      await pay(1500);
      await db.deleteExpense('a', deleted: false);
      expect((await account(), await cost()), (48001, (cents: 1999, there: true)));
    });

    test('ohne Ja zählt beides', () async {
      await pay(1250);
      await db.enterReceipt(await draft({'EINTRITT': 1250}));
      expect(await account(), 47500);
    });

    test('eine Ausgabe von Hand: ändern gilt auf beiden Seiten, löschen trennt nur', () async {
      final hand = await db.addExpense(DateTime(2026, 12, 26, 12), 1250, what: 'Eintritt');
      final undo = await pay(1250, same: await db.sameInMoney(1250, _day));
      expect((await account(), await spend()), (48750, hand));
      final changed = await pay(1500);
      expect((await account(), await cost()), (48500, (cents: 1500, there: true)));
      expect((await db.expensesFrom('')).single.what, 'Eintritt');
      await changed();
      expect((await account(), await cost()), (48750, (cents: 1250, there: true)));
      await db.unpayOuting('a');
      expect((await account(), await cost()), (48750, null));
      await undo();
      expect((await db.expensesFrom('')).single.id, hand);
    });

    test('ein fester Posten: keine zweite Zahlung', () async {
      await db.saveMoneyItem(
        const MoneyItemsCompanion(
          title: Value('Jahreskarte'),
          flow: Value(MoneyFlow.cost),
          cents: Value(4500),
          everyMonths: Value(12),
          anchorDay: Value(_day),
        ),
      );
      final before = (await db.moneyPage(now)).outlook?.euros;
      final same = await db.sameInMoney(4500, _day);
      expect((same?.spend, same?.what), (null, 'Jahreskarte'));
      await pay(4500, same: same);
      expect(await db.expensesFrom(''), isEmpty);
      expect((await db.moneyPage(now)).outlook?.euros, before);
      expect(await cost(), (cents: 4500, there: true));
    });

    for (final booked in [true, false]) {
      test('nach einem neuen Stand, ${booked ? 'schon' : 'noch nicht'} gebucht, zählt der Bon ebenso', () async {
        await pay(1250);
        await db.addBalance(
          DateTime(2026, 12, 27, 9),
          40000,
          openSpends: [if (!booked) 'a'],
          doneSpends: [if (booked) 'a'],
        );
        final whole = booked ? 40000 : 38750;
        expect(await account(), whole);
        final (id: _, :undo) = await db.enterReceipt(await draft({'EINTRITT': 1250}), replaces: {'a'});
        expect(await account(), whole);
        await undo();
        expect(await account(), whole);
      });
    }

    test('„Geld“ aus: eingetragen und gefragt wird trotzdem, danach stimmt „Übrig“', () async {
      await db.savePrefs(const SettingsCompanion(moneyOn: Value(false)));
      await pay(1250);
      expect((await db.outingPage('a'))!.moneyOn, isFalse);
      expect((await db.outingPage('a'))!.stand, isNull);
      expect((await db.paidThere(1250, _day))?.spend.id, 'a');
      await db.enterReceipt(await draft(withCoffee), replaces: {'a'});
      await db.savePrefs(const SettingsCompanion(moneyOn: Value(true)));
      expect(await account(), 48400);
    });

    test('Bon über Auto, Wunsch und Ausflug: die Frage nennt alle drei, alle zeigen danach auf ihn', () async {
      await db.putCarEntry(
        const CarLogCompanion(kind: Value(CarEntry.wash), cents: Value(1500)),
        at: DateTime(2026, 12, 26, 12),
        spendName: 'Waschen',
      );
      final wish = (await db.addGoal(
        const SaveGoalsCompanion(title: Value('Kamera'), cents: Value(9900), priceDay: Value(_day)),
      )).id;
      await db.buyGoal((await db.liveGoals()).single, DateTime(2026, 12, 26, 12), 9900);
      await pay(1250);
      final before = await account();
      final id = await draft({'WASCHEN': 1500, 'KAMERA': 9900, 'EINTRITT': 1250});
      final there = (await db.checkPage(id)).there;
      expect(
        thereText(there, '2026-12-27'),
        'Beim Auto stehen schon 15,00\u00a0€ vom 26.\u00a0Dezember, bei deinen Wünschen 99,00\u00a0€ vom '
        '26.\u00a0Dezember, beim Ausflug 12,50\u00a0€ für „Burg Hanstein“ vom 26.\u00a0Dezember. Ist das zusammen dieselbe Zahlung?',
      );
      expect(
        thereText([there.last], '2026-12-27'),
        'Beim Ausflug stehen schon 12,50\u00a0€ für „Burg Hanstein“ vom 26.\u00a0Dezember. Ist das dieselbe Zahlung?',
      );
      final (id: receipt, :undo) = await db.enterReceipt(id, replaces: {for (final p in there) p.spend.id});
      expect(await account(), before);
      expect(
        (await spend(), (await db.liveGoals()).single.spendId, (await db.select(db.carLog).getSingle()).spendId),
        (receipt, receipt, receipt),
      );
      await undo();
      expect((await account(), await spend(), (await db.liveGoals()).single.spendId), (before, 'a', wish));
    });
  });

  test('zwei Ausflüge am selben Tag mit demselben Betrag bleiben zwei Zahlungen', () async {
    await planned('b', 'Karlsaue');
    await pay(1250);
    expect(await db.sameInMoney(1250, _day), isNull);
    await pay(1250, id: 'b');
    expect(await account(), 47500);

    final (id: receipt, undo: _) = await db.enterReceipt(await draft({'EINTRITT': 1250}), replaces: {'a'});
    expect((await spend(), await spend('b'), await account()), (receipt, 'b', 47500));
    await db.unpayOuting('b');
    expect((await account(), await cost()), (48750, (cents: 1250, there: true)));
  });

  test('zwei Ausflüge auf einem Bon: jede Zeile nur einmal', () async {
    await planned('b', 'Karlsaue');
    final (id: receipt, undo: _) = await db.enterReceipt(await draft({'EINTRITT': 1250, 'BOOTSFAHRT': 800}));
    await pay(1250, same: await db.sameInMoney(1250, _day));
    await pay(800, id: 'b', same: await db.sameInMoney(800, _day));
    expect((await spend(), await spend('b'), await account()), (receipt, receipt, 47950));
    expect((await db.sameInMoney(1250, _day), await db.sameInMoney(800, _day)), (null, null));
  });

  group('Oberfläche', () {
    Future<void> show(
      WidgetTester tester, {
      Brightness look = Brightness.light,
      double scale = 1,
      double tall = 2400,
    }) async {
      tester.view
        ..physicalSize = Size(360, tall)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        RepaintBoundary(
          key: pictureFrame,
          child: MaterialApp(
            key: UniqueKey(),
            debugShowCheckedModeBanner: false,
            theme: buildTheme(look),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: scale == 1 ? null : AndroidScaler(scale)),
              child: child!,
            ),
            home: OutingPageScreen(db: db, id: 'a', writing: true, now: () => now),
          ),
        ),
      );
      await settled(tester, db);
    }

    Future<void> tap(WidgetTester tester, Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 420)));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(finder);
      await settled(tester, db);
      await tester.pump(const Duration(milliseconds: 500));
    }

    Future<T> run<T>(WidgetTester tester, Future<T> Function() ask) async => (await tester.runAsync(ask)) as T;
    Finder word(String text) => find.byWidgetPredicate((w) => w is WordButton && w.word == text);
    final enter = find.text('Bei Geld eintragen');
    final open = find.text('Betrag eintragen');

    testWidgets('Chip, eintragen, ändern, löschen, jedes mit „Rückgängig“', (tester) async {
      await show(tester);
      expect(find.text('Hat es etwas gekostet?'), findsOneWidget);
      await tap(tester, open);
      await tap(tester, enter);
      expect(find.text('Tipp noch einen Betrag ein, zum Beispiel 14,99.'), findsOneWidget);
      await tap(tester, find.widgetWithText(PickChip, '15\u00a0€'));
      await tap(tester, enter);
      expect(find.text('Eingetragen: 15,00\u00a0€'), findsOneWidget);
      expect(find.text('15,00\u00a0€'), findsOneWidget);
      expect(find.text('Steht in „Geld“.'), findsOneWidget);
      expect(await run(tester, account), 48500);

      await tap(tester, word('Betrag ändern'));
      await tester.enterText(find.byType(TextField), '12,50');
      await tap(tester, find.text('Speichern'));
      expect(await run(tester, account), 48750);
      await tap(tester, find.text('Rückgängig'));
      expect(await run(tester, account), 48500);

      await tap(tester, word('Betrag löschen'));
      expect(open, findsOneWidget);
      expect(await run(tester, account), 50000);
      await tap(tester, find.text('Rückgängig'));
      expect(find.text('15,00\u00a0€'), findsOneWidget);
      expect(await run(tester, account), 48500);
    });

    testWidgets('steht die Zahlung schon da, fragt das Blatt und verknüpft nur', (tester) async {
      await run(tester, () => db.addExpense(DateTime(2026, 12, 26, 12), 1250, what: 'Eintritt'));
      await show(tester);
      await tap(tester, open);
      await tester.enterText(find.byType(TextField), '12,50');
      await settled(tester, db);
      expect(find.textContaining('„Eintritt“. Ist das dieselbe Zahlung?'), findsOneWidget);
      await tap(tester, find.text('Ja, dieselbe'));
      await tap(tester, enter);
      expect(await run(tester, account), 48750);
      await tap(tester, word('Betrag löschen'));
      expect(find.text('Hier gelöscht. In „Geld“ bleibt die Zahlung.'), findsOneWidget);
      expect(await run(tester, account), 48750);
    });

    testWidgets('in „Geld“ gelöscht steht es da, „Geld“ aus sagt die Seite dazu nichts', (tester) async {
      await run(tester, () => pay(1250));
      await show(tester);
      await run(tester, () => db.deleteExpense('a'));
      await settled(tester, db);
      expect(find.text('In „Geld“ steht es nicht mehr.'), findsOneWidget);
      await run(tester, () => db.savePrefs(const SettingsCompanion(moneyOn: Value(false))));
      await settled(tester, db);
      expect(find.text('12,50\u00a0€'), findsOneWidget);
      expect(find.textContaining('„Geld“'), findsNothing);
      await run(tester, () => db.unpayOuting('a'));
      await settled(tester, db);
      await tap(tester, open);
      expect(enter, findsNothing);
      expect(find.text('Eintragen'), findsOneWidget);
    });

    const booked = 'Steckt das schon im Kontostand?';
    const inside = 'Steckt schon in deinem Kontostand.';

    for (final (kind, today, stand) in [
      ('Stand am Tag des Ausflugs, Eintrag danach', DateTime(2026, 12, 27, 10), DateTime(2026, 12, 26, 13)),
      ('Stand und Eintrag am Tag des Ausflugs', DateTime(2026, 12, 26, 17), DateTime(2026, 12, 26, 13)),
      ('Stand am Tag danach', DateTime(2026, 12, 27, 10), DateTime(2026, 12, 27, 9)),
    ]) {
      testWidgets('$kind: gefragt wird, „Nein“ ist vorgewählt', (tester) async {
        now = today;
        await run(tester, () => db.addBalance(stand, 40000));
        await show(tester);
        for (final (answer, left) in [(null, 38750), ('Ja', 40000), ('Nein', 38750)]) {
          await tap(tester, open);
          expect(find.text(booked), findsOneWidget);
          expect(find.text(inside), findsNothing);
          await tester.enterText(find.byType(TextField), '12,50');
          if (answer != null) await tap(tester, find.widgetWithText(PickChip, answer));
          await tap(tester, enter);
          expect(await run(tester, account), left, reason: '$answer');
          await tap(tester, word('Betrag löschen'));
          expect(await run(tester, account), 40000);
        }
      });
    }

    testWidgets('liegt der Stand länger zurück, sagt das Blatt es, bei „Geld“ aus nichts', (tester) async {
      await run(tester, () => db.addBalance(DateTime(2026, 12, 30, 9), 40000));
      await show(tester);
      await tap(tester, open);
      expect((find.text(inside).evaluate().length, find.text(booked).evaluate().length), (1, 0));
      Navigator.of(tester.element(find.byType(TextField))).pop();
      await run(tester, () => db.addBalance(DateTime(2026, 12, 31, 9), 40000));
      await run(tester, () => db.savePrefs(const SettingsCompanion(moneyOn: Value(false))));
      await settled(tester, db);
      await tester.pump(const Duration(milliseconds: 500));
      await tap(tester, open);
      expect(find.textContaining('ontostand'), findsNothing);
    });

    testWidgets('ohne Antwort auf „Ist das dieselbe Zahlung?“ trägt das Blatt nichts ein', (tester) async {
      await run(tester, () => db.addExpense(DateTime(2026, 12, 26, 12), 1250, what: 'Eintritt'));
      await show(tester);
      await tap(tester, open);
      // ohne Pause getippt, die Suche läuft noch
      await tester.enterText(find.byType(TextField), '12,50');
      await tester.tap(enter);
      await settled(tester, db);
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Ist das dieselbe Zahlung?'), findsOneWidget);
      expect(await run(tester, account), 48750);
      await tap(tester, find.text('Nein, eine andere'));
      await tap(tester, enter);
      expect(await run(tester, account), 47500);
    });

    testWidgets('Bon gelöscht und neu gescannt: „Betrag ändern“ findet ihn wieder', (tester) async {
      await run(tester, () async {
        await pay(1250);
        final (:id, undo: _) = await db.enterReceipt(await draft(withCoffee), replaces: {'a'});
        await db.deleteReceipt(id);
        await db.enterReceipt(await draft(withCoffee));
      });
      await show(tester);
      expect(find.text('In „Geld“ steht es nicht mehr.'), findsOneWidget);
      await tap(tester, word('Betrag ändern'));
      await tap(tester, find.text('Ja, dieselbe'));
      await tap(tester, find.text('Speichern'));
      expect(find.text('Steht in „Geld“.'), findsOneWidget);
      expect(await run(tester, account), 48400);
      await tap(tester, find.text('Rückgängig'));
      expect(find.text('In „Geld“ steht es nicht mehr.'), findsOneWidget);
      expect(find.text('12,50\u00a0€'), findsOneWidget);
    });

    testWidgets('scheitert das Eintragen, bleibt die Eingabe stehen', (tester) async {
      await run(
        tester,
        () =>
            db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON expenses BEGIN SELECT RAISE(ABORT, 'voll'); END"),
      );
      await show(tester);
      await tap(tester, open);
      await tester.enterText(find.byType(TextField), '12,50');
      await tap(tester, enter);
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, '12,50');
      expect(enter, findsOneWidget);
    });

    for (final (look, scale, tall) in [
      (Brightness.light, 1.0, 1500.0),
      (Brightness.dark, 1.0, 1500.0),
      (Brightness.light, 2.0, 3000.0),
    ]) {
      testWidgets('Bilder in ${look.name}-$scale', (tester) async {
        await run(tester, () => db.addBalance(DateTime(2026, 12, 26, 13), 40000));
        await run(tester, () => db.addExpense(DateTime(2026, 12, 26, 12), 1250, what: 'Eintritt'));
        await show(tester, look: look, scale: scale, tall: tall);
        await takePicture(tester, 'kosten-leer-${look.name}-$scale');
        await tap(tester, open);
        await tester.enterText(find.byType(TextField), '12,50');
        await settled(tester, db);
        expect(tester.takeException(), isNull);
        await takePicture(tester, 'kosten-blatt-${look.name}-$scale');
        await tap(tester, find.text('Ja, dieselbe'));
        await tap(tester, enter);
        expect(tester.takeException(), isNull);
        await takePicture(tester, 'kosten-da-${look.name}-$scale');
      });
    }
  });
}
