import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/car.dart';
import 'package:schritt/data/car_tables.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/money.dart';
import 'package:schritt/data/receipts.dart';
import 'package:schritt/features/car/car.dart';
import 'package:schritt/features/car/car_screen.dart';
import 'package:schritt/features/money/item_editor.dart';
import 'package:schritt/features/money/money.dart';
import 'package:schritt/features/money/money_screen.dart';
import 'package:schritt/features/purchases/check_screen.dart';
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
    await db.savePrefs(const SettingsCompanion(moneyOn: Value(true), carOn: Value(true)));
  });
  tearDown(() => db.close());

  Future<Undo> put(
    CarEntry kind,
    DateTime at, {
    int? cents,
    int? km,
    int? ml,
    bool full = true,
    bool gap = false,
    String what = '',
  }) => db.putCarEntry(
    CarLogCompanion(
      kind: Value(kind),
      cents: Value(cents),
      km: Value(km),
      ml: Value(ml),
      full: Value(full && kind == CarEntry.fuel),
      gap: Value(gap),
      what: Value(what),
    ),
    at: at,
    spendName: entryNames[kind]!,
  );

  Future<String> cost(String title, int cents, String anchor, {String? termEnd, String? carId}) => db.saveMoneyItem(
    MoneyItemsCompanion(
      title: Value(title),
      flow: const Value(MoneyFlow.cost),
      cents: Value(cents),
      everyMonths: const Value(12),
      anchorDay: Value(anchor),
      termEnd: Value(termEnd),
      noticeCount: Value(termEnd == null ? null : 1),
      noticeUnit: Value(termEnd == null ? null : NoticeUnit.months),
      renewMonths: Value(termEnd == null ? null : 12),
      carId: Value(carId),
    ),
  );

  Future<void> golf() async {
    await db.changeCar(
      const CarsCompanion(
        title: Value('Golf'),
        fuel: Value(CarFuel.e5),
        inspection: Value('2027-03'),
        serviceKm: Value(45000),
        seasonTires: Value(true),
        winterOn: Value(true),
      ),
    );
    final car = (await db.carNow()).id;
    await cost('Autoversicherung', 62000, '2026-01-01', termEnd: '2026-12-31', carId: car);
    await cost('Kfz-Steuer', 14800, '2026-03-15', carId: car);
    await put(CarEntry.tires, DateTime(2025, 10, 20, 12), cents: 40000);
    await put(CarEntry.inspection, DateTime(2026, 6, 2, 12), cents: 15000);
    await put(CarEntry.repair, DateTime(2026, 9, 10, 12), cents: 24000, what: 'Bremsen');
    await put(CarEntry.fuel, DateTime(2026, 10, 3, 12), cents: 7196, km: 41000, ml: 40000);
    await put(CarEntry.fuel, DateTime(2026, 10, 20, 12), cents: 2699, km: 41350, ml: 15000, full: false);
    await put(CarEntry.fuel, DateTime(2026, 11, 8, 12), cents: 6117, km: 41700, ml: 34000);
    await put(CarEntry.fuel, DateTime(2026, 11, 28, 12), cents: 6836, km: 42400, ml: 38000, gap: true);
    await put(CarEntry.fuel, DateTime(2026, 12, 19, 12), cents: 6608, km: 43000, ml: 40200);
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
    await tester.tap(f);
    await settle(tester);
  }

  Future<T> ask<T>(WidgetTester tester, Future<T> Function() query) async => (await tester.runAsync(query)) as T;

  Future<void> show(
    WidgetTester tester,
    Widget page,
    Finder ready, {
    double scale = 1,
    double height = 7200,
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
        home: page,
      ),
    );
    await until(tester, () => seen(ready));
    await settle(tester);
  }

  Future<void> car(WidgetTester tester, {double scale = 1, double height = 7200, Brightness look = Brightness.light}) =>
      show(
        tester,
        CarScreen(db: db, now: () => now),
        find.text('Getankt'),
        scale: scale,
        height: height,
        look: look,
      );

  Future<List<CarLogRow>> log(WidgetTester tester) => ask(tester, () async => db.carLogOf((await db.carNow()).id));

  Finder field(String label) => find.descendant(
    of: find.byWidgetPredicate((w) => w is Semantics && w.properties.label == label),
    matching: find.byType(TextField),
  );

  Future<void> block(WidgetTester tester, String table, String on) => tester.runAsync(
    () => db.customStatement("CREATE TRIGGER voll BEFORE $on ON $table BEGIN SELECT RAISE(ABORT, 'voll'); END"),
  );
  Future<void> unblock(WidgetTester tester) => tester.runAsync(() => db.customStatement('DROP TRIGGER voll'));

  group('Seite', () {
    testWidgets('Beispiel: Monat, Verbrauch, was ansteht, zuletzt', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(golf);
      await car(tester);
      expect(find.text('Golf, Super'), findsWidgets);
      expect(find.text('Dein Auto kostet etwa 185\u00a0€ im Monat.'), findsOneWidget);
      expect(find.text('Etwa 24\u00a0Cent je Kilometer. Ohne den Wertverlust.'), findsOneWidget);
      expect(find.text('Etwa 6,9\u00a0Liter auf 100\u00a0km.'), findsOneWidget);
      expect(find.text('Letzte Strecke: 6,7\u00a0Liter auf 100\u00a0km'), findsOneWidget);
      expect(find.text('bis Ende März 2027'), findsNWidgets(2));
      expect(find.text('etwa Anfang März'), findsNWidgets(2));
      expect(find.text('kündbar bis 30.\u00a0November'), findsOneWidget);
      expect(find.text('Winterreifen sind drauf'), findsNWidgets(2));
      expect(
        find.bySemanticsLabel('Getankt, 40,20 Liter, 66 Euro 8, 19.\u00a0Dezember, 43.000 Kilometer'),
        findsOneWidget,
      );
      expect(find.text('Werkstatt, Bremsen'), findsNothing);
      await tap(tester, find.text('Alle zeigen'));
      expect(find.text('Werkstatt, Bremsen'), findsOneWidget);
      expect(find.text('52\u00a0€'), findsNothing);
      await tap(tester, find.text('Woraus besteht das?'));
      for (final sum in ['52\u00a0€', '12\u00a0€', '88\u00a0€', '20\u00a0€', '6\u00a0€', '8\u00a0€']) {
        expect(find.text(sum), findsOneWidget, reason: sum);
      }
      semantics.dispose();
    });

    testWidgets('leer: ein Satz und was man eintragen kann', (tester) async {
      await car(tester);
      expect(find.text('Noch nichts eingetragen. Die nächste Tankfüllung reicht für den Anfang.'), findsOneWidget);
      expect(find.text('Trag ein, was du gerade weißt. Alles geht auch später.'), findsOneWidget);
      expect(find.text('Eintragen'), findsNWidgets(5));
      for (final heading in ['Im Monat', 'Verbrauch', 'Steht an', 'Zuletzt']) {
        expect(find.text(heading), findsNothing);
      }
    });

    testWidgets('wenig eingetragen: Festes steht da, der Verbrauch wartet', (tester) async {
      await tester.runAsync(() async {
        await put(CarEntry.fuel, DateTime(2026, 12, 19, 12), km: 43000, ml: 40200);
        final id = (await db.carNow()).id;
        await cost('Autoversicherung', 62000, '2026-01-01', carId: id);
        await cost('Kfz-Steuer', 14800, '2026-03-15', carId: id);
      });
      await car(tester);
      expect(
        find.text('Festes: etwa 64\u00a0€ im Monat. Tanken kommt dazu, sobald etwa zwei Monate eingetragen sind.'),
        findsOneWidget,
      );
      expect(find.text('Den Verbrauch weiß ich, wenn du zweimal vollgetankt hast.'), findsOneWidget);
      expect(find.text('Bei einer Füllung fehlt der Betrag, sie zählt nicht mit.'), findsOneWidget);
      expect(find.text('Frist fehlt noch'), findsOneWidget);
    });

    testWidgets('zweimal voll, aber erst 200 km: es fehlen Kilometer', (tester) async {
      await tester.runAsync(() async {
        await put(CarEntry.fuel, DateTime(2026, 12, 10, 12), cents: 6000, km: 43000, ml: 40000);
        await put(CarEntry.fuel, DateTime(2026, 12, 19, 12), cents: 2500, km: 43200, ml: 14000);
      });
      await car(tester);
      expect(find.text('Letzte Strecke: 7,0\u00a0Liter auf 100\u00a0km'), findsOneWidget);
      expect(find.text('Für den Schnitt fehlen noch ein paar Kilometer.'), findsOneWidget);
      expect(find.textContaining('zweimal vollgetankt'), findsNothing);
    });

    testWidgets('der Service ist schon vorbei: nicht „bald“', (tester) async {
      await tester.runAsync(() => db.changeCar(const CarsCompanion(serviceDay: Value('2026-10-15'))));
      await car(tester);
      expect(find.text('war etwa Mitte Oktober dran'), findsNWidgets(2));
      expect(find.textContaining('bald'), findsNothing);
    });

    testWidgets('ein Eintrag mit unlesbarem Tag fehlt, die Seite steht', (tester) async {
      await tester.runAsync(() async {
        await golf();
        await db.customStatement("UPDATE car_log SET day = 'bald' WHERE kind = 'repair'");
      });
      await car(tester);
      expect(find.text('Zuletzt'), findsOneWidget);
      expect(find.textContaining('Bremsen'), findsNothing);
      expect(find.text('Das ließ sich gerade nicht ausrechnen.'), findsNothing);
    });

    testWidgets('Regel gescheitert: ein Satz, die Listen bleiben', (tester) async {
      await tester.runAsync(() async {
        await golf();
        await db.customStatement("UPDATE money_items SET anchor_day = '2026-13-01'");
      });
      await car(tester);
      expect(find.text('Das ließ sich gerade nicht ausrechnen.'), findsOneWidget);
      expect(find.text('Zuletzt'), findsOneWidget);
    });

    testWidgets('Laden gescheitert, noch mal versuchen hilft', (tester) async {
      await tester.runAsync(() => db.customStatement('ALTER TABLE car_log RENAME TO weg'));
      await tester.runAsync(() => db.customStatement("INSERT INTO cars (id, updated_at) VALUES ('a', '2026-12-01')"));
      await show(tester, CarScreen(db: db, now: () => now), find.text('Noch mal versuchen'));
      await tester.runAsync(() => db.customStatement('ALTER TABLE weg RENAME TO car_log'));
      await tap(tester, find.text('Noch mal versuchen'));
      await until(tester, () => seen(find.text('Getankt')));
    });

    testWidgets('ausgeschaltet bleibt nur der Schalter', (tester) async {
      await tester.runAsync(() async {
        await golf();
        await db.savePrefs(const SettingsCompanion(carOn: Value(false)));
      });
      await show(tester, CarScreen(db: db, now: () => now), find.text(carOff));
      expect(find.text('Getankt'), findsNothing);
      await tap(tester, find.byType(Switch));
      await until(tester, () => seen(find.text('Im Monat')));
    });

    testWidgets('Reifenfrage im Oktober, ein Tipp beantwortet sie', (tester) async {
      now = DateTime(2026, 10, 5, 10);
      await tester.runAsync(() => db.changeCar(const CarsCompanion(seasonTires: Value(true), winterOn: Value(false))));
      await car(tester);
      expect(find.text('Die Nächte werden kalt. Sind die Winterreifen drauf?'), findsOneWidget);
      await tap(tester, find.text('Sind drauf'));
      expect(find.textContaining('Die Nächte werden kalt'), findsNothing);
      expect((await ask(tester, db.carNow)).winterOn, true);
    });

    testWidgets('altes Auto: seine Einträge bleiben lesbar', (tester) async {
      await tester.runAsync(golf);
      await car(tester);
      await tap(tester, find.text('Name und Kraftstoff'));
      await tap(tester, find.text('Ich habe es nicht mehr'));
      await until(tester, () => seen(find.text('Früher: Golf')));
      expect(find.text('Zuletzt'), findsNothing);
      await tap(tester, find.text('Früher: Golf'));
      expect(find.text('Getankt, 40,20\u00a0l'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.text('Zuletzt')));
    });
  });

  group('Getankt', () {
    testWidgets('nur der Betrag: eingetragen, in „Geld“ einmal, Rückgängig nimmt beides weg', (tester) async {
      await car(tester);
      await tap(tester, find.text('Getankt'));
      await tap(tester, find.widgetWithText(PickChip, '60\u00a0€'));
      await tap(tester, find.text('Eintragen').last);
      await until(tester, () => seen(find.text('Eingetragen: 60,00\u00a0€')));
      final entry = (await log(tester)).single;
      expect((entry.cents, entry.full, entry.day, entry.km, entry.ml), (6000, true, '2026-12-22', null, null));
      expect((await ask(tester, () => db.expensesFrom(''))).single.cents, 6000);
      await tap(tester, find.text('Rückgängig'));
      expect(await ask(tester, () => db.expensesFrom('')), isEmpty);
      expect(await log(tester), isEmpty);
    });

    testWidgets('Preis je Liter: die Liter rechnet die App', (tester) async {
      final semantics = tester.ensureSemantics();
      await car(tester);
      await tap(tester, find.text('Getankt'));
      await tester.enterText(field('Betrag in Euro'), '62,39');
      await tap(tester, find.text('Preis je Liter'));
      await tester.enterText(field('Preis je Liter in Euro'), '1,799');
      await tester.pump();
      expect(find.text('Das sind 34,68\u00a0Liter.'), findsOneWidget);
      await tester.enterText(field('Kilometerstand in Kilometern'), '42.400');
      await tap(tester, find.text('Eintragen').last);
      final entry = (await log(tester)).single;
      expect((entry.ml, entry.km), (34680, 42400));
      semantics.dispose();
    });

    test('Punkte im Kilometerstand sind nur Tausenderpunkte', () {
      for (final (typed, km) in [
        ('42400', 42400),
        ('42.400', 42400),
        ('1.042.400', 1042400),
        ('42400.5', null),
        ('42.5', null),
        ('4240.0', null),
        ('.400', null),
        ('42..400', null),
        ('', null),
      ]) {
        expect(parseKm(typed), km, reason: typed);
      }
    });

    testWidgets('leere Felder sagen ihre Einheit und zeigen keinen Wert', (tester) async {
      await car(tester);
      await tap(tester, find.text('Getankt'));
      double shown(String unit) => tester
          .widget<AnimatedOpacity>(find.ancestor(of: find.text(unit), matching: find.byType(AnimatedOpacity)).first)
          .opacity;
      expect((shown('l'), shown('km')), (1, 1));
      expect(find.text('34,68'), findsNothing);
      await tap(tester, find.text('Preis je Liter'));
      expect(shown('€ je Liter'), 1);
      expect(find.text('1,799'), findsNothing);
    });

    testWidgets('vertippter Kilometerstand: gefragt wird mit Tag, der falsche geht weg', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(() => put(CarEntry.fuel, DateTime(2026, 11, 28, 12), cents: 6000, km: 424000, ml: 38000));
      await car(tester);
      await tap(tester, find.text('Getankt').first);
      await tester.enterText(field('Betrag in Euro'), '50');
      await tester.enterText(field('Kilometerstand in Kilometern'), '43000');
      await tester.pump();
      expect(find.text('Welcher Stand stimmt?'), findsOneWidget);
      expect(find.text('424.000\u00a0km vom 28.\u00a0November'), findsOneWidget);
      await tap(tester, find.text('43.000\u00a0km von heute'));
      await tap(tester, find.text('Eintragen').last);
      final rows = await log(tester);
      expect(rows.map((l) => (l.km, l.cents)), [(43000, 5000), (null, 6000)]);
      semantics.dispose();
    });

    testWidgets('sehr wenig Verbrauch: fehlt davor eine Füllung?', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(golf);
      now = DateTime(2027, 1, 20, 10);
      await car(tester);
      await tap(tester, find.text('Getankt').first);
      await tester.enterText(field('Betrag in Euro'), '50');
      await tester.enterText(field('Menge in Litern'), '30');
      await tester.enterText(field('Kilometerstand in Kilometern'), '44000');
      await tester.pump();
      expect(find.textContaining('Fehlt davor eine Füllung?'), findsOneWidget);
      await tap(tester, find.text('Ja, eine fehlt'));
      await tap(tester, find.text('Eintragen').last);
      expect((await log(tester)).first.gap, true);
      semantics.dispose();
    });

    testWidgets('dieselbe Zahlung: „Ja“ verknüpft, die Ausgabe bleibt eine', (tester) async {
      final semantics = tester.ensureSemantics();
      final id = await ask(tester, () => db.addExpense(DateTime(2026, 12, 21, 12), 6239, what: 'Einkauf'));
      await car(tester);
      await tap(tester, find.text('Getankt'));
      await tester.enterText(field('Betrag in Euro'), '62,39');
      await until(tester, () => seen(find.textContaining('Ist das dieselbe Zahlung?')));
      expect(find.textContaining('In „Geld“ stehen schon 62,39\u00a0€ vom 21.\u00a0Dezember'), findsOneWidget);
      await tap(tester, find.text('Ja, dieselbe'));
      await tap(tester, find.text('Eintragen').last);
      expect((await log(tester)).single.spendId, id);
      expect(await ask(tester, () => db.expensesFrom('')), hasLength(1));
      semantics.dispose();
    });

    testWidgets('Bon mit Kaffee zuerst: gefragt wird nach dem ganzen Bon und der Zeile darin', (tester) async {
      final semantics = tester.ensureSemantics();
      final receipt = await ask(tester, () async {
        await db.addBalance(DateTime(2026, 12, 20, 12), 50000);
        final draft = await db.addDraft(
          scan([goods('SUPER', 6239), goods('KAFFEE', 250)], date: '2026-12-21', shop: 'Tankstelle'),
          at: now,
        );
        return (await db.enterReceipt(draft)).id;
      });
      await car(tester);
      await tap(tester, find.text('Getankt'));
      await tester.enterText(field('Betrag in Euro'), '62,39');
      await until(tester, () => seen(find.textContaining('dieselbe Zahlung?')));
      expect(
        find.text(
          'In „Geld“ stehen schon 64,89\u00a0€ vom 21.\u00a0Dezember, „Tankstelle“, darin 62,39\u00a0€. '
          'Ist das dieselbe Zahlung?',
        ),
        findsOneWidget,
      );
      await tap(tester, find.text('Ja, dieselbe'));
      await tap(tester, find.text('Eintragen').last);
      expect((await log(tester)).single.spendId, receipt);
      expect(await ask(tester, () => db.expensesFrom('')), isEmpty);
      expect((await ask(tester, () => db.moneyPage(now))).outlook?.euros, 435);
      semantics.dispose();
    });

    testWidgets('ändern und löschen über die Zeile', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(() => put(CarEntry.fuel, DateTime(2026, 12, 19, 12), cents: 6608, km: 43000, ml: 40200));
      await car(tester);
      await tap(tester, find.text('Getankt, 40,20\u00a0l'));
      await tester.enterText(field('Betrag in Euro'), '70');
      await tap(tester, find.text('Speichern'));
      expect((await ask(tester, () => db.expensesFrom(''))).single.cents, 7000);
      expect((await log(tester)).single.ml, 40200);
      await tap(tester, find.text('Getankt, 40,20\u00a0l'));
      await tap(tester, find.text('Eintrag löschen'));
      expect(await log(tester), isEmpty);
      expect(await ask(tester, () => db.expensesFrom('')), isEmpty);
      semantics.dispose();
    });

    testWidgets('leer, Speichern scheitert, zweiter Versuch, doppelt getippt', (tester) async {
      final semantics = tester.ensureSemantics();
      await car(tester);
      await tap(tester, find.text('Getankt'));
      await tap(tester, find.text('Eintragen').last);
      expect(find.text(amountMissing), findsOneWidget);
      await tester.enterText(field('Betrag in Euro'), '50');
      await block(tester, 'car_log', 'INSERT');
      await tap(tester, find.text('Eintragen').last);
      expect(find.text(notSaved), findsOneWidget);
      expect(await ask(tester, () => db.expensesFrom('')), isEmpty, reason: 'beides oder nichts');
      await unblock(tester);
      final add = tester
          .widget<ButtonStyleButton>(
            find.ancestor(of: find.text('Eintragen').last, matching: find.byWidgetPredicate((w) => w is FilledButton)),
          )
          .onPressed!;
      add();
      add();
      await settle(tester);
      expect(await log(tester), hasLength(1));
      semantics.dispose();
    });
  });

  group('Etwas anderes', () {
    testWidgets('TÜV: Kosten und die neue Plakette in einem', (tester) async {
      final semantics = tester.ensureSemantics();
      now = DateTime(2027, 2, 10, 10);
      await tester.runAsync(() => db.changeCar(const CarsCompanion(inspection: Value('2027-03'))));
      await car(tester);
      await tap(tester, find.text('Etwas anderes'));
      await tap(tester, find.text('Eintragen').last);
      expect(find.text('Tipp noch an, was es war.'), findsOneWidget);
      await tap(tester, find.widgetWithText(PickChip, 'TÜV'));
      expect(find.widgetWithText(PickChip, 'Februar 2029'), findsOneWidget);
      await tester.enterText(field('Betrag in Euro'), '150');
      await tester.pump();
      expect(find.text('Wie lange hält das etwa?'), findsOneWidget);
      await tap(tester, find.text('Eintragen').last);
      expect((await ask(tester, db.carNow)).inspection, '2029-02');
      expect((await ask(tester, () => db.expensesFrom(''))).single.what, 'TÜV');
      await tap(tester, find.text('Rückgängig'));
      expect((await ask(tester, db.carNow)).inspection, '2027-03');
      semantics.dispose();
    });

    for (final logged in [true, false]) {
      testWidgets('TÜV nachgetragen, ${logged ? 'ein neuerer steht da' : 'die Plakette ist neuer'}: sie bleibt', (
        tester,
      ) async {
        await tester.runAsync(() async {
          await db.changeCar(CarsCompanion(inspection: Value(logged ? null : '2027-03')));
          if (logged) await put(CarEntry.inspection, DateTime(2025, 3, 10, 12));
        });
        final was = (await ask(tester, db.carNow)).inspection;
        await car(tester);
        await tap(tester, find.text('Etwas anderes'));
        await tap(tester, find.widgetWithText(PickChip, 'TÜV').last);
        expect(find.text('Was steht jetzt auf der Plakette?'), findsOneWidget);
        await tap(tester, find.text('Anderer Tag'));
        await tap(tester, find.byIcon(Icons.edit_outlined));
        await tester.enterText(find.byType(TextField).last, '12/15/2024');
        await tap(tester, find.text('OK'));
        expect(find.text('Was steht jetzt auf der Plakette?'), findsNothing);
        await tap(tester, find.text('Eintragen').last);
        expect((await log(tester)).last.day, '2024-12-15');
        expect((await ask(tester, db.carNow)).inspection, was);
        expect(await ask(tester, () => db.nextCarAsk(now)), isNull);
      });
    }

    for (final (name, day, touch, kept) in [
      ('von heute, nichts angetippt: der alte Termin ist erledigt', null, false, false),
      ('nachgetragen, nichts angetippt: der Termin bleibt', '06/01/2026', false, true),
      ('nachgetragen und „später“ angetippt: der Termin geht', '06/01/2026', true, false),
    ]) {
      testWidgets('Service $name', (tester) async {
        await tester.runAsync(
          () => db.changeCar(const CarsCompanion(serviceDay: Value('2027-06-01'), serviceKm: Value(58000))),
        );
        await car(tester);
        await tap(tester, find.text('Etwas anderes'));
        await tap(tester, find.widgetWithText(PickChip, 'Service'));
        if (day != null) {
          await tap(tester, find.text('Anderer Tag').last);
          await tap(tester, find.byIcon(Icons.edit_outlined));
          await tester.enterText(find.byType(TextField).last, day);
          await tap(tester, find.text('OK'));
        }
        if (touch) await tap(tester, find.text('Steht im Serviceheft, später'));
        await tap(tester, find.text('Eintragen').last);
        final saved = await ask(tester, db.carNow);
        expect((saved.serviceDay, saved.serviceKm), kept ? ('2027-06-01', 58000) : (null, null));
      });
    }

    testWidgets('nächster Service bei 42.5: nachgefragt statt still geleert', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(() => db.changeCar(const CarsCompanion(serviceKm: Value(58000))));
      await car(tester);
      await tap(tester, find.text('Service').last);
      await tester.enterText(field('Nächster Service bei in Kilometern'), '42.5');
      await tap(tester, find.text('Speichern'));
      expect(find.text(kmUnclear), findsOneWidget);
      expect((await ask(tester, db.carNow)).serviceKm, 58000);
      await tester.enterText(field('Nächster Service bei in Kilometern'), '60.000');
      await tap(tester, find.text('Speichern'));
      expect((await ask(tester, db.carNow)).serviceKm, 60000);
      semantics.dispose();
    });

    testWidgets('Service nachgetragen, ein neuerer steht da: keine Frage, der Termin bleibt', (tester) async {
      await tester.runAsync(() async {
        await put(CarEntry.service, DateTime(2026, 12, 22, 9));
        await db.changeCar(const CarsCompanion(serviceDay: Value('2027-12-22')));
      });
      await car(tester);
      await tap(tester, find.text('Etwas anderes'));
      await tap(tester, find.widgetWithText(PickChip, 'Service'));
      await tap(tester, find.text('Gestern'));
      expect(find.text('Wann ist der nächste?'), findsNothing);
      await tap(tester, find.text('Eintragen').last);
      expect((await ask(tester, db.carNow)).serviceDay, '2027-12-22');
    });

    testWidgets('Service ohne Betrag, der nächste in 15.000 km', (tester) async {
      await tester.runAsync(golf);
      await car(tester);
      await tap(tester, find.text('Etwas anderes'));
      await tap(tester, find.widgetWithText(PickChip, 'Service'));
      await tap(tester, find.widgetWithText(PickChip, 'In einem Jahr'));
      await tap(tester, find.widgetWithText(PickChip, 'In 15.000\u00a0km'));
      await tap(tester, find.text('Eintragen').last);
      final now = await ask(tester, db.carNow);
      expect((now.serviceDay, now.serviceKm), ('2027-12-22', 58000));
      expect((await log(tester)).first.cents, isNull);
    });
  });

  group('Mit „Geld“', () {
    testWidgets('Versicherung aus „Geld“ nehmen', (tester) async {
      await tester.runAsync(() async {
        await cost('Autoversicherung', 62000, '2026-01-01');
        await cost('Miete', 52000, '2026-01-01');
      });
      await car(tester);
      await tap(tester, find.text('Versicherung und Steuer'));
      expect(find.textContaining('Miete aus'), findsNothing);
      expect(find.text('Aus „Geld“ nehmen'), findsOneWidget);
      await tap(tester, find.text('Autoversicherung'));
      await until(tester, () => seen(find.text('Im Monat')));
      expect((await ask(tester, db.liveMoneyItems)).first.carId, isNotNull);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => !seen(find.text('Im Monat')));
    });

    testWidgets('neue Versicherung: ein Tipp füllt Laufzeit und Frist', (tester) async {
      final semantics = tester.ensureSemantics();
      await car(tester);
      await tap(tester, find.text('Versicherung und Steuer'));
      await tap(tester, find.text('Versicherung eintragen'));
      expect(find.byType(MoneyEditor), findsOneWidget);
      await tap(tester, find.text('Ja, bis 31. Dezember'));
      expect(find.text('Schau zur Sicherheit in deinen Vertrag.'), findsOneWidget);
      await tester.enterText(field('Betrag in Euro'), '620');
      await tap(tester, find.text('Am 1.'));
      await tap(tester, find.text('Speichern'));
      final item = (await ask(tester, db.liveMoneyItems)).single;
      expect(
        (item.title, item.everyMonths, item.termEnd, item.noticeCount, item.noticeUnit, item.renewMonths),
        ('Autoversicherung', 12, '2026-12-31', 1, NoticeUnit.months, 12),
      );
      expect(item.carId, (await ask(tester, db.carNow)).id);
      await until(tester, () => seen(find.text('kündbar bis 30.\u00a0November')));
      semantics.dispose();
    });

    testWidgets('Ausgabe nach dem Auto-Eintrag: „Ja“ ersetzt sie, „Übrig“ bleibt', (tester) async {
      await tester.runAsync(() async {
        await db.addBalance(DateTime(2026, 12, 20, 12), 50000);
        await put(CarEntry.fuel, DateTime(2026, 12, 21, 12), cents: 6239);
      });
      await show(tester, MoneyScreen(db: db, now: () => now), find.text('Ausgabe'));
      Future<int?> left() => ask(tester, () async => (await db.moneyPage(now)).outlook?.euros);
      expect(await left(), 437);
      await tap(tester, find.text('Ausgabe'));
      await tester.enterText(find.byType(TextField).first, '62,39');
      await until(tester, () => seen(find.textContaining('Beim Auto stehen schon 62,39\u00a0€')));
      await tap(tester, find.text('Ja, dieselbe'));
      await tap(tester, find.text('Eintragen'));
      expect(await left(), 437);
      final spend = (await ask(tester, () => db.expensesFrom(''))).single;
      expect((await log(tester)).single.spendId, spend.id);
      await tap(tester, find.text('Rückgängig'));
      expect(await left(), 437);
    });

    // Stand, was davor und danach eingetragen wurde, und was am Ende übrig sein muss
    for (final (name, stand, whole) in [
      ('der Stand ist älter', DateTime(2026, 12, 20, 12), 50000 - 7989),
      ('der Stand liegt nach beiden', DateTime(2026, 12, 22, 9), 50000),
      ('der Stand liegt dazwischen', DateTime(2026, 12, 21, 15), 50000),
    ]) {
      testWidgets('Tanken und Waschen, dann der Bon mit Kaffee: $name', (tester) async {
        Future<int> exact() => ask(tester, () async {
          final page = await db.moneyPage(now);
          final cents = page.spent.fold(page.stand!.cents, (sum, s) => sum - s.cents);
          expect(page.outlook?.euros, cents ~/ 100);
          return cents;
        });
        final id = await ask(tester, () async {
          await put(CarEntry.fuel, DateTime(2026, 12, 21, 12), cents: 6239);
          await put(CarEntry.wash, DateTime(2026, 12, 21, 18), cents: 1500);
          await db.addBalance(stand, 50000);
          return db.addDraft(
            scan(
              [goods('KAFFEE', 250), goods('WASCHEN', 1500), goods('SUPER', 6239)],
              date: '2026-12-21',
              time: '11:40',
            ),
            at: now,
          );
        });
        final before = await exact();
        Done? done;
        await show(
          tester,
          Builder(
            builder: (context) => TextButton(
              onPressed: () async => done = await Navigator.push(
                context,
                MaterialPageRoute<Done>(
                  builder: (_) => CheckScreen(db: db, draftId: id, now: () => now),
                ),
              ),
              child: const Text('auf'),
            ),
          ),
          find.text('auf'),
        );
        await tap(tester, find.text('auf'));
        await until(tester, () => seen(find.textContaining('dieselbe Zahlung?')));
        final asked = tester.widget<Text>(find.textContaining('dieselbe Zahlung?')).data;
        await tap(tester, find.text('Ja, dieselbe'));
        await tap(tester, find.text('Eintragen'));
        await until(tester, () => done != null);
        expect(await exact(), whole);
        expect(await ask(tester, () => db.expensesFrom('')), isEmpty);
        final receipt = (await ask(tester, db.liveReceipts)).single.id;
        expect([for (final l in await log(tester)) l.spendId], [receipt, receipt]);
        await tester.runAsync(() => done!.undo());
        expect(await exact(), before);
        expect(await ask(tester, () => db.expensesFrom('')), hasLength(2));
        expect(
          asked,
          'Beim Auto stehen schon 15,00\u00a0€ und 62,39\u00a0€ vom 21.\u00a0Dezember. Ist das zusammen dieselbe Zahlung?',
        );
      });
    }

    testWidgets('„Gestern“ kommt mit zu den Litern, doppelt getippt öffnet ein Blatt', (tester) async {
      await show(tester, MoneyScreen(db: db, now: () => now), find.text('Ausgabe'));
      await tap(tester, find.text('Ausgabe'));
      await tester.enterText(find.byType(TextField).first, '50');
      await tap(tester, find.text('Gestern'));
      await tap(tester, find.text('Tanken'));
      final more = tester
          .widget<ButtonStyleButton>(
            find.ancestor(
              of: find.text('Mit Litern eintragen'),
              matching: find.byWidgetPredicate((w) => w is TextButton),
            ),
          )
          .onPressed!;
      more();
      more();
      await settle(tester);
      expect(find.text('Voll getankt?'), findsOneWidget);
      await tap(tester, find.text('Eintragen').last);
      final entry = (await log(tester)).single;
      expect((entry.day, entry.cents), ('2026-12-21', 5000));
      expect((await ask(tester, () => db.expensesFrom(''))).single.day, '2026-12-21');
    });

    testWidgets('„Tanken“ in „Geld“ führt zu den Litern, nur bei eingeschaltetem Auto', (tester) async {
      await show(tester, MoneyScreen(db: db, now: () => now), find.text('Ausgabe'));
      await tap(tester, find.text('Ausgabe'));
      expect(find.text('Mit Litern eintragen'), findsNothing);
      await tester.enterText(find.byType(TextField).first, '50');
      await tap(tester, find.text('Tanken'));
      await tap(tester, find.text('Mit Litern eintragen'));
      expect(find.text('Voll getankt?'), findsOneWidget);
      await tap(tester, find.text('Eintragen').last);
      expect((await log(tester)).single.cents, 5000);
      expect(find.text('Bar Bezahltes musst du nicht eintragen.'), findsNothing);
      expect(await ask(tester, () => db.expensesFrom('')), hasLength(1));
    });
  });

  group('Bilder', () {
    for (final (name, look, scale) in [
      ('hell', Brightness.light, 1.0),
      ('dunkel', Brightness.dark, 1.0),
      ('gross', Brightness.light, 2.0),
    ]) {
      testWidgets('nichts läuft über, $name', (tester) async {
        await tester.runAsync(golf);
        await tester.runAsync(
          () => db.changeCar(const CarsCompanion(title: Value('Der alte Kombi mit dem Dachträger und Anhänger'))),
        );
        await car(tester, look: look, scale: scale, height: scale == 1 ? 5400 : 9600);
        await tap(tester, find.text('Woraus besteht das?'));
        await takePicture(tester, 'auto-$name');
        await tester.drag(find.byType(CustomScrollView), const Offset(0, 9000));
        await tester.pumpAndSettle();
        await tap(tester, find.text('Getankt').first);
        await takePicture(tester, 'auto-getankt-$name');
      });
    }

    testWidgets('langer Postenname bei doppelter Schrift', (tester) async {
      const insurance = 'Haftpflichtversicherungsbeitragszahlung GmbH';
      await tester.runAsync(() => cost(insurance, 62000, '2026-01-01'));
      await car(tester, scale: 2, height: 4800);
      await tap(tester, find.text('Versicherung und Steuer'));
      expect(find.text('Aus „Geld“ nehmen'), findsOneWidget);
      expect(find.text(insurance), findsOneWidget);
      await takePicture(tester, 'auto-posten');
    });

    testWidgets('leer', (tester) async {
      await car(tester, height: 3600);
      await takePicture(tester, 'auto-leer');
      await tap(tester, find.text('Etwas anderes'));
      await tap(tester, find.widgetWithText(PickChip, 'TÜV'));
      await takePicture(tester, 'auto-tuev');
    });
  });
}
