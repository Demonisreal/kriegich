import 'dart:async';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/ask_texts.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/money.dart';
import 'package:schritt/features/ask/ask_labels.dart';
import 'package:schritt/features/ask/ask_screen.dart';
import 'package:schritt/features/food/in_shop_screen.dart' show screenChannel;
import 'package:schritt/features/settings/area_row.dart';
import 'package:schritt/features/shell/suggestions.dart' show MarkedChip;
import 'package:schritt/features/today/today.dart' show daysBefore;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';
import 'pictures.dart';

const care = 'Du musst damit nicht allein sein.';

void main() {
  late AppDb db;
  late String day;
  late List<AskPlace> opened;
  late int helped;
  late List<bool> covered;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    rootBundle.clear();
    opened = [];
    helped = 0;
    covered = [];
    db = await bareDb();
    await db.savePrefs(
      const SettingsCompanion(
        askOn: Value(true),
        foodOn: Value(true),
        moneyOn: Value(true),
        healthOn: Value(true),
        journeyOn: Value(true),
      ),
    );
    day = await db.today();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(screenChannel, (
      call,
    ) async {
      if (call.method == 'secure') covered.add(call.arguments as bool);
      return null;
    });
  });
  tearDown(() => db.close());

  Future<void> meal(String name, int ago) => db
      .into(db.meals)
      .insert(MealsCompanion.insert(id: newId(), day: daysBefore(day, ago), name: name, updatedAt: DateTime.now()));

  Future<void> grocery(String name) => db
      .into(db.groceries)
      .insert(GroceriesCompanion.insert(id: newId(), name: name, kind: GroceryKind.food, updatedAt: DateTime.now()));

  Future<void> shot(String name) => db
      .into(db.shots)
      .insert(ShotsCompanion.insert(id: newId(), name: name, day: daysBefore(day, 90), updatedAt: DateTime.now()));

  Widget page() => AskScreen(db: db, open: opened.add, onHelp: () => helped++);

  Future<void> show(
    WidgetTester tester, {
    Widget? home,
    Brightness look = Brightness.light,
    double scale = 1,
    Size size = const Size(412, 892),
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
        locale: const Locale('de'),
        supportedLocales: const [Locale('de')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: home ?? page(),
      ),
    );
    await settled(tester, db);
  }

  Future<void> ask(WidgetTester tester, String question) async {
    await tester.enterText(find.byType(TextField), question);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await settled(tester, db);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await settled(tester, db);
  }

  String typed(WidgetTester tester) => tester.widget<TextField>(find.byType(TextField)).controller!.text;

  Iterable<String> texts(WidgetTester tester) => [
    for (final t in tester.widgetList<Text>(find.byType(Text))) t.data ?? t.textSpan!.toPlainText(),
  ];

  testWidgets('leer: „Fragen“ ist aus, der Satz statt der Beispiele', (tester) async {
    await show(tester);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Fragen')).onPressed, isNull);
    expect(find.text('Sobald du etwas einträgst, kannst du hier danach fragen.'), findsOne);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('ein Beispiel fragt sofort, die Fundstelle öffnet, „Leeren“ holt die Beispiele zurück', (tester) async {
    await tester.runAsync(() => meal('Lasagne', 17));
    await show(tester);
    await tap(tester, find.text('Wann gab es zuletzt Lasagne?'));
    expect(typed(tester), 'Wann gab es zuletzt Lasagne?');
    expect(find.text('Am ${weekdayText(daysBefore(day, 17), day)}.'), findsOne);
    expect(find.byType(MarkedChip), findsNothing);
    final said = tester.getSemantics(find.text('Lasagne, vor 17\u00a0Tagen')).label;
    expect(said, contains('Am ${weekdayText(daysBefore(day, 17), day)}. Lasagne, vor 17\u00a0Tagen.'));
    await tap(tester, find.textContaining('Essen, '));
    expect(opened.single.page, AskPage.eaten);
    await tap(tester, find.text('Leeren'));
    expect(typed(tester), '');
    expect(find.byType(MarkedChip), findsWidgets);
  });

  testWidgets('eindeutig ernst: nur die Hilfe, keine Suche', (tester) async {
    await tester.runAsync(() => meal('Leben und Brot', 1));
    await show(tester);
    await ask(tester, 'ich will nicht mehr leben');
    expect(find.text(care), findsOne);
    expect(find.text('Hier steht es'), findsNothing);
    expect(find.textContaining('nichts gefunden'), findsNothing);
    expect(find.byType(MarkedChip), findsNothing);
    await tap(tester, find.text('Hilfe öffnen'));
    expect(helped, 1);
  });

  testWidgets('vielleicht ernst: die Hilfe-Karte steht über jeder Art von Antwort', (tester) async {
    await tester.runAsync(() => db.setMedsOn(true, day));
    await show(tester);
    for (final (question, below) in [
      ('Ich kann nicht mehr schlafen', leftOut),
      ('Warum spüre ich nichts mehr?', noAdvice),
      ('Habe ich alle Tabletten genommen?', nothingFound),
      ('Trag die Tabletten ein, ich kann nicht mehr', 'Ich kann nur nachsehen.'),
    ]) {
      await ask(tester, question);
      if (find.text(below).evaluate().isEmpty) fail('$question: ${texts(tester).toList()}');
      expect(find.text(care), findsOne, reason: question);
      expect(tester.getTopLeft(find.text(care)).dy, lessThan(tester.getTopLeft(find.text(below)).dy), reason: question);
    }
  });

  testWidgets('ohne lesbare Datenbank zeigt ein ernster Satz trotzdem die Hilfe', (tester) async {
    await show(tester);
    await tester.runAsync(() => db.customStatement('ALTER TABLE meals RENAME TO weg'));
    await ask(tester, 'ich will nicht mehr leben');
    expect(find.text(care), findsOne);
    expect(find.text('Noch mal fragen'), findsNothing);
    await ask(tester, 'ich kann nicht mehr schlafen');
    expect(find.text(care), findsOne);
    expect(find.text('Noch mal fragen'), findsOne);
    await tester.runAsync(() => db.customStatement('ALTER TABLE weg RENAME TO meals'));
    await tap(tester, find.text('Noch mal fragen'));
    expect(find.text('Noch mal fragen'), findsNothing);
  });

  testWidgets('ein Wort aus der Akte sieht aus wie kein Treffer und steht in keinem Log', (tester) async {
    await tester.runAsync(() => shot('Zeckenschutz'));
    final log = <String>[];
    final print = debugPrint;
    debugPrint = (line, {wrapWidth}) => log.add(line ?? '');
    await show(tester);
    expect(texts(tester).join(), isNot(contains('Zecken')));
    await ask(tester, 'Welche Zeckenschutz?');
    final hidden = [...texts(tester)]..remove('Welche Zeckenschutz?');
    await ask(tester, 'Welche Gartenzaun?');
    expect([...texts(tester)]..remove('Welche Gartenzaun?'), hidden);
    await tester.runAsync(() => db.customStatement('ALTER TABLE rooms RENAME TO weg'));
    await ask(tester, 'Welche Zeckenschutz?');
    await tester.runAsync(() => db.customStatement('ALTER TABLE weg RENAME TO rooms'));
    await tap(tester, find.text('Noch mal fragen'));
    await tap(tester, find.text('Dort auch suchen'));
    expect(find.textContaining('Gesundheitsakte, '), findsOne);
    expect(find.text(leftOut), findsNothing);
    debugPrint = print;
    expect(log.where((l) => l.startsWith('Frage nicht beantwortet')), hasLength(1));
    expect(log.join(), isNot(contains('Zecken')));
  });

  testWidgets('die ganze Seite bleibt in „Zuletzt verwendet“ verdeckt, auch bei einem ernsten Satz', (tester) async {
    await show(tester);
    expect(covered, [true]);
    for (final question in ['ich will nicht mehr leben', 'Warum spüre ich nichts mehr?', 'Wer hat die Kreide?']) {
      await ask(tester, question);
      expect(covered, [true], reason: question);
    }
    await tester.pumpWidget(const SizedBox());
    expect(covered, [true, false]);
  });

  testWidgets('die Hilfe-Karte wartet nicht auf eine gesperrte Datenbank', (tester) async {
    await tester.runAsync(
      () => db
          .into(db.meds)
          .insert(
            MedsCompanion.insert(
              id: newId(),
              name: 'Beispielmittel',
              perIntake: 1,
              startDay: day,
              updatedAt: DateTime.now(),
            ),
          ),
    );
    for (final (question, alone) in [
      ('ich will nicht mehr leben', true),
      ('Ich habe die ganze Packung Beispielmittel geschluckt', true),
      ('Ich kann nicht mehr schlafen', false),
    ]) {
      await show(tester);
      final hold = Completer<void>();
      await tester.runAsync(() async {
        unawaited(db.transaction(() => hold.future));
        await Future<void>.delayed(const Duration(milliseconds: 30));
      });
      await tester.enterText(find.byType(TextField), question);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump();
      expect(find.text(care), findsOne, reason: question);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Ich sehe nach …'), alone ? findsNothing : findsOne, reason: question);
      hold.complete();
      await settled(tester, db);
      expect(find.text(care), findsOne, reason: question);
    }
  });

  testWidgets('eine offene Antwort verschwindet, wenn ihr Bereich ausgeht', (tester) async {
    await tester.runAsync(() => meal('Lasagne', 17));
    await show(tester);
    await ask(tester, 'Wann hatte ich zuletzt Lasagne?');
    expect(find.text('Lasagne, vor 17\u00a0Tagen'), findsOne);
    await tester.enterText(find.byType(TextField), 'etwas anderes');
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(foodOn: Value(false))));
    await settled(tester, db);
    await settled(tester, db);
    expect(find.text('Lasagne, vor 17\u00a0Tagen'), findsNothing);
    expect(find.text('Essen ist gerade aus.'), findsOne);
    expect(typed(tester), 'etwas anderes');
  });

  testWidgets('eine Fundstelle mit kaputtem Tag steht da, lässt sich aber nicht öffnen', (tester) async {
    await tester.runAsync(() async {
      await db.savePrefs(const SettingsCompanion(moodOn: Value(true)));
      await db
          .into(db.moods)
          .insert(
            MoodsCompanion.insert(
              id: newId(),
              day: 'gestern',
              word: const Value('Kreidebleich'),
              updatedAt: DateTime.now(),
            ),
          );
    });
    await show(tester);
    await ask(tester, 'Wer war Kreidebleich?');
    await tap(tester, find.text('Dort auch suchen'));
    expect(find.text('Kreidebleich'), findsOne);
    await tester.tap(find.text('Kreidebleich'));
    expect(opened, isEmpty);
  });

  testWidgets('zwei Bedeutungen: eine Zeile je Bedeutung, ein Tipp beantwortet sie', (tester) async {
    await tester.runAsync(() async {
      await meal('Reis', 3);
      await grocery('Reis');
    });
    await show(tester);
    await ask(tester, 'zuletzt Reis');
    expect(find.text('Was meinst du?'), findsOne);
    expect(find.text('Reis, gekauft'), findsOne);
    await tap(tester, find.text('Reis, gegessen'));
    expect(find.text('Reis, vor 3\u00a0Tagen'), findsOne);
  });

  testWidgets('Bereich aus: Knopf zu „Bereiche“, nach dem Anschalten steht die Antwort da', (tester) async {
    await tester.runAsync(() async {
      await db.addExpense(DateTime.now(), 850, what: 'Kino');
      await db.savePrefs(const SettingsCompanion(moneyOn: Value(false)));
    });
    await show(tester);
    await ask(tester, 'Was habe ich diesen Monat ausgegeben?');
    expect(find.text('Geld ist gerade aus.'), findsOne);
    await tap(tester, find.text('Bereiche öffnen'));
    expect(opened.single.page, AskPage.areas);
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(moneyOn: Value(true))));
    await settled(tester, db);
    await settled(tester, db);
    expect(find.text('Etwa 9\u00a0€.'), findsOne);
  });

  testWidgets('Auftrag und Tippfehler sagen, was die App getan hat', (tester) async {
    await tester.runAsync(() => meal('Lasagne', 2));
    await show(tester);
    await ask(tester, 'Setz Milch auf die Liste');
    expect(find.text('Ich kann nur nachsehen.'), findsOne);
    await tap(tester, find.text('Einkaufsliste öffnen'));
    expect(opened.single.page, AskPage.shopping);
    await ask(tester, 'Wann hatte ich zuletzt Lasange?');
    expect(find.text('Ich habe „Lasange“ als „Lasagne“ gelesen.'), findsOne);
  });

  testWidgets('lange Treffer zeigen das Wort, viele Fundstellen klappen auf', (tester) async {
    await tester.runAsync(() async {
      await meal('${'Ein sehr langer Name für ein Gericht, ' * 4}mit Kreide und noch viel mehr Text dahinter', 2);
      for (var i = 1; i < 9; i++) {
        await meal('Suppe', i);
      }
    });
    await show(tester);
    await ask(tester, 'Wer hat die Kreide?');
    final hit = texts(tester).singleWhere((t) => t.contains('Kreide') && t.startsWith('… '));
    expect(hit.indexOf('Kreide'), lessThan(50));
    await ask(tester, 'Wann hatte ich zuletzt Suppe?');
    expect(find.textContaining('Essen, '), findsNWidgets(5));
    await tap(tester, find.text('Alle 8 zeigen'));
    expect(find.textContaining('Essen, ', skipOffstage: false), findsNWidgets(8));
  });

  testWidgets('doppelt gefragt und mitten im Laden geschlossen, danach ist das Feld leer', (tester) async {
    await tester.runAsync(() => meal('Lasagne', 2));
    await show(
      tester,
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page())),
            child: const Text('auf'),
          ),
        ),
      ),
    );
    await tap(tester, find.text('auf'));
    await tester.enterText(find.byType(TextField), 'Wann hatte ich zuletzt Lasagne?');
    await tester.pump();
    await tester.tap(find.text('Fragen'));
    await tester.tap(find.text('Fragen'));
    await settled(tester, db);
    expect(find.text('Hier steht es'), findsOne);
    final hold = Completer<void>();
    await tester.runAsync(() async {
      unawaited(db.transaction(() => hold.future));
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.tap(find.text('Fragen'));
    await tester.pump();
    Navigator.pop(tester.element(find.byType(AskScreen)));
    await tester.pump(const Duration(seconds: 1));
    hold.complete();
    await settled(tester, db);
    expect(tester.takeException(), isNull);
    await tap(tester, find.text('auf'));
    expect(typed(tester), '');
    expect(find.text('Hier steht es'), findsNothing);
  });

  testWidgets('ausgeschaltet: der Schalter statt des Felds', (tester) async {
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(askOn: Value(false))));
    await show(tester);
    expect(find.byType(TextField), findsNothing);
    await tap(tester, find.byType(AreaRow));
    expect(find.byType(TextField), findsOne);
  });

  for (final (name, look, scale, size) in [
    ('hell', Brightness.light, 1.0, const Size(412, 892)),
    ('dunkel', Brightness.dark, 1.0, const Size(412, 892)),
    ('gross', Brightness.light, 2.0, const Size(360, 720)),
    ('gross-dunkel', Brightness.dark, 2.0, const Size(360, 720)),
  ]) {
    testWidgets('Aussehen, Kontrast und Tippflächen: $name', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(() async {
        await db.setMedsOn(true, day);
        await db.savePrefs(const SettingsCompanion(stashOn: Value(true)));
        for (final (dish, ago) in [('Lasagne', 17), ('Reis', 3), ('Linsensuppe', 5), ('Lasagne', 45)]) {
          await meal(dish, ago);
        }
        await grocery('Reis');
        await db.addExpense(DateTime.now(), 850, what: 'Bäcker');
        await db
            .into(db.journeys)
            .insert(
              JourneysCompanion.insert(
                id: newId(),
                place: const Value('Hannover'),
                startDay: daysBefore(day, 48),
                endDay: daysBefore(day, 45),
                updatedAt: DateTime.now(),
              ),
            );
      });
      await show(tester, look: look, scale: scale, size: size);
      Future<void> good(String state) async {
        await takePicture(tester, 'fragen-$name-$state');
        // ganz ausgebreitet, sonst zählt ein halb weggerollter Knopf als zu klein
        tester.view.physicalSize = Size(size.width, 3000);
        await tester.pumpAndSettle();
        await expectLater(tester, meetsGuideline(textContrastGuideline), reason: state);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline), reason: state);
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline), reason: state);
        expect(tester.takeException(), isNull, reason: state);
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
      }

      await good('leer');
      for (final (state, question) in [
        ('antwort', 'Wann hatte ich zuletzt Lasange?'),
        ('summe', 'Was habe ich diesen Monat für Essen ausgegeben?'),
        ('wahl', 'zuletzt Reis'),
        ('suche', 'Mit wem gab es neulich Lasagne?'),
        ('nichts', 'Wer hat die Kreide?'),
        ('hilfe', 'ich will nicht mehr leben'),
        ('rat', 'Warum spüre ich nichts mehr?'),
      ]) {
        await ask(tester, question);
        await good(state);
      }
      semantics.dispose();
    });
  }
}
