import 'dart:async';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/food/dish_editor.dart';
import 'package:schritt/features/food/dish_screen.dart';
import 'package:schritt/features/food/dishes_screen.dart';
import 'package:schritt/features/food/link_sheet.dart';
import 'package:schritt/recipe/recipe_site.dart';
import 'package:schritt/features/shell/suggestions.dart' show FillChips, PickChip;
import 'package:schritt/src/rust/api/food.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';
import 'pictures.dart';

const link = 'https://www.kochen.example/linsensuppe';
const bread = RecipeDraft(name: 'Brot', servings: null, ingredients: ['500 g Mehl'], steps: ['Backen.'], cut: false);
const soup = RecipeDraft(
  name: 'Rote Linsensuppe',
  servings: 3,
  ingredients: ['200 g rote Linsen', '1 Zwiebel', '1 l Brühe'],
  steps: ['Zwiebel würfeln und anbraten.', 'Linsen und Brühe dazu, 15 Minuten kochen.', 'Abschmecken.'],
  cut: false,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late AppDb db;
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
    recipes = FakeRecipes(soup);
    clipboard = link;
    messenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => call.method == 'Clipboard.getData' && clipboard != null ? {'text': clipboard} : null,
    );
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    return db.close();
  });

  bool seen(Finder f) => f.evaluate().isNotEmpty;

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  Future<void> until(WidgetTester tester, Finder there) async {
    for (var i = 0; i < 60 && !seen(there); i++) {
      await settle(tester);
    }
    expect(there, findsWidgets);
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

  final fetch = find.widgetWithText(FilledButton, 'Kochrezept laden');
  final save = find.widgetWithText(FilledButton, 'Speichern');

  Future<List<Dish>> dishes(WidgetTester tester) async => (await tester.runAsync(db.liveDishes))!;

  Future<void> openEditor(WidgetTester tester, {double scale = 1, Brightness look = Brightness.light}) async {
    tester.view.physicalSize = const Size(1080, 6000);
    tester.view.devicePixelRatio = 3;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(look),
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: DishesScreen(db: db, live: ValueNotifier(null), recipes: recipes),
      ),
    );
    await until(tester, find.text('Neues Gericht'));
    await tap(tester, find.text('Neues Gericht'));
    await until(tester, find.byType(ChoiceChip));
  }

  Future<void> openSheet(WidgetTester tester) async {
    await tap(tester, find.text('Aus einem Link'));
    expect(find.byType(LinkSheet), findsOneWidget);
  }

  Future<void> fetched(WidgetTester tester) async {
    await openSheet(tester);
    await tap(tester, find.text('Adresse einfügen'));
    await tap(tester, fetch);
  }

  testWidgets('Weg 4: Adresse einfügen, Entwurf ansehen, ändern, speichern', (tester) async {
    await openEditor(tester);
    await openSheet(tester);
    expect(tester.widget<FilledButton>(fetch).onPressed, isNull);
    await tap(tester, find.text('Adresse einfügen'));
    expect(recipes.asked, isEmpty);
    await tap(tester, fetch);
    expect(recipes.asked, [Uri.parse(link)]);

    expect(find.byType(LinkSheet), findsNothing);
    expect(find.text('Von kochen.example. Schau drüber und ändere, was nicht passt.'), findsOneWidget);
    expect((name(tester), lines(tester)), ('Rote Linsensuppe', soup.ingredients.join('\n')));
    expect(steps(tester), soup.steps.join('\n'));
    expect(find.text('für 3 Portionen'), findsOneWidget);
    expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Kochen')).selected, isTrue);
    expect(await dishes(tester), isEmpty);

    await tester.enterText(field('Name'), 'Linsensuppe');
    await tap(tester, save);
    await until(tester, find.text('Angelegt: Linsensuppe'));
    final dish = (await dishes(tester)).single;
    expect((dish.name, dish.servings, dish.sourceUrl), ('Linsensuppe', 3, link));
    final saved = (await tester.runAsync(() => db.dishLines(dish.id)))!;
    expect([for (final i in saved) i.name], ['rote Linsen', 'Zwiebel', 'Brühe']);
  });

  testWidgets('zwei schnelle Tipps: ein Sheet, eine Anfrage, ein Gericht', (tester) async {
    await openEditor(tester);
    await tester.tap(find.text('Aus einem Link'));
    await tester.tap(find.text('Aus einem Link'), warnIfMissed: false);
    await settle(tester);
    expect(find.byType(LinkSheet), findsOneWidget);
    await tap(tester, find.text('Adresse einfügen'));
    recipes.hold = Completer();
    await tester.tap(fetch);
    await tester.tap(fetch);
    await tester.pump();
    expect(find.text('Holt das Rezept …'), findsOneWidget);
    expect(tester.widget<FilledButton>(fetch).onPressed, isNull);
    recipes.hold!.complete();
    await settle(tester);
    expect(recipes.asked, hasLength(1));
    expect(find.byType(DishEditor), findsOneWidget);
    await tester.tap(save);
    await tester.tap(save);
    await until(tester, find.text('Angelegt: Rote Linsensuppe'));
    await settle(tester);
    expect(await dishes(tester), hasLength(1));
  });

  testWidgets('verworfen ist nichts gespeichert, Zurück fragt vorher', (tester) async {
    await openEditor(tester);
    await fetched(tester);
    await tap(tester, find.byType(BackButton));
    await tap(tester, find.text('Verwerfen'));
    await until(tester, find.text('Alle Gerichte'));
    expect(await dishes(tester), isEmpty);
  });

  testWidgets('scheitert das Speichern, sagt es der Editor, der Entwurf bleibt und der nächste Tipp geht', (
    tester,
  ) async {
    await openEditor(tester);
    await fetched(tester);
    await tester.runAsync(
      () => db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON dishes BEGIN SELECT RAISE(ABORT, 'voll'); END"),
    );
    await tap(tester, save);
    await until(tester, find.text(notSaved));
    expect(name(tester), 'Rote Linsensuppe');
    await tester.runAsync(() => db.customStatement('DROP TRIGGER voll'));
    await tap(tester, save);
    await until(tester, find.text('Angelegt: Rote Linsensuppe'));
    expect(await dishes(tester), hasLength(1));
  });

  testWidgets('Selbstgetipptes bleibt, ein zweiter Link ersetzt nur das Geholte', (tester) async {
    await openEditor(tester);
    await tester.enterText(field('Name'), 'Omas Suppe');
    await tester.enterText(field('Zutaten, eine je Zeile'), 'Lorbeer');
    await fetched(tester);
    expect(name(tester), 'Omas Suppe');
    expect(lines(tester), 'Lorbeer\n${soup.ingredients.join('\n')}');

    recipes.draft = bread;
    await fetched(tester);
    expect(name(tester), 'Omas Suppe');
    expect(steps(tester), 'Backen.');
    expect(lines(tester), 'Lorbeer\n500 g Mehl');
  });

  testWidgets('ein zweiter Link ersetzt das Geholte auch mitten im Feld, Geändertes bleibt', (tester) async {
    await openEditor(tester);
    await tester.enterText(field('Zutaten, eine je Zeile'), 'Lorbeer');
    await fetched(tester);
    await tester.enterText(
      field('Zutaten, eine je Zeile'),
      lines(tester).replaceFirst('1 Zwiebel', '3 Zwiebeln').replaceFirst('1 l', 'Zimt\n1 l'),
    );
    await tap(tester, find.widgetWithText(ActionChip, 'Äpfel'));
    await tester.enterText(field('Schritte, einer je Zeile'), '${steps(tester)}\nDazu Brot.');
    recipes.draft = bread;
    await fetched(tester);
    expect(lines(tester), 'Lorbeer\n500 g Mehl\n3 Zwiebeln\nZimt\nÄpfel');
    expect(steps(tester), 'Backen.\nDazu Brot.');
  });

  testWidgets('der zweite Link scheitert, von Hand weiter: vom ersten bleibt nichts stehen', (tester) async {
    await openEditor(tester);
    await tester.enterText(field('Zutaten, eine je Zeile'), 'Lorbeer');
    await fetched(tester);
    recipes.draft = null;
    clipboard = 'https://backen.example/brot';
    await fetched(tester);
    await tap(tester, find.text('Von Hand eintragen'));
    expect((name(tester), lines(tester), steps(tester)), ('', 'Lorbeer', ''));
    expect(find.text('für 2 Portionen'), findsOneWidget);
    expect(find.text('Die Adresse von backen.example steht dann beim Gericht.'), findsOneWidget);
  });

  testWidgets('dieselbe Seite scheitert beim zweiten Mal: das Geholte bleibt', (tester) async {
    await openEditor(tester);
    await fetched(tester);
    recipes.draft = null;
    await fetched(tester);
    await tap(tester, find.text('Von Hand eintragen'));
    expect((name(tester), lines(tester)), (soup.name, soup.ingredients.join('\n')));
  });

  testWidgets('Aufwand von Hand bleibt, Portionen der ersten Seite nicht', (tester) async {
    bool chosen(String effort) => tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, effort)).selected;
    await openEditor(tester);
    await fetched(tester);
    expect(chosen('Kochen'), isTrue);
    await tap(tester, find.widgetWithText(ChoiceChip, '5 Minuten Arbeit'));
    recipes.draft = bread;
    await fetched(tester);
    expect(chosen('5 Minuten Arbeit'), isTrue);
    expect(find.text('für 2 Portionen'), findsOneWidget);
    await tap(tester, find.byTooltip('Eine Portion mehr'));
    await fetched(tester);
    expect(find.text('für 3 Portionen'), findsOneWidget);
  });

  testWidgets('nennt Rust das Rezept gekürzt, steht das da', (tester) async {
    recipes.draft = RecipeDraft(name: 'Brot', servings: 2, ingredients: bread.ingredients, steps: const [], cut: true);
    await openEditor(tester);
    await fetched(tester);
    expect(find.textContaining('Der Text war zu lang, am Ende fehlt etwas.'), findsOneWidget);
    recipes.draft = soup;
    await fetched(tester);
    expect(find.textContaining('Der Text war zu lang'), findsNothing);
  });

  testWidgets('ein Link nach einer Vorlage ersetzt sie, ohne Link hat sie keine Adresse', (tester) async {
    Future<void> pick() async {
      await openEditor(tester);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Linsensuppe'));
      expect(steps(tester), startsWith('Zwiebeln, Möhren'));
    }

    await pick();
    await fetched(tester);
    expect((name(tester), lines(tester)), (soup.name, soup.ingredients.join('\n')));
    expect(steps(tester), soup.steps.join('\n'));
    await tap(tester, save);
    await until(tester, find.text('Angelegt: Rote Linsensuppe'));
    expect((await dishes(tester)).single.sourceUrl, link);

    await tester.pumpWidget(const SizedBox());
    await pick();
    await tap(tester, save);
    await until(tester, find.text('Angelegt: Linsensuppe'));
    final idea = (await dishes(tester)).singleWhere((d) => d.name == 'Linsensuppe');
    expect(idea.sourceUrl, isNull);
  });

  testWidgets('Vorlage gewechselt: Schritte und Zutaten wechseln mit', (tester) async {
    await openEditor(tester);
    await tap(tester, find.widgetWithText(ChoiceChip, 'Linsensuppe'));
    await tap(tester, find.widgetWithText(ChoiceChip, 'Kartoffeln mit Quark'));
    expect(steps(tester), startsWith('Kartoffeln waschen'));
    await tap(tester, save);
    await until(tester, find.text('Angelegt: Kartoffeln mit Quark'));
    expect((await dishes(tester)).single.sourceUrl, isNull);
  });

  testWidgets('scheitert der Link nach einer Vorlage, bleibt die Vorlage', (tester) async {
    recipes.draft = null;
    await openEditor(tester);
    await tap(tester, find.widgetWithText(ChoiceChip, 'Linsensuppe'));
    await fetched(tester);
    await tap(tester, find.text('Von Hand eintragen'));
    expect(name(tester), 'Linsensuppe');
    expect(steps(tester), startsWith('Zwiebeln, Möhren'));
    await tap(tester, save);
    await until(tester, find.text('Angelegt: Linsensuppe'));
    expect((await dishes(tester)).single.sourceUrl, link);
  });

  testWidgets('eine angetippte Vorlage weicht dem Rezept ganz', (tester) async {
    await openEditor(tester);
    await tap(tester, find.widgetWithText(ChoiceChip, 'Rührei mit Brot'));
    await fetched(tester);
    expect((name(tester), lines(tester)), (soup.name, soup.ingredients.join('\n')));
  });

  testWidgets('ohne Portionen auf der Seite steht das da, bis man sie einstellt', (tester) async {
    const open = 'Auf der Seite steht nicht, für wie viele Portionen die Mengen gelten.';
    recipes.draft = const RecipeDraft(name: 'Brot', servings: null, ingredients: ['500 g Mehl'], steps: [], cut: false);
    await openEditor(tester);
    await fetched(tester);
    expect(find.text(open), findsOneWidget);
    await tap(tester, find.byTooltip('Eine Portion mehr'));
    expect(find.text(open), findsNothing);
  });

  testWidgets('30 Portionen bleiben 30', (tester) async {
    recipes.draft = const RecipeDraft(name: 'Gulasch', servings: 30, ingredients: ['5 kg Rind'], steps: [], cut: false);
    await openEditor(tester);
    await fetched(tester);
    expect(find.text('für 30 Portionen'), findsOneWidget);
    await tap(tester, find.byTooltip('Eine Portion mehr'));
    expect(find.text('für 31 Portionen'), findsOneWidget);
  });

  for (final (hitch, note) in [
    (RecipeHitch.offline, 'Gerade kein Netz, oder die Adresse stimmt nicht. Von Hand geht es trotzdem.'),
    (RecipeHitch.slow, 'Die Seite antwortet gerade nicht. Versuch es noch mal, oder trag es von Hand ein.'),
    (RecipeHitch.closed, 'Die Seite lässt sich hier nicht öffnen. Du kannst es von Hand eintragen.'),
    (RecipeHitch.noRecipe, 'Auf der Seite steht kein Rezept, das ich lesen kann. Du kannst es von Hand eintragen.'),
  ]) {
    testWidgets('${hitch.name}: ein Satz, noch mal versuchen, von Hand mit der Adresse', (tester) async {
      recipes
        ..draft = null
        ..hitch = hitch;
      await openEditor(tester);
      await fetched(tester);
      expect(find.text(note), findsOneWidget);
      await tap(tester, fetch);
      expect(recipes.asked, hasLength(2));
      await tap(tester, find.text('Von Hand eintragen'));
      expect(find.byType(LinkSheet), findsNothing);
      expect((name(tester), lines(tester), steps(tester)), ('', '', ''));
      expect(find.text('Die Adresse von kochen.example steht dann beim Gericht.'), findsOneWidget);
      await tester.enterText(field('Name'), 'Suppe');
      await tap(tester, save);
      await until(tester, find.text('Angelegt: Suppe'));
      expect((await dishes(tester)).single.sourceUrl, link);
    });
  }

  testWidgets('kein Rezept: kopierter Text kommt unverändert in die Schritte', (tester) async {
    recipes.draft = null;
    await openEditor(tester);
    await fetched(tester);
    await tap(tester, find.text('Text einfügen'));
    expect(find.text('Kopier zuerst den Text auf der Seite und komm dann hierher zurück.'), findsOneWidget);
    clipboard = 'Zutaten:\n2 Eier\n\nEier 8 Minuten kochen.';
    await tap(tester, find.text('Text einfügen'));
    expect(find.byType(LinkSheet), findsNothing);
    expect(steps(tester), clipboard);
    expect(lines(tester), isEmpty);
  });

  testWidgets('zu langer Text wird gekürzt, und das steht da', (tester) async {
    recipes.draft = null;
    await openEditor(tester);
    await fetched(tester);
    clipboard = 'Eier kochen. ' * 2000;
    await tap(tester, find.text('Text einfügen'));
    expect(steps(tester).length, 20000);
    expect(find.textContaining('Der Text war zu lang, am Ende fehlt etwas.'), findsOneWidget);
    recipes.draft = soup;
    clipboard = link;
    await fetched(tester);
    expect(steps(tester), soup.steps.join('\n'));
    expect(find.textContaining('Der Text war zu lang'), findsNothing);
  });

  testWidgets('eingefügter Text verliert, was man nicht sieht', (tester) async {
    recipes.draft = null;
    await openEditor(tester);
    await fetched(tester);
    clipboard = 'Eier\u{202e} kochen\u{2060}.\nEssen\u{e0041}.';
    await tap(tester, find.text('Text einfügen'));
    expect(steps(tester), 'Eier kochen.\nEssen.');
  });

  testWidgets('Adresse nach einem Fehler geändert: gespeichert wird die neue', (tester) async {
    recipes.draft = null;
    await openEditor(tester);
    await fetched(tester);
    await tester.enterText(field('Adresse der Seite'), 'Suppe');
    await tap(tester, find.text('Von Hand eintragen'));
    expect(find.text('Das ist keine Adresse. Meist fängt sie mit https:// an.'), findsOneWidget);
    await tester.enterText(field('Adresse der Seite'), 'backen.example/brot');
    await tap(tester, find.text('Von Hand eintragen'));
    await tester.enterText(field('Name'), 'Brot');
    await tap(tester, save);
    await until(tester, find.text('Angelegt: Brot'));
    expect((await dishes(tester)).single.sourceUrl, 'https://backen.example/brot');
  });

  testWidgets('keine Adresse: weder getippt noch in der Zwischenablage wird etwas geholt', (tester) async {
    clipboard = 'Milch und Brot';
    await openEditor(tester);
    await openSheet(tester);
    await tap(tester, find.text('Adresse einfügen'));
    expect(
      find.text('In der Zwischenablage steht keine Adresse. Kopier sie im Browser oder tipp sie hier ein.'),
      findsOneWidget,
    );
    await tester.enterText(field('Adresse der Seite'), 'Linsensuppe');
    await tap(tester, fetch);
    expect(find.text('Das ist keine Adresse. Meist fängt sie mit https:// an.'), findsOneWidget);
    expect(find.text('Von Hand eintragen'), findsNothing);
    expect(recipes.asked, isEmpty);
  });

  testWidgets('Sheet geschlossen, während die Seite noch lädt: der Editor bleibt, wie er war', (tester) async {
    recipes.hold = Completer();
    await openEditor(tester);
    await openSheet(tester);
    await tap(tester, find.text('Adresse einfügen'));
    await tester.tap(fetch);
    await tester.pump();
    await tester.tapAt(const Offset(200, 10));
    await tester.pump(const Duration(milliseconds: 20));
    recipes.hold!.complete();
    await settle(tester);
    expect(find.byType(LinkSheet), findsNothing);
    expect(find.byType(DishEditor), findsOneWidget);
    expect(name(tester), '');
  });

  testWidgets('ein zweiter geteilter Link, während der erste lädt: danach ist der erste da', (tester) async {
    recipes.hold = Completer();
    await openEditor(tester);
    await openSheet(tester);
    await tap(tester, find.text('Adresse einfügen'));
    await tester.tap(fetch);
    await tester.pump();
    final below = tester.element(find.byType(DishesScreen, skipOffstage: false));
    unawaited(newDish(below, db, recipes, link: Uri.parse('https://backen.example/brot')));
    await settle(tester);
    expect(find.byType(LinkSheet), findsOneWidget);
    recipes.hold!.complete();
    await settle(tester);
    expect(find.byType(DishEditor), findsOneWidget);
    for (var i = 0; i < 2; i++) {
      await tester.binding.handlePopRoute();
      await settle(tester);
    }
    expect(find.byType(LinkSheet), findsNothing);
    expect(find.byType(DishEditor), findsOneWidget);
    expect(name(tester), soup.name);
  });

  testWidgets('Knopf zur Seite nur mit einer https-Adresse', (tester) async {
    for (final url in ['http://[', 'javascript:alert(1)', 'http://kochen.example/', 'https:///x', 'suppe']) {
      await tester.runAsync(
        () =>
            db.saveDish(DishesCompanion(name: Value(url), effort: const Value(Effort.cook), sourceUrl: Value(url)), ''),
      );
      await openEditor(tester);
      await tap(tester, find.byType(BackButton));
      final row = find.descendant(of: find.byType(DishesScreen), matching: find.text(url));
      await until(tester, row);
      await tap(tester, row);
      await until(tester, find.byType(DishScreen));
      await until(tester, find.text('Gekocht'));
      expect(tester.takeException(), isNull, reason: url);
      expect(find.textContaining('Rezept auf'), findsNothing, reason: url);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('Schritte zählen nur einmal, Überschriften gar nicht', (tester) async {
    await tester.runAsync(
      () => db.saveDish(
        const DishesCompanion(
          name: Value('Pizza'),
          effort: Value(Effort.cook),
          steps: Value('Für den Teig:\n1. Kneten.\n2. Gehen lassen.\nFür oben:\n1. Belegen.'),
        ),
        '',
      ),
    );
    await openEditor(tester);
    await tap(tester, find.byType(BackButton));
    final row = find.descendant(of: find.byType(DishesScreen), matching: find.text('Pizza'));
    await until(tester, row);
    await tap(tester, row);
    await until(tester, find.text('Für den Teig:'));
    for (final step in ['Kneten.', 'Gehen lassen.', 'Belegen.', 'Für oben:']) {
      expect(find.text(step), findsOneWidget);
    }
    expect(find.textContaining(RegExp(r'^\d+\.?$')), findsNWidgets(3));
  });

  testWidgets('der eigene Name kommt auch nach langem Scrollen zurück', (tester) async {
    await openEditor(tester);
    tester.view.physicalSize = const Size(1080, 1500);
    await tester.enterText(field('Name'), 'Omas Eintopf');
    final chip = find.descendant(of: find.byType(FillChips), matching: find.byType(PickChip)).first;
    await tap(tester, chip);
    expect(find.text('Omas Eintopf'), findsNothing);
    await tester.drag(find.byType(ListView).last, const Offset(0, -4000));
    await tester.pumpAndSettle();
    expect(find.byType(FillChips), findsNothing);
    await tester.drag(find.byType(ListView).last, const Offset(0, 4000));
    await tester.pumpAndSettle();
    await tap(tester, chip);
    expect(find.text('Omas Eintopf'), findsOneWidget);
  });

  testWidgets('beim Ändern gibt es keinen Link-Knopf, die Adresse bleibt; das Gericht öffnet die Seite', (
    tester,
  ) async {
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    final opened = <Object?>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      opened.add((call.arguments as Map)['url']);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await openEditor(tester);
    await fetched(tester);
    await tap(tester, save);
    final row = find.descendant(of: find.byType(DishesScreen), matching: find.text('Rote Linsensuppe'));
    await until(tester, row);
    await tap(tester, row);
    await until(tester, find.text('Rezept auf kochen.example'));
    await tap(tester, find.text('Rezept auf kochen.example'));
    expect(opened, [link]);
    await tap(tester, find.text('Bearbeiten'));
    expect(find.text('Aus einem Link'), findsNothing);
    await tester.enterText(field('Name'), 'Suppe');
    await tap(tester, save);
    await until(tester, find.byType(DishScreen));
    final dish = (await dishes(tester)).single;
    expect((dish.name, dish.sourceUrl), ('Suppe', link));
  });

  for (final (kind, look, scale) in [
    ('hell', Brightness.light, 1.0),
    ('dunkel', Brightness.dark, 1.0),
    ('200', Brightness.light, 2.0),
  ]) {
    testWidgets('jeder Zustand: Tippflächen, Namen, kein Überlauf, $kind', (tester) async {
      final semantics = tester.ensureSemantics();
      final size = scale == 1 ? const Size(360, 892) : const Size(360, 780);
      Future<void> shot(String name, {double? height}) async {
        tester.view.physicalSize = Size(size.width, height ?? size.height);
        tester.view.devicePixelRatio = 1;
        await settle(tester);
        expect(tester.takeException(), isNull, reason: name);
        await takePicture(tester, 'link_${name}_$kind');
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        tester.view.physicalSize = Size(size.width, 4000);
        await settle(tester);
      }

      recipes.hold = Completer();
      await openEditor(tester, scale: scale, look: look);
      await shot('editor_leer');
      await openSheet(tester);
      await shot('sheet');
      clipboard = 'Milch und Brot';
      await tap(tester, find.text('Adresse einfügen'));
      await shot('keine_adresse');
      clipboard = link;
      await tap(tester, find.text('Adresse einfügen'));
      await tester.tap(fetch);
      await tester.pump();
      await shot('laedt');
      recipes.draft = null;
      recipes.hold!.complete();
      await until(tester, find.text('Von Hand eintragen'));
      await shot('kein_rezept');
      recipes
        ..hitch = RecipeHitch.offline
        ..hold = null;
      await tap(tester, fetch);
      await shot('kein_netz');
      recipes.draft = RecipeDraft(
        name: soup.name,
        servings: null,
        ingredients: soup.ingredients,
        steps: ['Für die Suppe:', ...soup.steps],
        cut: false,
      );
      await tap(tester, fetch);
      await shot('entwurf', height: scale == 1 ? 1500 : 3000);
      await tap(tester, save);
      final row = find.descendant(of: find.byType(DishesScreen), matching: find.text(soup.name));
      await until(tester, row);
      await tap(tester, row);
      await until(tester, find.text('Rezept auf kochen.example'));
      await shot('gericht', height: scale == 1 ? null : 1700);
      semantics.dispose();
    });
  }
}
