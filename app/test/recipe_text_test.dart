import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/ai_told.dart';
import 'package:schritt/data/cabinet.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/food/dish_editor.dart';
import 'package:schritt/features/food/text_sheet.dart';
import 'package:schritt/recipe/recipe_site.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/sync/account.dart';
import 'package:schritt/sync/api.dart';
import 'package:schritt/theme.dart';

import 'ai_server.dart';
import 'fakes.dart';
import 'keystore.dart';
import 'pictures.dart';

const soupText = 'Linsensuppe für 3\n250 g Linsen\n½ Bund Petersilie\nSalz\nLinsen 30 Minuten kochen.';
const soup = {
  'name': 'Linsensuppe',
  'servings': 3,
  'ingredients': [
    {'amount': 250, 'unit': 'g', 'name': 'Linsen'},
    {'amount': 0.5, 'unit': 'Bund', 'name': 'Petersilie'},
    {'name': 'Salz'},
  ],
  'steps': ['Linsen 30 Minuten kochen.'],
};
const soupLines = '250 g Linsen\n½ Bund Petersilie\nSalz';
const waiting = 'Kriegich liest das Rezept …';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late AppDb db;
  late Keystore store;
  late AiServer server;
  late FakeRecipes recipes;
  String? clipboard;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    rootBundle.clear();
    db = await bareDb();
    await db.noteTold(AiTold.recipe);
    store = Keystore()..plugIn();
    store.entries['sync_refresh'] = 'r0';
    server = AiServer()..says(soup);
    recipes = FakeRecipes()..hitch = RecipeHitch.noRecipe;
    clipboard = soupText;
    messenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => call.method == 'Clipboard.getData' && clipboard != null ? {'text': clipboard} : null,
    );
  });
  tearDown(() {
    store.unplug();
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    return db.close();
  });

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

  Finder field(String label) => find.descendant(
    of: find.byWidgetPredicate((w) => w is Semantics && w.properties.label == label),
    matching: find.byType(TextField),
  );
  String text(WidgetTester tester, String label) => tester.widget<TextField>(field(label)).controller!.text;
  String name(WidgetTester tester) => text(tester, 'Name');
  String lines(WidgetTester tester) => text(tester, 'Zutaten, eine je Zeile');
  String steps(WidgetTester tester) => text(tester, 'Schritte, einer je Zeile');

  final open = find.widgetWithText(OutlinedButton, 'Aus einem Text');
  final paste = find.widgetWithText(OutlinedButton, 'Text einfügen');
  final go = find.widgetWithText(FilledButton, 'Rezept lesen');
  final stop = find.widgetWithText(OutlinedButton, 'Abbrechen');

  Future<void> show(
    WidgetTester tester, {
    bool withServer = true,
    double scale = 1,
    Brightness look = Brightness.light,
    double height = 2400,
    Uri? link,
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
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        debugShowCheckedModeBanner: false,
        theme: buildTheme(look),
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: DishEditor(db: db, recipes: recipes, account: withServer ? account : null, link: link),
      ),
    );
    await until(tester, () => seen(find.byType(ChoiceChip)));
    await settle(tester);
  }

  Future<void> pasted(WidgetTester tester) async {
    await tap(tester, open);
    await tap(tester, paste);
    expect(text(tester, 'Text vom Rezept'), clipboard);
  }

  testWidgets('ein Mittel im Text hält das Rezept auf, bis Mika es herausnimmt', (tester) async {
    clipboard = '$soupText\nDenk an dein Candesartan';
    await show(tester);
    await pasted(tester);
    await tap(tester, go);
    expect(find.textContaining('Im Text steht „Candesartan“.'), findsOneWidget);
    expect(server.asked, isEmpty);
    await takePicture(tester, 'rezepttext-mittel');
    await tester.enterText(field('Text vom Rezept'), soupText);
    await tap(tester, go);
    await until(tester, () => server.asked.isNotEmpty);
    expect(server.asked.single.body, isNot(contains('Candesartan')));
  });

  testWidgets('ein Name aus der Hausapotheke hält es auch auf, selbst weggeworfen und mit ausgeschaltetem Bereich', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await db.saveCabinet((kind: CabinetKind.remedy, name: 'Quastelin', place: null, placeName: '', expires: null));
      await db.dropCabinet(await db.liveCabinet());
      await db.savePrefs(const SettingsCompanion(cabinetOn: Value(false)));
    });
    clipboard = '$soupText\nDenk an Quastelin';
    await show(tester);
    await pasted(tester);
    await tap(tester, go);
    expect(find.textContaining('Im Text steht „Quastelin“.'), findsOneWidget);
    expect(server.asked, isEmpty);
  });

  testWidgets('„Das ist kein Medikament“ gilt nur für dieses Wort', (tester) async {
    await tester.runAsync(
      () => db.saveMed(
        const MedsCompanion(name: Value('Ingwer Kapseln'), perIntake: Value(1), startDay: Value('2026-12-01')),
        [8 * 60],
      ),
    );
    clipboard = '$soupText\n1 Stück Ingwer\nEisen 2 mg je Portion';
    await show(tester);
    await pasted(tester);
    await tap(tester, go);
    expect(find.textContaining('Im Text steht „Ingwer“.'), findsOneWidget);
    await tester.enterText(field('Text vom Rezept'), '$clipboard\nIbuprofen kaufen');
    await tap(tester, find.text('Das ist kein Medikament'));
    expect(find.textContaining('Im Text steht „Ibuprofen“.'), findsOneWidget);
    expect(server.asked, isEmpty);
    await tester.enterText(field('Text vom Rezept'), clipboard!);
    await tap(tester, go);
    await until(tester, () => server.asked.isNotEmpty);
  });

  testWidgets('abgemeldet oder ohne Server bleibt alles wie bisher', (tester) async {
    store.entries.clear();
    await show(tester);
    expect(open, findsNothing);
    await show(tester, withServer: false);
    expect(open, findsNothing);
    expect(find.text('Aus einem Link'), findsOneWidget);
  });

  testWidgets('Vorschlag: Name, Zutaten, Portionen und Schritte, gespeichert wird erst mit „Speichern“', (
    tester,
  ) async {
    await tester.runAsync(() => db.delete(db.hintsDismissed).go());
    await show(tester);
    await pasted(tester);
    expect(server.asked, isEmpty);
    await tap(tester, go);
    expect(find.text('Was verschickt wird'), findsOneWidget);
    expect(server.asked, isEmpty);
    await tap(tester, find.text('Weiter'));
    await until(tester, () => !seen(find.byType(TextSheet)));
    expect(server.body, {'text': soupText});
    expect((name(tester), lines(tester), steps(tester)), ('Linsensuppe', soupLines, 'Linsen 30 Minuten kochen.'));
    expect(find.text('für 3 Portionen'), findsOneWidget);
    expect(find.text('Aus deinem Text. Schau drüber und ändere, was nicht passt.'), findsOneWidget);
    expect(await tester.runAsync(db.liveDishes), isEmpty);

    await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
    final dish = (await tester.runAsync(db.liveDishes))!.single;
    expect((dish.name, dish.servings, dish.sourceUrl), ('Linsensuppe', 3, null));
  });

  testWidgets('Eigenes bleibt stehen', (tester) async {
    await show(tester);
    await tester.enterText(field('Name'), 'Suppe wie früher');
    await tester.enterText(field('Zutaten, eine je Zeile'), '2 Lorbeerblätter');
    await tester.enterText(field('Schritte, einer je Zeile'), 'Großen Topf nehmen.');
    await tap(tester, find.byTooltip('Eine Portion mehr'));
    await tap(tester, find.byTooltip('Eine Portion mehr'));
    server.says({...soup}..remove('servings'));
    await pasted(tester);
    await tap(tester, go);
    await until(tester, () => !seen(find.byType(TextSheet)));
    expect(name(tester), 'Suppe wie früher');
    expect(lines(tester), '2 Lorbeerblätter\n$soupLines');
    expect(steps(tester), 'Großen Topf nehmen.\nLinsen 30 Minuten kochen.');
    expect(find.text('für 4 Portionen'), findsOneWidget);
    expect(find.text('Im Text steht nicht klar, für wie viele Portionen die Mengen gelten.'), findsOneWidget);
  });

  testWidgets('eine Menge, die nicht im Text steht, kommt nicht hinein', (tester) async {
    server.says({
      ...soup,
      'servings': 6,
      'ingredients': [
        {'amount': 400, 'unit': 'g', 'name': 'Linsen'},
      ],
    });
    await show(tester);
    await pasted(tester);
    await tap(tester, go);
    await until(tester, () => !seen(find.byType(TextSheet)));
    expect(lines(tester), 'Linsen');
    expect(find.text('für 2 Portionen'), findsOneWidget);
    expect(find.textContaining('Bei Linsen bin ich mir mit der Menge nicht sicher.'), findsOneWidget);
  });

  testWidgets('vertauschte Mengen bleiben stehen, der Hinweis nennt die Zutaten', (tester) async {
    clipboard = 'Teig für 3\n200 g Mehl, 100 g Zucker\n4 Eier\nAlles verrühren.';
    server.says({
      'name': 'Teig',
      'servings': 4,
      'ingredients': [
        {'amount': 100, 'unit': 'g', 'name': 'Mehl'},
        {'amount': 200, 'unit': 'g', 'name': 'Zucker'},
        {'amount': 4, 'name': 'Eier'},
      ],
      'steps': ['Alles verrühren.'],
    });
    await show(tester);
    await pasted(tester);
    await tap(tester, go);
    await until(tester, () => !seen(find.byType(TextSheet)));
    expect(lines(tester), '100 g Mehl\n200 g Zucker\n4 Eier');
    expect(
      find.textContaining('Bei Mehl und Zucker bin ich mir mit der Menge nicht sicher. Vergleich sie mit deinem Text.'),
      findsOneWidget,
    );
    // vier Eier sind keine vier Portionen
    expect(find.text('für 2 Portionen'), findsOneWidget);
    expect(find.text('Im Text steht nicht klar, für wie viele Portionen die Mengen gelten.'), findsOneWidget);
  });

  testWidgets('nennt der Text die Portionen, gelten die, und das steht da', (tester) async {
    await show(tester);
    await tap(tester, find.byTooltip('Eine Portion mehr'));
    await tap(tester, find.byTooltip('Eine Portion mehr'));
    await pasted(tester);
    await tap(tester, go);
    await until(tester, () => !seen(find.byType(TextSheet)));
    expect(find.text('für 3 Portionen'), findsOneWidget);
    const taken = 'Du hattest 4 Portionen gewählt. Die Mengen gelten für 3, darum steht das jetzt hier.';
    expect(find.text(taken), findsOneWidget);
    await tap(tester, find.byTooltip('Eine Portion mehr'));
    expect(find.text(taken), findsNothing);
  });

  for (final (what, answer, hint) in [
    (
      'nichts erkannt',
      () => AiServer.reply({'name': '', 'ingredients': <Object>[], 'steps': <Object>[]}),
      'In dem Text habe ich kein Rezept gefunden. Von Hand geht es trotzdem.',
    ),
    (
      'ohne Netz',
      () => throw const SocketException('weg'),
      'Gerade kein Netz, oder dein Server ist nicht zu erreichen. Von Hand geht es trotzdem.',
    ),
    (
      'KI aus',
      () => AiServer.reply({'error': 'ai_off'}, 503),
      'Dein Server liest gerade keine Rezepte. Von Hand geht es trotzdem.',
    ),
  ]) {
    testWidgets('$what: der Text bleibt stehen', (tester) async {
      server.answer = answer;
      await show(tester);
      await pasted(tester);
      await tap(tester, go);
      await until(tester, () => seen(find.text(hint)));
      expect(text(tester, 'Text vom Rezept'), soupText);
      server.says(soup);
      await tap(tester, go);
      await until(tester, () => !seen(find.byType(TextSheet)));
      expect(lines(tester), soupLines);
    });
  }

  testWidgets('zu langer Text geht gar nicht erst raus', (tester) async {
    clipboard = 'Linsen ' * 3000;
    await show(tester);
    await tap(tester, open);
    await tap(tester, paste);
    await tap(tester, go);
    expect(find.text('Der Text ist zu lang. Lass nur das Rezept stehen.'), findsOneWidget);
    expect(server.asked, isEmpty);
  });

  testWidgets('Doppeltipp fragt einmal; abgebrochen kommt nichts mehr an', (tester) async {
    final held = Completer<http.Response>();
    server.answer = () => held.future;
    await show(tester);
    await pasted(tester);
    await tester.tap(go);
    await tester.tap(go, warnIfMissed: false);
    await until(tester, () => server.asked.isNotEmpty);
    await settle(tester);
    expect(server.asked, hasLength(1));
    expect(find.text(waiting), findsOneWidget);
    await tap(tester, stop);
    held.complete(AiServer.reply(soup));
    await settle(tester);
    expect(find.byType(TextSheet), findsOneWidget);
    expect(text(tester, 'Text vom Rezept'), soupText);
    expect(find.text(waiting), findsNothing);
  });

  testWidgets('Scrollen bricht nicht ab und fragt nicht noch einmal', (tester) async {
    final held = Completer<http.Response>();
    server.answer = () => held.future;
    await show(tester, height: 480, scale: 2);
    await pasted(tester);
    await tap(tester, go);
    await until(tester, () => server.asked.isNotEmpty);
    final sheet = find.descendant(of: find.byType(TextSheet), matching: find.byType(Scrollable)).first;
    for (final by in [-600.0, 600.0]) {
      await tester.drag(sheet, Offset(0, by), warnIfMissed: false);
      await settle(tester);
    }
    expect(stop, findsOneWidget);
    held.complete(AiServer.reply(soup));
    await until(tester, () => !seen(find.byType(TextSheet)));
    expect(server.asked, hasLength(1));
  });

  testWidgets('Seite ohne Rezept: der kopierte Text landet im Leser, abgebrochen bei den Schritten', (tester) async {
    await show(tester);
    clipboard = 'https://www.kochen.example/linsensuppe';
    await tap(tester, find.text('Aus einem Link'));
    await tap(tester, find.text('Adresse einfügen'));
    await tap(tester, find.widgetWithText(FilledButton, 'Kochrezept laden'));
    expect(
      find.text('Auf der Seite steht kein Rezept, das ich lesen kann. Kopier den Text dort und füg ihn hier ein.'),
      findsOneWidget,
    );
    clipboard = soupText;
    await tap(tester, paste);
    await until(tester, () => seen(find.byType(TextSheet)));
    expect(server.asked, isEmpty);
    expect(steps(tester), soupText);
    await tap(tester, go);
    await until(tester, () => !seen(find.byType(TextSheet)));
    expect((lines(tester), steps(tester)), (soupLines, 'Linsen 30 Minuten kochen.'));
    expect(find.text('Von kochen.example. Schau drüber und ändere, was nicht passt.'), findsOneWidget);
    await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
    expect((await tester.runAsync(db.liveDishes))!.single.sourceUrl, 'https://www.kochen.example/linsensuppe');
  });

  testWidgets('geteilter Link: das Blatt weiß schon, dass der Server Texte liest', (tester) async {
    await show(tester, link: Uri.parse('https://www.kochen.example/linsensuppe'));
    await until(tester, () => seen(find.text('Rezept aus einem Link')));
    await tap(tester, find.widgetWithText(FilledButton, 'Kochrezept laden'));
    expect(
      find.text('Auf der Seite steht kein Rezept, das ich lesen kann. Kopier den Text dort und füg ihn hier ein.'),
      findsOneWidget,
    );
  });

  for (final (look, scale, what) in [
    (Brightness.light, 1.0, 'hell'),
    (Brightness.dark, 1.0, 'dunkel'),
    (Brightness.light, 2.0, '200'),
  ]) {
    testWidgets('Bilder und Platz, $what', (tester) async {
      Future<void> drawn(Finder f, double by) async {
        for (var i = 0; i < 20 && !seen(f); i++) {
          await tester.drag(find.byType(ListView).first, Offset(0, by));
          await settle(tester);
        }
      }

      await show(tester, look: look, scale: scale, height: 740);
      await takePicture(tester, 'rezept-$what-editor');
      await drawn(find.byTooltip('Eine Portion mehr'), -200);
      await tap(tester, find.byTooltip('Eine Portion mehr'));
      await tap(tester, find.byTooltip('Eine Portion mehr'));
      await drawn(open, 200);
      await tap(tester, open);
      await takePicture(tester, 'rezept-$what-leer');
      await tap(tester, paste);
      server.says({'error': 'ai_unreadable'}, 422);
      await tap(tester, go);
      await until(tester, () => seen(find.textContaining('kein Rezept gefunden')));
      await takePicture(tester, 'rezept-$what-unlesbar');
      server.says({
        ...soup,
        'ingredients': [
          {'amount': 30, 'unit': 'g', 'name': 'Linsen'},
          {'amount': 250, 'unit': 'g', 'name': 'Petersilie'},
        ],
      });
      await tap(tester, go);
      await until(tester, () => !seen(find.byType(TextSheet)));
      await takePicture(tester, 'rezept-$what-fertig');
      await drawn(find.textContaining('Du hattest'), -200);
      await tester.ensureVisible(find.textContaining('Du hattest'));
      await tester.pumpAndSettle();
      await takePicture(tester, 'rezept-$what-portionen');
      expect(tester.takeException(), isNull);
    });
  }
}
