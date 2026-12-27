import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/ideas.dart';
import 'package:schritt/features/ideas/all_ideas_screen.dart';
import 'package:schritt/features/ideas/ideas.dart';
import 'package:schritt/features/ideas/ideas_screen.dart';
import 'package:schritt/features/shell/suggestions.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/src/rust/api/ideas.dart';
import 'package:schritt/src/rust/api/weather.dart' show DayWeather;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/weather/weather.dart';

import 'fakes.dart';
import 'pictures.dart';

const long = 'Mit einem Freund den alten Film noch einmal in voller Länge anschauen';

class _Sky extends Weather {
  _Sky({this.rain}) : super(FakeWeather());

  final bool? rain;
  final asked = <String>{};

  @override
  DayWeather? dayWeather(String day) {
    asked.add(day);
    return DayWeather(rain: rain);
  }
}

void main() {
  late AppDb db;
  late String day;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    rootBundle.clear();
    db = await bareDb();
    await db.savePrefs(const SettingsCompanion(ideasOn: Value(true)));
    day = await db.today();
  });
  tearDown(() => db.close());

  Future<T> run<T>(WidgetTester tester, Future<T> Function() then) async => (await tester.runAsync(then)) as T;

  Future<void> show(
    WidgetTester tester,
    Widget home, {
    Brightness look = Brightness.light,
    double scale = 1,
    Size size = const Size(412, 1400),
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
        home: home,
      ),
    );
    await settled(tester, db);
  }

  Widget page([Weather? weather]) => IdeasScreen(db: db, live: ValueNotifier<Today?>(null), weather: weather);

  Future<void> rest(WidgetTester tester) =>
      tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 420)));

  Future<void> tap(WidgetTester tester, Finder f) async {
    await rest(tester);
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await settled(tester, db);
    await tester.pump(const Duration(milliseconds: 420));
  }

  Finder inSheet(Finder f) => find.descendant(of: find.byType(BottomSheet), matching: f);
  Finder chip(String label) => find.widgetWithText(PickChip, label);

  Future<String> add(String title) =>
      db.saveIdea(ideaRow(ideaTemplates.where((t) => t.title == title).firstOrNull ?? ownIdea(IdeaKind.hobby, title)));

  Future<List<Idea>> ideas(WidgetTester tester) => run(tester, db.liveIdeas);
  Future<List<IdeaDone>> log(WidgetTester tester) => run(tester, db.liveIdeaLog);

  Future<void> done(String ideaId, int ago) => db
      .into(db.ideaLog)
      .insert(
        IdeaLogCompanion.insert(
          id: newId(),
          ideaId: ideaId,
          day: daysBefore(day, ago),
          asked: const Value(true),
          updatedAt: DateTime.now(),
        ),
      );

  Future<void> fill() async {
    for (final t in ['Lesen', 'Park', 'Puzzle', 'Café', 'Jemanden anrufen', 'Kino']) {
      await add(t);
    }
    await done(await add('Musik hören'), 21);
  }

  int offered() => find.text('Mache ich').evaluate().length;

  testWidgets('leer: Vorschläge je Art, ein Tipp trägt ein und sie bleiben stehen', (tester) async {
    await show(tester, page());
    expect(find.text('Noch keine Ideen'), findsOne);
    expect(offered(), 0);
    await takePicture(tester, 'ideen-leer');
    await tap(tester, find.text('Eigene Idee'));
    // ein Hinweis im Knoten des Felds ginge auf Android verloren
    expect(tester.getSemantics(find.textContaining('Fünf reichen.')).flagsCollection.isTextField, isFalse);
    expect(tester.getSemantics(find.byType(TextField)).label, 'Eigene Idee eintragen\nTitel');
    await tap(tester, find.text('Doku'));
    expect((await ideas(tester)).single.energy, 1);
    expect(find.text('1 Idee'), findsOne);
    expect(offered(), 1);
    expect(find.text('Zum Anfangen'), findsOne);
    await tap(tester, chip('Hobby'));
    await tap(tester, find.text('Lesen'));
    expect(offered(), 2);
    await tap(tester, find.text('Rückgängig'));
    expect([for (final i in await ideas(tester)) i.title], ['Doku']);
    expect(find.text('Zum Anfangen'), findsOne);
  });

  testWidgets('höchstens drei, „Andere Ideen“ blättert', (tester) async {
    await run(tester, fill);
    await show(tester, page());
    await takePicture(tester, 'ideen-hell');
    expect(offered(), 3);
    Set<String> titles() => {for (final e in find.text('Mache ich').evaluate()) (e.widget as Text).semanticsLabel!};
    final first = titles();
    await tap(tester, find.text('Andere Ideen'));
    expect(titles().intersection(first), isEmpty);
  });

  testWidgets('Chips filtern, „Alles zeigen“ stellt alles weit', (tester) async {
    await run(tester, () => add('Museum'));
    await show(tester, page());
    expect(find.text('Dafür passt gerade keine Idee.'), findsOne);
    await takePicture(tester, 'ideen-nichts');
    await tap(tester, find.text('Alles zeigen'));
    expect(find.text('Museum'), findsOne);
    await tap(tester, chip('wenig').first);
    expect(find.text('Museum'), findsNothing);
  });

  testWidgets('Regen nimmt heraus, was trocken sein muss; ohne Wetter bleibt es', (tester) async {
    await run(tester, () async {
      await add('Park');
      await add('Puzzle');
    });
    final sky = _Sky(rain: true);
    await show(tester, page(sky));
    expect(sky.asked, {day});
    expect(find.text('Park'), findsNothing);
    expect(find.textContaining('Heute kann es regnen.'), findsOne);
    for (final rain in [null, false]) {
      await show(tester, page(_Sky(rain: rain)));
      expect(find.text('Park'), findsOne);
      expect(find.textContaining('regnen'), findsNothing);
    }
    await show(tester, page());
    expect(find.text('Park'), findsOne);
  });

  testWidgets('nur Ideen für draußen und Regen: Grund steht da, „Alles zeigen“ gilt bis zur nächsten Wahl', (
    tester,
  ) async {
    await run(tester, () => add('Park'));
    await show(tester, page(_Sky(rain: true)));
    expect(find.text('Heute kann es regnen, und was sonst passt, geht nur im Trockenen.'), findsOne);
    expect(find.text('Dafür passt gerade keine Idee.'), findsNothing);
    await tap(tester, find.text('Alles zeigen'));
    expect(find.text('Park'), findsOne);
    await tap(tester, chip('etwas'));
    expect(find.text('Park'), findsNothing);
  });

  testWidgets('„Mache ich“: Doppeltipp trifft nicht die nächste, Rückgängig', (tester) async {
    await run(tester, () async {
      await add('Lesen');
      await add('Puzzle');
    });
    await show(tester, page());
    final at = tester.getCenter(find.text('Mache ich').first);
    await tester.tapAt(at);
    await settled(tester, db);
    await tester.tapAt(at);
    await settled(tester, db);
    expect(await log(tester), hasLength(1));
    expect(find.textContaining('Heute eingetragen: '), findsOne);
    expect(find.textContaining('Wie war'), findsNothing);
    expect(offered(), 1);
    await tap(tester, find.text('Rückgängig'));
    expect(await log(tester), isEmpty);
    expect(offered(), 2);
  });

  testWidgets('beim nächsten Öffnen eine Frage, Antwort und Überspringen', (tester) async {
    await run(tester, () async => db.doIdea(await add('Lesen')));
    await show(tester, page());
    expect(find.text('Wie war „Lesen“?'), findsOne);
    // alles war gerade erst, „Alles zeigen“ zeigte auch nichts
    expect(find.textContaining('Gerade ist nichts Neues dabei.'), findsOne);
    expect(find.text('Alles zeigen'), findsNothing);
    await takePicture(tester, 'ideen-frage');
    for (final word in ['gern', 'ging so', 'eher nicht']) {
      expect(find.descendant(of: find.widgetWithText(ActionChip, word), matching: find.byType(Icon)), findsOne);
    }
    await tap(tester, find.text('gern'));
    expect((await log(tester)).single.liked, 3);
    expect(find.textContaining('Wie war'), findsNothing);
    await tap(tester, find.text('Rückgängig'));
    expect(find.text('Wie war „Lesen“?'), findsOne);
    await tap(tester, find.text('Überspringen'));
    final skipped = (await log(tester)).single;
    expect((skipped.asked, skipped.liked), (true, null));
  });

  testWidgets('Sheet: mehrere Ideen, eigene dazu, ein Rückgängig für alle', (tester) async {
    await run(tester, () => add('Lesen'));
    await show(tester, page());
    await tap(tester, find.widgetWithText(FilledButton, 'Idee'));
    await takePicture(tester, 'ideen-neu');
    await tap(tester, inSheet(find.text('Kino')));
    await tap(tester, inSheet(chip('Hobby')));
    expect(inSheet(find.text('Lesen')), findsNothing);
    await tap(tester, inSheet(find.text('Eigene Idee')));
    await tester.enterText(inSheet(find.byType(TextField)), 'Stricken');
    await tester.pump();
    await tap(tester, inSheet(find.text('Anlegen')));
    await tap(tester, inSheet(find.widgetWithText(FilledButton, 'Fertig')));
    expect({for (final i in await ideas(tester)) i.title}, {'Lesen', 'Kino', 'Stricken'});
    expect(find.text('2 Ideen eingetragen'), findsOne);
    await tap(tester, find.text('Rückgängig'));
    expect((await ideas(tester)).single.title, 'Lesen');
  });

  testWidgets('Sheet: scheitert das Speichern, steht es im Sheet; Vorhandenes wird benannt', (tester) async {
    await run(tester, () => add('Lesen'));
    await show(tester, page());
    await tap(tester, find.widgetWithText(FilledButton, 'Idee'));
    await block(tester, db);
    await tap(tester, inSheet(find.text('Kino')));
    expect(inSheet(find.text(notSaved)), findsOne);
    await run(tester, () => db.customStatement('DROP TRIGGER voll'));
    await tap(tester, inSheet(find.text('Kino')));
    expect(inSheet(find.text(notSaved)), findsNothing);
    await tap(tester, inSheet(find.text('Eigene Idee')));
    await tester.enterText(inSheet(find.byType(TextField)), ' lesen');
    await tester.pump();
    await tap(tester, inSheet(find.text('Anlegen')));
    expect(inSheet(find.text('Lesen gibt es schon.')), findsOne);
    expect(await ideas(tester), hasLength(2));
  });

  testWidgets('200 % in „Neue Ideen“ und „Idee ändern“', (tester) async {
    await run(tester, () => add(long));
    await show(tester, AllIdeasScreen(db: db), scale: 2, size: const Size(360, 2600));
    await tap(tester, find.widgetWithText(FilledButton, 'Idee'));
    await tap(tester, inSheet(find.text('Eigene Idee')));
    await takePicture(tester, 'ideen-neu-gross');
    expect(tester.takeException(), isNull);
    await tap(tester, inSheet(find.widgetWithText(FilledButton, 'Fertig')));
    await tap(tester, find.text(long));
    await takePicture(tester, 'ideen-aendern-gross');
    expect(tester.takeException(), isNull);
  });

  testWidgets('Speichern scheitert: Hinweis, eigener Text bleibt', (tester) async {
    await show(tester, page());
    await block(tester, db);
    await tap(tester, find.text('Doku'));
    expect(find.text(notSaved), findsOne);
    await tap(tester, find.text('Eigene Idee'));
    await tester.enterText(find.byType(TextField), 'Alter Film');
    await tester.pump();
    await tap(tester, find.text('Anlegen'));
    expect(find.text(notSaved), findsOne);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'Alter Film');
    await run(tester, () => db.customStatement('DROP TRIGGER voll'));
    await tap(tester, find.text('Anlegen'));
    expect((await ideas(tester)).single.again, isFalse);
  });

  testWidgets('„Mache ich“ scheitert: Hinweis, gleich noch mal', (tester) async {
    await run(tester, () => add('Lesen'));
    await show(tester, page());
    await block(tester, db, table: 'idea_log');
    await tap(tester, find.text('Mache ich'));
    expect(find.text(notSaved), findsOne);
    await run(tester, () => db.customStatement('DROP TRIGGER voll'));
    await tap(tester, find.text('Mache ich'));
    expect(await log(tester), hasLength(1));
  });

  testWidgets('Alle Ideen: ändern, löschen, zurückholen', (tester) async {
    await run(tester, () => add('Park'));
    await show(tester, AllIdeasScreen(db: db));
    await takePicture(tester, 'ideen-alle');
    await tap(tester, find.text('Park'));
    await tap(tester, inSheet(chip('viel')));
    await tap(tester, inSheet(find.text('Nur wenn es trocken ist')));
    await takePicture(tester, 'ideen-aendern');
    await tap(tester, inSheet(find.text('Speichern')));
    var park = (await ideas(tester)).single;
    expect((park.energy, park.dry, park.title), (3, false, 'Park'));
    await tap(tester, find.text('Rückgängig'));
    park = (await ideas(tester)).single;
    expect((park.energy, park.dry), (2, true));
    await tap(tester, find.text('Park'));
    await tap(tester, inSheet(find.text('Löschen')));
    expect(find.text('Hier steht noch keine Idee.'), findsOne);
    await tap(tester, find.text('Rückgängig'));
    expect(find.text('Park'), findsOne);
  });

  testWidgets('aus: nur der Schalter', (tester) async {
    await run(tester, () async {
      await fill();
      await db.savePrefs(const SettingsCompanion(ideasOn: Value(false)));
    });
    await show(tester, page());
    expect(offered(), 0);
    expect(find.text(ideasOff), findsOne);
    await tap(tester, find.byType(Switch));
    expect(offered(), 3);
  });

  testWidgets('Laden scheitert: Knopf versucht es noch mal', (tester) async {
    await run(tester, () => db.customStatement('ALTER TABLE ideas RENAME TO weg'));
    await show(tester, page());
    expect(find.text('Noch mal versuchen'), findsOne);
    await run(tester, () => db.customStatement('ALTER TABLE weg RENAME TO ideas'));
    await tap(tester, find.text('Noch mal versuchen'));
    expect(find.text('Zum Anfangen'), findsOne);
  });

  testWidgets('dunkel, 200 %, schmal, langer Titel: nichts läuft über', (tester) async {
    await run(tester, () async {
      await fill();
      await add(long);
    });
    await show(tester, page(_Sky(rain: true)), look: Brightness.dark);
    await takePicture(tester, 'ideen-dunkel');
    await show(tester, page(_Sky(rain: true)), scale: 2, size: const Size(360, 3000));
    await takePicture(tester, 'ideen-gross');
    expect(tester.takeException(), isNull);
    await show(tester, AllIdeasScreen(db: db), scale: 2, size: const Size(360, 3000));
    await takePicture(tester, 'ideen-alle-gross');
    expect(tester.takeException(), isNull);
  });

  for (final look in Brightness.values) {
    testWidgets('Tippflächen und Kontrast, ${look.name}', (tester) async {
      final semantics = tester.ensureSemantics();
      await run(tester, () async {
        await fill();
        await db.doIdea((await db.liveIdeas()).first.id);
      });
      await show(tester, page(_Sky(rain: true)), look: look);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      await show(tester, AllIdeasScreen(db: db), look: look);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      semantics.dispose();
    });
  }
}

Future<void> block(WidgetTester tester, AppDb db, {String table = 'ideas'}) => tester.runAsync(
  () => db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON $table BEGIN SELECT RAISE(ABORT, 'voll'); END"),
);
