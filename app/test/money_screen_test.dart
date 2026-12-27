import 'dart:async';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/money.dart';
import 'package:schritt/features/money/amounts.dart';
import 'package:schritt/features/money/deadline.dart';
import 'package:schritt/features/money/item_editor.dart';
import 'package:schritt/features/money/money.dart';
import 'package:schritt/features/money/money_screen.dart';
import 'package:schritt/features/shell/suggestions.dart' show PickChip;
import 'package:schritt/src/rust/api/money.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  var now = DateTime(2026, 12, 22, 10);

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });
  setUp(() async {
    rootBundle.clear();
    now = DateTime(2026, 12, 22, 10);
    db = await bareDb();
    await db.savePrefs(const SettingsCompanion(moneyOn: Value(true)));
  });
  tearDown(() => db.close());

  Future<String> item(
    String title,
    int cents,
    String anchor, {
    MoneyFlow flow = MoneyFlow.cost,
    int every = 1,
    String? termEnd,
    int? notice = 1,
    int? renew = 12,
    String? end,
  }) => db.saveMoneyItem(
    MoneyItemsCompanion(
      title: Value(title),
      flow: Value(flow),
      cents: Value(cents),
      everyMonths: Value(every),
      anchorDay: Value(anchor),
      endDay: Value(end),
      termEnd: Value(termEnd),
      noticeCount: Value(termEnd == null ? null : notice),
      noticeUnit: Value(termEnd == null || notice == null ? null : NoticeUnit.months),
      renewMonths: Value(termEnd == null ? null : renew),
    ),
  );

  Future<void> december() async {
    await item('Handy', 1499, '2026-11-23');
    await item('Strom', 7800, '2026-11-28');
    await item('Miete', 52000, '2026-12-01');
    await item('Gehalt', 150000, '2026-10-31', flow: MoneyFlow.income);
    await db.addBalance(DateTime(2026, 12, 20, 12), 64000);
    await db.addExpense(DateTime(2026, 12, 21, 18), 2340, what: 'Einkauf');
    await db.addExpense(DateTime(2026, 12, 19, 12), 1200, what: 'Tanken');
  }

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  bool seen(Finder f) => f.evaluate().isNotEmpty;

  Future<void> until(WidgetTester tester, bool Function() there) async {
    for (var i = 0; i < 60 && !there(); i++) {
      await settle(tester);
    }
    expect(there(), isTrue);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    // so lange ist eine neue Frage auf „Heute“ gegen Doppeltipps gesperrt
    await tester.pump(const Duration(milliseconds: 420));
    await tester.tap(f);
    await settle(tester);
  }

  // Tausend dp hoch genügt keiner vollen Seite, darum hoch genug für alle Zeilen
  void tall(WidgetTester tester, {double scale = 1, double height = 6000}) {
    tester.view.physicalSize = Size(1080, height);
    tester.view.devicePixelRatio = 3;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
  }

  Future<void> show(
    WidgetTester tester,
    Widget page,
    Finder ready, {
    double scale = 1,
    double height = 6000,
    Brightness look = Brightness.light,
  }) async {
    tall(tester, scale: scale, height: height);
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

  Future<void> money(
    WidgetTester tester, {
    double scale = 1,
    double height = 6000,
    Brightness look = Brightness.light,
  }) async {
    await show(
      tester,
      MoneyScreen(db: db, now: () => now),
      find.text('Kontostand eintragen'),
      scale: scale,
      height: height,
      look: look,
    );
    await settle(tester);
  }

  Future<T> ask<T>(WidgetTester tester, Future<T> Function() query) async => (await tester.runAsync(query)) as T;

  Future<void> block(WidgetTester tester, String table, String on) => tester.runAsync(
    () => db.customStatement("CREATE TRIGGER voll BEFORE $on ON $table BEGIN SELECT RAISE(ABORT, 'voll'); END"),
  );
  Future<void> unblock(WidgetTester tester) => tester.runAsync(() => db.customStatement('DROP TRIGGER voll'));

  Finder left(int whole) => find.text(leftText('2026-12-30', whole, '2026-12-22'));
  Finder amountField() => find.byType(TextField).first;
  Finder row(String about) => find.bySemanticsLabel(about);

  group('Bildschirm', () {
    testWidgets('Beispiel: Satz, Stand, Kommt noch, Ausgaben', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(december);
      await money(tester);
      expect(left(523), findsOneWidget);
      expect(find.text('Stand vom 20.\u00a0Dezember: 640,00\u00a0€'), findsOneWidget);
      final coming = find.byKey(const ValueKey('kommt'));
      expect(find.descendant(of: coming, matching: find.text('Handy')), findsOneWidget);
      expect(find.descendant(of: coming, matching: find.text('Miete')), findsNothing);
      expect(row('Strom, 78 Euro, geht am 28.\u00a0Dezember ab'), findsOneWidget);
      expect(find.text('Einkauf'), findsOneWidget);
      expect(find.text('Tanken'), findsNothing);
      expect(find.text('+1.500,00\u00a0€'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('leer: kein Stand, keine Posten, nichts Überflüssiges', (tester) async {
      await money(tester);
      expect(find.text('Noch kein Stand'), findsOneWidget);
      expect(find.text('Trag deinen Kontostand ein, dann rechnet Kriegich aus, was übrig bleibt.'), findsOneWidget);
      expect(find.text('Noch keine festen Posten. Miete und Strom machen am meisten aus.'), findsOneWidget);
      for (final heading in ['Kommt noch', 'Ausgaben', 'Verträge']) {
        expect(find.text(heading), findsNothing);
      }
    });

    testWidgets('Stand zu alt: keine Zahl, die Bitte steht da', (tester) async {
      await tester.runAsync(() => db.addBalance(DateTime(2026, 11, 12, 9), 64000));
      await money(tester);
      expect(
        find.text('Dein letzter Stand ist vom 12.\u00a0November. Mit einem neuen stimmt die Rechnung wieder.'),
        findsOneWidget,
      );
      expect(find.textContaining('ungefähr'), findsNothing);
    });

    testWidgets('ausgeschaltet bleibt nur der Schalter, der alles zurückholt', (tester) async {
      await tester.runAsync(() async {
        await december();
        await db.savePrefs(const SettingsCompanion(moneyOn: Value(false)));
      });
      await show(tester, MoneyScreen(db: db, now: () => now), find.text(moneyOff));
      expect(find.text('Strom'), findsNothing);
      expect(find.text('Kontostand eintragen'), findsNothing);
      await tap(tester, find.byType(Switch));
      await until(tester, () => seen(left(523)));
    });

    testWidgets('Regel gescheitert: Satz statt Zahl, Listen bleiben', (tester) async {
      await tester.runAsync(() async {
        await december();
        await db.customStatement("UPDATE money_items SET anchor_day = 'bald' WHERE title = 'Strom'");
      });
      await money(tester);
      expect(find.text('Das ließ sich gerade nicht ausrechnen.'), findsOneWidget);
      expect(find.text('Strom'), findsOneWidget);
      expect(find.text('Einkauf'), findsOneWidget);
    });

    testWidgets('Laden gescheitert, noch mal versuchen hilft', (tester) async {
      await tester.runAsync(() => db.customStatement('ALTER TABLE balances RENAME TO weg'));
      await show(tester, MoneyScreen(db: db, now: () => now), find.text('Noch mal versuchen'));
      await tester.runAsync(() => db.customStatement('ALTER TABLE weg RENAME TO balances'));
      await tap(tester, find.text('Noch mal versuchen'));
      await until(tester, () => seen(find.text('Mein Monat')));
    });

    testWidgets('über Nacht offen: nach dem Zurückkommen gilt der neue Tag', (tester) async {
      await tester.runAsync(december);
      await money(tester);
      now = DateTime(2026, 12, 31, 8);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await until(tester, () => seen(find.text(leftText('2027-01-30', 1410, '2026-12-31'))));
    });

    testWidgets('nichts mehr übrig: gleiche Farbe wie sonst', (tester) async {
      await tester.runAsync(() => db.addBalance(DateTime(2026, 12, 20, 12), -4000));
      await money(tester);
      final below = tester.widget<Text>(left(-40)).style!.color;
      await tester.runAsync(() => db.addBalance(DateTime(2026, 12, 21, 12), 4000));
      await until(tester, () => seen(left(40)));
      expect(tester.widget<Text>(left(40)).style!.color, below);
    });
  });

  group('Ausgabe', () {
    testWidgets('zwei Tipps und die Zahl, die Summe sinkt sofort, Rückgängig holt sie zurück', (tester) async {
      await tester.runAsync(december);
      await money(tester);
      expect(find.bySemanticsLabel('Ausgabe eintragen'), findsOneWidget);
      await tap(tester, find.text('Ausgabe'));
      await tester.enterText(amountField(), '20');
      await tap(tester, find.text('Eintragen'));
      await until(tester, () => seen(left(503)));
      expect(find.text('Eingetragen: 20,00\u00a0€'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(left(523)));
    });

    testWidgets('gestern und vor dem Stand: steckt schon drin', (tester) async {
      await tester.runAsync(() => db.addBalance(DateTime(2026, 12, 22, 9), 10000));
      await money(tester);
      await tap(tester, find.text('Ausgabe'));
      expect(find.text('Bar Bezahltes musst du nicht eintragen.'), findsOneWidget);
      expect(find.text('Steckt schon in deinem Kontostand.'), findsNothing);
      await tap(tester, find.text('Gestern'));
      expect(find.text('Steckt schon in deinem Kontostand.'), findsOneWidget);
      await tester.enterText(amountField(), '12,5');
      await tap(tester, find.text('Drogerie'));
      await tap(tester, find.text('Eintragen'));
      final [spend] = await ask(tester, () => db.expensesFrom(''));
      expect((spend.day, spend.cents, spend.what), ('2026-12-21', 1250, 'Drogerie'));
      expect(left(100), findsOneWidget);
    });

    testWidgets('unklar oder leer: der Hinweis nennt, was fehlt, gespeichert wird nichts', (tester) async {
      await money(tester);
      await tap(tester, find.text('Ausgabe'));
      await tap(tester, find.text('Eintragen'));
      expect(find.text(amountMissing), findsOneWidget);
      await tester.enterText(amountField(), '1,500');
      await tester.pump();
      expect(find.text(amountUnclear), findsOneWidget);
      await tester.enterText(amountField(), '0');
      await tester.pump();
      expect(find.text(amountMissing), findsOneWidget);
      expect(await ask(tester, () => db.expensesFrom('')), isEmpty);
    });

    testWidgets('Doppeltipp trägt einmal ein', (tester) async {
      await money(tester);
      await tester.tap(find.text('Ausgabe'));
      await tester.tap(find.text('Ausgabe'), warnIfMissed: false);
      await settle(tester);
      expect(find.text('Eintragen'), findsOneWidget);
      await tester.enterText(amountField(), '7');
      await tester.pumpAndSettle();
      // zwei getrennte Tipps kämen hier erst an, wenn die Testdatenbank längst fertig ist
      final add = tester
          .widget<ButtonStyleButton>(
            find.ancestor(of: find.text('Eintragen'), matching: find.byWidgetPredicate((w) => w is FilledButton)),
          )
          .onPressed!;
      add();
      add();
      await settle(tester);
      expect(await ask(tester, () => db.expensesFrom('')), hasLength(1));
    });

    testWidgets('Speichern scheitert: Betrag bleibt stehen, der zweite Versuch klappt', (tester) async {
      await money(tester);
      await block(tester, 'expenses', 'INSERT');
      await tap(tester, find.text('Ausgabe'));
      await tester.enterText(amountField(), '7,20');
      await tap(tester, find.text('Eintragen'));
      expect(find.text(notSaved), findsOneWidget);
      expect(find.text('7,20'), findsOneWidget);
      await unblock(tester);
      await tap(tester, find.text('Eintragen'));
      expect((await ask(tester, () => db.expensesFrom(''))).single.cents, 720);
    });

    testWidgets('angefangen und weggewischt: erst fragen', (tester) async {
      await money(tester);
      await tap(tester, find.text('Ausgabe'));
      await tester.enterText(amountField(), '7');
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Änderungen verwerfen?'), findsOneWidget);
      await tap(tester, find.text('Verwerfen'));
      expect(find.text('Eintragen'), findsNothing);
    });

    testWidgets('löschen mit Rückgängig', (tester) async {
      await tester.runAsync(december);
      await money(tester);
      await tap(tester, find.byTooltip('Einkauf, 23 Euro 40, löschen'));
      await until(tester, () => seen(left(547)));
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(left(523)));
    });
  });

  group('Kontostand', () {
    testWidgets('fragt nach Fälligem und merkt sich beides', (tester) async {
      now = DateTime(2026, 12, 28, 10);
      await tester.runAsync(december);
      await money(tester);
      await tap(tester, find.text('Kontostand eintragen'));
      expect(find.text('Schon abgebucht?'), findsOneWidget);
      expect(find.text('Schon da?'), findsOneWidget);
      bool there(String key) => tester.widget<SwitchListTile>(find.byKey(ValueKey(key))).value;
      final items = await ask(tester, () => db.liveMoneyItems());
      String key(String title, String day) => '${items.firstWhere((m) => m.title == title).id} $day';
      final (phone, power, pay) = (key('Handy', '2026-12-23'), key('Strom', '2026-12-28'), key('Gehalt', '2026-12-31'));
      expect((there(phone), there(power), there(pay)), (true, false, false));
      await tap(tester, find.byKey(ValueKey(phone)));
      await tap(tester, find.byKey(ValueKey(pay)));
      await tester.enterText(amountField(), '1.900,00');
      await tap(tester, find.text('Speichern'));
      final stand = standOf((await ask(tester, () => db.lastBalance()))!);
      expect([for (final due in stand.open) due.day], ['2026-12-23', '2026-12-28']);
      expect([for (final due in stand.early) due.day], ['2026-12-31']);
      // Gehalt ist da, also bis 30. Januar: 1900 − 14,99 − 78 − 520 − 14,99 − 78
      await until(tester, () => seen(find.text(leftText('2027-01-30', 1194, '2026-12-28'))));
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.text('Stand vom 20.\u00a0Dezember: 640,00\u00a0€')));
    });

    testWidgets('was beim letzten Mal schon da war, ist diesmal vorbelegt', (tester) async {
      now = DateTime(2026, 12, 30, 10);
      late final String pay;
      await tester.runAsync(() async {
        pay = await item('Gehalt', 150000, '2026-10-31', flow: MoneyFlow.income);
        await db.addBalance(
          DateTime(2026, 12, 29, 9),
          1,
          early: [MoneyDue(item: pay, day: '2026-12-31')],
        );
      });
      await money(tester);
      await tap(tester, find.text('Kontostand eintragen'));
      expect(tester.widget<SwitchListTile>(find.byKey(ValueKey('$pay 2026-12-31'))).value, isTrue);
    });

    testWidgets('unter null und null gehen, ohne Posten kommt keine Frage', (tester) async {
      await money(tester);
      for (final (typed, cents) in [('-40', -4000), ('0', 0)]) {
        await tap(tester, find.text('Kontostand eintragen'));
        expect(find.byType(SwitchListTile), findsNothing);
        await tester.enterText(amountField(), typed);
        await tap(tester, find.text('Speichern'));
        expect((await ask(tester, () => db.lastBalance()))!.cents, cents);
      }
    });

    testWidgets('Speichern scheitert: die Eingabe bleibt', (tester) async {
      await money(tester);
      await block(tester, 'balances', 'INSERT');
      await tap(tester, find.text('Kontostand eintragen'));
      await tester.enterText(amountField(), '640');
      await tap(tester, find.text('Speichern'));
      expect(find.text(notSaved), findsOneWidget);
      expect(find.text('640'), findsOneWidget);
    });
  });

  group('Posten', () {
    Future<void> newItem(WidgetTester tester) async {
      await money(tester);
      await tap(tester, find.text('Posten'));
      await until(tester, () => seen(find.text('Neuer Posten')));
    }

    testWidgets('Gehalt am letzten Tag: kommt rein, Anker mit 31', (tester) async {
      now = DateTime(2027, 2, 10, 10);
      await newItem(tester);
      await tap(tester, find.text('Gehalt'));
      await tester.enterText(find.byType(TextField).last, '1.500,00');
      await tap(tester, find.text('Am letzten Tag'));
      expect(find.text('28.\u00a0Februar 2027'), findsOneWidget);
      expect(find.text('Hat eine Laufzeit'), findsNothing);
      await tap(tester, find.text('Speichern'));
      final [pay] = await ask(tester, () => db.liveMoneyItems());
      expect((pay.title, pay.flow, pay.cents, pay.anchorDay), ('Gehalt', MoneyFlow.income, 150000, '2027-01-31'));
      expect(find.text('Eingetragen: Gehalt'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      expect(await ask(tester, () => db.liveMoneyItems()), isEmpty);
    });

    testWidgets('der eigene Name kommt auch nach langem Scrollen zurück', (tester) async {
      await newItem(tester);
      tester.view.physicalSize = const Size(1080, 1500);
      await tester.enterText(find.byType(TextField).first, 'Zeitung');
      await tap(tester, find.widgetWithText(PickChip, 'Strom'));
      expect(find.text('Zeitung'), findsNothing);
      await tester.drag(find.byType(ListView).last, const Offset(0, -3000));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(PickChip, 'Strom'), findsNothing);
      await tester.drag(find.byType(ListView).last, const Offset(0, 3000));
      await tester.pumpAndSettle();
      await tap(tester, find.widgetWithText(PickChip, 'Strom'));
      expect(find.text('Zeitung'), findsOneWidget);
    });

    for (final (title, question, flow, booked, whole) in [
      ('Miete', 'Schon abgebucht?', MoneyFlow.cost, false, 80),
      ('Miete', 'Schon abgebucht?', MoneyFlow.cost, true, 100),
      ('Gehalt', 'Schon da?', MoneyFlow.income, false, 120),
    ]) {
      testWidgets('$title am Tag des Stands: $question ${booked ? 'Ja' : 'Nein'}', (tester) async {
        await tester.runAsync(() => db.addBalance(DateTime(2026, 12, 22, 9), 10000));
        await newItem(tester);
        await tap(tester, find.text(title));
        await tester.enterText(find.byType(TextField).last, '20');
        expect(find.text(question), findsNothing);
        await tap(tester, find.text('Anderer Tag'));
        await tap(tester, find.text('22'));
        await tap(tester, find.text('OK'));
        expect(tester.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, question)).value, isFalse);
        if (booked) await tap(tester, find.text(question));
        await tap(tester, find.text('Speichern'));
        expect((await ask(tester, () => db.liveMoneyItems())).single.flow, flow);
        await until(tester, () => seen(left(whole)));
        expect(find.text('Kommt noch'), booked ? findsNothing : findsOneWidget);
        await tap(tester, find.text('Rückgängig'));
        await until(tester, () => seen(left(100)));
        expect((await ask(tester, () => db.lastBalance()))!.openDues, '[]');
      });
    }

    testWidgets('auf den Tag des Stands verschoben: auch danach fragt der Editor', (tester) async {
      await tester.runAsync(() async {
        await db.addBalance(DateTime(2026, 12, 22, 9), 10000);
        await item('Strom', 2000, '2026-12-28');
      });
      await money(tester);
      await until(tester, () => seen(left(80)));
      await tap(tester, find.text('Strom').last);
      await until(tester, () => seen(find.text('Posten bearbeiten')));
      expect(find.text('Schon abgebucht?'), findsNothing);
      await tap(tester, find.text('Anderer Tag'));
      await tap(tester, find.text('22'));
      await tap(tester, find.text('OK'));
      expect(find.text('Schon abgebucht?'), findsOneWidget);
      await tap(tester, find.text('Speichern'));
      await until(tester, () => seen(find.text('Geändert: Strom')));
      expect(left(80), findsOneWidget);
    });

    for (final (what, on) in [
      ('auf den 15. verschoben', DateTime(2026, 12, 22, 10)),
      ('am Tag danach derselbe Tag noch einmal angetippt', DateTime(2026, 12, 23, 10)),
    ]) {
      testWidgets('am Tag des Stands fällig und offen, $what: das Geld geht trotzdem noch ab', (tester) async {
        now = on;
        await tester.runAsync(() async {
          final power = await item('Strom', 2000, '2026-11-22');
          await db.addBalance(
            DateTime(2026, 12, 22, 9),
            10000,
            open: [MoneyDue(item: power, day: '2026-12-22')],
          );
        });
        await money(tester);
        await until(tester, () => seen(left(80)));
        await tap(tester, find.text('Strom').last);
        await until(tester, () => seen(find.text('Posten bearbeiten')));
        await tap(tester, find.text('Anderer Tag'));
        if (find.text('Januar 2027').evaluate().isEmpty) await tap(tester, find.byIcon(Icons.chevron_right));
        await tap(tester, find.text(on.day == 22 ? '15' : '22'));
        await tap(tester, find.text('OK'));
        await tap(tester, find.text('Speichern'));
        await until(tester, () => seen(find.text('Geändert: Strom')));
        final stand = standOf((await ask(tester, () => db.lastBalance()))!);
        expect([for (final due in stand.open) due.day], ['2026-12-22']);
        expect(left(80), findsOneWidget);
      });
    }

    testWidgets('Bon-Fragen im Stand überstehen das Verschieben eines Postens', (tester) async {
      late String shop;
      await tester.runAsync(() async {
        await item('Strom', 2000, '2026-11-28');
        shop = await db.addExpense(DateTime(2026, 12, 21, 9), 1000, what: 'Einkauf');
        await db.addBalance(DateTime(2026, 12, 22, 9), 10000, openSpends: [shop]);
      });
      await money(tester);
      await until(tester, () => seen(left(70)));
      await tap(tester, find.text('Strom').last);
      await until(tester, () => seen(find.text('Posten bearbeiten')));
      await tap(tester, find.text('Anderer Tag'));
      await tap(tester, find.text('22'));
      await tap(tester, find.text('OK'));
      await tap(tester, find.text('Speichern'));
      await until(tester, () => seen(find.text('Geändert: Strom')));
      final stand = standOf((await ask(tester, () => db.lastBalance()))!);
      expect(stand.openSpends, [shop]);
      expect([for (final due in stand.open) due.day], ['2026-12-22']);
      expect(left(70), findsOneWidget);
    });

    testWidgets('offener älterer Tag steht unter „Kommt noch“ und geht beim Verschieben mit', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(() async {
        final power = await item('Strom', 2000, '2026-11-21');
        await db.addBalance(
          DateTime(2026, 12, 22, 9),
          10000,
          open: [MoneyDue(item: power, day: '2026-12-21')],
        );
      });
      await money(tester);
      final coming = find.byKey(const ValueKey('kommt'));
      Finder within(String text) => find.descendant(of: coming, matching: find.text(text));
      expect(left(80), findsOneWidget);
      expect(within('21.\u00a0Dezember, noch nicht im Stand'), findsOneWidget);
      expect(row('Strom, 20 Euro, vom 21.\u00a0Dezember, noch nicht im Stand'), findsOneWidget);
      await tap(tester, find.text('Strom').last);
      await until(tester, () => seen(find.text('Posten bearbeiten')));
      await tap(tester, find.text('Am letzten Tag'));
      await tap(tester, find.text('Speichern'));
      await until(tester, () => seen(find.text('Geändert: Strom')));
      expect(coming, findsNothing);
      expect(left(100), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(left(80)));
      expect(within('Strom'), findsOneWidget);
      semantics.dispose();
    });

    Future<void> editor(WidgetTester tester, String id) async {
      final found = await ask(tester, () => db.moneyItem(id));
      await show(tester, const Scaffold(body: Text('drunter')), find.text('drunter'));
      final context = tester.element(find.text('drunter'));
      unawaited(
        openMoneyItem(context, db, item: found, now: now).then((done) {
          if (done != null && context.mounted) showDone(context, done);
        }),
      );
      await until(tester, () => seen(find.text('Posten bearbeiten')));
    }

    testWidgets('ein kaputter Tag lässt sich im Editor richten', (tester) async {
      final id = await ask(tester, () => item('Zeitung', 990, '2026-12-05', termEnd: '2027-01-31', end: '2027-01-31'));
      await tester.runAsync(
        () =>
            db.customStatement("UPDATE money_items SET anchor_day = 'bald', term_end = '2027-02-31', end_day = 'nie'"),
      );
      await editor(tester, id);
      expect(tester.takeException(), isNull);
      await tap(tester, find.text('Speichern'));
      expect(find.text('Such noch aus, wann er das nächste Mal dran ist.'), findsOneWidget);
      await tap(tester, find.text('Am 1.'));
      await tap(tester, find.text('Speichern'));
      expect(find.text('Trag noch ein, bis wann der Vertrag läuft.'), findsOneWidget);
      await tap(tester, find.text('Hat eine Laufzeit'));
      await tap(tester, find.text('Speichern'));
      final paper = await ask(tester, () => db.moneyItem(id));
      expect((paper.anchorDay, paper.termEnd, paper.endDay), ('2027-01-01', null, null));
    });

    testWidgets('ein kaputter Tag hält den Kontostand nicht auf', (tester) async {
      await tester.runAsync(() async {
        await item('Strom', 7800, '2026-11-22');
        final id = await item('Zeitung', 990, '2026-12-05');
        await db.customStatement("UPDATE money_items SET anchor_day = 'bald' WHERE id = '$id'");
      });
      await money(tester);
      await tap(tester, find.text('Kontostand eintragen'));
      expect(tester.takeException(), isNull);
      expect(find.widgetWithText(SwitchListTile, 'Strom'), findsOneWidget);
      await tester.enterText(amountField(), '640');
      await tap(tester, find.text('Speichern'));
      expect((await ask(tester, () => db.lastBalance()))!.cents, 64000);
    });

    testWidgets('auch eine Ausgabe mit kaputtem Tag nicht', (tester) async {
      await tester.runAsync(() async {
        await db.addExpense(DateTime(2026, 12, 21, 9), 1200, what: 'Einkauf');
        final id = await db.addExpense(DateTime(2026, 12, 20, 9), 700, what: 'Kino');
        await db.customStatement("UPDATE expenses SET day = 'heute' WHERE id = '$id'");
      });
      await money(tester);
      await tap(tester, find.text('Kontostand eintragen'));
      expect(tester.takeException(), isNull);
      expect(find.widgetWithText(SwitchListTile, 'Einkauf'), findsOneWidget);
      expect(find.widgetWithText(SwitchListTile, 'Kino'), findsNothing);
    });

    testWidgets('sagt der Reihe nach, was noch fehlt', (tester) async {
      await newItem(tester);
      Future<void> missing(String text) async {
        await tap(tester, find.text('Speichern'));
        expect(find.text(text), findsOneWidget);
      }

      await missing('Gib dem Posten noch einen Namen.');
      await tap(tester, find.text('Fitnessstudio'));
      await missing(amountMissing);
      await tester.enterText(find.byType(TextField).last, '1,500');
      await missing(amountUnclear);
      await tester.enterText(find.byType(TextField).last, '29,90');
      await missing('Such noch aus, wann er das nächste Mal dran ist.');
      await tap(tester, find.text('Am 1.'));
      await tap(tester, find.text('Hat eine Laufzeit'));
      await missing('Trag noch ein, bis wann der Vertrag läuft.');
      expect(await ask(tester, () => db.liveMoneyItems()), isEmpty);
    });

    testWidgets('Versicherung: nichts vorbelegt, sonst ein Monat und monatlich', (tester) async {
      await newItem(tester);
      bool on(String word) => tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, word)).selected;
      await tap(tester, find.text('Hat eine Laufzeit'));
      await tap(tester, find.text('Handy'));
      expect((on('1 Monat'), on('Jeden Monat kündbar')), (true, true));
      await tap(tester, find.text('Versicherung'));
      expect((on('1 Monat'), on('Jeden Monat kündbar')), (false, false));
      expect(find.text(inYourContract), findsOneWidget);
    });

    testWidgets('Preis ändern lässt den Anker stehen', (tester) async {
      final id = await ask(tester, () => item('Strom', 7800, '2026-08-31'));
      await editor(tester, id);
      expect(find.text('78,00'), findsOneWidget);
      await tester.enterText(find.byType(TextField).last, '81');
      await tap(tester, find.text('Speichern'));
      final power = await ask(tester, () => db.moneyItem(id));
      expect((power.cents, power.anchorDay), (8100, '2026-08-31'));
      await tap(tester, find.text('Rückgängig'));
      expect((await ask(tester, () => db.moneyItem(id))).cents, 7800);
    });

    testWidgets('Frist steht sofort da und folgt der Auswahl', (tester) async {
      final id = await ask(tester, () => item('Fitnessstudio', 2990, '2026-12-01', termEnd: '2027-01-31'));
      await editor(tester, id);
      expect(find.text('Kündigen geht bis 31.\u00a0Dezember. Eine Woche früher ist sicherer.'), findsOneWidget);
      await tap(tester, find.text('14 Tage'));
      expect(find.text('Kündigen geht bis 17.\u00a0Januar. Eine Woche früher ist sicherer.'), findsOneWidget);
      await tap(tester, find.text('Andere Frist'));
      await tap(tester, find.byTooltip('Länger'));
      expect(find.text('Kündigen geht bis 16.\u00a0Januar. Eine Woche früher ist sicherer.'), findsOneWidget);
      await tap(tester, find.text('Speichern'));
      final gym = await ask(tester, () => db.moneyItem(id));
      expect((gym.noticeCount, gym.noticeUnit, gym.renewMonths), (15, NoticeUnit.days, 12));
    });

    testWidgets('Gekündigt schlägt das Ende vor, Rückgängig und der Weg zurück gehen', (tester) async {
      final id = await ask(tester, () => item('Fitnessstudio', 2990, '2026-12-01', termEnd: '2027-01-31'));
      Future<String?> end() async => (await ask(tester, () => db.moneyItem(id))).endDay;
      await editor(tester, id);
      await tap(tester, find.text('Gekündigt'));
      await tap(tester, find.descendant(of: find.byType(BottomSheet), matching: find.text('Speichern')));
      expect(await end(), '2027-01-31');
      await until(tester, () => seen(find.text('Gekündigt: Fitnessstudio')));
      await tap(tester, find.text('Rückgängig'));
      expect(await end(), isNull);

      await tester.runAsync(() async => db.endMoneyItem(await db.moneyItem(id), '2027-01-31'));
      await editor(tester, id);
      expect(find.text('Endet am 31.\u00a0Januar 2027.'), findsOneWidget);
      await tap(tester, find.text('Doch nicht gekündigt'));
      expect(await end(), isNull);
    });

    testWidgets('beendeter Posten: ein neuer Tag lässt sich trotzdem wählen', (tester) async {
      final id = await ask(tester, () => item('Zeitung', 990, '2026-01-05', termEnd: '2026-06-30', end: '2026-06-30'));
      await editor(tester, id);
      await tap(tester, find.text('Anderer Tag'));
      expect(tester.takeException(), isNull);
      expect(find.byType(DatePickerDialog), findsOneWidget);
    });

    testWidgets('löschen mit Rückgängig, ungespeichert fragt nach', (tester) async {
      final id = await ask(tester, () => item('Strom', 7800, '2026-11-28'));
      await editor(tester, id);
      await tester.enterText(find.byType(TextField).last, '81');
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Änderungen verwerfen?'), findsOneWidget);
      await tap(tester, find.text('Weiter bearbeiten'));
      await tap(tester, find.text('Posten löschen'));
      expect(await ask(tester, () => db.liveMoneyItems()), isEmpty);
      await tap(tester, find.text('Rückgängig'));
      expect((await ask(tester, () => db.liveMoneyItems())).single.cents, 7800);
    });

    testWidgets('Speichern scheitert: alles bleibt stehen', (tester) async {
      final id = await ask(tester, () => item('Strom', 7800, '2026-11-28'));
      await editor(tester, id);
      await block(tester, 'money_items', 'UPDATE');
      await tester.enterText(find.byType(TextField).last, '81');
      await tap(tester, find.text('Speichern'));
      expect(find.text(notSaved), findsOneWidget);
      expect(find.text('81'), findsOneWidget);
    });
  });

  testWidgets('Monatsbeginn gilt sofort, Rückgängig auch', (tester) async {
    await tester.runAsync(december);
    await money(tester);
    expect(find.text('Beginnt am letzten Tag'), findsOneWidget);
    await tap(tester, find.text('Mein Monat'));
    await tap(tester, find.descendant(of: find.byType(BottomSheet), matching: find.text('1.')));
    // bis 31. Dezember, das Gehalt ist dabei
    await until(tester, () => seen(find.text(leftText('2026-12-31', 2023, '2026-12-22'))));
    expect(find.text('Beginnt am 1.'), findsOneWidget);
    await tap(tester, find.text('Rückgängig'));
    await until(tester, () => seen(left(523)));
  });

  group('Zeile für „Heute“', () {
    late Deadline? next;

    Future<void> today(WidgetTester tester) async {
      next = await ask(tester, () => db.nextDeadline(now));
      await show(
        tester,
        Scaffold(
          body: StreamBuilder<void>(
            stream: db.changes,
            builder: (context, _) => FutureBuilder(
              future: db.nextDeadline(now),
              initialData: next,
              builder: (_, found) => switch (found.data) {
                null => const Text('leer'),
                final next => DeadlineRow(
                  next: next,
                  now: now,
                  onPlan: () => planDeadline(context, db, next),
                  onDismiss: () => quietDeadline(context, db, next),
                ),
              },
            ),
          ),
        ),
        find.byType(DeadlineRow),
      );
    }

    testWidgets('höchstens eine, „Nein danke“ zeigt die nächste, Rückgängig die alte', (tester) async {
      await tester.runAsync(() async {
        await item('Zeitung', 900, '2026-12-01', termEnd: '2027-02-15');
        await item('Fitnessstudio', 2990, '2026-12-01', termEnd: '2027-01-31');
      });
      await today(tester);
      expect(find.byType(DeadlineRow), findsOneWidget);
      await tap(tester, find.text('Nein danke'));
      expect(find.text('Zu dieser Frist kommt nichts mehr.'), findsOneWidget);
      await until(tester, () => seen(find.textContaining('Zeitung: Kündigen geht bis')));
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.textContaining('Fitnessstudio: Kündigen geht bis')));
    });

    testWidgets('scheitert es, bleibt die Zeile und der nächste Tipp klappt', (tester) async {
      await tester.runAsync(() => item('Fitnessstudio', 2990, '2026-12-01', termEnd: '2027-01-31'));
      await today(tester);
      await block(tester, 'tasks', 'INSERT');
      await tap(tester, find.text('Als Aufgabe anlegen'));
      expect(find.text(notSaved), findsOneWidget);
      expect(find.byType(DeadlineRow), findsOneWidget);
      await unblock(tester);
      await tap(tester, find.text('Als Aufgabe anlegen'));
      await until(tester, () => seen(find.text('leer')));
    });
  });

  group('Aussehen', () {
    Future<void> full() async {
      await december();
      await item('Fitnessstudio', 2990, '2026-12-01', termEnd: '2027-01-31');
      await item(
        'Haftpflichtversicherung mit Schlüsselschutz',
        6480,
        '2027-03-01',
        every: 12,
        termEnd: '2027-02-28',
        notice: null,
        renew: null,
      );
      await item('Internet', 3999, '2026-12-15', termEnd: '2026-09-30', renew: 0);
      await item('Zeitung', 990, '2026-12-05', termEnd: '2027-01-31', end: '2027-01-31');
      await db.addExpense(DateTime(2026, 12, 22, 9), 123456789 ~/ 100);
    }

    for (final (kind, look, scale) in [
      ('hell', Brightness.light, 1.0),
      ('dunkel', Brightness.dark, 1.0),
      ('200', Brightness.light, 2.0),
    ]) {
      testWidgets('nichts läuft über, Kontrast und Tippflächen reichen: $kind', (tester) async {
        final semantics = tester.ensureSemantics();
        final item = await ask(tester, () async {
          await full();
          return (await db.liveMoneyItems()).firstWhere((m) => m.title == 'Fitnessstudio');
        });
        Future<void> check(String name) async {
          expect(tester.takeException(), isNull, reason: name);
          await takePicture(tester, 'geld_${name}_$kind');
          await expectLater(tester, meetsGuideline(textContrastGuideline));
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        }

        final height = scale == 1 ? 5200.0 : 9000.0;
        await money(tester, look: look, scale: scale, height: height);
        await check('seite');
        now = DateTime(2026, 12, 28, 10);
        await money(tester, look: look, scale: scale, height: 2400);
        await tap(tester, find.text('Kontostand eintragen'));
        await check('stand');
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await tap(tester, find.text('Ausgabe').first);
        await tap(tester, find.text('Eintragen'));
        await check('ausgabe');
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(find.text('Mein Monat'), 300, scrollable: find.byType(Scrollable).first);
        await tap(tester, find.text('Mein Monat'));
        await check('monat');
        now = DateTime(2026, 12, 22, 10);
        await show(
          tester,
          MoneyEditor(db: db, item: item, now: now),
          find.text('Posten bearbeiten'),
          look: look,
          scale: scale,
          height: height,
        );
        await check('posten');
        final next = (await ask(tester, () => db.nextDeadline(now)))!;
        await show(
          tester,
          Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(20),
              child: DeadlineRow(next: next, now: now, onPlan: () {}, onDismiss: () {}),
            ),
          ),
          find.byType(DeadlineRow),
          look: look,
          scale: scale,
          height: 2400,
        );
        await check('frist');
        semantics.dispose();
      });
    }

    testWidgets('leer', (tester) async {
      await money(tester, height: 2400);
      await takePicture(tester, 'geld_leer_hell');
      expect(tester.takeException(), isNull);
    });
  });
}
