import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart' show PlatformException, rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/cabinet.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/photo_files.dart';
import 'package:schritt/data/plate.dart';
import 'package:schritt/features/food/meal_sheet.dart';
import 'package:schritt/features/month/photo_pick.dart';
import 'package:schritt/features/shell/camera_screen.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/features/wake/lens.dart';
import 'package:schritt/src/rust/api/food.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/sync/account.dart';
import 'package:schritt/sync/api.dart';
import 'package:schritt/theme.dart';

import 'ai_server.dart';
import 'fakes.dart';
import 'keystore.dart';
import 'pictures.dart';

const waiting = 'Kriegich schaut sich das Foto an …';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  late Directory dir;
  late String day;
  late Keystore store;
  late AiServer server;
  late List<PhotoLens> lenses;
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUpAll(() async {
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    rootBundle.clear();
    lensCloser.forget();
    dir = Directory.systemTemp.createTempSync('teller');
    db = await bareDb(dir: dir);
    await db.savePrefs(const SettingsCompanion(foodOn: Value(true), kcalOn: Value(true)));
    await db.notePlateTold();
    day = await db.today();
    store = Keystore()..plugIn();
    store.entries['sync_refresh'] = 'r0';
    server = AiServer();
    lenses = [];
  });
  tearDown(() async {
    store.unplug();
    messenger.setMockMethodCallHandler(photoChannel, null);
    await db.close();
    dir.deleteSync(recursive: true);
  });

  // 400 g zu 230 kcal in zwei Portionen, also 460 je Portion
  Future<Pot> chili({String name = 'Chili', String? on, String more = ''}) async {
    final id = await db.saveDish(
      DishesCompanion(name: Value(name), effort: const Value(Effort.cook), servings: const Value(2)),
      '400 g Hackfleisch\n1 Dose Bohnen$more',
    );
    final line = (await db.dishLines(id)).first;
    await db.pickKcal(
      LineSpot(line.id),
      kcal100: const Value(230),
      source: const Value(KcalSource.own),
      sourceKey: const Value(null),
    );
    return db.cook(await db.dish(id), on ?? day);
  }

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

  final foto = find.widgetWithText(OutlinedButton, 'Foto');
  final gallery = find.widgetWithText(OutlinedButton, 'Aus der Galerie');
  final stop = find.widgetWithText(OutlinedButton, 'Abbrechen');
  final save = find.widgetWithText(FilledButton, 'Speichern');

  Finder field(String label) => find.descendant(
    of: find.byWidgetPredicate((w) => w is Semantics && w.properties.label == label),
    matching: find.byType(TextField),
  );

  String typed(WidgetTester tester) => tester.widget<TextField>(field('Was gab es?')).controller!.text;

  Future<void> open(
    WidgetTester tester, {
    bool withServer = true,
    double scale = 1,
    Brightness look = Brightness.light,
    double height = 2400,
    Meal? meal,
  }) async {
    tester.view.physicalSize = Size(360, height);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    final account = Account(
      ApiClient(Uri.parse('https://sicherung.example/'), client: () => MockClient(server.call)),
      pauses: const [],
    );
    final photos = PhotoKit(
      waker: FakeWaker(),
      lens: () {
        lenses.add(PhotoLens());
        return lenses.last;
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: buildTheme(look),
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showMealSheet(
                context,
                db,
                ValueNotifier<Today?>(null),
                meal: meal,
                scan: (
                  web: FakeOpenFood(),
                  waker: FakeWaker(),
                  scanner: FakeScanners().call,
                  plates: withServer ? (account: account, photos: photos) : null,
                ),
              ),
              child: const Text('Los'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Los'));
    await until(tester, () => seen(field('Was gab es?')));
    // so lange ist ein neues Sheet gegen Doppeltipps gesperrt
    await tester.pump(const Duration(milliseconds: 420));
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await settle(tester);
  }

  // bis der Server gefragt ist
  Future<void> shoot(WidgetTester tester) async {
    final before = server.asked.length;
    await tap(tester, foto);
    await until(
      tester,
      () => seen(find.byType(Shutter)) && tester.widget<Shutter>(find.byType(Shutter)).onPressed != null,
    );
    await tester.tap(find.byType(Shutter));
    await until(tester, () => server.asked.length > before, 'gefragt');
    await settle(tester);
  }

  Future<List<Meal>> meals(WidgetTester tester) => read(tester, db.liveMeals);

  List<String> left() => [
    for (final f in dir.listSync(recursive: true))
      if (f is File) f.path,
  ];

  group('ein Topf erkannt', () {
    setUp(() => server.says({'ref': 1, 'portions': 1.5, 'name': 'Chili'}));

    testWidgets('steht als Satz da und füllt das Blatt, gespeichert wird erst mit „Speichern“', (tester) async {
      final pot = await read(tester, () => chili(on: daysBefore(day, 1)));
      await open(tester);
      await shoot(tester);
      expect(said('Sieht nach Chili von gestern aus, etwa 1,5 Portionen.'), findsOneWidget);
      expect(typed(tester), 'Chili');
      expect(saying('Ergibt'), findsOneWidget);
      expect(await meals(tester), isEmpty);

      await tap(tester, save);
      final meal = (await meals(tester)).single;
      expect((meal.potId, meal.share, meal.shareKind), (pot.id, 1.5, ShareKind.portion));
      expect((meal.kcalMin, meal.kcalMax), (null, null));

      await tester.tap(find.text('Rückgängig'));
      await settle(tester);
      expect(await meals(tester), isEmpty);
    });

    testWidgets('alles lässt sich vorher ändern', (tester) async {
      await tester.runAsync(chili);
      await open(tester);
      await shoot(tester);
      await tap(tester, find.byTooltip('Eine halbe Portion weniger'));
      await tap(tester, find.text('Gestern'));
      await tap(tester, save);
      final meal = (await meals(tester)).single;
      // aus einem Topf von heute gab es gestern noch nichts
      expect((meal.day, meal.potId, meal.share), (daysBefore(day, 1), null, 1));
    });

    testWidgets('ein anderer Name hebt den Vorschlag auf', (tester) async {
      await tester.runAsync(chili);
      await open(tester);
      await shoot(tester);
      await tester.enterText(field('Was gab es?'), 'Suppe');
      await settle(tester);
      expect(saying('Sieht nach'), findsNothing);
      await tap(tester, save);
      final meal = (await meals(tester)).single;
      expect((meal.name, meal.potId), ('Suppe', null));
    });

    testWidgets('Kalorien aus: nur das Gericht, keine Menge und keine Zahl', (tester) async {
      await tester.runAsync(chili);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(kcalOn: Value(false))));
      await open(tester);
      await shoot(tester);
      expect(said('Sieht nach Chili von heute aus.'), findsOneWidget);
      expect(saying('kcal'), findsNothing);
      await tap(tester, save);
      final meal = (await meals(tester)).single;
      expect((meal.name, meal.share, meal.shareKind, meal.kcalMin), ('Chili', null, null, null));
    });
  });

  group('was Mika beim Warten tippt', () {
    late Completer<http.Response> held;
    setUp(() {
      held = Completer();
      server.answer = () => held.future;
    });

    Future<void> answers(WidgetTester tester, Map<String, Object?> json) async {
      held.complete(AiServer.reply(json));
      await until(tester, () => !seen(said(waiting)));
      await settle(tester);
    }

    testWidgets('„Gestern“: vom Topf von heute bleibt nur der Name', (tester) async {
      await tester.runAsync(chili);
      await open(tester);
      await shoot(tester);
      await tap(tester, find.text('Gestern'));
      await answers(tester, {'ref': 1, 'portions': 1.5, 'name': 'Chili con Carne'});
      expect(said('Sieht nach Chili aus.'), findsOneWidget);
      await tap(tester, save);
      final meal = (await meals(tester)).single;
      expect((meal.day, meal.name, meal.potId, meal.share), (daysBefore(day, 1), 'Chili', null, null));
    });

    testWidgets('die eigene Menge bleibt, die aus einem Vorschlag nicht', (tester) async {
      await tester.runAsync(chili);
      await open(tester);
      await shoot(tester);
      await answers(tester, {'ref': 1, 'portions': 1.5, 'name': 'Chili'});
      server.says({'ref': 1, 'portions': 3, 'name': 'Chili'});
      await shoot(tester);
      expect(said('Sieht nach Chili von heute aus, etwa 3 Portionen.'), findsOneWidget);

      held = Completer();
      server.answer = () => held.future;
      await shoot(tester);
      await tap(tester, find.byTooltip('Eine halbe Portion weniger'));
      await answers(tester, {'ref': 1, 'portions': 1, 'name': 'Chili'});
      expect(said('Sieht nach Chili von heute aus.'), findsOneWidget);
      await tap(tester, save);
      expect((await meals(tester)).single.share, 2.5);
    });

    testWidgets('auch vor dem Foto gewählt, und auch wenn es kein Topf ist', (tester) async {
      await open(tester);
      await tap(tester, find.byTooltip('Eine halbe Portion mehr'));
      await tap(tester, find.byTooltip('Eine halbe Portion mehr'));
      await shoot(tester);
      await answers(tester, {'name': 'Pizza', 'kcal_low': 500, 'kcal_high': 900});
      await tap(tester, save);
      final meal = (await meals(tester)).single;
      expect((meal.name, meal.share, meal.kcalMin), ('Pizza', 1.5, 500));
    });

    testWidgets('Eiweiß, Fett und Kohlenhydrate vom Foto: eigene Zahl gilt, weglassen geht', (tester) async {
      const pizza = {
        'name': 'Pizza',
        'kcal_low': 500,
        'kcal_high': 900,
        'protein': {'low': 20, 'high': 35},
        'fat': {'low': 18, 'high': 40},
      };
      await open(tester);
      await shoot(tester);
      await answers(tester, pizza);
      expect(saying('Eiweiß etwa 31 g · Fett etwa 35 g · Kohlenhydrate unbekannt'), findsOneWidget);
      await tap(tester, find.text('Eiweiß, Fett, Kohlenhydrate'));
      await tester.enterText(field('Fett in Gramm in der ganzen Mahlzeit'), '25');
      await tap(tester, save);
      final meal = (await meals(tester)).single;
      expect((meal.proteinMin, meal.proteinMax), (20, 35));
      expect((meal.fatMin, meal.fatMax, meal.carbsMin), (25, 25, null));

      await open(tester);
      server.says(pizza);
      await shoot(tester);
      await tap(tester, find.text('Schätzung weglassen'));
      expect(saying('Eiweiß etwa'), findsNothing);
    });

    testWidgets('Gramm bleibt Gramm', (tester) async {
      await tester.runAsync(chili);
      await open(tester);
      server.says({'ref': 1, 'portions': 1, 'name': 'Chili'});
      await shoot(tester);
      await tap(tester, find.text('Gramm'));
      await tester.enterText(field('Gegessen in Gramm'), '300');
      await shoot(tester);
      await tap(tester, save);
      final meal = (await meals(tester)).single;
      expect((meal.share, meal.shareKind), (300, ShareKind.grams));
    });

    testWidgets('selbst geleert bleibt leer', (tester) async {
      await tester.runAsync(chili);
      await open(tester);
      server.says({'ref': 1, 'portions': 1, 'name': 'Chili'});
      await shoot(tester);
      await tap(tester, find.text('Leeren'));
      await shoot(tester);
      await tap(tester, save);
      expect((await meals(tester)).single.share, isNull);
    });

    testWidgets('Kalorien aus: die eigene Menge bleibt', (tester) async {
      await tester.runAsync(chili);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(kcalOn: Value(false))));
      await open(tester);
      await shoot(tester);
      await tap(tester, find.byTooltip('Eine halbe Portion mehr'));
      await tap(tester, find.byTooltip('Eine halbe Portion mehr'));
      await answers(tester, {'ref': 1, 'portions': 3, 'name': 'Chili'});
      await tap(tester, save);
      expect((await meals(tester)).single.share, 1.5);
    });
  });

  testWidgets('ohne Foto: auf „Gestern“ geändert, verliert die Mahlzeit auch einen gelöschten Topf', (tester) async {
    final meal = await read(tester, () async {
      final pot = await chili();
      await db.saveMeal(
        MealsCompanion(day: Value(day), name: const Value('Chili'), dishId: Value(pot.dishId), potId: Value(pot.id)),
      );
      await db.deletePot(pot.id);
      return (await db.liveMeals()).single;
    });
    await open(tester, meal: meal);
    await tap(tester, find.text('Gestern'));
    await tap(tester, save);
    final after = (await meals(tester)).single;
    expect((after.day, after.potId), (daysBefore(day, 1), null));
  });

  group('nur geschätzt', () {
    setUp(() => server.says({'name': 'Pizza', 'kcal_low': 500, 'kcal_high': 900}));

    testWidgets('gezeigt wird eine Zahl, gespeichert die Spanne', (tester) async {
      await open(tester);
      await shoot(tester);
      expect(said('Sieht nach Pizza aus: etwa 800 kcal, geschätzt.'), findsOneWidget);
      expect(typed(tester), 'Pizza');
      await tap(tester, save);
      final meal = (await meals(tester)).single;
      expect((meal.name, meal.potId, meal.share), ('Pizza', null, null));
      expect((meal.kcalMin, meal.kcalMax), (500, 900));
    });

    testWidgets('Name, Portionen und Schätzung stehen gleich unter dem Satz, andere Gerichte hinter einem Knopf', (
      tester,
    ) async {
      final dishes = find.byKey(const ValueKey('auswahl'));
      final others = find.text('Anderes Gericht wählen');
      await tester.runAsync(chili);
      await open(tester, height: 740);
      expect(dishes, findsOneWidget);
      expect(others, findsNothing);
      await shoot(tester);
      for (final f in [
        field('Was gab es?'),
        find.byTooltip('Eine halbe Portion mehr'),
        said('Nach dem Foto etwa 800 kcal, eher zu hoch geschätzt.'),
      ]) {
        expect(f.hitTestable(), findsOneWidget);
      }
      final tops = [
        for (final f in [
          saying('Sieht nach Pizza aus'),
          field('Was gab es?'),
          find.text('Portionen'),
          saying('Nach dem Foto'),
          foto,
          others,
          find.text('Wann?'),
        ])
          tester.getTopLeft(f).dy,
      ];
      expect(tops, [...tops]..sort());
      expect(dishes, findsNothing);

      await tester.enterText(field('Was gab es?'), 'Flammkuchen');
      await settle(tester);
      expect(dishes, findsNothing);
      await tap(tester, others);
      expect(others, findsNothing);
      await tap(tester, find.text('Chili von heute'));
      final meal = (await meals(tester)).single;
      expect((meal.name, meal.share, meal.kcalMin), ('Chili', 1, null));
      expect(meal.potId, isNotNull);
    });

    testWidgets('ein erkannter Topf und ein Fehler lassen das Blatt, wie es war', (tester) async {
      await tester.runAsync(chili);
      await open(tester);
      server.says({'error': 'ai_unreadable'}, 422);
      await shoot(tester);
      expect(find.byKey(const ValueKey('auswahl')), findsOneWidget);
      server.says({'ref': 1, 'portions': 1, 'name': 'Chili'});
      await shoot(tester);
      expect(find.byKey(const ValueKey('auswahl')), findsOneWidget);
      expect(find.text('Anderes Gericht wählen'), findsNothing);
    });

    testWidgets('beim nächsten Foto steht „Abbrechen“ gleich unter dem Satz', (tester) async {
      await open(tester);
      await shoot(tester);
      final held = Completer<http.Response>();
      server.answer = () => held.future;
      await shoot(tester);
      expect(tester.getTopLeft(stop).dy, lessThan(tester.getTopLeft(field('Was gab es?')).dy));
      expect(typed(tester), 'Pizza');
      held.complete(AiServer.reply({'name': 'Suppe'}));
      await until(tester, () => typed(tester) == 'Suppe');
    });

    testWidgets('die eigene Zahl gilt mehr', (tester) async {
      await open(tester);
      await shoot(tester);
      await tester.enterText(field('Kalorien der ganzen Mahlzeit'), '700');
      await settle(tester);
      expect(said('Sieht nach Pizza aus.'), findsOneWidget);
      await tap(tester, save);
      final meal = (await meals(tester)).single;
      expect((meal.kcalMin, meal.kcalMax), (700, 700));
    });

    testWidgets('die eigene Zahl steht beim nächsten Foto oben, ohne Foto nur im Feld', (tester) async {
      await open(tester);
      await tester.enterText(field('Kalorien der ganzen Mahlzeit'), '800');
      await settle(tester);
      expect(saying('Deine Zahl'), findsNothing);
      await shoot(tester);
      expect(said('Deine Zahl: 800 kcal.'), findsOneWidget);
      server.says({'name': 'Salat', 'kcal_low': 100, 'kcal_high': 200});
      await shoot(tester);
      expect(said('Sieht nach Salat aus.'), findsOneWidget);
      expect(said('Deine Zahl: 800 kcal.'), findsOneWidget);
      expect(
        tester.getTopLeft(said('Deine Zahl: 800 kcal.')).dy,
        lessThan(tester.getTopLeft(find.text('Anderes Gericht wählen')).dy),
      );
      await tester.enterText(field('Kalorien der ganzen Mahlzeit'), '');
      await settle(tester);
      expect(saying('Deine Zahl'), findsNothing);
      expect(saying('Nach dem Foto'), findsOneWidget);
    });

    testWidgets('ein besserer Name behält sie, weglassen geht mit einem Tipp', (tester) async {
      await open(tester);
      await shoot(tester);
      await tester.enterText(field('Was gab es?'), 'Flammkuchen');
      await settle(tester);
      expect(said('Nach dem Foto etwa 800 kcal, eher zu hoch geschätzt.'), findsOneWidget);
      await tap(tester, find.widgetWithText(TextButton, 'Schätzung weglassen'));
      expect(saying('geschätzt'), findsNothing);
      await tap(tester, save);
      final meal = (await meals(tester)).single;
      expect((meal.name, meal.kcalMin, meal.kcalMax), ('Flammkuchen', null, null));
    });

    testWidgets('die gezählten Teile stehen darunter, bis eine eigene Zahl gilt', (tester) async {
      const parts = [
        {'name': 'Wurststück', 'count': 8, 'grams': 150, 'kcal': 450},
        {'name': 'Currysoße', 'grams': 80, 'kcal': 100},
        {'name': 'Pommes', 'count': 1, 'grams': 1200, 'kcal': 3360},
      ];
      server.says({'name': 'Wurst mit Soße', 'kcal_low': 3520, 'kcal_high': 4300, 'parts': parts});
      await open(tester);
      await shoot(tester);
      final lines = ['8 × Wurststück, 150 g, 450 kcal', 'Currysoße, 80 g, 100 kcal', 'Pommes, 1.200 g, 3.360 kcal'];
      for (final text in lines) {
        expect(said(text), findsOneWidget);
      }
      await tester.enterText(field('Kalorien der ganzen Mahlzeit'), '900');
      await settle(tester);
      expect(saying('Wurststück'), findsNothing);
      await tester.enterText(field('Kalorien der ganzen Mahlzeit'), '');
      await settle(tester);
      expect(said(lines.first), findsOneWidget);
      await tap(tester, find.widgetWithText(TextButton, 'Schätzung weglassen'));
      expect(saying('Wurststück'), findsNothing);
    });

    testWidgets('ein Topf aus den Chips hat seine eigenen Kalorien', (tester) async {
      final pot = await read(tester, chili);
      await open(tester);
      await shoot(tester);
      await tap(tester, find.text('Anderes Gericht wählen'));
      await tap(tester, find.text('Chili von heute'));
      final meal = (await meals(tester)).single;
      expect((meal.potId, meal.kcalMin, meal.kcalMax), (pot.id, null, null));
    });

    testWidgets('Kalorien aus: nur der Name', (tester) async {
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(kcalOn: Value(false))));
      await open(tester);
      await shoot(tester);
      expect(said('Sieht nach Pizza aus.'), findsOneWidget);
      expect(saying('kcal'), findsNothing);
      expect(saying('Schätzung'), findsNothing);
      await tap(tester, save);
      final meal = (await meals(tester)).single;
      expect((meal.name, meal.kcalMin, meal.kcalMax), ('Pizza', null, null));
    });

    testWidgets('ein zweites Foto ersetzt das erste ganz', (tester) async {
      await tester.runAsync(chili);
      await open(tester);
      await shoot(tester);
      server.says({'ref': 1, 'portions': 1, 'name': 'Chili'});
      await shoot(tester);
      expect(said('Sieht nach Chili von heute aus, etwa 1 Portion.'), findsOneWidget);
      expect(saying('geschätzt'), findsNothing);
      server.says({'name': 'Pizza', 'kcal_low': 500, 'kcal_high': 900});
      await shoot(tester);
      await tap(tester, save);
      final meal = (await meals(tester)).single;
      expect((meal.name, meal.potId, meal.share, meal.kcalMin), ('Pizza', null, null, 500));
    });
  });

  group('was hinausgeht', () {
    setUp(() => server.says({'name': 'Pizza', 'kcal_low': 500, 'kcal_high': 900}));

    testWidgets('das Foto kleiner und neu geschrieben, ohne Ort und Zeit', (tester) async {
      expect(latin1.decode(photo), allOf(contains(place), contains(taken), contains('Exif')));
      await open(tester);
      await shoot(tester);
      final sent = base64Decode(server.body['image']! as String);
      expect(sent.take(3), [0xff, 0xd8, 0xff]);
      final text = latin1.decode(sent);
      for (final trace in ['Exif', 'GPS', place, taken, 'http://ns.adobe.com']) {
        expect(text.contains(trace), isFalse, reason: trace);
      }
      expect(server.asked.single.headers['Authorization'], 'Bearer a1');
    });

    testWidgets('dazu nur Töpfe: Nummer, Name, Portionen und Zutaten', (tester) async {
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(kcalGoal: Value(2345), heightCm: Value(187)));
        await db.saveMeal(MealsCompanion(day: Value(day), name: const Value('Döner'), kcalMin: const Value(777)));
        await chili(on: daysBefore(day, 3));
        await chili(name: 'Suppe');
        await chili(name: 'Zu alt', on: daysBefore(day, 4));
      });
      await open(tester);
      await shoot(tester);
      expect(server.body.keys, ['image', 'pots']);
      expect(server.body['pots'], [
        {
          'ref': 1,
          'name': 'Suppe',
          'servings': 2,
          'ingredients': ['Hackfleisch', 'Bohnen aus der Dose'],
        },
        {
          'ref': 2,
          'name': 'Chili',
          'servings': 2,
          'ingredients': ['Hackfleisch', 'Bohnen aus der Dose'],
        },
      ]);
    });

    testWidgets('kein Mittel, weder als Name noch als Zutat', (tester) async {
      await tester.runAsync(() async {
        await chili(
          name: 'Suppe',
          more: '\n1 TL Beispielin\n1 Ibuprofen\n1 Aspirin\n1 Päckchen Dr. Oetker Vanillezucker',
        );
        await chili(name: 'Tee mit Beispielin');
        await db.saveMed(
          MedsCompanion(name: const Value('Beispielin 20 mg'), perIntake: const Value(1), startDay: Value(day)),
          [8 * 60],
        );
      });
      await open(tester);
      await shoot(tester);
      final pot = (server.body['pots']! as List).single as Map<String, Object?>;
      // die Nummer zählt weiter über alle Töpfe, sonst meint die Antwort einen anderen
      expect((pot['ref'], pot['name']), (2, 'Suppe'));
      expect(pot['ingredients'], ['Hackfleisch', 'Bohnen aus der Dose', 'Dr. Oetker Vanillezucker']);
      expect(
        server.asked.single.body.toLowerCase(),
        allOf([
          for (final drug in ['beispielin', 'ibuprofen', 'aspirin']) isNot(contains(drug)),
        ]),
      );
    });

    testWidgets('auch kein Name aus der Hausapotheke, selbst weggeworfen und mit ausgeschaltetem Bereich', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await chili(name: 'Suppe', more: '\n1 TL Quastelin');
        await chili(name: 'Tee mit Quastelin');
        await db.saveCabinet((kind: CabinetKind.remedy, name: 'Quastelin', place: null, placeName: '', expires: null));
        await db.dropCabinet(await db.liveCabinet());
        await db.savePrefs(const SettingsCompanion(cabinetOn: Value(false)));
      });
      await open(tester);
      await shoot(tester);
      expect(((server.body['pots']! as List).single as Map<String, Object?>)['name'], 'Suppe');
      expect(server.asked.single.body, isNot(contains('Quastelin')));
    });

    testWidgets('höchstens 20 Töpfe, die neuesten', (tester) async {
      await tester.runAsync(() async {
        for (var n = 1; n <= 22; n++) {
          await chili(name: 'Topf $n');
        }
      });
      await open(tester);
      await shoot(tester);
      final pots = (server.body['pots']! as List).cast<Map<String, Object?>>();
      expect(pots, hasLength(20));
      expect([for (final p in pots) p['ref']], [for (var n = 1; n <= 20; n++) n]);
      expect(pots.first['name'], 'Topf 22');
    });

    testWidgets('aus der Galerie genauso, und im App-Ordner bleibt nichts liegen', (tester) async {
      messenger.setMockMethodCallHandler(photoChannel, (call) async {
        final path = (call.arguments as Map)['path'] as String;
        expect(path, startsWith('${dir.path}/photos/plate/'));
        File(path)
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(photo);
        return '2026-12-23';
      });
      await open(tester);
      await tap(tester, gallery);
      await until(tester, () => seen(saying('Sieht nach Pizza aus')));
      final text = latin1.decode(base64Decode(server.body['image']! as String));
      expect(text.contains(place) || text.contains('Exif'), isFalse);
      expect(left(), isEmpty);
    });
  });

  group('kein Foto', () {
    testWidgets('Galerie abgebrochen: alles wie vorher', (tester) async {
      messenger.setMockMethodCallHandler(photoChannel, (_) async => null);
      await open(tester);
      await tap(tester, gallery);
      expect(foto, findsOneWidget);
      expect(server.asked, isEmpty);
    });

    testWidgets('Galerie scheitert mitten im Schreiben: ein Satz, nichts bleibt liegen', (tester) async {
      messenger.setMockMethodCallHandler(photoChannel, (call) async {
        File('${(call.arguments as Map)['path']}.1')
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(photo);
        throw PlatformException(code: 'unreadable');
      });
      await open(tester);
      await tap(tester, gallery);
      await until(tester, () => seen(said('Das Foto ließ sich nicht holen. Versuch es mit einem anderen.')));
      expect(left(), isEmpty);
      expect(server.asked, isEmpty);
    });

    testWidgets('aus der Kamera wieder zurück', (tester) async {
      await open(tester);
      await tap(tester, foto);
      await until(tester, () => seen(find.byType(Shutter)));
      await tap(tester, find.text('Ohne Foto weiter'));
      expect(foto, findsOneWidget);
      expect(server.asked, isEmpty);
      expect(left(), isEmpty);
    });
  });

  test('was ein Absturz liegen ließ, räumt der nächste Start weg', () async {
    for (final name in ['a.jpg', 'b.jpg.1']) {
      File('${dir.path}/$plateFolder/$name')
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(photo);
    }
    await sweepPhotos(db, DateTime.now());
    expect(left(), isEmpty);
  });

  group('Fehler', () {
    const byHand = 'Von Hand geht es trotzdem.';
    final hitches = <String, (FutureOr<http.Response> Function(), String)>{
      'kein Netz': (
        () => throw http.ClientException('weg'),
        'Gerade kein Netz, oder dein Server ist nicht zu erreichen. $byHand',
      ),
      'Server aus, der Proxy davor antwortet': (
        () => http.Response('<html>', 502),
        'Dein Server antwortet gerade nicht richtig. $byHand',
      ),
      for (final (code, status, text) in const [
        ('ai_off', 503, 'Die Fotoerkennung ist auf deinem Server aus. $byHand'),
        ('ai_busy', 503, 'Gerade ist zu viel los. Versuch es in ein paar Minuten noch mal. $byHand'),
        ('too_many', 429, 'Gerade ist zu viel los. Versuch es in ein paar Minuten noch mal. $byHand'),
        (
          'ai_limit',
          429,
          'Für heute sind alle Anfragen an die KI verbraucht. Nach Mitternacht geht es wieder. $byHand',
        ),
        ('ai_unreadable', 422, 'Auf dem Foto war kein Essen zu erkennen. Versuch es mit einem anderen. $byHand'),
        ('too_large', 413, 'Das hat nicht geklappt. $byHand'),
        ('bad_request', 400, 'Das hat nicht geklappt. $byHand'),
        ('wartung', 503, 'Das hat nicht geklappt. $byHand'),
      ])
        code: (() => AiServer.reply({'error': code}, status), text),
    };
    for (final MapEntry(key: name, value: (answer, text)) in hitches.entries) {
      testWidgets('$name: ein ruhiger Satz, danach geht beides weiter', (tester) async {
        server.answer = answer;
        await open(tester);
        await shoot(tester);
        expect(said(text), findsOneWidget);
        expect(foto, findsOneWidget);
        expect(left(), isEmpty);
        await tester.enterText(field('Was gab es?'), 'Brot');
        await tap(tester, save);
        expect((await meals(tester)).single.name, 'Brot');
      });
    }

    testWidgets('abgemeldet: der Satz bleibt, die Knöpfe gehen, beim nächsten Mal steht nichts mehr da', (
      tester,
    ) async {
      server.refused = () => AiServer.reply({'error': 'session_revoked'}, 401);
      await open(tester);
      await tap(tester, foto);
      await until(tester, () => seen(find.byType(Shutter)));
      await settle(tester);
      await tester.tap(find.byType(Shutter));
      const text = 'Dein Server möchte eine neue Anmeldung. Die machst du in den Einstellungen unter „Server“. $byHand';
      await until(tester, () => seen(said(text)));
      expect([foto, gallery, stop], everyElement(findsNothing));
      expect(server.asked, isEmpty);
      await tester.enterText(field('Was gab es?'), 'Brot');
      await tap(tester, save);
      expect((await meals(tester)).single.name, 'Brot');

      await open(tester);
      expect([foto, gallery], everyElement(findsNothing));
    });

    testWidgets('eine Topfnummer, die es nicht gibt, ist nur ein Name', (tester) async {
      server.says({'ref': 7, 'portions': 1, 'name': 'Eintopf'});
      await open(tester);
      await shoot(tester);
      expect(said('Sieht nach Eintopf aus.'), findsOneWidget);
    });
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets('auch wenn das Blatt gescrollt war, ist der Satz danach zu sehen, ${(scale * 100).round()} %', (
      tester,
    ) async {
      await open(tester, scale: scale, height: 740);
      // unter dem Griff des Blatts fängt der scrollende Teil an
      final top = tester.getRect(find.byType(SingleChildScrollView)).top;
      for (final (json, status, text) in [
        ({'name': 'Pizza', 'kcal_low': 500, 'kcal_high': 900}, 200, 'Sieht nach Pizza aus'),
        ({'error': 'ai_limit'}, 429, 'Für heute sind'),
      ]) {
        server.says(json, status);
        await Scrollable.ensureVisible(tester.element(gallery));
        await shoot(tester);
        await until(tester, () => seen(saying(text)));
        final line = tester.getRect(saying(text));
        expect(line.top, greaterThanOrEqualTo(top), reason: text);
        expect(line.top, lessThan(300), reason: text);
      }
    });
  }

  group('Warten', () {
    late Completer<http.Response> held;
    setUp(() {
      held = Completer();
      server.answer = () => held.future;
    });

    void late() => held.complete(AiServer.reply({'name': 'Pizza', 'kcal_low': 500, 'kcal_high': 900}));

    testWidgets('„Abbrechen“ gilt sofort, eine späte Antwort ändert nichts mehr', (tester) async {
      await open(tester);
      await shoot(tester);
      expect(said(waiting), findsOneWidget);
      expect(foto, findsNothing);
      await tap(tester, stop);
      expect(said(waiting), findsNothing);
      expect(foto, findsOneWidget);
      late();
      await settle(tester);
      expect(typed(tester), '');
      expect(saying('Sieht nach'), findsNothing);
      expect(left(), isEmpty);
    });

    testWidgets('ganz nach unten scrollen bricht nicht ab', (tester) async {
      await open(tester, height: 500, scale: 2);
      await shoot(tester);
      await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -5000));
      await settle(tester);
      expect(said(waiting).hitTestable(), findsNothing);
      late();
      await until(tester, () => typed(tester) == 'Pizza');
      expect(server.asked, hasLength(1));
    });

    testWidgets('wer selbst tippt, braucht das Foto nicht mehr', (tester) async {
      await open(tester);
      await shoot(tester);
      await tester.enterText(field('Was gab es?'), 'Brot');
      await settle(tester);
      expect(said(waiting), findsNothing);
      late();
      await settle(tester);
      expect(typed(tester), 'Brot');
      await tap(tester, save);
      expect((await meals(tester)).single.kcalMin, isNull);
    });

    testWidgets('das Blatt geht einfach zu, ohne Nachfrage', (tester) async {
      await open(tester);
      await shoot(tester);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.byType(MealSheet), findsNothing);
      late();
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(await meals(tester), isEmpty);
    });

    testWidgets('Doppeltipps: eine Kamera, ein Foto, eine Anfrage, eine Mahlzeit', (tester) async {
      await open(tester);
      await tester.tap(foto);
      await tester.tap(foto, warnIfMissed: false);
      await until(tester, () => seen(find.byType(Shutter)));
      expect(find.byType(PhotoCameraScreen<Uint8List>, skipOffstage: false), findsOneWidget);
      await settle(tester);
      await tester.tap(find.byType(Shutter));
      await tester.tap(find.byType(Shutter), warnIfMissed: false);
      await until(tester, () => server.asked.isNotEmpty);
      late();
      await until(tester, () => seen(saying('Sieht nach')));
      expect(server.asked, hasLength(1));
      await tester.tap(save);
      await tester.tap(save, warnIfMissed: false);
      await settle(tester);
      expect(await meals(tester), hasLength(1));
    });
  });

  group('vor dem ersten Mal', () {
    setUp(() async {
      await db.delete(db.hintsDismissed).go();
      server.says({'name': 'Pizza', 'kcal_low': 500, 'kcal_high': 900});
    });

    testWidgets('steht da, was verschickt wird; ohne „Weiter“ geht keine Kamera auf', (tester) async {
      await open(tester);
      await tap(tester, foto);
      expect(find.text('Was verschickt wird'), findsOneWidget);
      expect(lenses, isEmpty);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(lenses, isEmpty);

      await tap(tester, foto);
      expect(find.text('Was verschickt wird'), findsOneWidget);
      await tap(tester, find.widgetWithText(FilledButton, 'Weiter'));
      await until(tester, () => seen(find.byType(Shutter)));
      await tap(tester, find.text('Ohne Foto weiter'));

      await tap(tester, foto);
      expect(find.text('Was verschickt wird'), findsNothing);
      await until(tester, () => seen(find.byType(Shutter)));
    });

    for (final look in Brightness.values) {
      for (final scale in [1.0, 2.0]) {
        testWidgets('passt auf 360 dp, ${look.name}, ${(scale * 100).round()} %', (tester) async {
          await open(tester, scale: scale, look: look, height: 740);
          await tap(tester, foto);
          await takePicture(tester, 'hinweis-${look.name}-${(scale * 100).round()}');
          expect(find.widgetWithText(FilledButton, 'Weiter').hitTestable(), findsOneWidget);
          await expectLater(tester, meetsGuideline(textContrastGuideline));
          expect(tester.takeException(), isNull);
        });
      }
    }
  });

  group('kein toter Knopf', () {
    testWidgets('ohne Server im Bau', (tester) async {
      await open(tester, withServer: false);
      expect([foto, gallery], everyElement(findsNothing));
    });

    testWidgets('ohne Anmeldung', (tester) async {
      store.entries.clear();
      await open(tester);
      expect([foto, gallery], everyElement(findsNothing));
      expect(server.turns, 0);
    });
  });

  group('Aussehen', () {
    for (final look in Brightness.values) {
      for (final scale in [1.0, 2.0]) {
        final kind = '${look.name}-${(scale * 100).round()}';
        testWidgets('Knöpfe, Warten, Vorschlag und Fehler passen auf 360 dp, $kind', (tester) async {
          final talk = tester.ensureSemantics();
          Future<void> fits(String name) async {
            await takePicture(tester, '$name-$kind');
            // am Rand angeschnittenes und Ausgeblendetes zählte sonst als zu klein und zu blass
            tester.view.physicalSize = const Size(360, 4000);
            await settle(tester);
            await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
            await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
            await expectLater(tester, meetsGuideline(textContrastGuideline));
            expect(tester.takeException(), isNull, reason: name);
            tester.view.physicalSize = const Size(360, 740);
            await settle(tester);
          }

          await tester.runAsync(() => chili(on: daysBefore(day, 1)));
          await open(tester, scale: scale, look: look, height: 740);
          await fits('knoepfe');
          final held = Completer<http.Response>();
          server.answer = () => held.future;
          await shoot(tester);
          expect(stop.hitTestable(), findsOneWidget);
          await fits('warten');
          held.complete(AiServer.reply({'ref': 1, 'portions': 1.5, 'name': 'Chili'}));
          final line = said('Sieht nach Chili von gestern aus, etwa 1,5 Portionen.');
          await until(tester, () => seen(line));
          expect(line.hitTestable(), findsOneWidget);
          final spoken = tester.getSemantics(line);
          expect(spoken.label, 'Sieht nach Chili von gestern aus, etwa 1,5 Portionen.');
          expect(spoken.flagsCollection.isLiveRegion, isTrue);
          await fits('topf');

          server.says({
            'name': 'Süßkartoffelauflauf mit Spinat und Feta aus dem Ofen',
            'kcal_low': 500,
            'kcal_high': 1200,
          });
          await shoot(tester);
          await fits('schaetzung');
          tester.view.physicalSize = const Size(360, 4000);
          await settle(tester);
          await tester.enterText(field('Kalorien der ganzen Mahlzeit'), '1200');
          tester.view.physicalSize = const Size(360, 740);
          await settle(tester);
          await fits('eigene');
          await tap(tester, find.text('Anderes Gericht wählen'));
          await fits('andere');
          server.says({'error': 'ai_limit'}, 429);
          await shoot(tester);
          await fits('fehler');
          talk.dispose();
        });
      }
    }
  });
}
