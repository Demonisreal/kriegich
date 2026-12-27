import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/ai_told.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/fridge.dart';
import 'package:schritt/data/never.dart';
import 'package:schritt/features/food/food.dart' show loadFoodIdeas;
import 'package:schritt/features/fridge/fridge.dart' show neverIdeas;
import 'package:schritt/features/fridge/fridge_dish.dart';
import 'package:schritt/features/fridge/fridge_ideas.dart';
import 'package:schritt/features/fridge/fridge_screen.dart';
import 'package:schritt/features/shell/camera_screen.dart';
import 'package:schritt/features/shell/suggestions.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/src/rust/api/food.dart' show Effort;
import 'package:schritt/src/rust/api/fridge.dart';
import 'package:schritt/src/rust/api/shop.dart' show Aisle;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/sync/account.dart';
import 'package:schritt/sync/api.dart';
import 'package:schritt/theme.dart';

import 'ai_server.dart';
import 'fakes.dart';
import 'keystore.dart';
import 'pictures.dart';

const day = '2027-01-12';

Map<String, Object?> idea(
  String name, {
  String effort = 'cook',
  List<String> uses = const ['Quark'],
  List<String> missing = const [],
  List<String> ingredients = const ['150 g Quark', '300 g Kartoffeln'],
  List<String> steps = const ['Kartoffeln weich kochen.', 'Mit dem Quark essen.'],
}) => {'name': name, 'effort': effort, 'uses': uses, 'missing': missing, 'ingredients': ingredients, 'steps': steps};

final potatoes = idea(
  'Kartoffeln mit Kräuterquark',
  missing: ['Schnittlauch'],
  ingredients: ['300 g Kartoffeln', '150 g Quark', 'Schnittlauch', 'Salz'],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DatedDb db;
  late Keystore store;
  late AiServer server;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    rootBundle.clear();
    db = await dbOn(day);
    await db.savePrefs(const SettingsCompanion(foodOn: Value(true), fridgeOn: Value(true)));
    await db.noteTold(AiTold.dishes);
    await db.saveFridgeRound([
      FridgeThing.typed('Quark').copyWith(first: true),
      FridgeThing.typed('Kartoffeln'),
      FridgeThing.typed('Zeug von Oma'),
    ]);
    store = Keystore()..plugIn();
    store.entries['sync_refresh'] = 'r0';
    server = AiServer()
      ..says({
        'dishes': [potatoes],
      });
  });
  tearDown(() async {
    store.unplug();
    await db.close();
  });

  bool seen(Finder f) => f.evaluate().isNotEmpty;

  Future<T> run<T>(WidgetTester tester, Future<T> Function() then) async => (await tester.runAsync(then)) as T;

  Future<void> until(WidgetTester tester, Finder f) async {
    for (var i = 0; i < 40 && !seen(f); i++) {
      await settled(tester, db);
    }
    expect(f, findsWidgets);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await until(tester, f);
    await tester.ensureVisible(f.first);
    await tester.pumpAndSettle();
    await tester.tap(f.first);
    await settled(tester, db);
  }

  Future<void> open(
    WidgetTester tester, {
    Brightness look = Brightness.light,
    double scale = 1,
    Size size = const Size(360, 3200),
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        debugShowCheckedModeBanner: false,
        theme: buildTheme(look),
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: FridgeScreen(
          db: db,
          live: ValueNotifier<Today?>(null),
          ai: (
            account: Account(
              ApiClient(Uri.parse('https://sicherung.example/'), client: () => MockClient(server.call)),
              pauses: const [],
            ),
            photos: PhotoKit(waker: FakeWaker()),
          ),
        ),
      ),
    );
    await until(tester, find.text('Das geht damit'));
  }

  final fetch = find.text('Neue Ideen holen');
  final send = find.widgetWithText(FilledButton, 'So abschicken');
  Finder chip(String name) =>
      find.descendant(of: find.byType(IdeasSheet), matching: find.widgetWithText(PickChip, name));
  Finder inRow(String name, String word) => find.descendant(
    of: find.byWidgetPredicate((w) => w is FridgeDishRow && w.fit.claude && w.fit.name == name),
    matching: find.text(word),
  );
  List<String> ideas(WidgetTester tester) => [
    for (final row in tester.widgetList<FridgeDishRow>(find.byType(FridgeDishRow)))
      if (row.fit.claude) row.fit.name,
  ];
  Future<List<String>> own(WidgetTester tester) =>
      run(tester, () async => [for (final d in await db.liveDishes()) d.name]);

  Future<void> asked(WidgetTester tester) async {
    await tap(tester, fetch);
    await tap(tester, send);
    for (var i = 0; i < 40 && seen(find.byType(IdeasSheet)); i++) {
      await settled(tester, db);
    }
    expect(find.byType(IdeasSheet), findsNothing);
  }

  testWidgets('ohne Anmeldung fehlt der Knopf', (tester) async {
    store.entries.clear();
    await open(tester);
    expect(fetch, findsNothing);
  });

  testWidgets('vor dem ersten Mal steht, was verschickt wird; zugemacht fragt nichts', (tester) async {
    await run(tester, () => db.delete(db.hintsDismissed).go());
    await open(tester);
    await tap(tester, fetch);
    expect(find.textContaining('nichts über dich'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settled(tester, db);
    expect(find.byType(IdeasSheet), findsNothing);
    expect(server.asked, isEmpty);
  });

  testWidgets('erst „So abschicken“ fragt, Weggelassenes und Unbekanntes steht nicht in der Anfrage', (tester) async {
    await run(
      tester,
      () => db.savePrefs(const SettingsCompanion(foodNever: Value('["Rosenkohl","Fisch","Ibuprofen","Shampoo"]'))),
    );
    await open(tester);
    await tap(tester, fetch);
    expect(server.asked, isEmpty);
    expect(find.text('Zuerst weg: Quark'), findsOneWidget);
    expect(find.text('Höchstens: Kochen'), findsOneWidget);
    expect(find.text('Das bleibt hier'), findsOneWidget);
    expect(find.textContaining('Zeug von Oma'), findsWidgets);
    expect(chip('Zeug von Oma'), findsNothing);
    await tap(tester, chip('Kartoffeln'));
    await tap(tester, send);
    await until(tester, find.text('Neue Ideen holen'));

    expect(server.asked.single.url.path, '/v1/ai/dishes');
    expect(server.body.keys, {'foods', 'first', 'never', 'effort'});
    expect(server.body['foods'], ['Quark']);
    expect(server.body['first'], ['Quark']);
    expect(server.body['effort'], 'cook');
    expect(server.body['never'], ['Rosenkohl', 'Fisch']);
    for (final word in ['Oma', 'Kartoffeln', 'Ibuprofen', 'Shampoo', day]) {
      expect(server.asked.single.body, isNot(contains(word)));
    }
  });

  testWidgets('über 40 Sachen: Gesehenes und Getipptes geht vor, der Rest steht mit Satz da', (tester) async {
    final all = await run(tester, loadFoodIdeas);
    final home = [
      for (final aisle in [Aisle.produce, Aisle.pantry]) ...?all.aisles[aisle],
    ].where((name) => !['Quark', 'Kartoffeln', 'Gouda'].contains(name)).take(45).toList();
    await run(tester, () async {
      for (final name in home) {
        final food = newId();
        await db
            .into(db.groceries)
            .insert(GroceriesCompanion.insert(id: food, name: name, kind: GroceryKind.food, updatedAt: DateTime.now()));
        await db
            .into(db.purchases)
            .insert(PurchasesCompanion.insert(id: newId(), groceryId: food, day: day, updatedAt: DateTime.now()));
      }
      await db.saveFridgeRound([
        FridgeThing.typed('Kartoffeln'),
        FridgeThing.photo(const PhotoFood(name: 'Gouda', sure: true), raw: false),
        FridgeThing.typed('Quark').copyWith(first: true),
      ]);
    });
    await open(tester);
    await tap(tester, fetch);
    await tap(tester, send);
    await until(tester, find.text('Neue Ideen holen'));
    final foods = (server.body['foods']! as List).cast<String>();
    expect(foods, hasLength(40));
    expect(foods.take(3), ['Quark', 'Kartoffeln', 'Gouda']);

    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1100)));
    await tap(tester, fetch);
    final over = home.where((name) => !foods.contains(name)).toList();
    expect(over, isNotEmpty);
    expect(find.text('Das bleibt hier'), findsOneWidget);
    final names = find.byWidgetPredicate(
      (w) => w is Text && w.data!.split(', ').toSet().containsAll(over) && w.data!.split(', ').length == over.length,
    );
    expect(names, findsOneWidget);
    expect(find.text('${over.length} Sachen bleiben hier, mehr als 40 gehen nicht auf einmal.'), findsOneWidget);
    await takePicture(tester, 'ideen-ueber-40');
  });

  testWidgets('nichts sicher Essbares: Satz, kein Knopf', (tester) async {
    await run(tester, () => db.saveFridgeRound([FridgeThing.typed('Zeug von Oma')]));
    await open(tester);
    await tap(tester, fetch);
    expect(find.text('Hier ist nichts dabei, was ich sicher als Lebensmittel kenne.'), findsOneWidget);
    expect(find.text('Eine Sache bleibt hier, weil ich sie nicht sicher als Lebensmittel kenne.'), findsOneWidget);
    expect(send, findsNothing);
  });

  testWidgets('eine Idee: gezählt auf dem Handy, Schritte mit festem Satz, Gericht erst nach dem Tipp', (tester) async {
    await open(tester);
    await asked(tester);
    const name = 'Kartoffeln mit Kräuterquark';
    expect(ideas(tester), [name]);
    expect(inRow(name, 'Fehlt: Schnittlauch'), findsOneWidget);
    expect(inRow(name, 'Damit wird weg: Quark'), findsOneWidget);
    expect(find.textContaining('Idee von Claude, nicht ausprobiert'), findsOneWidget);
    expect(await own(tester), isEmpty);

    await tap(tester, inRow(name, name));
    expect(find.text('Fleisch, Fisch und Eier ganz durchgaren.'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settled(tester, db);

    await tap(tester, inRow(name, 'Das mache ich'));
    expect(await own(tester), [name]);
    await tap(tester, inRow(name, 'Auf die Liste'));
    expect(await run(tester, () async => [for (final (_, g) in await db.shoppingList()) g.name]), ['Schnittlauch']);
    await tap(tester, inRow(name, 'Rückgängig'));
    expect(await own(tester), isEmpty);
    expect(await run(tester, () => db.planBetween(day, day)), isEmpty);
    expect(ideas(tester), [name]);
  });

  testWidgets('„Zu meinen Gerichten“ übernimmt Zutaten und Schritte, geplant wird dann dasselbe', (tester) async {
    await open(tester);
    await asked(tester);
    const name = 'Kartoffeln mit Kräuterquark';
    await tap(tester, inRow(name, 'Zu meinen Gerichten'));
    final (dish, lines) = await run(tester, () async {
      final dish = (await db.liveDishes()).single;
      return (dish, [for (final line in await db.dishLines(dish.id)) line.name]);
    });
    expect((dish.name, dish.servings), (name, 1));
    expect(dish.steps, 'Kartoffeln weich kochen.\nMit dem Quark essen.');
    expect(lines, containsAll(['Kartoffeln', 'Quark', 'Schnittlauch']));
    expect(inRow(name, 'Steht bei deinen Gerichten.'), findsOneWidget);
    expect(inRow(name, 'Zu meinen Gerichten'), findsNothing);
    await tap(tester, inRow(name, 'Das mache ich'));
    expect(await own(tester), [name]);
    await tap(tester, inRow(name, 'Rückgängig'));
    expect(await own(tester), [name]);
  });

  testWidgets('das Handy prüft nach: zu viel Fehlendes und Gemiedenes kommen nicht durch', (tester) async {
    await run(tester, () => db.savePrefs(const SettingsCompanion(foodNever: Value('["Zwiebeln","Sellerie"]'))));
    server.says({
      'dishes': [
        idea('Rahmkartoffeln', steps: ['Sellerie in die Soße geben.']),
        idea('Großer Auflauf', ingredients: ['Quark', 'Kartoffeln', 'Lauch', 'Nudeln', 'Paprika']),
        idea('Zwiebelkartoffeln', ingredients: ['Quark', 'Kartoffeln', '1 Zwiebeln']),
      ],
    });
    await open(tester);
    await tap(tester, fetch);
    await tap(tester, send);
    await until(tester, find.text(noIdea));
    expect(ideas(tester), isEmpty);
    expect(find.text('Noch mal versuchen'), findsOneWidget);
  });

  testWidgets('rohes Fleisch behält seinen Hinweis', (tester) async {
    await run(tester, () => db.saveFridgeRound([FridgeThing.typed('Hackfleisch'), FridgeThing.typed('Kartoffeln')]));
    server.says({
      'dishes': [
        idea('Hackpfanne', uses: ['Hackfleisch'], ingredients: ['200 g Hackfleisch', '300 g Kartoffeln']),
      ],
    });
    await open(tester);
    await asked(tester);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('ideen')),
        matching: find.textContaining('Schau auf das Verbrauchsdatum'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('wieder geöffnet stehen die Ideen von heute noch da', (tester) async {
    await run(
      tester,
      () => db.saveFridgeRound(
        [FridgeThing.typed('Quark'), FridgeThing.typed('Kartoffeln')],
        ideas: Value(
          jsonEncode({
            'dishes': [potatoes],
          }),
        ),
      ),
    );
    await open(tester);
    await until(tester, find.text('Neue Ideen'));
    expect(ideas(tester), ['Kartoffeln mit Kräuterquark']);
    expect(server.asked, isEmpty);
  });

  testWidgets('Warten mit Satz, „Abbrechen“ lässt alles, wie es war', (tester) async {
    final held = Completer<http.Response>();
    server.answer = () => held.future;
    await open(tester);
    await tap(tester, fetch);
    await tester.tap(send);
    await tester.pump();
    expect(find.text('Ich suche etwas Passendes. Das dauert etwa 10 Sekunden.'), findsOneWidget);
    await tap(tester, find.text('Abbrechen'));
    held.complete(
      AiServer.reply({
        'dishes': [potatoes],
      }),
    );
    await settled(tester, db);
    expect(find.byType(IdeasSheet), findsNothing);
    expect(ideas(tester), isEmpty);
  });

  for (final (name, answer, says) in [
    (
      'kein Netz',
      () => throw http.ClientException('weg'),
      'Gerade kein Netz, oder dein Server ist nicht zu erreichen. Deine Gerichte gehen trotzdem.',
    ),
    (
      'KI aus',
      () => AiServer.reply({'error': 'ai_off'}, 503),
      'Die KI ist auf deinem Server aus. Deine Gerichte gehen trotzdem.',
    ),
    (
      'Tagesgrenze',
      () => AiServer.reply({'error': 'ai_limit'}, 429),
      'Für heute sind alle Anfragen an die KI verbraucht. Nach Mitternacht geht es wieder. '
          'Deine Gerichte gehen trotzdem.',
    ),
    (
      'nicht angenommen',
      () => AiServer.reply({'error': 'bad_request'}, 400),
      'Mit diesen Angaben kommt dein Server nicht zurecht. Deine Gerichte gehen trotzdem.',
    ),
    ('nichts Brauchbares', () => AiServer.reply({'error': 'ai_unreadable'}, 422), noIdea),
  ]) {
    testWidgets('$name: eigener Satz, „Noch mal versuchen“', (tester) async {
      server.answer = answer;
      await open(tester);
      await tap(tester, fetch);
      await tap(tester, send);
      await until(tester, find.text(says));
      server.says({
        'dishes': [potatoes],
      });
      await tap(tester, find.text('Noch mal versuchen'));
      await until(tester, find.text('Neue Ideen'));
    });
  }

  test('was nur unter „fehlt“ steht, wird Zutat, Genanntes nicht zweimal', () async {
    final entry = ideaEntry(
      const FridgeIdea(
        name: 'Quarkreis',
        effort: Effort.cook,
        uses: ['Quark'],
        missing: ['Schnittlauch', 'Ei'],
        ingredients: ['Quark', 'Reis', '1 Bund Schnittlauch'],
        steps: ['Reis kochen.'],
      ),
      await loadFoodIdeas(),
    );
    expect(entry.ingredients, ['Quark', 'Reis', '1 Bund Schnittlauch', 'Ei']);
  });

  test('bei Fleisch, Fisch und Ei ist Durchgaren der letzte Schritt, sonst nicht', () async {
    final ideas = await loadFoodIdeas();
    bool heats(String line, {List<String> missing = const []}) => ideaEntry(
      FridgeIdea(
        name: 'Pfanne',
        effort: Effort.cook,
        uses: const [],
        missing: missing,
        ingredients: ['300 g Kartoffeln', line],
        steps: const ['Alles braten.'],
      ),
      ideas,
    ).steps.endsWith('\nFleisch, Fisch und Eier ganz durchgaren.');
    for (final line in [
      '200 g Hackfleisch',
      '1 Putenbrust',
      '1 Lachsfilet',
      '2 Eier',
      '1 Ei',
      '1 Eigelb',
      '2 Hühnereier',
    ]) {
      expect(heats(line), isTrue, reason: line);
    }
    expect(heats('150 g Quark', missing: ['Eier']), isTrue);
    for (final line in ['150 g Quark', '1 Eisbergsalat', '200 g Reis', 'Petersilie']) {
      expect(heats(line), isFalse, reason: line);
    }
  });

  testWidgets('die Warnung zieht in das übernommene Gericht mit um, auch bei Ei', (tester) async {
    await run(tester, () => db.saveFridgeRound([FridgeThing.typed('Eier'), FridgeThing.typed('Kartoffeln')]));
    server.says({
      'dishes': [
        idea('Bauernfrühstück', uses: ['Eier'], ingredients: ['3 Eier', '300 g Kartoffeln'], steps: ['Alles braten.']),
      ],
    });
    await open(tester);
    await asked(tester);
    await tap(tester, inRow('Bauernfrühstück', 'Bauernfrühstück'));
    expect(find.textContaining('Fleisch, Fisch und Eier ganz durchgaren.'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settled(tester, db);
    await tap(tester, inRow('Bauernfrühstück', 'Zu meinen Gerichten'));
    final dish = await run(tester, () async => (await db.liveDishes()).single);
    expect(dish.steps, 'Alles braten.\nFleisch, Fisch und Eier ganz durchgaren.');
  });

  testWidgets('„Rückgängig“ von „Zu meinen Gerichten“ geht mit „Das mache ich“ weg', (tester) async {
    await open(tester);
    await asked(tester);
    const name = 'Kartoffeln mit Kräuterquark';
    await tap(tester, inRow(name, 'Zu meinen Gerichten'));
    expect(find.widgetWithText(SnackBarAction, 'Rückgängig'), findsOneWidget);
    await tap(tester, inRow(name, 'Das mache ich'));
    expect(find.widgetWithText(SnackBarAction, 'Rückgängig'), findsNothing);
    expect(await own(tester), [name]);
  });

  testWidgets('über dem Knopf steht kein Satz über eigene Gerichte', (tester) async {
    await open(tester);
    expect(find.byType(FridgeDishRow), findsWidgets);
    expect(find.textContaining('Aus deinen Gerichten'), findsNothing);
    await run(tester, () => db.saveFridgeRound([FridgeThing.typed('Zeug von Oma')]));
    await open(tester);
    expect(find.byType(FridgeDishRow), findsNothing);
    expect(find.text('Damit fällt mir aus deinen Gerichten nichts ein.'), findsOneWidget);
    expect(fetch, findsOneWidget);
  });

  test('was die App selbst für die Nie-Liste vorschlägt, darf auch raus', () async {
    final ideas = await loadFoodIdeas();
    expect((await db.foodToSend(neverIdeas, ideas, await db.fridgeInput(ideas))).kept, isEmpty);
  });

  test('die Prüfung kennt Gang von Hand und Nährwerte', () async {
    final ideas = await loadFoodIdeas();
    final input = await db.fridgeInput(ideas);
    Future<FoodOnly> sorted() => db.foodToSend(['Omas Glas', 'Quark'], ideas, input);
    expect((await sorted()).kept, ['Omas Glas']);
    await db.putOnList([(name: 'Omas Glas', amount: null, unit: null, kind: GroceryKind.food, line: null)]);
    await db.update(db.groceries).write(const GroceriesCompanion(kcal100: Value(120)));
    expect((await sorted()).send, ['Omas Glas', 'Quark']);
  });

  for (final (look, scale) in [(Brightness.light, 1.0), (Brightness.dark, 1.0), (Brightness.light, 2.0)]) {
    testWidgets('Bilder: ${look.name}, $scale', (tester) async {
      final semantics = tester.ensureSemantics();
      await run(tester, () => db.savePrefs(const SettingsCompanion(foodNever: Value('["Rosenkohl","Fisch"]'))));
      await open(tester, look: look, scale: scale, size: Size(360, 1100 * scale));
      await tap(tester, fetch);
      await takePicture(tester, 'ideen-geht-raus-${look.name}-$scale');
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await tap(tester, send);
      await until(tester, find.text('Neue Ideen'));
      tester.view.physicalSize = Size(360, 2000 * scale);
      await settled(tester, db);
      await takePicture(tester, 'ideen-da-${look.name}-$scale');
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      expect(tester.takeException(), isNull);
      semantics.dispose();
    });
  }
}
