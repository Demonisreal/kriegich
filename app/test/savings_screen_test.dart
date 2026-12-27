import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/money.dart';
import 'package:schritt/data/receipts.dart';
import 'package:schritt/data/savings.dart';
import 'package:schritt/data/savings_tables.dart';
import 'package:schritt/features/money/item_editor.dart';
import 'package:schritt/features/money/money_screen.dart';
import 'package:schritt/features/month/photo_pick.dart' show photoChannel;
import 'package:schritt/features/savings/goal_editor.dart';
import 'package:schritt/features/savings/savings.dart';
import 'package:schritt/features/savings/savings_screen.dart';
import 'package:schritt/features/savings/wish_screen.dart';
import 'package:schritt/features/shell/camera_screen.dart' show PhotoKit;
import 'package:schritt/features/shell/suggestions.dart' show PickChip;
import 'package:schritt/src/rust/api/money.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';
import 'receipt_samples.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  late Directory dir;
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
    dir = Directory.systemTemp.createTempSync('sparen');
    db = await bareDb(dir: dir);
    await db.savePrefs(
      const SettingsCompanion(
        moneyOn: Value(true),
        savingsOn: Value(true),
        moneyStartDay: Value(31),
        savingsMonthCents: Value(76094),
      ),
    );
  });
  tearDown(() async {
    await db.close();
    dir.deleteSync(recursive: true);
  });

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

  Future<String> goal(String title, int cents, {String? photo, String? askDay, String day = '2026-12-22'}) async {
    final (:id, undo: _) = await db.addGoal(
      SaveGoalsCompanion(
        title: Value(title),
        cents: Value(cents),
        priceDay: Value(day),
        photo: Value(photo),
        askDay: Value(askDay),
      ),
    );
    return id;
  }

  Future<String> december({bool insured = false}) async {
    await item('Handy', 1499, '2026-10-23');
    await item('Strom', 7800, '2026-10-28');
    await item('Miete', 52000, '2026-10-01');
    await item('Gehalt', 180000, '2026-10-31', flow: MoneyFlow.income);
    if (insured) await item('Autoversicherung', 62000, '2026-01-01', every: 12);
    final stand = await db.addBalance(DateTime(2026, 12, 20, 12), 64000);
    await db.addExpense(DateTime(2026, 12, 21, 12), 2340);
    return stand;
  }

  Future<T> ask<T>(WidgetTester tester, Future<T> Function() query) async => (await tester.runAsync(query)) as T;
  Future<int> pot(WidgetTester tester, String id) =>
      ask(tester, () async => potOn(await db.savingsPage(now), id, calendarDay(now)));
  Future<int?> left(WidgetTester tester) => ask(tester, () async => (await db.moneyPage(now)).outlook?.euros);
  Future<SaveGoalRow> row(WidgetTester tester, String id) =>
      ask(tester, () async => (await db.select(db.saveGoals).get()).firstWhere((g) => g.id == id));

  Future<void> show(
    WidgetTester tester, {
    Widget? page,
    double scale = 1,
    double height = 7000,
    Brightness look = Brightness.light,
  }) async {
    tester.view.physicalSize = Size(1080, height);
    tester.view.devicePixelRatio = 3;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        debugShowCheckedModeBanner: false,
        theme: buildTheme(look),
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home:
            page ??
            SavingsScreen(
              db: db,
              kit: PhotoKit(waker: FakeWaker()),
              now: () => now,
            ),
      ),
    );
    await settled(tester, db);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 420)));
    await tester.tap(f);
    await settled(tester, db);
  }

  Finder chip(String word) => find.widgetWithText(PickChip, word);
  bool picked(WidgetTester tester, String word) => tester.widget<PickChip>(chip(word)).selected;

  Future<void> block(WidgetTester tester, String table, String on) => tester.runAsync(
    () => db.customStatement("CREATE TRIGGER voll BEFORE $on ON $table BEGIN SELECT RAISE(ABORT, 'voll'); END"),
  );
  Future<void> unblock(WidgetTester tester) => tester.runAsync(() => db.customStatement('DROP TRIGGER voll'));

  group('Seite', () {
    testWidgets('leer, dann ein Wunsch aus zwei Tipps mit dem Angebot, drüber zu schlafen', (tester) async {
      await tester.runAsync(december);
      await show(tester);
      expect(find.text('Noch kein Wunsch. Worauf hättest du Lust, auch wenn es noch dauert?'), findsOneWidget);
      await tap(tester, find.text('Wunsch'));
      await tap(tester, find.text('Speichern'));
      expect(find.text('Schreib noch, was du dir wünschst.'), findsOneWidget);
      await tap(tester, chip('Kopfhörer'));
      expect(find.text('Schreib noch, was es ungefähr kostet.'), findsOneWidget);
      await tap(tester, chip('100\u00a0€'));
      await tap(tester, find.text('Speichern'));
      expect(find.text('Eingetragen: Kopfhörer'), findsOneWidget);
      expect(find.text('Das ist jetzt drin.'), findsOneWidget);
      expect(find.text('Magst du ein paar Tage drüber schlafen?'), findsOneWidget);
      await tap(tester, find.text('1 Woche'));
      expect(find.text('Magst du ein paar Tage drüber schlafen?'), findsNothing);
      final saved = (await ask(tester, db.liveGoals)).single;
      expect((saved.cents, saved.priceDay, saved.askDay), (10000, '2026-12-22', '2026-12-29'));
    });

    testWidgets('Bedenkzeit um: bleiben oder gehen, beides mit Rückgängig', (tester) async {
      final id = await ask(tester, () async {
        await december();
        return goal('Kopfhörer', 15000, askDay: '2026-12-22');
      });
      await show(tester);
      await tap(tester, find.text('Nicht mehr so'));
      expect(find.text('Kopfhörer'), findsNothing);
      await tap(tester, find.text('Rückgängig'));
      await tap(tester, find.text('Ja, immer noch'));
      expect(find.text('Die Bedenkzeit ist um. Magst du es noch?'), findsNothing);
      expect((await row(tester, id)).askDay, isNull);
    });

    testWidgets('was fehlt, steht einmal da, und der Knopf führt hin', (tester) async {
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(moneyOn: Value(false)));
        await goal('Kopfhörer', 15000);
        await goal('Fahrrad', 60000);
      });
      await show(tester);
      expect(find.text(lackText[Lack.money]!), findsOneWidget);
      await tap(tester, find.text('Geld einschalten'));
      expect(find.text(lackText[Lack.balance]!), findsOneWidget);
      await tap(tester, find.text('Kontostand eintragen'));
      await tester.enterText(find.byType(TextField).first, '640');
      await tap(tester, find.text('Speichern'));
      expect(find.text(lackText[Lack.income]!), findsOneWidget);
      await tap(tester, find.text('Posten eintragen'));
      expect(find.byType(MoneyEditor), findsOneWidget);
    });

    testWidgets('alter Stand und kaputter Tag: Satz statt Datum, die Karten bleiben', (tester) async {
      await tester.runAsync(() async {
        await december();
        await goal('Kopfhörer', 15000);
      });
      now = DateTime(2027, 1, 21, 10);
      await show(tester);
      expect(find.text(lackText[Lack.oldBalance]!), findsOneWidget);
      await tester.runAsync(() => item('Kaputt', 100, '2026-02-31'));
      await settled(tester, db);
      expect(find.text(lackText[Lack.rule]!), findsOneWidget);
      expect(find.text('Kopfhörer'), findsOneWidget);
    });

    testWidgets('unlesbare Tage: der Eintrag fehlt, die Seite steht', (tester) async {
      final id = await ask(tester, () async {
        await december();
        await goal('Fahrrad', 60000);
        for (final name in ['Lampe', 'Tasche']) {
          final broken = await goal(name, 3000);
          await db.addStep(broken, now, 500, PotWay.other);
        }
        final phones = await goal('Kopfhörer', 15000);
        await db.addStep(phones, now, 4000, PotWay.other);
        await db.addStep(phones, now, 700, PotWay.other);
        await db.addStep(phones, now, -100, PotWay.transfer);
        await db.customStatement("UPDATE save_steps SET day = 'bald' WHERE cents = 700");
        await db.customStatement("UPDATE save_goals SET price_day = 'bald' WHERE title = 'Lampe'");
        await db.customStatement("UPDATE save_goals SET state = 'bought' WHERE title = 'Tasche'");
        return phones;
      });
      await show(tester);
      expect(find.text('Fahrrad'), findsOneWidget);
      expect(find.text('Schon erfüllt'), findsNothing);
      // was in ihren Töpfen liegt, geht nicht verloren
      expect(find.text('5\u00a0€ liegen noch im Topf.'), findsNWidgets(2));
      expect((await left(tester), await pot(tester, id)), (523, 4000));
      await tap(tester, find.text('Ansehen').last);
      expect(find.text('Zurückgelegt: 40\u00a0€'), findsOneWidget);
      expect(find.textContaining('7\u00a0€'), findsNothing);
    });

    testWidgets('ohne Tageswert fragt die Seite, ein Tipp genügt', (tester) async {
      await tester.runAsync(() async {
        await december(insured: true);
        await db.savePrefs(const SettingsCompanion(savingsMonthCents: Value(null)));
        await goal('Kopfhörer', 15000);
      });
      await show(tester);
      expect(find.textContaining('Bezahlbar'), findsNothing);
      await tap(tester, chip('700\u00a0€'));
      expect(find.textContaining('Bezahlbar etwa Ende\u00a0Januar.'), findsOneWidget);
      expect(find.text('Neben dem Festen gehen bei dir etwa 23\u00a0€ am Tag weg.'), findsOneWidget);
    });

    testWidgets('der Rest auf dem Konto darf null sein', (tester) async {
      await tester.runAsync(() async {
        await december();
        await goal('Kopfhörer', 15000);
      });
      await show(tester);
      await tap(tester, find.text('Ändern').last);
      await tap(tester, chip('0\u00a0€'));
      await tap(tester, find.text('Speichern'));
      expect(find.text('Mindestens 0\u00a0€ bleiben immer stehen.'), findsOneWidget);
    });

    testWidgets('ausgeschaltet bleibt nur der Schalter, Laden gescheitert hilft noch mal', (tester) async {
      await tester.runAsync(() async {
        await goal('Kopfhörer', 15000);
        await db.savePrefs(const SettingsCompanion(savingsOn: Value(false)));
      });
      await show(tester);
      expect(find.text(savingsOff), findsOneWidget);
      expect(find.text('Kopfhörer'), findsNothing);
      await tap(tester, find.byType(Switch));
      expect(find.text('Kopfhörer'), findsOneWidget);

      await tester.runAsync(() => db.customStatement('ALTER TABLE save_steps RENAME TO weg'));
      await show(tester);
      expect(find.textContaining('Das ließ sich gerade nicht laden.'), findsOneWidget);
      await tester.runAsync(() => db.customStatement('ALTER TABLE weg RENAME TO save_steps'));
      await tap(tester, find.text('Noch mal versuchen'));
      expect(find.text('Kopfhörer'), findsOneWidget);
    });

    testWidgets('TalkBack hört je Karte einen Satz', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(() async {
        await december(insured: true);
        await db.addStep(await goal('Kopfhörer', 25000), now, 4000, PotWay.other);
      });
      await show(tester);
      expect(
        find.bySemanticsLabel(
          RegExp(r'^Kopfhörer, 250 Euro, Bezahlbar etwa Ende\sJanuar\. .*, 40 Euro liegen bereit$'),
        ),
        findsOneWidget,
      );
      semantics.dispose();
    });
  });

  group('Bild', () {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    tearDown(() => messenger.setMockMethodCallHandler(photoChannel, null));

    testWidgets('aus der Galerie; ohne Speichern ist es wieder weg', (tester) async {
      messenger.setMockMethodCallHandler(photoChannel, (call) async {
        final path = (call.arguments as Map)['path'] as String;
        File(path)
          ..createSync(recursive: true)
          ..writeAsBytesSync(File('assets/heads/07.webp').readAsBytesSync());
        return '';
      });
      List<FileSystemEntity> files() => Directory('${dir.path}/photos/savings').listSync();
      await show(tester);
      await tap(tester, find.text('Wunsch'));
      await tap(tester, find.text('Aus der Galerie'));
      expect(files(), hasLength(1));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tap(tester, find.text('Verwerfen'));
      // gelöscht wird erst, wenn die Seite ganz zu ist
      await settled(tester, db);
      expect(files(), isEmpty);

      await tap(tester, find.text('Wunsch'));
      await tap(tester, chip('Fahrrad'));
      await tap(tester, chip('500\u00a0€'));
      await tap(tester, find.text('Aus der Galerie'));
      await tap(tester, find.text('Speichern'));
      final saved = (await ask(tester, db.liveGoals)).single;
      expect(File('${dir.path}/${saved.photo}').existsSync(), isTrue);
    });

    testWidgets('das Holen scheitert: ein Satz, die Eingaben bleiben', (tester) async {
      messenger.setMockMethodCallHandler(photoChannel, (_) async => throw StateError('kaputt'));
      await show(tester);
      await tap(tester, find.text('Wunsch'));
      await tap(tester, chip('Fahrrad'));
      await tap(tester, find.text('Aus der Galerie'));
      expect(find.textContaining('Das Foto ließ sich nicht übernehmen.'), findsOneWidget);
      expect(picked(tester, 'Fahrrad'), isTrue);
    });

    testWidgets('fehlt die Datei, steht „Foto machen“ da', (tester) async {
      final id = await ask(tester, () => goal('Fahrrad', 60000, photo: 'photos/savings/weg.jpg'));
      await show(
        tester,
        page: WishScreen(
          db: db,
          kit: PhotoKit(waker: FakeWaker()),
          id: id,
          now: () => now,
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('Foto machen'), findsOneWidget);
    });
  });

  group('Zurücklegen und Rausnehmen', () {
    testWidgets('vom Konto: „Übrig“ sinkt einmal, Rückgängig holt es zurück', (tester) async {
      final id = await ask(tester, () async {
        await december();
        return goal('Kopfhörer', 15000);
      });
      await show(tester);
      await tap(tester, find.text('Zurücklegen'));
      await tap(tester, find.text('Zurücklegen').last);
      expect(find.textContaining('Tipp noch einen Betrag ein'), findsOneWidget);
      await tap(tester, chip('5\u00a0€'));
      expect(find.text('Überweisen oder abheben musst du selbst.'), findsOneWidget);
      await tap(tester, find.text('Zurücklegen').last);
      expect(find.text('5\u00a0€ liegen für Kopfhörer bereit.'), findsOneWidget);
      expect(await left(tester), 518);
      await tap(tester, find.text('Rückgängig'));
      expect((await left(tester), await pot(tester, id)), (523, 0));
    });

    testWidgets('am Tag des Stands: gefragt wird nur beim Konto, vorgewählt ist „Nein“', (tester) async {
      now = DateTime(2026, 12, 20, 15);
      await tester.runAsync(() async {
        await december();
        await goal('Kopfhörer', 15000);
      });
      await show(tester);
      await tap(tester, find.text('Zurücklegen'));
      expect(picked(tester, 'Nein'), isTrue);
      await tap(tester, chip('Hatte ich bar'));
      expect(find.text('Steckt das schon im Kontostand?'), findsNothing);
      await tap(tester, chip('Vom Konto'));
      await tap(tester, chip('20\u00a0€'));
      await tap(tester, chip('Ja'));
      final before = await left(tester);
      await tap(tester, find.text('Zurücklegen').last);
      expect(await left(tester), before);
    });

    testWidgets('rausnehmen: nie mehr als drin ist, aufs Konto steigt „Übrig“', (tester) async {
      final id = await ask(tester, () async {
        await december();
        final id = await goal('Kopfhörer', 15000);
        await db.addStep(id, DateTime(2026, 12, 1, 12), 4000, PotWay.other);
        return id;
      });
      await show(tester);
      await tap(tester, find.text('Ansehen'));
      expect(find.text('40\u00a0€ liegen bereit, 110\u00a0€ fehlen noch.'), findsOneWidget);
      await tap(tester, find.text('Rausnehmen'));
      await tester.enterText(find.byType(TextField), '50');
      await tap(tester, find.text('Rausnehmen').last);
      expect(find.text('So viel ist nicht im Topf, es sind 40\u00a0€.'), findsOneWidget);
      await tap(tester, chip('Die Hälfte'));
      await tap(tester, find.text('Rausnehmen').last);
      expect(find.text('Gut, dass es da war.'), findsOneWidget);
      expect(find.text('Gebraucht: 20\u00a0€'), findsOneWidget);
      expect((await left(tester), await pot(tester, id)), (543, 2000));
    });

    testWidgets('Speichern scheitert: der Betrag bleibt, Doppeltipp trägt einmal ein', (tester) async {
      final id = await ask(tester, () => goal('Kopfhörer', 15000));
      await show(tester);
      await tap(tester, find.text('Zurücklegen'));
      await tap(tester, chip('10\u00a0€'));
      await block(tester, 'save_steps', 'INSERT');
      await tap(tester, find.text('Zurücklegen').last);
      expect(find.text(notSaved), findsOneWidget);
      expect(picked(tester, '10\u00a0€'), isTrue);
      await unblock(tester);
      await tester.tap(find.text('Zurücklegen').last);
      await tester.tap(find.text('Zurücklegen').last, warnIfMissed: false);
      await settled(tester, db);
      expect(await pot(tester, id), 1000);
    });

    testWidgets('„Geld“ zeigt die Zeile und fragt beim nächsten Stand danach', (tester) async {
      await tester.runAsync(() async {
        await december();
        final id = await goal('Kopfhörer', 15000);
        await db.addStep(id, DateTime(2026, 12, 21, 12), 3000, PotWay.account);
        await db.addStep(id, DateTime(2026, 12, 22, 9), -1000, PotWay.account);
      });
      await show(
        tester,
        page: MoneyScreen(db: db, now: () => now),
      );
      expect(find.text('20\u00a0€ hast du seitdem zurückgelegt.'), findsOneWidget);
      await tap(tester, find.text('Kontostand eintragen'));
      bool on(String title) => tester.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, title)).value;
      expect((on('Zurückgelegt: Kopfhörer'), on('Aus dem Topf: Kopfhörer')), (true, true));
      await tester.enterText(find.byType(TextField).first, '596,60');
      await tap(tester, find.widgetWithText(SwitchListTile, 'Zurückgelegt: Kopfhörer'));
      await tap(tester, find.text('Speichern'));
      expect(find.text('30\u00a0€ hast du seitdem zurückgelegt.'), findsOneWidget);

      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(savingsOn: Value(false))));
      await settled(tester, db);
      expect(find.textContaining('hast du seitdem zurückgelegt.'), findsNothing);
      await tap(tester, find.text('Kontostand eintragen'));
      expect(find.text('Zurückgelegt'), findsOneWidget);
      expect(find.textContaining('Kopfhörer'), findsNothing);
    });
  });

  group('Ansehen', () {
    Future<String> two(WidgetTester tester) => ask(tester, () async {
      await december(insured: true);
      final id = await goal('Kopfhörer', 15000);
      await goal('Fahrrad', 60000);
      await db.addStep(id, DateTime(2026, 12, 1, 12), 4000, PotWay.other);
      return id;
    });

    testWidgets('gekauft mit Topf: eine Ausgabe, „Schon erfüllt“, Rückgängig nimmt alles', (tester) async {
      final id = await two(tester);
      await show(tester);
      await tap(tester, find.text('Ansehen').first);
      await tap(tester, find.text('Habe ich gekauft'));
      expect(picked(tester, '40\u00a0€ aus dem Topf, 110\u00a0€ vom Konto'), isTrue);
      await tap(tester, find.text('Gekauft'));
      expect(find.byType(WishScreen), findsNothing);
      expect(find.text('Gekauft am 22.\u00a0Dezember, 150\u00a0€'), findsOneWidget);
      expect(await left(tester), 413);
      expect((await ask(tester, () => db.expensesFrom('2026-12-22'))).single.cents, 15000);
      await tap(tester, find.text('Rückgängig'));
      expect((await left(tester), await pot(tester, id)), (523, 4000));
      expect(find.text('Schon erfüllt'), findsNothing);
    });

    testWidgets('steht schon in „Geld“: die Frage muss beantwortet sein, dann nur verknüpft', (tester) async {
      final id = await two(tester);
      final paid = await ask(tester, () => db.addExpense(DateTime(2026, 12, 21, 18), 15000, what: 'Elektromarkt'));
      await show(tester);
      await tap(tester, find.text('Ansehen').first);
      await tap(tester, find.text('Habe ich gekauft'));
      expect(find.textContaining('„Elektromarkt“. Ist das dieselbe Zahlung?'), findsOneWidget);
      await tap(tester, find.text('Gekauft'));
      expect(find.byType(WishScreen), findsOneWidget);
      await tap(tester, chip('Ja, dieselbe'));
      await tap(tester, find.text('Gekauft'));
      expect((await row(tester, id)).spendId, paid);
      expect(await left(tester), 413);
    });

    testWidgets('„Geld“ aus: gefragt wird trotzdem, auch nach einer Zeile auf dem Bon', (tester) async {
      final id = await two(tester);
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(moneyOn: Value(false)));
        await db.enterReceipt(
          await db.addDraft(
            scan([goods('KAFFEE', 350), goods('KOPFHOERER', 15000)], date: '2026-12-21', time: '18:00'),
          ),
        );
      });
      await show(tester);
      await tap(tester, find.text('Ansehen').first);
      await tap(tester, find.text('Habe ich gekauft'));
      expect(find.textContaining('153,50\u00a0€'), findsOneWidget);
      expect(find.textContaining('darin 150,00\u00a0€. Ist das dieselbe Zahlung?'), findsOneWidget);
      await tap(tester, chip('Ja, dieselbe'));
      await tap(tester, find.text('Gekauft'));
      expect((await row(tester, id)).state, GoalState.bought);
      expect(await ask(tester, () => db.expensesFrom('2026-12-22')), isEmpty);
    });

    testWidgets('alles vom Konto: der Topf bleibt voll und die App fragt, wohin damit', (tester) async {
      final id = await two(tester);
      await show(tester);
      await tap(tester, find.text('Ansehen').first);
      await tap(tester, find.text('Habe ich gekauft'));
      await tap(tester, chip('Alles vom Konto'));
      await tap(tester, find.text('Gekauft'));
      expect(find.text('In deinem Topf liegen noch 40\u00a0€.'), findsOneWidget);
      await tap(tester, chip('Zu einem anderen Wunsch'));
      await tap(tester, find.text('Fertig'));
      expect(find.text('Gekauft: Kopfhörer. 40\u00a0€ umgelegt zu Fahrrad.'), findsOneWidget);
      expect(find.text('40\u00a0€ liegen dafür bereit.'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      expect((await pot(tester, id), await left(tester)), (4000, 523));
    });

    testWidgets('gelöscht mit „Später“: der Topf steht weiter da und lässt sich leeren', (tester) async {
      final id = await two(tester);
      await show(tester);
      await tap(tester, find.text('Ansehen').first);
      await tap(tester, find.text('Wunsch löschen'));
      await tap(tester, find.text('Später'));
      expect(find.text('Noch im Topf'), findsOneWidget);
      expect(find.text('40\u00a0€ liegen noch im Topf.'), findsOneWidget);
      expect(find.text('Kopfhörer'), findsOneWidget);
      await tap(tester, find.text('Aufs Konto'));
      await tap(tester, find.text('Fertig'));
      expect(find.text('Noch im Topf'), findsNothing);
      expect((await left(tester), await pot(tester, id)), (563, 0));
    });

    testWidgets('geschenkt bekommen, Löschen scheitert ohne Verlust', (tester) async {
      final id = await ask(tester, () => goal('Kopfhörer', 15000));
      await show(tester);
      await tap(tester, find.text('Ansehen'));
      await block(tester, 'save_goals', 'UPDATE');
      await tap(tester, find.text('Wunsch löschen'));
      expect(find.text(notSaved), findsOneWidget);
      expect(find.byType(WishScreen), findsOneWidget);
      await unblock(tester);
      await tap(tester, find.text('Habe ich geschenkt bekommen'));
      expect(find.text('Geschenkt bekommen am 22.\u00a0Dezember'), findsOneWidget);
      expect((await row(tester, id)).state, GoalState.gifted);
    });

    testWidgets('erfüllt, doch noch offen, beides mit Rückgängig', (tester) async {
      final id = await two(tester);
      await tester.runAsync(
        () async => db.buyGoal(await db.liveGoals().then((g) => g.first), now, 51000, fromPot: 4000),
      );
      await show(tester);
      await tap(tester, find.textContaining('Gekauft am'));
      await tap(tester, find.text('Doch noch offen'));
      expect(find.text('Wieder offen: Kopfhörer.'), findsOneWidget);
      expect(find.text('Habe ich gekauft'), findsOneWidget);
      expect((await left(tester), await pot(tester, id)), (523, 4000));
      await tap(tester, find.text('Rückgängig'));
      expect(find.text('Gekauft am 22.\u00a0Dezember, 510\u00a0€'), findsOneWidget);
      expect((await left(tester), await pot(tester, id)), (53, 0));
      await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
      await tap(tester, find.text('Doch noch offen'));
      await tap(tester, find.text('Habe ich geschenkt bekommen'));
      await tap(tester, find.text('Später'));
      expect((await row(tester, id)).state, GoalState.gifted);
      await tap(tester, find.textContaining('Geschenkt bekommen am'));
      await tap(tester, find.text('Doch noch offen'));
      expect((await row(tester, id)).state, GoalState.open);
    });

    testWidgets('neuer Preis rechnet gleich nach, ein alter fragt', (tester) async {
      final id = await ask(tester, () async {
        await december(insured: true);
        return goal('Kopfhörer', 15000, day: '2026-09-10');
      });
      await show(tester);
      await tap(tester, find.text('Ansehen'));
      expect(find.text('Der Preis ist vom September. Stimmt er noch?'), findsOneWidget);
      await tap(tester, find.text('Preis ändern'));
      await tester.enterText(find.byType(TextField), '180');
      await tap(tester, find.text('Speichern'));
      expect(find.textContaining('Jetzt 180\u00a0€. Bezahlbar etwa Ende\u00a0Januar.'), findsOneWidget);
      expect(find.textContaining('Stimmt er noch?'), findsNothing);
      final changed = await row(tester, id);
      expect((changed.cents, changed.priceDay), (18000, '2026-12-22'));
    });

    testWidgets('Reihenfolge ändern', (tester) async {
      await two(tester);
      await show(tester);
      await tap(tester, find.text('Ansehen').first);
      expect(find.text('Weiter nach oben'), findsNothing);
      await tap(tester, find.text('Weiter nach unten'));
      expect([for (final g in await ask(tester, db.liveGoals)) g.title], ['Fahrrad', 'Kopfhörer']);
      expect(find.text('Weiter nach oben'), findsOneWidget);
    });

    testWidgets('inzwischen woanders gelöscht', (tester) async {
      final id = await two(tester);
      await show(
        tester,
        page: WishScreen(
          db: db,
          kit: PhotoKit(waker: FakeWaker()),
          id: id,
          now: () => now,
        ),
      );
      await tester.runAsync(() => db.deleteGoal(id));
      await settled(tester, db);
      expect(find.text('Diesen Wunsch gibt es nicht mehr.'), findsOneWidget);
    });
  });

  group('Aussehen', () {
    for (final (kind, look, scale) in [
      ('hell', Brightness.light, 1.0),
      ('dunkel', Brightness.dark, 1.0),
      ('200', Brightness.light, 2.0),
    ]) {
      testWidgets('nichts läuft über, Kontrast und Tippflächen reichen: $kind', (tester) async {
        final semantics = tester.ensureSemantics();
        final id = await ask(tester, () async {
          Directory('${dir.path}/photos/savings').createSync(recursive: true);
          File('assets/heads/07.webp').copySync('${dir.path}/photos/savings/rad.jpg');
          await december(insured: true);
          final bike = await goal('Fahrrad', 60000, photo: 'photos/savings/rad.jpg', day: '2026-09-10');
          await db.changeGoal(
            bike,
            const SaveGoalsCompanion(note: Value('Rahmen 56, gern grün'), link: Value('https://example.org/rad')),
          );
          await db.addStep(bike, DateTime(2026, 12, 1, 12), 10000, PotWay.other);
          await db.addStep(bike, DateTime(2026, 12, 21, 12), 2000, PotWay.account);
          await db.addStep(bike, DateTime(2026, 12, 22, 9), -1000, PotWay.other);
          await goal('Geräuschunterdrückende Kopfhörer mit Ladeschale und langem Namen', 24999, askDay: '2026-12-20');
          final lamp = await goal('Lampe', 4000);
          await db.addStep(lamp, DateTime(2026, 12, 1, 12), 6000, PotWay.other);
          final all = await db.liveGoals();
          await db.buyGoal(all.last, DateTime(2026, 12, 19, 12), 3900, fromPot: 3900);
          return bike;
        });
        Future<void> check(String name) async {
          expect(tester.takeException(), isNull, reason: name);
          // das Foto lädt nur, wenn echte Zeit und Pumpen sich abwechseln
          for (var i = 0; i < 3; i++) {
            await settled(tester, db);
          }
          await takePicture(tester, 'sparen_${name}_$kind');
          await expectLater(tester, meetsGuideline(textContrastGuideline));
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        }

        Widget wish() => WishScreen(
          db: db,
          kit: PhotoKit(waker: FakeWaker()),
          id: id,
          now: () => now,
        );
        final height = scale == 1 ? 5400.0 : 9600.0;
        await show(tester, look: look, scale: scale, height: height);
        await check('seite');
        await show(tester, page: wish(), look: look, scale: scale, height: height);
        await check('wunsch');
        now = DateTime(2026, 12, 20, 15);
        await show(tester, page: wish(), look: look, scale: scale, height: 2400);
        for (final (word, name) in [('Habe ich gekauft', 'gekauft'), ('Zurücklegen', 'zuruecklegen')]) {
          await tester.scrollUntilVisible(find.text(word), 200, scrollable: find.byType(Scrollable).first);
          await tap(tester, find.text(word));
          await check(name);
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
        }
        now = DateTime(2026, 12, 22, 10);
        await show(
          tester,
          page: GoalEditor(
            db: db,
            kit: PhotoKit(waker: FakeWaker()),
            day: '2026-12-22',
          ),
          look: look,
          scale: scale,
          height: height,
        );
        await check('neu');
        await show(tester, look: look, scale: scale, height: height);
        await tap(tester, find.textContaining('Gekauft am'));
        expect(find.text('Doch noch offen'), findsOneWidget);
        await check('erfuellt');
        semantics.dispose();
      });
    }
  });
}
