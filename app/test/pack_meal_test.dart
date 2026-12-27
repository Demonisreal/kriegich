import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart' show StringCodec, rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/account/server_scope.dart';
import 'package:schritt/features/account/server_screen.dart';
import 'package:schritt/features/food/food_screen.dart';
import 'package:schritt/features/food/meal_sheet.dart';
import 'package:schritt/features/food/scan_kit.dart';
import 'package:schritt/features/food/worth_sheet.dart';
import 'package:schritt/features/shell/camera_screen.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/features/wake/lens.dart';
import 'package:schritt/food/open_food.dart';
import 'package:schritt/src/rust/api/food.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/sync/account.dart';
import 'package:schritt/sync/api.dart';
import 'package:schritt/theme.dart';

import 'ai_server.dart';
import 'fake_link.dart';
import 'fakes.dart';
import 'keystore.dart';
import 'pictures.dart';

const bar = '4006381333931';
const cheese = '4000417025005';
const counter = '2912345678906';

const waiting = 'Kriegich liest die Packung …';
const question = 'Wie viel hast du gegessen?';
const guessed = 'Geschätzt, eine Tabelle war nicht zu sehen.';
const noWorth = 'Nährwerte für das Produkt selbst stehen nicht drauf. Du kannst sie selbst eintragen.';
const otherUnit =
    'Das Foto nennt die Nährwerte je 100 ml, hier stehen sie je 100 g. Übernommen ist davon nichts. '
    'Soll das Foto gelten, leer die Nährwerte hier und mach noch ein Foto.';
const sizeInGrams = 'Die Nährwerte gelten je 100 g. Trag die Packungsgröße deshalb in Gramm ein.';

final oats = jsonDecode(File('../crates/api_types/fixtures/pack_resp.json').readAsStringSync()) as Map<String, Object?>;

const Packed gouda = (
  name: 'Gouda jung',
  brand: 'Hof',
  amount: 400,
  unit: FoodUnit.g,
  kcal100: 350,
  macros100: Macros(protein: 25, fat: 28, carbs: 0),
  portion: null,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  late Directory dir;
  late String day;
  late Keystore store;
  late AiServer server;
  late FakeOpenFood web;
  late FakeScanners scanners;
  late List<PhotoLens> lenses;

  setUpAll(() async {
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    rootBundle.clear();
    lensCloser.forget();
    dir = Directory.systemTemp.createTempSync('packung');
    db = await bareDb(dir: dir);
    await db.savePrefs(const SettingsCompanion(foodOn: Value(true), kcalOn: Value(true)));
    await db.into(db.hintsDismissed).insert(HintsDismissedCompanion.insert(day: '9999-12-31', what: 'pack-told'));
    day = await db.today();
    store = Keystore()..plugIn();
    store.entries['sync_refresh'] = 'r0';
    server = AiServer()..says(oats);
    web = FakeOpenFood();
    scanners = FakeScanners();
    lenses = [];
  });
  tearDown(() async {
    store.unplug();
    await db.close();
    dir.deleteSync(recursive: true);
  });

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  bool seen(Finder f) => f.evaluate().isNotEmpty;

  Future<void> until(WidgetTester tester, bool Function() there, [String? why]) async {
    for (var i = 0; i < 60 && !there(); i++) {
      await settle(tester);
    }
    expect(there(), isTrue, reason: why);
  }

  Future<T> read<T>(WidgetTester tester, Future<T> Function() from) async => (await tester.runAsync(from)) as T;

  String plain(Widget w) => (w is RichText ? w.text.toPlainText() : '').replaceAll('\u00a0', ' ');

  Finder said(String text) => find.byWidgetPredicate((w) => plain(w) == text, description: text);

  Finder saying(String text) => find.byWidgetPredicate((w) => plain(w).contains(text), description: text);

  final scan = find.widgetWithText(OutlinedButton, 'Packung scannen');
  final shootIt = find.widgetWithText(OutlinedButton, 'Nährwerte fotografieren');
  final another = find.widgetWithText(OutlinedButton, 'Noch ein Foto');
  final save = find.widgetWithText(FilledButton, 'Speichern');
  final yes = find.widgetWithText(FilledButton, 'Stimmt');
  final enter = find.widgetWithText(FilledButton, 'Eintragen');

  Finder field(String label) => find.descendant(
    of: find.byWidgetPredicate((w) => w is Semantics && w.properties.label == label),
    matching: find.byType(TextField),
  );

  String typed(WidgetTester tester, String label) => tester.widget<TextField>(field(label)).controller!.text;

  Finder chip(String text) => find.ancestor(of: said(text), matching: find.byType(ChoiceChip));

  ScanKit kit({required bool withServer}) => (
    web: web,
    waker: FakeWaker(),
    scanner: scanners.call,
    plates: !withServer
        ? null
        : (
            account: Account(
              ApiClient(Uri.parse('https://sicherung.example/'), client: () => MockClient(server.call)),
              pauses: const [],
            ),
            photos: PhotoKit(
              waker: FakeWaker(),
              lens: () {
                lenses.add(PhotoLens());
                return lenses.last;
              },
            ),
          ),
  );

  Future<void> frame(
    WidgetTester tester,
    Widget Function(ScanKit kit) page, {
    bool withServer = true,
    double scale = 1,
    Brightness look = Brightness.light,
    double height = 2400,
  }) async {
    tester.view
      ..physicalSize = Size(360, height)
      ..devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    final tools = kit(withServer: withServer);
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: buildTheme(look),
        builder: (_, page) {
          final framed = RepaintBoundary(key: pictureFrame, child: page);
          return switch (tools.plates) {
            null => framed,
            final plates => ServerScope(link: linkFor(db, plates.account), unlocker: FakeUnlocker(), child: framed),
          };
        },
        home: page(tools),
      ),
    );
  }

  // „Eintragen“, wie es „Essen“ öffnet
  Future<void> open(
    WidgetTester tester, {
    bool withServer = true,
    double scale = 1,
    Brightness look = Brightness.light,
    double height = 2400,
  }) async {
    await frame(
      tester,
      (kit) => Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showMealSheet(context, db, ValueNotifier<Today?>(null), scan: kit),
            child: const Text('Los'),
          ),
        ),
      ),
      withServer: withServer,
      scale: scale,
      look: look,
      height: height,
    );
    await tester.tap(find.text('Los'));
    await until(tester, () => seen(field('Was gab es?')));
    await tester.pump(const Duration(milliseconds: 420));
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 420));
    await tester.tap(f);
    await settle(tester);
  }

  Future<void> write(WidgetTester tester, String label, String text) async {
    await tester.ensureVisible(field(label));
    await tester.enterText(field(label), text);
    await tester.pumpAndSettle();
  }

  Future<void> show(WidgetTester tester, String code) async {
    await tap(tester, scan);
    await until(tester, () => scanners.live.isNotEmpty);
    scanners.show(code);
    await settle(tester);
    await until(tester, () => !seen(find.text('Schaut die Nummer nach …')));
  }

  Future<void> camera(WidgetTester tester, Finder button) async {
    await tap(tester, button);
    await until(
      tester,
      () => seen(find.byType(Shutter)) && tester.widget<Shutter>(find.byType(Shutter)).onPressed != null,
    );
  }

  // bis die Antwort da ist
  Future<void> shoot(WidgetTester tester, Finder button) async {
    final before = server.asked.length;
    await camera(tester, button);
    await tester.tap(find.byType(Shutter));
    await until(tester, () => server.asked.length > before, 'gefragt');
    await settle(tester);
  }

  Future<void> outside(WidgetTester tester) async {
    await tester.tapAt(const Offset(180, 5));
    await settle(tester);
  }

  Future<void> full(WidgetTester tester, String table, {String on = 'INSERT'}) => tester.runAsync(
    () => db.customStatement("CREATE TRIGGER voll BEFORE $on ON $table BEGIN SELECT RAISE(ABORT, 'voll'); END"),
  );

  Future<void> space(WidgetTester tester) => tester.runAsync(() => db.customStatement('DROP TRIGGER voll'));

  Future<void> life(WidgetTester tester, AppLifecycleState state) => tester.binding.defaultBinaryMessenger
      .handlePlatformMessage('flutter/lifecycle', const StringCodec().encodeMessage('$state'), (_) {});

  Future<List<Meal>> meals(WidgetTester tester) => read(tester, db.liveMeals);

  Future<(Barcode, Grocery)?> pack(WidgetTester tester, [String code = bar]) => read(tester, () => db.packOf(code));

  Future<void> known({double? pieceG = 25, double? kcal100 = 412, FoodUnit unit = FoodUnit.g}) => db.savePack(
    bar,
    name: 'Haferriegel Apfel',
    kcal100: kcal100,
    macros: const Macros(protein: 7.1, fat: 14, carbs: 61),
    source: KcalSource.own,
    amount: 150,
    unit: unit,
    pieceG: Value(pieceG),
  );

  group('vom Strichcode bis zur Mahlzeit', () {
    testWidgets('unbekannt: Foto, prüfen, speichern, ein Riegel; danach geht es ohne Netz und ohne Foto', (
      tester,
    ) async {
      await open(tester);
      await show(tester, bar);
      expect(saying('Den kenne ich nicht.'), findsOneWidget);
      await shoot(tester, shootIt);
      expect(server.asked.single.url.path, '/v1/ai/pack');
      expect(typed(tester, 'Name des Lebensmittels'), 'Haferriegel Apfel');
      expect(typed(tester, 'Kilokalorien je 100 Gramm'), '412');
      expect(typed(tester, 'Eiweiß in Gramm je 100 Gramm'), '7,1');
      expect(typed(tester, 'Menge in der ganzen Packung'), '150');
      expect(saying('1 Riegel wiegt 25 g'), findsOneWidget);
      expect(find.text(guessed), findsNothing);
      expect(await pack(tester), isNull, reason: 'erst nach dem Prüfen');

      await tap(tester, save.last);
      await until(tester, () => seen(find.text(question)));
      expect(said('etwa 100 kcal'), findsOneWidget);
      expect(saying('Eiweiß etwa 2 g · Fett etwa 4 g · Kohlenhydrate etwa 15 g'), findsOneWidget);
      await tap(tester, enter);
      await until(tester, () => !seen(find.text(question)));
      final meal = (await meals(tester)).single;
      expect((meal.name, meal.day, meal.potId, meal.dishId), ('Haferriegel Apfel, 1 Riegel', day, null, null));
      expect((meal.kcalMin, meal.kcalMax), (103, 103));
      expect((meal.proteinMin, meal.proteinMax, meal.fatMax, meal.carbsMin), (1.8, 1.8, 3.5, 15.3));
      expect(meal.at, isNotNull);
      expect(find.text('Eingetragen: Haferriegel Apfel, 1 Riegel'), findsOneWidget);
      final (code, food) = (await pack(tester))!;
      expect((food.kcal100, food.pieceG, food.source), (412, 25, KcalSource.own));
      expect((code.packAmount, code.packUnit), (150, FoodUnit.g));

      await tester.tap(find.text('Rückgängig'));
      await settle(tester);
      expect(await meals(tester), isEmpty);
      expect((await pack(tester))?.$2.kcal100, 412, reason: 'die Packung bleibt');

      web.hitch = OffHitch.offline;
      server.answer = () => throw http.ClientException('weg');
      await open(tester);
      await show(tester, bar);
      expect(find.text(question), findsOneWidget);
      expect((web.asked.length, server.asked.length), (1, 1));
    });

    testWidgets('von Open Food Facts: „Stimmt“, dann gleich die Menge', (tester) async {
      web.known[cheese] = gouda;
      await open(tester);
      await show(tester, cheese);
      expect(said('Gouda jung, 400 g, 350 kcal je 100 g. Stimmt das?'), findsOneWidget);
      expect(shootIt, findsNothing);
      await tap(tester, yes);
      await until(tester, () => seen(find.text(question)));
      await tap(tester, chip('100 g'));
      expect(said('etwa 350 kcal'), findsOneWidget);
      await tap(tester, enter);
      expect((await meals(tester)).map((m) => (m.name, m.kcalMin)), [('Gouda jung, 100 g', 350)]);
    });

    testWidgets('der gewählte Tag gilt, und er steht dabei', (tester) async {
      await tester.runAsync(known);
      await open(tester);
      await tap(tester, find.text('Gestern'));
      await show(tester, bar);
      expect(said('Haferriegel Apfel, 150 g · Gestern'), findsOneWidget);
      await tap(tester, enter);
      final meal = (await meals(tester)).single;
      expect((meal.day, meal.at), (daysBefore(day, 1), null));
    });

    testWidgets('auch direkt aus „Essen“', (tester) async {
      await tester.runAsync(known);
      await frame(
        tester,
        (kit) => Scaffold(
          body: FoodScreen(db: db, live: ValueNotifier<Today?>(null), selected: true, scan: kit),
        ),
      );
      await until(tester, () => seen(scan));
      await show(tester, bar);
      await until(tester, () => seen(find.text(question)));
      await tap(tester, enter.last);
      await until(tester, () => seen(find.text('Eingetragen: Haferriegel Apfel, 1 Stück')));
      await tap(tester, find.text('Rückgängig'));
      expect(await meals(tester), isEmpty);
    });

    testWidgets('zurück aus dem Scanner bleibt „Eintragen“, wie es war', (tester) async {
      await open(tester);
      await tap(tester, find.text('Gestern'));
      await tap(tester, scan);
      await tester.tap(find.byType(BackButton));
      await settle(tester);
      expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Gestern')).selected, isTrue);
      expect(find.text(question), findsNothing);
    });

    testWidgets('ist schon etwas getippt, fragt es vor dem Scannen nach', (tester) async {
      await open(tester);
      await write(tester, 'Was gab es?', 'Suppe');
      await tap(tester, scan);
      expect(find.text('Änderungen verwerfen?'), findsOneWidget);
      await tap(tester, find.text('Weiter bearbeiten'));
      expect(typed(tester, 'Was gab es?'), 'Suppe');
      expect(scanners.all, isEmpty);
    });

    testWidgets('Nummer vom Laden: der Satz wie bisher, nichts wird gefragt', (tester) async {
      await open(tester);
      await tap(tester, scan);
      await until(tester, () => scanners.live.isNotEmpty);
      scanners.show(counter);
      await settle(tester);
      expect(saying('hat der Laden selbst vergeben'), findsOneWidget);
      expect((web.asked.length, server.asked.length), (0, 0));
    });

    testWidgets('nur gespeichert und nichts eingetragen: das lässt sich zurücknehmen', (tester) async {
      web.known[cheese] = gouda;
      await open(tester);
      await show(tester, cheese);
      await tap(tester, yes);
      await until(tester, () => seen(find.text(question)));
      await outside(tester);
      expect(find.text('Gespeichert: Gouda jung'), findsOneWidget);
      await tester.tap(find.text('Rückgängig'));
      await settle(tester);
      expect(await pack(tester, cheese), isNull);
      expect(await meals(tester), isEmpty);
    });
  });

  group('Wie viel', () {
    testWidgets('Schnellwahl: ein Riegel, zwei, ganze Packung, 100 g', (tester) async {
      await tester.runAsync(known);
      await tester.runAsync(
        () => db.saveMeal(MealsCompanion(day: Value(day), name: const Value('Haferriegel Apfel, 2 Riegel'))),
      );
      await open(tester);
      await show(tester, bar);
      for (final (pick, kcal) in [
        ('2 Riegel', 'etwa 210 kcal'),
        ('Ganze Packung', 'etwa 620 kcal'),
        ('100 g', 'etwa 410 kcal'),
        ('1 Riegel', 'etwa 100 kcal'),
      ]) {
        await tap(tester, chip(pick));
        expect(said(kcal), findsOneWidget, reason: pick);
      }
      expect(chip('500 g'), findsNothing, reason: 'mehr als in der Packung ist');
      await tap(tester, chip('Ganze Packung'));
      await tap(tester, enter);
      expect((await meals(tester)).last.name, 'Haferriegel Apfel, 1 Packung');
    });

    testWidgets('selbst tippen, in Stück und in Gramm; umschalten behält Getipptes', (tester) async {
      await tester.runAsync(known);
      await open(tester);
      await show(tester, bar);
      await write(tester, 'Anzahl Stück', '1,5');
      expect(said('etwa 150 kcal'), findsOneWidget);
      await write(tester, 'Anzahl Stück', '40');
      await tap(tester, chip('Gramm'));
      expect(typed(tester, 'Menge in Gramm'), '40');
      expect(said('etwa 160 kcal'), findsOneWidget);
      await tap(tester, enter);
      final meal = (await meals(tester)).single;
      expect((meal.name, meal.kcalMin), ('Haferriegel Apfel, 40 g', 165));
    });

    testWidgets('von einer Schnellwahl umgeschaltet ist das Feld leer', (tester) async {
      await tester.runAsync(known);
      await open(tester);
      await show(tester, bar);
      await tap(tester, chip('Gramm'));
      expect(typed(tester, 'Menge in Gramm'), '');
      expect(tester.widget<FilledButton>(enter).onPressed, isNull);
    });

    testWidgets('Unsinn, 0 und zu viel sperren „Eintragen“', (tester) async {
      await tester.runAsync(known);
      await open(tester);
      await show(tester, bar);
      for (final text in ['0', 'viel', '9999999', '']) {
        await write(tester, 'Anzahl Stück', text);
        expect(tester.widget<FilledButton>(enter).onPressed, isNull, reason: text);
      }
    });

    testWidgets('Milliliter bleiben Milliliter und zählen wie Gramm', (tester) async {
      await tester.runAsync(() => known(unit: FoodUnit.ml, pieceG: null));
      await open(tester);
      await show(tester, bar);
      await tap(tester, chip('100 ml'));
      expect(said('etwa 410 kcal'), findsOneWidget);
      await tap(tester, enter);
      expect((await meals(tester)).single.name, 'Haferriegel Apfel, 100 ml');
    });

    testWidgets('ohne Größe gilt die Einheit der anderen Packung', (tester) async {
      await tester.runAsync(() async {
        await db.savePack(cheese, name: 'Eis', kcal100: 130, source: KcalSource.own, amount: 900, unit: FoodUnit.ml);
        await db.savePack(bar, name: 'Eis', kcal100: null, source: KcalSource.own);
      });
      await open(tester);
      await show(tester, bar);
      expect(chip('Gramm'), findsNothing);
      await tap(tester, chip('100 ml'));
      expect(said('etwa 130 kcal'), findsOneWidget);
      await tap(tester, enter);
      expect((await meals(tester)).single.name, 'Eis, 100 ml');
    });

    testWidgets('gleich nach dem Foto gilt dessen Einheit, auch ohne Größe', (tester) async {
      server.says({'name': 'Eis', 'table': true, 'kcal100': 130.0, 'pack_unit': 'ml'});
      await open(tester);
      await show(tester, bar);
      await shoot(tester, shootIt);
      await tap(tester, save.last);
      await until(tester, () => seen(find.text(question)));
      expect(chip('100 ml'), findsOneWidget);
      expect(chip('Gramm'), findsNothing);
      // „Stimmt“ ändert nichts, also auch nicht die Einheit
      await tap(tester, find.text('Packung ändern'));
      await tap(tester, yes);
      await until(tester, () => !seen(field('Name des Lebensmittels')));
      expect(chip('100 ml'), findsOneWidget);
    });

    testWidgets('Gewicht unbekannt: aus der Zahl in der Packung, danach weiß es Kriegich', (tester) async {
      await tester.runAsync(() => known(pieceG: null));
      await open(tester);
      await show(tester, bar);
      expect(find.text('Was wiegt ein Stück?'), findsNothing);
      await tap(tester, chip('1 Stück'));
      expect(find.text('Was wiegt ein Stück?'), findsOneWidget);
      expect(said('Ohne das Gewicht bleiben die Kalorien unbekannt.'), findsOneWidget);
      await write(tester, 'Wie viele sind in der Packung?', '6');
      expect(said('Ein Stück wiegt dann 25 g.'), findsOneWidget);
      expect(said('etwa 100 kcal'), findsOneWidget);
      await tap(tester, chip('Riegel'));
      await tap(tester, enter);
      expect((await meals(tester)).single.name, 'Haferriegel Apfel, 1 Riegel');
      expect((await pack(tester))!.$2.pieceG, 25);

      await open(tester);
      await show(tester, bar);
      expect(find.text('Was wiegt ein Stück?'), findsNothing);
      expect(chip('1 Riegel'), findsOneWidget);
      expect(said('1 Riegel wiegt 25 g.'), findsOneWidget);
    });

    testWidgets('Rückgängig nimmt auch das neue Gewicht zurück', (tester) async {
      await tester.runAsync(() => known(pieceG: null));
      await open(tester);
      await show(tester, bar);
      await tap(tester, chip('1 Stück'));
      await write(tester, 'Gramm je Stück', '30');
      await tap(tester, enter);
      expect((await pack(tester))!.$2.pieceG, 30);
      await tester.tap(find.text('Rückgängig'));
      await settle(tester);
      expect((await pack(tester))!.$2.pieceG, isNull);
      expect(await meals(tester), isEmpty);
    });

    testWidgets('ohne Gewicht geht „Eintragen“ trotzdem, die Kalorien fehlen dann', (tester) async {
      await tester.runAsync(() => known(pieceG: null));
      await open(tester);
      await show(tester, bar);
      await tap(tester, chip('2 Stück'));
      await tap(tester, enter);
      final meal = (await meals(tester)).single;
      expect((meal.name, meal.kcalMin, meal.proteinMin), ('Haferriegel Apfel, 2 Stück', null, null));
    });

    testWidgets('die Portion von Open Food Facts ist ein Vorschlag, mehr nicht', (tester) async {
      web.known[bar] = (
        name: 'Prinzenkeks',
        brand: '',
        amount: 300,
        unit: FoodUnit.g,
        kcal100: 470,
        macros100: const Macros(),
        portion: 20,
      );
      await open(tester);
      await show(tester, bar);
      await tap(tester, yes);
      await until(tester, () => seen(find.text(question)));
      await tap(tester, chip('1 Stück'));
      expect(saying('kcal'), findsNothing);
      await tap(tester, chip('20 g, laut Packung eine Portion'));
      expect(typed(tester, 'Gramm je Stück'), '20');
      expect(said('etwa 90 kcal'), findsOneWidget);
    });

    testWidgets('ein falsches Gewicht lässt sich ändern', (tester) async {
      await tester.runAsync(known);
      await open(tester);
      await show(tester, bar);
      await tap(tester, find.widgetWithText(TextButton, 'Ändern'));
      expect(typed(tester, 'Gramm je Stück'), '25');
      await write(tester, 'Gramm je Stück', '50');
      expect(said('etwa 210 kcal'), findsOneWidget);
      await tap(tester, enter);
      expect((await pack(tester))!.$2.pieceG, 50);
    });

    testWidgets('„Packung ändern“: falsche Kalorien lassen sich dort berichtigen', (tester) async {
      await tester.runAsync(known);
      await open(tester);
      await show(tester, bar);
      await tap(tester, find.text('Packung ändern'));
      await write(tester, 'Kilokalorien je 100 Gramm', '400');
      await tap(tester, save.last);
      await until(tester, () => seen(said('etwa 100 kcal')));
      await tap(tester, chip('100 g'));
      expect(said('etwa 400 kcal'), findsOneWidget);
      await outside(tester);
      if (seen(find.text('Verwerfen'))) await tap(tester, find.text('Verwerfen'));
      expect(find.text('Gespeichert: Haferriegel Apfel'), findsOneWidget);
      await tester.tap(find.text('Rückgängig'));
      await settle(tester);
      expect((await pack(tester))!.$2.kcal100, 412);
    });

    testWidgets('scheitert das Speichern, bleibt alles stehen, auch das Gewicht ist nicht halb gespeichert', (
      tester,
    ) async {
      await tester.runAsync(() => known(pieceG: null));
      await open(tester);
      await show(tester, bar);
      await tap(tester, chip('2 Stück'));
      await write(tester, 'Gramm je Stück', '30');
      await full(tester, 'meals');
      await tap(tester, enter);
      expect(find.text(notSaved), findsOneWidget);
      expect(typed(tester, 'Gramm je Stück'), '30');
      expect((await pack(tester))!.$2.pieceG, isNull);
      await space(tester);
      await tap(tester, enter);
      expect((await meals(tester)).single.name, 'Haferriegel Apfel, 2 Stück');
    });

    testWidgets('Doppeltipps: ein Scanner, ein Blatt, eine Mahlzeit', (tester) async {
      await tester.runAsync(known);
      await open(tester);
      await tester.tap(scan);
      await tester.tap(scan, warnIfMissed: false);
      await settle(tester);
      expect(scanners.asked, hasLength(1));
      scanners
        ..show(bar)
        ..show(bar);
      await settle(tester);
      expect(find.text(question), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 420));
      await tester.tap(enter);
      await tester.tap(enter, warnIfMissed: false);
      await settle(tester);
      expect(await meals(tester), hasLength(1));
      expect(tester.takeException(), isNull);
    });
  });

  group('Foto der Packung', () {
    testWidgets('das Foto geht ohne Ort und Zeit hinaus, sonst nichts', (tester) async {
      await open(tester);
      await show(tester, bar);
      await shoot(tester, shootIt);
      expect(server.body.keys, ['image']);
      final sent = String.fromCharCodes(base64Decode(server.body['image']! as String));
      expect((sent.contains('GPS'), sent.contains('2026:12:23')), (false, false));
      expect(dir.listSync(recursive: true).whereType<File>(), isEmpty);
    });

    testWidgets('beim ersten Mal steht da, was verschickt wird; ohne „Weiter“ geht keine Kamera auf', (tester) async {
      await tester.runAsync(() => db.delete(db.hintsDismissed).go());
      await open(tester);
      await show(tester, bar);
      await tap(tester, shootIt);
      expect(find.text('Was verschickt wird'), findsOneWidget);
      await outside(tester);
      expect(lenses, isEmpty);
      await tap(tester, shootIt);
      await tap(tester, find.text('Weiter'));
      await until(tester, () => lenses.isNotEmpty);
      await tap(tester, find.text('Ohne Foto weiter'));
      await tap(tester, shootIt);
      expect(find.text('Was verschickt wird'), findsNothing);
      expect(server.asked, isEmpty);
    });

    testWidgets('ohne Tabelle steht „Geschätzt“ da, bis die Tabelle fotografiert ist', (tester) async {
      server.says({'name': 'Haferriegel', 'table': false, 'kcal100': 450.0, 'protein100': 9.0, 'fat100': 15.0});
      await open(tester);
      await show(tester, bar);
      await shoot(tester, shootIt);
      expect(typed(tester, 'Kilokalorien je 100 Gramm'), '450');
      expect(find.text(guessed), findsOneWidget);
      server.says({'table': true, 'kcal100': 412.0, 'protein100': 7.1});
      await shoot(tester, another);
      expect(typed(tester, 'Name des Lebensmittels'), 'Haferriegel');
      expect(typed(tester, 'Kilokalorien je 100 Gramm'), '412');
      expect(typed(tester, 'Fett in Gramm je 100 Gramm'), '', reason: 'geschätzt neben Gelesenem passt nicht');
      expect(find.text(guessed), findsNothing);
    });

    testWidgets('erst die Vorderseite, dann die Tabelle: sie ersetzt das Geschätzte, aber nichts von Mika', (
      tester,
    ) async {
      server.says({
        'name': 'Haferriegel',
        'table': false,
        'kcal100': 450.0,
        'protein100': 9.0,
        'fat100': 15.0,
        'carbs100': 60.0,
        'pack_amount': 150.0,
        'pack_unit': 'g',
      });
      await open(tester);
      await show(tester, bar);
      await shoot(tester, shootIt);
      await write(tester, 'Eiweiß in Gramm je 100 Gramm', '8');
      await write(tester, 'Fett in Gramm je 100 Gramm', '');
      await write(tester, 'Fett in Gramm je 100 Gramm', '15');
      server.says(oats);
      await shoot(tester, another);
      expect(typed(tester, 'Kilokalorien je 100 Gramm'), '412');
      expect(typed(tester, 'Kohlenhydrate in Gramm je 100 Gramm'), '61');
      expect(typed(tester, 'Eiweiß in Gramm je 100 Gramm'), '8', reason: 'geändert');
      expect(typed(tester, 'Fett in Gramm je 100 Gramm'), '15', reason: 'dieselbe Zahl, aber selbst getippt');
      expect(typed(tester, 'Name des Lebensmittels'), 'Haferriegel');
      expect(saying('1 Riegel wiegt 25 g'), findsOneWidget);
      expect(find.text(guessed), findsNothing);
    });

    testWidgets('eine Schätzung überschreibt nichts Abgelesenes, sie füllt nur Lücken', (tester) async {
      server.says({'name': 'Haferriegel', 'table': true, 'kcal100': 412.0, 'protein100': 7.1});
      await open(tester);
      await show(tester, bar);
      await shoot(tester, shootIt);
      expect(find.text(guessed), findsNothing);
      server.says({'name': 'Riegel', 'table': false, 'kcal100': 450.0, 'protein100': 9.0, 'fat100': 15.0});
      await shoot(tester, another);
      expect(typed(tester, 'Name des Lebensmittels'), 'Haferriegel');
      expect(typed(tester, 'Kilokalorien je 100 Gramm'), '412');
      expect(typed(tester, 'Eiweiß in Gramm je 100 Gramm'), '7,1');
      expect(typed(tester, 'Fett in Gramm je 100 Gramm'), '15');
      expect(find.text(guessed), findsOneWidget);
    });

    testWidgets('nur zubereitet: kein „Geschätzt“, die Felder sind leer, und es steht da, warum', (tester) async {
      server.says({'name': 'Tomatensuppe', 'table': false, 'kcal100': 350.0, 'fat100': 9.0});
      await open(tester);
      await show(tester, bar);
      await shoot(tester, shootIt);
      server.says({'name': 'Tomatensuppe', 'table': true, 'pack_amount': 62.0, 'pack_unit': 'g'});
      await shoot(tester, another);
      expect(saying(noWorth), findsOneWidget);
      expect(saying('sie stehen meist hinten'), findsNothing);
      expect(find.text(guessed), findsNothing);
      expect(typed(tester, 'Kilokalorien je 100 Gramm'), '');
      expect(typed(tester, 'Fett in Gramm je 100 Gramm'), '');
      expect(typed(tester, 'Menge in der ganzen Packung'), '62');
      await write(tester, 'Kilokalorien je 100 Gramm', '340');
      await tap(tester, save.last);
      await until(tester, () => seen(find.text(question)));
      await tap(tester, chip('Ganze Packung'));
      expect(said('etwa 210 kcal'), findsOneWidget);
    });

    testWidgets('erst die Tabelle ohne Namen, dann vorn: der Name kommt dazu, die Werte bleiben', (tester) async {
      server.says({
        'table': true,
        'kcal100': 481.0,
        'protein100': 8.6,
        'fat100': 22.5,
        'carbs100': 60.5,
        'pack_unit': 'g',
      });
      await open(tester);
      await show(tester, bar);
      await shoot(tester, shootIt);
      expect(saying('Der Name fehlt noch, er steht meist vorn.'), findsOneWidget);
      server.says({'name': 'Snickers Schokoriegel', 'table': false, 'kcal100': 490.0, 'piece_word': 'Riegel'});
      await shoot(tester, another);
      expect(typed(tester, 'Name des Lebensmittels'), 'Snickers Schokoriegel');
      expect(typed(tester, 'Kilokalorien je 100 Gramm'), '481');
      expect(find.text(guessed), findsNothing);
      await tap(tester, save.last);
      await until(tester, () => seen(find.text(question)));
      expect(chip('1 Riegel'), findsOneWidget);
    });

    testWidgets('scheitert das zweite Foto, steht „Geschätzt“ weiter da', (tester) async {
      server.says({'name': 'Haferriegel', 'table': false, 'kcal100': 450.0});
      await open(tester);
      await show(tester, bar);
      await shoot(tester, shootIt);
      server.says({'error': 'ai_unreadable'}, 422);
      await shoot(tester, another);
      expect(saying('Auf dem Foto war keine Packung zu erkennen.'), findsOneWidget);
      expect(find.text(guessed), findsOneWidget);
    });

    testWidgets('ein zweites Foto füllt nur, was leer ist', (tester) async {
      server.says({'table': true, 'kcal100': 412.0});
      await open(tester);
      await show(tester, bar);
      await write(tester, 'Fett in Gramm je 100 Gramm', '13');
      await shoot(tester, shootIt);
      expect(saying('Der Name fehlt noch'), findsOneWidget);
      await write(tester, 'Kilokalorien je 100 Gramm', '410');
      server.says(oats);
      await shoot(tester, another);
      expect(typed(tester, 'Name des Lebensmittels'), 'Haferriegel Apfel');
      expect(typed(tester, 'Kilokalorien je 100 Gramm'), '410');
      expect(typed(tester, 'Fett in Gramm je 100 Gramm'), '13');
      expect(typed(tester, 'Eiweiß in Gramm je 100 Gramm'), '7,1');
    });

    testWidgets('was Mika beim Warten tippt, bleibt', (tester) async {
      final held = Completer<http.Response>();
      server.answer = () => held.future;
      await open(tester);
      await show(tester, bar);
      await shoot(tester, shootIt);
      expect(find.text(waiting), findsOneWidget);
      await write(tester, 'Name des Lebensmittels', 'Mein Riegel');
      held.complete(AiServer.reply(oats));
      await until(tester, () => !seen(find.text(waiting)));
      expect(typed(tester, 'Name des Lebensmittels'), 'Mein Riegel');
      expect(typed(tester, 'Kilokalorien je 100 Gramm'), '412');
    });

    testWidgets('Blatt zu, während die Antwort kommt: nichts passiert', (tester) async {
      final held = Completer<http.Response>();
      server.answer = () => held.future;
      await open(tester);
      await show(tester, bar);
      await shoot(tester, shootIt);
      await outside(tester);
      expect(find.text('Name'), findsNothing);
      held.complete(AiServer.reply(oats));
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(await pack(tester), isNull);
      expect(field('Was gab es?'), findsOneWidget);
    });

    testWidgets('Netz weg: ein Satz, Getipptes bleibt, dasselbe Foto geht noch mal hinaus', (tester) async {
      server.answer = () => throw http.ClientException('weg');
      await open(tester);
      await show(tester, bar);
      await write(tester, 'Fett in Gramm je 100 Gramm', '13');
      await shoot(tester, shootIt);
      expect(
        find.text('Gerade kein Netz, oder dein Server ist nicht zu erreichen. Von Hand geht es trotzdem.'),
        findsOneWidget,
      );
      expect(typed(tester, 'Fett in Gramm je 100 Gramm'), '13');
      server.says(oats);
      final cameras = lenses.length;
      await tap(tester, find.widgetWithText(OutlinedButton, 'Foto noch mal schicken'));
      await until(tester, () => typed(tester, 'Kilokalorien je 100 Gramm') == '412');
      expect(lenses, hasLength(cameras));
      expect(another, findsOneWidget);
    });

    testWidgets('„Abbrechen“ gilt sofort, danach kommt ein neues Foto', (tester) async {
      final held = Completer<http.Response>();
      server.answer = () => held.future;
      await open(tester);
      await show(tester, bar);
      await shoot(tester, shootIt);
      await tap(tester, find.widgetWithText(OutlinedButton, 'Abbrechen'));
      held.complete(AiServer.reply(oats));
      await settle(tester);
      expect(typed(tester, 'Kilokalorien je 100 Gramm'), '');
      expect(shootIt, findsOneWidget);
    });

    testWidgets('Speichern scheitert nach dem Foto: alles bleibt, der zweite Tipp speichert', (tester) async {
      await open(tester);
      await show(tester, bar);
      await shoot(tester, shootIt);
      await full(tester, 'barcodes');
      await tap(tester, save.last);
      expect(find.text(notSaved), findsOneWidget);
      expect(typed(tester, 'Kilokalorien je 100 Gramm'), '412');
      await space(tester);
      await tap(tester, save.last);
      await until(tester, () => seen(find.text(question)));
      expect((await pack(tester))!.$2.pieceG, 25);
    });

    testWidgets('zugemacht fragt es nach, das Gelesene ist sonst weg', (tester) async {
      await open(tester);
      await show(tester, bar);
      await shoot(tester, shootIt);
      await outside(tester);
      expect(find.text('Änderungen verwerfen?'), findsOneWidget);
    });

    testWidgets('nicht angemeldet führt der Knopf zur Seite „Server“, danach geht die Kamera', (tester) async {
      store.entries.clear();
      await open(tester);
      await show(tester, bar);
      expect(find.text('Dafür musst du dich an deinem Server anmelden.'), findsOneWidget);
      await tap(tester, shootIt);
      await until(tester, () => seen(find.byType(ServerScreen)));
      store.entries['sync_refresh'] = 'r0';
      await tester.tap(find.byType(BackButton).last);
      await until(tester, () => seen(shootIt) && !seen(find.text('Dafür musst du dich an deinem Server anmelden.')));
      await camera(tester, shootIt);
    });

    testWidgets('ohne Server im Bau steht da, warum es keins gibt; von Hand geht es', (tester) async {
      await open(tester, withServer: false);
      await show(tester, bar);
      expect(shootIt, findsNothing);
      expect(find.text('Vom Foto lesen geht nur mit deinem eigenen Server.'), findsOneWidget);
      await write(tester, 'Name des Lebensmittels', 'Riegel');
      await write(tester, 'Kilokalorien je 100 Gramm', '400');
      await write(tester, 'Menge in der ganzen Packung', '120');
      await tap(tester, save.last);
      await until(tester, () => seen(find.text(question)));
      await tap(tester, chip('Ganze Packung'));
      expect(said('etwa 480 kcal'), findsOneWidget);
    });
  });

  group('Gramm und Milliliter', () {
    const front = {
      'name': 'Eis Vanille',
      'table': false,
      'kcal100': 130.0,
      'pack_amount': 900.0,
      'pack_unit': 'ml',
      'piece_g': 90.0,
    };
    const back = {'table': true, 'kcal100': 240.0, 'pack_unit': 'g'};

    String size(WidgetTester tester) => typed(tester, 'Menge in der ganzen Packung');

    bool picked(WidgetTester tester, String unit) => tester.widget<ChoiceChip>(chip(unit)).selected;

    Future<void> wholePack(WidgetTester tester, String kcal) async {
      await tap(tester, save.last);
      await until(tester, () => seen(find.text(question)));
      await tap(tester, chip('Ganze Packung'));
      expect(said(kcal), findsOneWidget);
    }

    testWidgets('vorn 900 ml, hinten je 100 g: die Größe gilt nicht mehr, und es steht da, was fehlt', (tester) async {
      server.says(front);
      await open(tester);
      await show(tester, bar);
      await shoot(tester, shootIt);
      expect((size(tester), picked(tester, 'Milliliter')), ('900', true));
      expect(said('kcal je 100 ml'), findsOneWidget);
      server.says(back);
      await shoot(tester, another);
      expect(typed(tester, 'Kilokalorien je 100 Gramm'), '240');
      expect((size(tester), picked(tester, 'Gramm')), ('', true));
      expect(saying(sizeInGrams), findsOneWidget);
      await write(tester, 'Menge in der ganzen Packung', '500');
      await wholePack(tester, 'etwa 1.200 kcal');
      expect((await pack(tester))!.$2.pieceG, isNull, reason: 'das Stückgewicht war auch in ml');
    });

    testWidgets('steht hinten auch das Gewicht, kommt es gleich hinein', (tester) async {
      server.says(front);
      await open(tester);
      await show(tester, bar);
      await shoot(tester, shootIt);
      server.says({...back, 'pack_amount': 500.0, 'piece_g': 50.0});
      await shoot(tester, another);
      expect((size(tester), picked(tester, 'Gramm')), ('500', true));
      expect(saying(sizeInGrams), findsNothing);
      await wholePack(tester, 'etwa 1.200 kcal');
      expect((await pack(tester))!.$2.pieceG, 50);
    });

    testWidgets('andersherum: zu Werten je 100 g kommen keine 900 ml', (tester) async {
      server.says(back);
      await open(tester);
      await show(tester, bar);
      await shoot(tester, shootIt);
      server.says(front);
      await shoot(tester, another);
      expect(typed(tester, 'Name des Lebensmittels'), 'Eis Vanille');
      expect((size(tester), picked(tester, 'Gramm')), ('', true));
      expect(saying(sizeInGrams), findsOneWidget);
      await tap(tester, save.last);
      await until(tester, () => seen(find.text(question)));
      expect((await pack(tester))!.$2.pieceG, isNull);
    });

    testWidgets('auch die Größe von Open Food Facts weicht', (tester) async {
      web.known[bar] = (
        name: 'Eis Vanille',
        brand: '',
        amount: 900,
        unit: FoodUnit.ml,
        kcal100: null,
        macros100: const Macros(),
        portion: null,
      );
      server.says(back);
      await open(tester);
      await show(tester, bar);
      await shoot(tester, shootIt);
      expect((size(tester), picked(tester, 'Gramm')), ('', true));
      expect(saying(sizeInGrams), findsOneWidget);
    });

    testWidgets('und die gespeicherte, samt Stückgewicht; Rückgängig holt beides zurück', (tester) async {
      await tester.runAsync(
        () => db.savePack(
          bar,
          name: 'Eis Vanille',
          kcal100: null,
          source: KcalSource.own,
          amount: 900,
          unit: FoodUnit.ml,
          pieceG: const Value(90),
        ),
      );
      server.says(back);
      await open(tester);
      await show(tester, bar);
      await shoot(tester, shootIt);
      expect(size(tester), '');
      await tap(tester, save.last);
      await until(tester, () => seen(find.text(question)));
      expect(chip('Ganze Packung'), findsNothing);
      final (code, food) = (await pack(tester))!;
      expect((food.kcal100, food.pieceG, code.packAmount, code.packUnit), (240, null, null, null));
      await outside(tester);
      await tester.tap(find.text('Rückgängig'));
      await settle(tester);
      final (codeWas, foodWas) = (await pack(tester))!;
      expect((foodWas.kcal100, foodWas.pieceG, codeWas.packAmount, codeWas.packUnit), (null, 90, 900, FoodUnit.ml));
    });

    testWidgets('von Mika getippte Milliliter gehen nicht still weg', (tester) async {
      await open(tester);
      await show(tester, bar);
      await write(tester, 'Menge in der ganzen Packung', '900');
      await tap(tester, chip('Milliliter'));
      server.says(back);
      await shoot(tester, shootIt);
      expect((size(tester), picked(tester, 'Gramm')), ('', true));
      expect(saying(sizeInGrams), findsOneWidget);
    });

    testWidgets('ein Lebensmittel mit demselben Namen behält sein Stückgewicht', (tester) async {
      await tester.runAsync(
        () => db.savePack(cheese, name: 'Eis Vanille', kcal100: 240, source: KcalSource.own, pieceG: const Value(80)),
      );
      server.says(front);
      await open(tester);
      await show(tester, bar);
      await shoot(tester, shootIt);
      server.says(back);
      await shoot(tester, another);
      await tap(tester, save.last);
      await until(tester, () => seen(find.text(question)));
      expect((await pack(tester))!.$2.pieceG, 80);
    });

    testWidgets('ein Gewicht vom Foto steht nur da, wenn es auch gespeichert wird', (tester) async {
      await tester.runAsync(
        () => db.savePack(
          cheese,
          name: 'Haferriegel Apfel',
          kcal100: 412,
          source: KcalSource.own,
          pieceG: const Value(80),
        ),
      );
      await open(tester);
      await show(tester, bar);
      await shoot(tester, shootIt);
      expect(saying('1 Riegel wiegt'), findsNothing);
      await write(tester, 'Name des Lebensmittels', 'Haferriegel Birne');
      expect(said('1 Riegel wiegt 25 g.'), findsOneWidget);
      await write(tester, 'Name des Lebensmittels', 'Haferriegel Apfel');
      expect(saying('1 Riegel wiegt'), findsNothing);
      await write(tester, 'Name des Lebensmittels', 'Haferriegel Birne');
      await tap(tester, save.last);
      await until(tester, () => seen(find.text(question)));
      expect((await pack(tester))!.$2.pieceG, 25);
      expect((await pack(tester, cheese))!.$2.pieceG, 80);
    });

    testWidgets('eine geleerte Größe kommt nicht aus der Datenbank zurück', (tester) async {
      await tester.runAsync(known);
      await open(tester);
      await show(tester, bar);
      await tap(tester, find.text('Packung ändern'));
      await write(tester, 'Menge in der ganzen Packung', '');
      await tap(tester, save.last);
      await until(tester, () => seen(said('Haferriegel Apfel')));
      expect(chip('Ganze Packung'), findsNothing);
      expect((await pack(tester))!.$1.packAmount, isNull);
    });

    testWidgets('Kalorien aus: gemischt wird auch dann nichts, und kein Satz nennt Nährwerte', (tester) async {
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(kcalOn: Value(false))));
      web.known[bar] = (
        name: '',
        brand: '',
        amount: 900,
        unit: FoodUnit.ml,
        kcal100: 130,
        macros100: const Macros(),
        portion: null,
      );
      server.says({...back, 'pack_amount': 500.0});
      await open(tester);
      await show(tester, bar);
      await write(tester, 'Menge in der ganzen Packung', '');
      await shoot(tester, find.widgetWithText(OutlinedButton, 'Packung fotografieren'));
      expect(size(tester), '');
      expect(saying('Nährwerte'), findsNothing);
    });

    testWidgets('die Einheit kommt auch ohne Größe', (tester) async {
      server.says({'name': 'Hafermilch', 'table': true, 'kcal100': 45.0, 'pack_unit': 'ml'});
      await open(tester);
      await show(tester, bar);
      await shoot(tester, shootIt);
      expect((size(tester), picked(tester, 'Milliliter')), ('', true));
      expect(said('kcal je 100 ml'), findsOneWidget);
      expect(saying('45 kcal je 100 ml'), findsOneWidget);
      await write(tester, 'Menge in der ganzen Packung', '1000');
      await wholePack(tester, 'etwa 450 kcal');
      expect((await pack(tester))!.$1.packUnit, FoodUnit.ml);
    });
  });

  group('Einheit der Nährwerte und der Größe getrennt', () {
    String size(WidgetTester tester) => typed(tester, 'Menge in der ganzen Packung');

    Future<void> wholePack(WidgetTester tester, String kcal) async {
      await tap(tester, save.last);
      await until(tester, () => seen(find.text(question)));
      await tap(tester, chip('Ganze Packung'));
      expect(said(kcal), findsOneWidget);
    }

    testWidgets('stehen Werte je 100 g da, kommt aus einer Tabelle je 100 ml nichts dazu', (tester) async {
      web.known[bar] = (
        name: 'Joghurtdrink',
        brand: '',
        amount: 450,
        unit: FoodUnit.g,
        kcal100: 200,
        macros100: const Macros(),
        portion: null,
      );
      server.says({'table': true, 'kcal100': 100.0, 'fat100': 5.0, 'pack_amount': 900.0, 'pack_unit': 'ml'});
      await open(tester);
      await show(tester, bar);
      await shoot(tester, shootIt);
      expect(typed(tester, 'Kilokalorien je 100 Gramm'), '200');
      expect(typed(tester, 'Fett in Gramm je 100 Gramm'), '');
      expect(size(tester), '450');
      expect(said('kcal je 100 g'), findsOneWidget);
      expect(said(otherUnit), findsOneWidget);
      await write(tester, 'Kilokalorien je 100 Gramm', '');
      await shoot(tester, another);
      expect(typed(tester, 'Kilokalorien je 100 Milliliter'), '100');
      expect(typed(tester, 'Fett in Gramm je 100 Milliliter'), '5');
      expect(size(tester), '900');
      await wholePack(tester, 'etwa 900 kcal');
    });

    testWidgets('„Milliliter“ deutet Werte je 100 g nicht um, die Größe zählt erst, wenn es passt', (tester) async {
      server.says({'name': 'Eis Vanille', 'table': true, 'kcal100': 240.0, 'pack_unit': 'g'});
      await open(tester);
      await show(tester, bar);
      await shoot(tester, shootIt);
      await write(tester, 'Menge in der ganzen Packung', '900');
      await tap(tester, chip('Milliliter'));
      expect(said('kcal je 100 g'), findsOneWidget);
      expect(said(sizeInGrams), findsOneWidget);
      await tap(tester, save.last);
      await until(tester, () => seen(find.text(question)));
      expect(chip('Ganze Packung'), findsNothing);
      expect((await pack(tester))!.$1.packAmount, isNull);
    });

    testWidgets('von Hand in Milliliter: ein Tipp, und die Werte gelten auch je 100 ml', (tester) async {
      await open(tester);
      await show(tester, bar);
      await write(tester, 'Name des Lebensmittels', 'Hafermilch');
      await write(tester, 'Kilokalorien je 100 Gramm', '45');
      await write(tester, 'Menge in der ganzen Packung', '1000');
      await tap(tester, chip('Milliliter'));
      await tap(tester, said('Nährwerte gelten je 100 ml'));
      expect(said(sizeInGrams), findsNothing);
      expect(typed(tester, 'Kilokalorien je 100 Milliliter'), '45');
      expect(said('Eiweiß, Fett und Kohlenhydrate je 100 ml, freiwillig'), findsOneWidget);
      await wholePack(tester, 'etwa 450 kcal');
    });

    testWidgets('gespeichert ohne Größe gilt je 100 g, 900 ml vom Foto kommen nicht dazu', (tester) async {
      await tester.runAsync(() => db.savePack(bar, name: 'Eis Vanille', kcal100: 240, source: KcalSource.own));
      await open(tester);
      await show(tester, bar);
      await tap(tester, find.text('Packung ändern'));
      server.says({
        'name': 'Eis',
        'table': false,
        'kcal100': 130.0,
        'fat100': 7.0,
        'pack_amount': 900.0,
        'pack_unit': 'ml',
      });
      await shoot(tester, shootIt);
      expect(size(tester), '');
      expect(typed(tester, 'Kilokalorien je 100 Gramm'), '240');
      expect(typed(tester, 'Fett in Gramm je 100 Gramm'), '');
      expect(saying('Übernommen ist davon nichts'), findsNothing, reason: 'für eine Schätzung leert keiner etwas');
      expect(saying(sizeInGrams), findsOneWidget);
    });

    testWidgets('eine neue Zahl in der falschen Einheit lässt nicht still die alte Größe zählen', (tester) async {
      await tester.runAsync(known);
      await open(tester);
      await show(tester, bar);
      await tap(tester, find.text('Packung ändern'));
      await write(tester, 'Menge in der ganzen Packung', '900');
      await tap(tester, chip('Milliliter').last);
      await tap(tester, save.last);
      await until(tester, () => seen(said('Haferriegel Apfel')));
      expect(chip('Ganze Packung'), findsNothing);
      final code = (await pack(tester))!.$1;
      expect((code.packAmount, code.packUnit), (null, null));
    });

    testWidgets('hat Foto oder Open Food Facts die Einheit genannt, lässt sie sich nicht umstellen', (tester) async {
      final turn = said('Nährwerte gelten je 100 ml');
      server.says({'name': 'Eis Vanille', 'table': true, 'kcal100': 240.0, 'pack_unit': 'g'});
      await open(tester);
      await show(tester, bar);
      await shoot(tester, shootIt);
      await write(tester, 'Menge in der ganzen Packung', '900');
      await tap(tester, chip('Milliliter'));
      expect(said(sizeInGrams), findsOneWidget);
      expect(turn, findsNothing);

      web.known[cheese] = gouda;
      await open(tester);
      await show(tester, cheese);
      await tap(tester, chip('Milliliter'));
      expect(said(sizeInGrams), findsOneWidget);
      expect(turn, findsNothing);
    });

    testWidgets('umgestellt gilt auch das alte Stückgewicht nicht mehr, zurückgestellt schon', (tester) async {
      await tester.runAsync(
        () => db.savePack(bar, name: 'Hafermilch', kcal100: 45, source: KcalSource.own, pieceG: const Value(20)),
      );
      await open(tester);
      await show(tester, bar);
      await tap(tester, find.text('Packung ändern'));
      await write(tester, 'Menge in der ganzen Packung', '1000');
      await tap(tester, chip('Milliliter').last);
      await tap(tester, said('Nährwerte gelten je 100 ml'));
      await tap(tester, chip('Gramm').last);
      await tap(tester, said('Nährwerte gelten je 100 g'));
      await tap(tester, save.last);
      await until(tester, () => seen(said('Hafermilch, 1 kg')));
      expect((await pack(tester))!.$2.pieceG, 20);

      await tester.runAsync(
        () => db.savePack(cheese, name: 'Sojamilch', kcal100: 40, source: KcalSource.own, pieceG: const Value(20)),
      );
      await open(tester);
      await show(tester, cheese);
      await tap(tester, find.text('Packung ändern'));
      await write(tester, 'Menge in der ganzen Packung', '1000');
      await tap(tester, chip('Milliliter').last);
      await tap(tester, said('Nährwerte gelten je 100 ml'));
      await tap(tester, save.last);
      await until(tester, () => !seen(field('Name des Lebensmittels')));
      final (code, food) = (await pack(tester, cheese))!;
      expect((code.packAmount, code.packUnit, food.pieceG), (1000, FoodUnit.ml, null));
    });

    testWidgets('auch das Stückgewicht vom Foto geht beim Umstellen weg', (tester) async {
      server.says({'name': 'Hafermilch', 'table': true, 'pack_unit': 'g', 'piece_g': 30.0});
      await open(tester);
      await show(tester, bar);
      await shoot(tester, shootIt);
      await write(tester, 'Kilokalorien je 100 Gramm', '45');
      await write(tester, 'Menge in der ganzen Packung', '1000');
      await tap(tester, chip('Milliliter'));
      await tap(tester, said('Nährwerte gelten je 100 ml'));
      await tap(tester, save.last);
      await until(tester, () => seen(find.text(question)));
      expect((await pack(tester))!.$2.pieceG, isNull);
    });

    testWidgets('erst das Foto in ml, dann findet Open Food Facts Werte je 100 g: sie bleiben je 100 g', (
      tester,
    ) async {
      web.hitch = OffHitch.offline;
      server.says({'name': 'Eis Vanille', 'table': false, 'pack_amount': 900.0, 'pack_unit': 'ml'});
      await open(tester);
      await show(tester, bar);
      await shoot(tester, shootIt);
      web
        ..hitch = null
        ..known[bar] = (
          name: 'Eis',
          brand: '',
          amount: 450,
          unit: FoodUnit.g,
          kcal100: 200,
          macros100: const Macros(),
          portion: null,
        );
      await tap(tester, find.widgetWithText(OutlinedButton, 'Noch mal versuchen'));
      await until(tester, () => seen(said('kcal je 100 g')));
      expect(typed(tester, 'Kilokalorien je 100 Gramm'), '200');
      expect(said(sizeInGrams), findsOneWidget);
    });

    testWidgets('nennt Open Food Facts keine Einheit, gelten die Werte je 100 g', (tester) async {
      web.hitch = OffHitch.offline;
      server.says({'name': 'Eis Vanille', 'table': false, 'pack_amount': 900.0, 'pack_unit': 'ml'});
      await open(tester);
      await show(tester, bar);
      await shoot(tester, shootIt);
      web
        ..hitch = null
        ..known[bar] = (
          name: 'Eis',
          brand: '',
          amount: null,
          unit: null,
          kcal100: 200,
          macros100: const Macros(),
          portion: null,
        );
      await tap(tester, find.widgetWithText(OutlinedButton, 'Noch mal versuchen'));
      await until(tester, () => seen(said('kcal je 100 g')));
      expect(said(sizeInGrams), findsOneWidget);
      expect(said('Nährwerte gelten je 100 ml'), findsOneWidget);
    });

    testWidgets('gehört derselbe Name zu Werten je 100 g, sagt das Blatt es und lässt die Milliliter weg', (
      tester,
    ) async {
      await tester.runAsync(
        () => db.savePack(
          cheese,
          name: 'Eis Vanille',
          kcal100: 240,
          source: KcalSource.own,
          amount: 500,
          unit: FoodUnit.g,
        ),
      );
      server.says({'name': 'Eis Vanille', 'table': false, 'pack_amount': 900.0, 'pack_unit': 'ml'});
      await open(tester);
      await show(tester, bar);
      await shoot(tester, shootIt);
      expect(
        saying('„Eis Vanille“ zählt je 100 g, diese Packung in Milliliter. Ihre Größe wird deshalb nicht gespeichert.'),
        findsOneWidget,
      );
      await tap(tester, save.last);
      await until(tester, () => seen(find.text(question)));
      expect(chip('Ganze Packung'), findsNothing);
    });

    testWidgets('eine Packung ohne Größe übernimmt die Einheit der anderen Packung', (tester) async {
      await tester.runAsync(() async {
        await db.savePack(
          cheese,
          name: 'Eis',
          kcal100: 130,
          source: KcalSource.own,
          amount: 900,
          unit: FoodUnit.ml,
          pieceG: const Value(80),
        );
        await db.savePack(bar, name: 'Eis', kcal100: null, source: KcalSource.own, amount: 500, unit: FoodUnit.g);
      });
      await open(tester);
      await show(tester, bar);
      await tap(tester, find.text('Packung ändern'));
      expect(typed(tester, 'Kilokalorien je 100 Milliliter'), '130');
      await write(tester, 'Menge in der ganzen Packung', '500');
      expect(saying('Die Nährwerte gelten je 100 ml.'), findsOneWidget);
      await tap(tester, save.last);
      await until(tester, () => seen(find.text(question)));
      final (code, food) = (await pack(tester))!;
      expect((code.packAmount, food.kcal100, food.pieceG), (null, 130, 80));
    });

    group('eigene Nährwerte in der anderen Einheit', () {
      const strange = '„Eis“ zählt je 100 ml, hier stehen Werte je 100 g. Nimm für diese Packung einen anderen Namen.';
      bool ready(WidgetTester tester) => tester.widget<FilledButton>(save.last).onPressed != null;

      setUp(
        () => db.savePack(cheese, name: 'Eis', kcal100: 130, source: KcalSource.own, amount: 900, unit: FoodUnit.ml),
      );

      Future<void> otherStays(WidgetTester tester) async {
        final (code, food) = (await pack(tester, cheese))!;
        expect((food.kcal100, code.packAmount, code.packUnit), (130, 900, FoodUnit.ml));
      }

      testWidgets('in einer gespeicherten Packung: erst ein anderer Name, dann speichern', (tester) async {
        await tester.runAsync(
          () => db.savePack(bar, name: 'Eis', kcal100: null, source: KcalSource.own, amount: 500, unit: FoodUnit.g),
        );
        await open(tester);
        await show(tester, bar);
        await tap(tester, find.text('Packung ändern'));
        await write(tester, 'Menge in der ganzen Packung', '500');
        expect(find.text('Ist es eine andere Sorte, nimm einen anderen Namen.'), findsOneWidget);
        expect(saying('leer die Nährwerte'), findsNothing);
        await write(tester, 'Kilokalorien je 100 Milliliter', '');
        await write(tester, 'Kilokalorien je 100 Gramm', '240');
        expect(said(strange), findsOneWidget);
        expect(ready(tester), isFalse);
        await write(tester, 'Name des Lebensmittels', 'Eis am Stiel');
        expect(said(strange), findsNothing);
        await tap(tester, save.last);
        await until(tester, () => seen(said('Eis am Stiel, 500 g')));
        expect((await pack(tester))!.$2.kcal100, 240);
        await otherStays(tester);
      });

      testWidgets('bei einer neuen Nummer genauso', (tester) async {
        server.says({'name': 'Eis', 'table': true, 'kcal100': 240.0, 'pack_amount': 500.0, 'pack_unit': 'g'});
        await open(tester);
        await show(tester, bar);
        await shoot(tester, shootIt);
        expect(said(strange), findsOneWidget);
        expect(saying('hat bisher'), findsNothing);
        expect(ready(tester), isFalse);
        await otherStays(tester);
      });

      testWidgets('ein unveränderter Treffer von Open Food Facts auch', (tester) async {
        web.known[bar] = (
          name: 'Eis',
          brand: 'Hof',
          amount: 500,
          unit: FoodUnit.g,
          kcal100: 240,
          macros100: const Macros(),
          portion: null,
        );
        await open(tester);
        await show(tester, bar);
        expect(said(strange), findsOneWidget);
        expect(said('Nährwerte gelten je 100 ml'), findsNothing, reason: 'dort steht die Einheit');
        final go = find.ancestor(
          of: find.textContaining(RegExp('^(Stimmt|Speichern)\$')),
          matching: find.bySubtype<FilledButton>(),
        );
        expect(tester.widget<FilledButton>(go.last).onPressed, isNull);
        await tap(tester, chip('Eis Hof'));
        await tap(tester, save.last);
        await until(tester, () => seen(find.text(question)));
        expect((await pack(tester))!.$2.kcal100, 240);
        await otherStays(tester);
      });

      testWidgets('das Stückgewicht vom Foto kommt nicht zu Werten je 100 ml', (tester) async {
        server.says({'name': 'Eis', 'table': false, 'pack_amount': 500.0, 'pack_unit': 'g', 'piece_g': 50.0});
        await open(tester);
        await show(tester, bar);
        await shoot(tester, shootIt);
        await tap(tester, save.last);
        await until(tester, () => seen(find.text(question)));
        expect((await pack(tester, cheese))!.$2.pieceG, isNull);
        await otherStays(tester);
      });

      testWidgets('von Hand ohne Einheit: ein Tipp stellt sie um', (tester) async {
        await open(tester);
        await show(tester, bar);
        await write(tester, 'Name des Lebensmittels', 'Eis');
        await write(tester, 'Kilokalorien je 100 Gramm', '130');
        expect(said(strange), findsOneWidget);
        await tap(tester, said('Nährwerte gelten je 100 ml'));
        expect(said(strange), findsNothing);
        expect(typed(tester, 'Kilokalorien je 100 Milliliter'), '130');
        await write(tester, 'Menge in der ganzen Packung', '500');
        expect(said('Nährwerte gelten je 100 g'), findsNothing);
        await tap(tester, save.last);
        await until(tester, () => seen(said('Eis, 500 ml')));
        await otherStays(tester);
      });
    });

    testWidgets('eine mit der falschen Einheit gespeicherte Packung lässt sich umstellen', (tester) async {
      await tester.runAsync(
        () => db.savePack(
          bar,
          name: 'Hafermilch',
          kcal100: 45,
          source: KcalSource.own,
          amount: 1000,
          unit: FoodUnit.g,
          pieceG: const Value(90),
        ),
      );
      await open(tester);
      await show(tester, bar);
      await tap(tester, find.text('Packung ändern'));
      await tap(tester, chip('Milliliter').last);
      await tap(tester, said('Nährwerte gelten je 100 ml'));
      await tap(tester, save.last);
      await until(tester, () => seen(said('Hafermilch, 1 l')));
      final (code, food) = (await pack(tester))!;
      expect((code.packAmount, code.packUnit, food.pieceG), (1000, FoodUnit.ml, null));
    });

    testWidgets('wer geschätzte Werte durch eigene ersetzt, kann die Einheit umstellen', (tester) async {
      server.says({'name': 'Eis', 'table': false, 'kcal100': 130.0, 'pack_unit': 'ml'});
      await open(tester);
      await show(tester, bar);
      await shoot(tester, shootIt);
      await write(tester, 'Kilokalorien je 100 Milliliter', '240');
      await write(tester, 'Menge in der ganzen Packung', '500');
      await tap(tester, chip('Gramm'));
      await tap(tester, said('Nährwerte gelten je 100 g'));
      await tap(tester, save.last);
      await until(tester, () => seen(said('Eis, 500 g')));
      expect((await pack(tester))!.$2.kcal100, 240);
    });

    testWidgets('neu getippt in der anderen Einheit gilt das alte Stückgewicht nicht mehr', (tester) async {
      await tester.runAsync(
        () => db.savePack(
          bar,
          name: 'Eis',
          kcal100: 130,
          source: KcalSource.own,
          amount: 900,
          unit: FoodUnit.ml,
          pieceG: const Value(90),
        ),
      );
      await open(tester);
      await show(tester, bar);
      await tap(tester, find.text('Packung ändern'));
      await write(tester, 'Kilokalorien je 100 Milliliter', '');
      await tap(tester, chip('Gramm').last);
      await write(tester, 'Kilokalorien je 100 Gramm', '240');
      await write(tester, 'Menge in der ganzen Packung', '500');
      await tap(tester, save.last);
      await until(tester, () => seen(said('Eis, 500 g')));
      expect((await pack(tester))!.$2.pieceG, isNull);
    });

    testWidgets('nach „Rückgängig“ kommt die alte Größe beim nächsten Scan nicht wieder', (tester) async {
      await tester.runAsync(() async {
        final undo = await db.savePack(
          bar,
          name: 'Eis Vanille',
          kcal100: 130,
          source: KcalSource.own,
          amount: 900,
          unit: FoodUnit.ml,
        );
        await undo();
      });
      server.says({'name': 'Eis Vanille', 'table': true, 'kcal100': 240.0, 'pack_unit': 'g'});
      await open(tester);
      await show(tester, bar);
      await shoot(tester, shootIt);
      await tap(tester, save.last);
      await until(tester, () => seen(find.text(question)));
      expect(said('Eis Vanille'), findsOneWidget);
      expect(chip('Ganze Packung'), findsNothing);
    });

    testWidgets('eine gute Größe bleibt gespeichert, wenn die neue nicht passt', (tester) async {
      await tester.runAsync(known);
      await open(tester);
      await show(tester, bar);
      await tap(tester, find.text('Packung ändern'));
      await tap(tester, chip('Milliliter').last);
      expect(said(sizeInGrams), findsOneWidget);
      await tap(tester, save.last);
      await until(tester, () => seen(said('Haferriegel Apfel, 150 g')));
      expect((await pack(tester))!.$1.packUnit, FoodUnit.g);
    });
  });

  group('„Packung ändern“', () {
    Future<void> change(WidgetTester tester) async {
      await tester.runAsync(known);
      await open(tester);
      await show(tester, bar);
      await tap(tester, find.text('Packung ändern'));
    }

    testWidgets('neuer Name, noch kein Stückgewicht: es fragt danach', (tester) async {
      await change(tester);
      await write(tester, 'Name des Lebensmittels', 'Nussriegel');
      await tap(tester, save.last);
      await until(tester, () => seen(said('Nussriegel, 150 g')));
      expect(saying('wiegt .'), findsNothing);
      expect(find.text('Was wiegt ein Stück?'), findsOneWidget);
      await write(tester, 'Gramm je Stück', '50');
      expect(said('etwa 210 kcal'), findsOneWidget);
      await tap(tester, enter);
      expect((await pack(tester))!.$2.pieceG, 50);
    });

    testWidgets('„Gehört zu etwas anderem“ ohne Stückgewicht fragt auch', (tester) async {
      await change(tester);
      await tap(tester, find.text('Gehört zu etwas anderem'));
      await write(tester, 'Name des Lebensmittels', 'Nussriegel');
      await tap(tester, save.last);
      await until(tester, () => seen(said('Nussriegel, 150 g')));
      expect(find.text('Was wiegt ein Stück?'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('das Wort fürs Stück geht mit', (tester) async {
      await tester.runAsync(
        () => db.saveMeal(MealsCompanion(day: Value(day), name: const Value('Butterkeks, 2 Kekse'))),
      );
      await change(tester);
      await write(tester, 'Name des Lebensmittels', 'Butterkeks');
      await tap(tester, save.last);
      await until(tester, () => seen(said('Butterkeks, 150 g')));
      expect(chip('1 Keks'), findsOneWidget);
    });

    testWidgets('das Wort vom Foto bleibt', (tester) async {
      await open(tester);
      await show(tester, bar);
      await shoot(tester, shootIt);
      await tap(tester, save.last);
      await until(tester, () => seen(chip('1 Riegel')));
      await tap(tester, find.text('Packung ändern'));
      await write(tester, 'Name des Lebensmittels', 'Hafer Apfel');
      await tap(tester, save.last);
      await until(tester, () => seen(said('Hafer Apfel, 150 g')));
      expect(chip('1 Riegel'), findsOneWidget);
    });

    testWidgets('geleerte Kalorien sind weg, Rückgängig holt sie zurück', (tester) async {
      await change(tester);
      await write(tester, 'Kilokalorien je 100 Gramm', '');
      await tap(tester, save.last);
      await until(tester, () => seen(find.text('Die Kalorien sind noch unbekannt.')));
      final food = (await pack(tester))!.$2;
      expect((food.kcal100, food.source, food.sourceKey, food.fat100), (null, null, null, 14));
      await outside(tester);
      await tester.tap(find.text('Rückgängig'));
      await settle(tester);
      final was = (await pack(tester))!.$2;
      expect((was.kcal100, was.source), (412, KcalSource.own));
    });

    testWidgets('geleerte Kalorien treffen nur diese Packung, dafür braucht sie einen eigenen Namen', (tester) async {
      await tester.runAsync(() async {
        await known();
        await db.savePack(cheese, name: 'Haferriegel Apfel', kcal100: null, source: KcalSource.own);
      });
      await open(tester);
      await show(tester, bar);
      await tap(tester, find.text('Packung ändern'));
      await write(tester, 'Kilokalorien je 100 Gramm', '');
      const others =
          '„Haferriegel Apfel“ hat noch andere Packungen, ohne Kalorien wären sie auch dort weg. '
          'Nimm für diese Packung einen anderen Namen.';
      expect(said(others), findsOneWidget);
      expect(tester.widget<FilledButton>(save.last).onPressed, isNull);
      await write(tester, 'Name des Lebensmittels', 'Haferriegel Birne');
      expect(said(others), findsNothing);
      await tap(tester, save.last);
      await until(tester, () => seen(said('Haferriegel Birne, 150 g')));
      expect((await pack(tester))!.$2.kcal100, isNull);
      expect((await pack(tester, cheese))!.$2.kcal100, 412);
      await outside(tester);
      await tester.tap(find.text('Rückgängig'));
      await settle(tester);
      expect((await pack(tester))!.$2.kcal100, 412);
    });

    testWidgets('zwei Lebensmittel mit gleichem Namen: es bleibt das von der Packung', (tester) async {
      await tester.runAsync(() async {
        await known();
        await db
            .into(db.groceries)
            .insert(
              GroceriesCompanion.insert(
                id: 'doppelt',
                name: 'Haferriegel Apfel',
                kind: GroceryKind.food,
                updatedAt: DateTime.now(),
              ),
            );
      });
      final id = (await pack(tester))!.$2.id;
      await open(tester);
      await show(tester, bar);
      await tap(tester, find.text('Packung ändern'));
      await write(tester, 'Kilokalorien je 100 Gramm', '400');
      await tap(tester, save.last);
      await until(tester, () => !seen(field('Name des Lebensmittels')));
      final food = (await pack(tester))!.$2;
      expect((food.id, food.kcal100, food.pieceG), (id, 400, 25));
    });
  });

  testWidgets('an der Zutat gibt es das Foto auch, danach steht der Wert an ihr', (tester) async {
    final (id, line) = await read(tester, () async {
      final id = await db.saveDish(
        const DishesCompanion(name: Value('Pausenbrot'), effort: Value(Effort.quick)),
        '50 g Riegel',
      );
      return (id, (await db.dishLines(id)).single);
    });
    await frame(
      tester,
      (kit) => Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => fillWorth(
              context,
              db,
              spot: LineSpot(line.id),
              part: (
                name: 'Riegel',
                amount: 50,
                unit: FoodUnit.g,
                groceryId: null,
                grams: 50,
                kcal100: null,
                macros100: const Macros(),
              ),
              label: '50 g Riegel',
              scan: kit,
            ),
            child: const Text('Los'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Los'));
    await until(tester, () => seen(find.widgetWithText(OutlinedButton, 'Scannen')));
    await tap(tester, find.widgetWithText(OutlinedButton, 'Scannen'));
    await until(tester, () => scanners.live.isNotEmpty);
    scanners.show(bar);
    await until(tester, () => seen(shootIt));
    await shoot(tester, shootIt);
    await tap(tester, save.last);
    await until(tester, () => seen(find.text('Gespeichert: Haferriegel Apfel')));
    expect(find.text(question), findsNothing);
    final food = (await pack(tester))!.$2;
    expect((food.kcal100, food.pieceG), (412, 25));
    expect((await read(tester, () => db.dishLines(id))).single.groceryId, food.id);
  });

  testWidgets('an der Zutat stehen Werte je 100 ml auch so da', (tester) async {
    final (line, food) = await read(tester, () async {
      await db.savePack(bar, name: 'Milch', kcal100: 64, source: KcalSource.own, amount: 1000, unit: FoodUnit.ml);
      final id = await db.saveDish(
        const DishesCompanion(name: Value('Kakao'), effort: Value(Effort.quick)),
        '250 ml Milch',
      );
      return ((await db.dishLines(id)).single, (await db.packOf(bar))!.$2);
    });
    await frame(
      tester,
      (kit) => Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => fillWorth(
              context,
              db,
              spot: LineSpot(line.id),
              part: (
                name: 'Milch',
                amount: 250,
                unit: FoodUnit.ml,
                groceryId: food.id,
                grams: 250,
                kcal100: 64,
                macros100: const Macros(),
              ),
              label: '250 ml Milch',
            ),
            child: const Text('Los'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Los'));
    await until(tester, () => seen(find.text('Selbst eintragen')));
    expect(saying('Bisher 64 kcal je 100 ml.'), findsOneWidget);
    await tap(tester, find.text('Selbst eintragen'));
    expect(said('kcal je 100 ml'), findsOneWidget);
    expect(saying('Kohlenhydrate je 100 ml'), findsOneWidget);
    expect(field('Eiweiß in Gramm je 100 Milliliter'), findsOneWidget);
    await write(tester, 'Kilokalorien je 100 Milliliter', '950');
    expect(saying('Mehr als 900 kcal je 100 ml'), findsOneWidget);
  });

  testWidgets('lässt sich die Nummer nicht nachsehen, sagt es das Blatt, und es geht noch mal', (tester) async {
    await tester.runAsync(known);
    await open(tester);
    await tester.runAsync(() => db.customStatement('ALTER TABLE barcodes RENAME TO weg'));
    await show(tester, bar);
    expect(find.text('Nachsehen klappt gerade nicht. Von Hand geht es trotzdem.'), findsOneWidget);
    await tester.runAsync(() => db.customStatement('ALTER TABLE weg RENAME TO barcodes'));
    await tap(tester, find.widgetWithText(OutlinedButton, 'Noch mal versuchen'));
    await until(tester, () => seen(yes));
    await tap(tester, yes);
    await until(tester, () => seen(find.text(question)));
  });

  group('Der Wecker geht vor', () {
    testWidgets('offene Kamera und offener Scanner lassen sofort los und gehen danach weiter', (tester) async {
      addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
      await life(tester, AppLifecycleState.resumed);
      await open(tester);
      await tap(tester, scan);
      await until(tester, () => scanners.live.isNotEmpty);
      final ringing = life(tester, AppLifecycleState.inactive);
      expect(scanners.live, isEmpty);
      await ringing;
      await life(tester, AppLifecycleState.resumed);
      await until(tester, () => scanners.live.isNotEmpty);
      scanners.show(bar);
      await settle(tester);

      await camera(tester, shootIt);
      final lens = lenses.last;
      await life(tester, AppLifecycleState.inactive);
      expect(lens.closed, 1);
      await life(tester, AppLifecycleState.resumed);
      await until(tester, () => tester.widget<Shutter>(find.byType(Shutter)).onPressed != null);
      await tester.tap(find.byType(Shutter));
      await until(tester, () => server.asked.isNotEmpty);
      await settle(tester);
      expect(typed(tester, 'Kilokalorien je 100 Gramm'), '412');
    });
  });

  group('Kalorien aus', () {
    setUp(() => db.savePrefs(const SettingsCompanion(kcalOn: Value(false))));

    testWidgets('eintragen geht, nirgends steht eine Zahl dazu', (tester) async {
      web.known[cheese] = gouda;
      await open(tester);
      await show(tester, cheese);
      expect(said('Gouda jung, 400 g. Stimmt das?'), findsOneWidget);
      expect(saying('kcal'), findsNothing);
      expect(saying('Eiweiß'), findsNothing);
      await tap(tester, yes);
      await until(tester, () => seen(find.text(question)));
      await tap(tester, chip('1 Stück'));
      expect(saying('kcal'), findsNothing);
      expect(saying('Kalorien'), findsNothing);
      expect(find.text('Was wiegt ein Stück?'), findsNothing);
      await tap(tester, enter);
      final meal = (await meals(tester)).single;
      expect((meal.name, meal.kcalMin, meal.proteinMin), ('Gouda jung, 1 Stück', null, null));
    });

    testWidgets('vom Foto kommt nur, was zu sehen ist: Name und Größe, keine ungeprüften Nährwerte', (tester) async {
      await open(tester);
      await show(tester, bar);
      await shoot(tester, find.widgetWithText(OutlinedButton, 'Packung fotografieren'));
      expect(saying('kcal'), findsNothing);
      expect(saying('1 Riegel wiegt 25 g'), findsOneWidget);
      await tap(tester, save.last);
      await until(tester, () => seen(find.text(question)));
      final (code, food) = (await pack(tester))!;
      expect((food.name, food.kcal100, food.protein100, code.packAmount), ('Haferriegel Apfel', null, null, 150));
    });

    testWidgets('bekannte Nährwerte bleiben, die Größe in der anderen Einheit kommt nicht dazu', (tester) async {
      await tester.runAsync(
        () => db.savePack(
          cheese,
          name: 'Eis',
          kcal100: 240,
          macros: const Macros(fat: 12),
          source: KcalSource.own,
          amount: 500,
          unit: FoodUnit.g,
        ),
      );
      web.known[bar] = (
        name: 'Eis',
        brand: '',
        amount: 900,
        unit: FoodUnit.ml,
        kcal100: 130,
        macros100: const Macros(fat: 7),
        portion: null,
      );
      await open(tester);
      await show(tester, bar);
      expect(saying('Ihre Größe wird deshalb nicht gespeichert.'), findsOneWidget);
      await tap(tester, yes);
      await until(tester, () => seen(find.text(question)));
      final (code, food) = (await pack(tester))!;
      expect((food.kcal100, food.fat100, code.packAmount, code.packUnit), (240, 12, null, null));
      expect((await pack(tester, cheese))!.$1.packAmount, 500);
    });

    testWidgets('Werte je 100 g kommen nicht ungesehen zu einer Packung in Milliliter', (tester) async {
      await tester.runAsync(
        () => db.savePack(
          cheese,
          name: 'Gouda jung',
          kcal100: null,
          source: KcalSource.own,
          amount: 900,
          unit: FoodUnit.ml,
        ),
      );
      web.known[bar] = gouda;
      await open(tester);
      await show(tester, bar);
      await tap(tester, yes);
      await until(tester, () => seen(find.text(question)));
      final food = (await pack(tester, cheese))!.$2;
      expect((food.kcal100, food.fat100), (null, null));
    });

    testWidgets('eine neue Größe löscht die ausgeblendeten Nährwerte nicht', (tester) async {
      await tester.runAsync(known);
      await open(tester);
      await show(tester, bar);
      await tap(tester, find.text('Packung ändern'));
      await write(tester, 'Menge in der ganzen Packung', '200');
      await tap(tester, save.last);
      await until(tester, () => seen(find.text(question)));
      final (code, food) = (await pack(tester))!;
      expect((food.kcal100, food.fat100, food.source, code.packAmount), (412, 14, KcalSource.own, 200));
    });

    testWidgets('eine gespeicherte Packung ohne Kalorien geht gleich zur Menge', (tester) async {
      await tester.runAsync(() => known(kcal100: null));
      await open(tester);
      await show(tester, bar);
      expect(find.text(question), findsOneWidget);
    });
  });

  for (final (kind, look, scale) in [
    ('hell', Brightness.light, 1.0),
    ('dunkel', Brightness.dark, 1.0),
    ('200', Brightness.light, 2.0),
    ('200_dunkel', Brightness.dark, 2.0),
  ]) {
    testWidgets('Bilder, Tippflächen, Kontrast und Vorlesen, $kind', (tester) async {
      final semantics = tester.ensureSemantics();
      final tall = scale == 1 ? 1700.0 : 4000.0;
      Future<void> shot(String name) async {
        tester.view.physicalSize = Size(360, scale == 1 ? 892 : 780);
        await settle(tester);
        expect(tester.takeException(), isNull, reason: name);
        await takePicture(tester, 'packung_${name}_$kind');
        tester.view.physicalSize = Size(360, tall);
        await settle(tester);
        expect(tester.takeException(), isNull, reason: name);
        await takePicture(tester, 'packung_${name}_ganz_$kind');
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline), reason: name);
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline), reason: name);
        await expectLater(tester, meetsGuideline(textContrastGuideline), reason: name);
      }

      void alone(String text) =>
          expect(tester.getSemantics(said(text)).flagsCollection.isTextField, isFalse, reason: '$text steht für sich');

      server.says({...oats, 'table': false, 'piece_g': null});
      await open(tester, scale: scale, look: look, height: tall);
      await shot('eintragen');
      await show(tester, bar);
      await shot('unbekannt');
      await shoot(tester, shootIt);
      alone(guessed);
      await shot('gelesen');
      await tap(tester, chip('Milliliter'));
      alone(sizeInGrams);
      await shot('einheit');
      await tap(tester, chip('Gramm'));
      await tap(tester, save.last);
      await until(tester, () => seen(find.text(question)));
      await shot('menge_leer');
      await tap(tester, chip('1 Riegel'));
      alone('Ohne das Gewicht bleiben die Kalorien unbekannt.');
      await shot('menge_gewicht');
      await write(tester, 'Wie viele sind in der Packung?', '6');
      alone('Ein Stück wiegt dann 25 g.');
      await tap(tester, enter);
      await until(tester, () => !seen(find.text(question)));
      await open(tester, scale: scale, look: look, height: tall);
      await show(tester, bar);
      alone('etwa 100 kcal');
      await shot('menge');

      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(kcalOn: Value(false))));
      await open(tester, scale: scale, look: look, height: tall);
      await show(tester, bar);
      await shot('ohne_kalorien');

      await frame(
        tester,
        (kit) => Scaffold(
          body: FoodScreen(db: db, live: ValueNotifier<Today?>(null), selected: true, scan: kit),
        ),
        scale: scale,
        look: look,
        height: tall,
      );
      await until(tester, () => seen(scan));
      tester.view.physicalSize = Size(360, scale == 1 ? 892 : 780);
      await settle(tester);
      await takePicture(tester, 'packung_essen_$kind');
      semantics.dispose();
    });
  }
}
