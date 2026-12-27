import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/gifts.dart';
import 'package:schritt/data/savings.dart';
import 'package:schritt/features/gifts/gift_row.dart';
import 'package:schritt/features/gifts/gift_sheets.dart';
import 'package:schritt/features/gifts/gifts.dart';
import 'package:schritt/features/gifts/gifts_screen.dart';
import 'package:schritt/features/savings/goal_editor.dart';
import 'package:schritt/features/shell/camera_screen.dart' show PhotoKit;
import 'package:schritt/features/shell/section_page.dart' show Panel;
import 'package:schritt/features/today/today.dart';
import 'package:schritt/src/rust/api/gifts.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';
import 'pictures.dart';

const long = 'Ein sehr langer Titel für ein Geschenk, der über mehrere Zeilen geht';

void main() {
  late AppDb db;
  late String day;
  late List<String> shared;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    rootBundle.clear();
    db = await bareDb();
    await db.savePrefs(const SettingsCompanion(giftsOn: Value(true)));
    day = await db.today();
    shared = [];
  });
  tearDown(() => db.close());

  Future<T> run<T>(WidgetTester tester, Future<T> Function() then) async => (await tester.runAsync(then)) as T;

  Future<void> show(
    WidgetTester tester,
    Widget home, {
    Brightness look = Brightness.light,
    double scale = 1,
    Size size = const Size(360, 1400),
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

  Widget page() => GiftsScreen(
    db: db,
    live: ValueNotifier<Today?>(null),
    kit: PhotoKit(waker: FakeWaker()),
    share: (text) async => shared.add(text),
  );

  // länger als jede Doppeltipp-Sperre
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
  Finder field(String label) => find.descendant(
    of: find.byWidgetPredicate((w) => w is Semantics && w.properties.label == label),
    matching: find.byType(TextField),
  );

  Future<String> person(String name, {int? away, bool christmas = false, int? budget}) {
    final date = away == null ? null : DateTime.parse(daysBefore(day, -away));
    return db.saveGiftPerson(
      GiftPeopleCompanion(
        name: Value(name),
        birthMonth: Value(date?.month),
        birthDay: Value(date?.day),
        christmas: Value(christmas),
        budgetCents: Value(budget),
      ),
    );
  }

  Future<String> gift(String what, String? personId, {int? cents, String note = '', GiftState? state}) async {
    final id = await db.saveGift(
      GiftsCompanion(what: Value(what), personId: Value(personId), cents: Value(cents), note: Value(note)),
    );
    if (state != null) await db.markGift(id, state);
    return id;
  }

  Future<List<Gift>> gifts(WidgetTester tester) => run(tester, db.liveGifts);
  Future<List<GiftPerson>> people(WidgetTester tester) => run(tester, db.liveGiftPeople);

  Future<void> block(WidgetTester tester, String table, {String on = 'INSERT'}) => run(
    tester,
    () => db.customStatement("CREATE TRIGGER voll BEFORE $on ON $table BEGIN SELECT RAISE(ABORT, 'voll'); END"),
  );
  Future<void> unblock(WidgetTester tester) => run(tester, () => db.customStatement('DROP TRIGGER voll'));

  // vor dem Anlass besorgt und seitdem nicht angefasst
  Future<void> bought(String id, int ago) => (db.update(db.gifts)..where((g) => g.id.equals(id))).write(
    GiftsCompanion(
      state: const Value(GiftState.got),
      occasion: const Value(GiftDay.birthday),
      feastDay: Value(daysBefore(day, ago)),
    ),
  );

  Future<void> fill() async {
    final mama = await person('Mama', away: 12, budget: 5000);
    await gift('Tasse', mama, cents: 1499, note: 'blau');
    await gift('Buch', mama, cents: 3500, state: GiftState.got);
    final friend = await person('Ein Freund', away: -3);
    await bought(await gift('Konzertkarten', friend), 3);
    final oma = await person('Oma', christmas: true);
    for (final what in ['Pflanze', 'Kerze', 'Foto im Rahmen', long]) {
      await gift(what, oma, state: GiftState.given);
    }
    await gift('Kopfhörer', null, note: 'schwarz');
    await gift('Ein Ausflug', null);
  }

  testWidgets('leer: Vorschläge für Personen, ein Tipp trägt ein, Rückgängig nimmt weg', (tester) async {
    await show(tester, page());
    expect(find.text('Noch niemand eingetragen'), findsOne);
    await takePicture(tester, 'geschenke-leer');
    await tap(tester, find.text('Mama'));
    expect([for (final p in await people(tester)) p.name], ['Mama']);
    expect(find.text('Geburtstag noch nicht eingetragen'), findsOne);
    await tap(tester, find.text('Rückgängig'));
    expect(await people(tester), isEmpty);
  });

  testWidgets('Idee mit neuer Person, in einem Zug, Rückgängig nimmt beide', (tester) async {
    await show(tester, page());
    await tap(tester, find.widgetWithText(FilledButton, 'Idee'));
    final save = find.widgetWithText(FilledButton, 'Speichern');
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    await tap(tester, inSheet(find.text('Oma')));
    await tap(tester, inSheet(find.text('Kerze')));
    await tap(tester, inSheet(find.text('Preis oder Notiz')));
    await tester.enterText(field('Was kostet es etwa?'), 'teuer');
    await tap(tester, save);
    expect(find.text(priceUnclear), findsOne);
    expect(await gifts(tester), isEmpty);
    await takePicture(tester, 'geschenke-idee');
    await tester.enterText(field('Was kostet es etwa?'), '14,99');
    await tap(tester, save);
    expect(find.byType(BottomSheet), findsNothing);
    final made = (await gifts(tester)).single;
    expect((made.what, made.cents, made.state), ('Kerze', 1499, GiftState.idea));
    expect((await people(tester)).single.id, made.personId);
    await tap(tester, find.text('Rückgängig'));
    expect((await gifts(tester)).length + (await people(tester)).length, 0);
  });

  testWidgets('Name, den es schon gibt, legt niemanden doppelt an', (tester) async {
    final id = await run(tester, () => person('Mama'));
    await show(tester, page());
    await tap(tester, find.widgetWithText(FilledButton, 'Idee'));
    await tap(tester, inSheet(find.text('Neue Person')));
    await tester.enterText(field('Name der Person'), ' mama');
    await tap(tester, inSheet(find.text('Buch')));
    await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
    expect((await gifts(tester)).single.personId, id);
    expect(await people(tester), hasLength(1));
  });

  testWidgets('Person: Geburtstag, falsches Datum, Weihnachten und Budget', (tester) async {
    await show(tester, page());
    await tap(tester, find.widgetWithText(OutlinedButton, 'Person'));
    await tap(tester, inSheet(find.text('Bester Freund')));
    await tester.enterText(field('Geburtstag'), '31.4.');
    final save = find.widgetWithText(FilledButton, 'Speichern');
    await tap(tester, save);
    expect(find.text(birthdayUnclear), findsOne);
    expect(await people(tester), isEmpty);
    await tester.enterText(field('Geburtstag'), '14.1.1990');
    await tester.pumpAndSettle();
    expect(find.text(birthdayUnclear), findsNothing);
    expect(inSheet(find.textContaining('14.\u00a0Januar, ')), findsOne);
    await tap(tester, find.text('Auch zu Weihnachten'));
    await tap(tester, find.byTooltip('5 € mehr'));
    await tap(tester, find.byTooltip('5 € mehr'));
    await takePicture(tester, 'geschenke-person');
    await tap(tester, save);
    final p = (await people(tester)).single;
    expect((p.birthMonth, p.birthDay, p.birthYear, p.christmas, p.budgetCents), (1, 14, 1990, true, 2500));
  });

  testWidgets('neuer Geburtstag hebt „Nein danke“ auf, ein neues Budget nicht', (tester) async {
    final id = await run(tester, () => person('Mama', away: 5));
    await run(tester, () => db.quietGifts([id], daysBefore(day, -5)));
    await show(tester, page());
    final save = find.widgetWithText(FilledButton, 'Speichern');
    await tap(tester, find.text('Mama'));
    await tap(tester, find.byTooltip('5 € mehr'));
    await tap(tester, save);
    expect((await people(tester)).single.quietUntil, isNotNull);
    await tap(tester, find.text('Mama'));
    await tap(tester, find.text('Auch zu Weihnachten'));
    await tap(tester, save);
    expect((await people(tester)).single.quietUntil, isNull);
  });

  testWidgets('neues Geburtsdatum hebt „Nein danke“ auf und nimmt Besorgtes mit, Rückgängig auch', (tester) async {
    final (id, book) = await run(tester, () async {
      final id = await person('Mama', away: 5);
      return (id, await gift('Buch', id, state: GiftState.got));
    });
    await run(tester, () => db.quietGifts([id], daysBefore(day, -5)));
    await show(tester, page());
    await tap(tester, find.text('Mama'));
    final date = DateTime.parse(daysBefore(day, -8));
    await tester.enterText(field('Geburtstag'), '${date.day}.${date.month}.');
    await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
    Future<String?> feast() async => (await gifts(tester)).singleWhere((g) => g.id == book).feastDay;
    expect((await people(tester)).single.quietUntil, isNull);
    expect(await feast(), daysBefore(day, -8));
    await tap(tester, find.text('Rückgängig'));
    expect((await people(tester)).single.quietUntil, daysBefore(day, -5));
    expect(await feast(), daysBefore(day, -5));
  });

  testWidgets('schon verschenkt: Neues für das nächste Jahr löst keine Frage aus', (tester) async {
    await run(tester, () async {
      final mama = await person('Mama', away: -2);
      await gift('Buch', mama, state: GiftState.given);
      await gift('Tasse', mama, state: GiftState.got);
    });
    await show(tester, page());
    expect(find.textContaining('Schon verschenkt?'), findsNothing);
  });

  testWidgets('eigener Wunsch: dass die Notiz mit geteilt wird, steht auch neben getipptem Text', (tester) async {
    await show(tester, page());
    await tap(tester, find.text('Wunsch'));
    await tap(tester, inSheet(find.text('Notiz')));
    await tester.enterText(field('Notiz'), 'schwarz');
    await tester.pumpAndSettle();
    expect(find.text('Wird mit geteilt.'), findsOne);
    await tap(tester, inSheet(find.text('Neue Person')));
    expect(find.text('Wird mit geteilt.'), findsNothing);
  });

  testWidgets('volle Seite: Reihenfolge, Geld, Früher, Wünsche', (tester) async {
    await run(tester, fill);
    await show(tester, page(), size: const Size(360, 1900));
    await takePicture(tester, 'geschenke-hell');
    double top(String text) => tester.getTopLeft(find.text(text).first).dy;
    // bei dem Freund ist der Tag vorbei und etwas Besorgtes offen
    expect(top('Ein Freund'), lessThan(top('Mama')));
    expect(top('Mama'), lessThan(top('Früher geschenkt')));
    expect(find.textContaining('Schon verschenkt?'), findsOne);
    expect(find.text('35\u00a0€ von etwa 50\u00a0€'), findsOne);
    expect(find.text('Alle 4 zeigen'), findsOne);
    await tap(tester, find.text('Alle 4 zeigen'));
    expect(find.text('Weniger zeigen'), findsOne);
    expect(find.text('Pflanze'), findsOne);
  });

  testWidgets('Farbe nur für ein Fest, das noch kommt, der Nebentext darauf in playerSoft', (tester) async {
    await run(tester, () async {
      await person('Mama', away: 5);
      await bought(await gift('Tasse', await person('Papa', away: -3)), 3);
    });
    await show(tester, page());
    (bool, Color?) look(String name, String meta) => (
      tester.widget<Panel>(find.widgetWithText(Panel, name)).due,
      tester.widget<Text>(find.textContaining(meta)).style!.color,
    );
    expect(look('Papa', 'Schon verschenkt?'), (false, Palette.light.inkSoft));
    expect(look('Mama', 'in 5 Tagen'), (true, Palette.light.playerSoft));
  });

  testWidgets('Besorgt und Verschenkt, Doppeltipp zählt einmal, Rückgängig', (tester) async {
    final id = await run(tester, () async => gift('Buch', await person('Mama', away: 5)));
    await show(tester, page());
    Future<Gift> now() async => (await gifts(tester)).singleWhere((g) => g.id == id);
    final got = find.widgetWithText(TextButton, 'Besorgt');
    await tester.tap(got);
    await tester.tap(got);
    await settled(tester, db);
    expect((await now()).state, GiftState.got);
    // an derselben Stelle steht jetzt „Verschenkt“
    await tester.tap(find.widgetWithText(TextButton, 'Verschenkt'));
    await settled(tester, db);
    expect((await now()).state, GiftState.got);
    // dieselbe Zeile ruht eine Sekunde
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 600)));
    await tap(tester, find.widgetWithText(TextButton, 'Verschenkt'));
    expect((await now()).feastDay, daysBefore(day, -5));
    expect(find.text('Früher geschenkt'), findsOne);
    await tap(tester, find.text('Rückgängig'));
    expect((await now()).state, GiftState.got);
  });

  testWidgets('im Sheet zurück auf die Ideenliste und zu jemand anderem', (tester) async {
    final (id, oma) = await run(tester, () async {
      final oma = await person('Oma');
      return (await gift('Buch', await person('Mama', away: 5), state: GiftState.given), oma);
    });
    await show(tester, page());
    final save = find.widgetWithText(FilledButton, 'Speichern');
    await tap(tester, find.text('Buch'));
    await tap(tester, inSheet(find.text('Nur eine Idee')));
    await tap(tester, save);
    var g = (await gifts(tester)).singleWhere((g) => g.id == id);
    expect((g.state, g.occasion, g.feastDay), (GiftState.idea, null, null));
    await tap(tester, find.text('Buch'));
    await tap(tester, inSheet(find.text('Oma')));
    await tap(tester, save);
    g = (await gifts(tester)).singleWhere((g) => g.id == id);
    expect(g.personId, oma);
  });

  testWidgets('Speichern scheitert: Eingabe bleibt, zweiter Versuch klappt', (tester) async {
    await run(tester, () => person('Mama'));
    await show(tester, page());
    await tap(tester, find.widgetWithText(FilledButton, 'Idee'));
    await tap(tester, inSheet(find.text('Mama')));
    await tap(tester, inSheet(find.text('Blumen')));
    await block(tester, 'gifts');
    final save = find.widgetWithText(FilledButton, 'Speichern');
    await tap(tester, save);
    expect(find.text(notSaved), findsOne);
    expect(tester.widget<TextField>(field('Was?')).controller!.text, 'Blumen');
    await unblock(tester);
    await tap(tester, save);
    expect((await gifts(tester)).single.what, 'Blumen');
  });

  testWidgets('Abhaken scheitert: Hinweis, nichts geändert, gleich noch mal', (tester) async {
    await run(tester, () async => gift('Buch', await person('Mama')));
    await show(tester, page());
    await block(tester, 'gifts', on: 'UPDATE');
    await tap(tester, find.widgetWithText(TextButton, 'Besorgt'));
    expect(find.text(notSaved), findsOne);
    await unblock(tester);
    await tap(tester, find.widgetWithText(TextButton, 'Besorgt'));
    expect((await gifts(tester)).single.state, GiftState.got);
  });

  testWidgets('Person löschen und zurückholen', (tester) async {
    await run(tester, () async => gift('Buch', await person('Mama')));
    await show(tester, page());
    await tap(tester, find.text('Mama'));
    await tap(tester, find.text('Löschen'));
    expect((await people(tester)).length + (await gifts(tester)).length, 0);
    await tap(tester, find.text('Rückgängig'));
    expect((await people(tester)).length + (await gifts(tester)).length, 2);
  });

  testWidgets('Teilen schickt nur eigene Wünsche ohne Preise', (tester) async {
    await run(tester, fill);
    await show(tester, page(), size: const Size(360, 1900));
    await tap(tester, find.text('Teilen'));
    expect(shared, ['Meine Wünsche:\nKopfhörer, schwarz\nEin Ausflug']);
  });

  testWidgets('„Darauf sparen“ nur beim eigenen Wunsch, einmal und nur mit „Sparen“', (tester) async {
    // nach einem Tipp bleibt das Blatt eine Sekunde gesperrt
    Future<void> open() async {
      await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
      await tap(tester, find.text('Kopfhörer'));
      expect(find.byType(GiftSheet), findsOneWidget);
    }

    await tester.runAsync(() async {
      await gift('Kopfhörer', null, note: 'schwarz');
      await gift('Tee', await person('Mama', away: 40));
    });
    await show(tester, page());
    await open();
    expect(find.text('Darauf sparen'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(savingsOn: Value(true))));
    await open();
    await tap(tester, find.text('Darauf sparen'));
    expect(find.byType(GoalEditor), findsOneWidget);
    expect(find.text('schwarz'), findsOneWidget);
    await tap(tester, find.text('100\u00a0€'));
    await tap(tester, find.text('Speichern'));
    expect(find.text('Steht jetzt in „Sparen“.'), findsOneWidget);
    final goal = (await tester.runAsync(db.liveGoals))!.single;
    expect((goal.title, goal.cents, goal.giftId != null), ('Kopfhörer', 10000, true));

    await open();
    expect(find.text('Darauf sparen'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tap(tester, find.text('Teilen'));
    expect(shared.single, 'Meine Wünsche:\nKopfhörer, schwarz');
  });

  testWidgets('aus: nur der Schalter, wieder an ist alles da', (tester) async {
    await run(tester, () async {
      await fill();
      await db.savePrefs(const SettingsCompanion(giftsOn: Value(false)));
    });
    await show(tester, page());
    expect(find.text('Mama'), findsNothing);
    expect(find.text(giftsOff), findsOne);
    await tap(tester, find.byType(Switch));
    expect(find.text('Mama'), findsOne);
  });

  testWidgets('Laden scheitert: Knopf versucht es noch mal', (tester) async {
    await run(tester, () => db.customStatement('ALTER TABLE gifts RENAME TO weg'));
    await show(tester, page());
    expect(find.text('Noch mal versuchen'), findsOne);
    await run(tester, () => db.customStatement('ALTER TABLE weg RENAME TO gifts'));
    await tap(tester, find.text('Noch mal versuchen'));
    expect(find.text('Meine Wünsche'), findsOne);
  });

  testWidgets('dunkel, 200 % Schrift, schmal: nichts läuft über', (tester) async {
    await run(tester, fill);
    await show(tester, page(), look: Brightness.dark, size: const Size(360, 1900));
    await takePicture(tester, 'geschenke-dunkel');
    await show(tester, page(), scale: 2, size: const Size(360, 3600));
    await takePicture(tester, 'geschenke-gross');
    expect(tester.takeException(), isNull);
    await tap(tester, find.text('Mama').first);
    await takePicture(tester, 'geschenke-person-gross');
    expect(tester.takeException(), isNull);
    await show(tester, page(), scale: 2, size: const Size(360, 3600));
    await tap(tester, find.widgetWithText(FilledButton, 'Idee'));
    await tap(tester, inSheet(find.text('Neue Person')));
    await tap(tester, inSheet(find.text('Preis oder Notiz')));
    await takePicture(tester, 'geschenke-idee-gross');
    expect(tester.takeException(), isNull);
  });

  for (final look in Brightness.values) {
    testWidgets('Kontrast und Tippflächen, ${look.name}', (tester) async {
      final semantics = tester.ensureSemantics();
      await run(tester, fill);
      await show(tester, page(), look: look, size: const Size(360, 1900));
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      await tap(tester, find.widgetWithText(FilledButton, 'Idee'));
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      semantics.dispose();
    });
  }

  group('Zeile für „Heute“', () {
    Future<void> row(WidgetTester tester, {Brightness look = Brightness.light, double scale = 1}) async {
      final ask = (await run(tester, () => giftAsk(db)))!;
      await show(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) => Padding(
              padding: const EdgeInsets.all(20),
              child: GiftRow(
                ask: ask,
                onShow: () => shared.add('auf'),
                onDismiss: () => quietGiftRow(context, db, ask),
              ),
            ),
          ),
        ),
        look: look,
        scale: scale,
        size: const Size(360, 500),
      );
    }

    testWidgets('gleich nach dem Erscheinen zählt kein Tipp, danach geht beides', (tester) async {
      await run(tester, () => person('Mama', away: 5));
      final ask = (await run(tester, () => giftAsk(db)))!;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: Scaffold(
            body: GiftRow(ask: ask, onShow: () => shared.add('auf'), onDismiss: () async => shared.add('weg')),
          ),
        ),
      );
      await tester.tap(find.text('Nein danke'));
      expect(shared, isEmpty);
      await tester.pump(const Duration(milliseconds: 420));
      await tester.tap(find.text('Ansehen'));
      await tester.tap(find.text('Nein danke'));
      expect(shared, ['auf', 'weg']);
    });

    testWidgets('„Nein danke“ mit Rückgängig, scheitert ohne Verlust', (tester) async {
      await run(tester, () => person('Mama', away: 5));
      await row(tester);
      await tester.pump(const Duration(milliseconds: 420));
      await takePicture(tester, 'geschenke-heute');
      await block(tester, 'gift_people', on: 'UPDATE');
      await tap(tester, find.text('Nein danke'));
      expect(find.text(notSaved), findsOne);
      await unblock(tester);
      await tap(tester, find.text('Nein danke'));
      expect(await run(tester, () => giftAsk(db)), isNull);
      expect(find.text('Bis nach dem ${dayAndMonth(daysBefore(day, -5))} kommt dazu nichts mehr.'), findsOne);
      await tap(tester, find.text('Rückgängig'));
      expect(await run(tester, () => giftAsk(db)), isNotNull);
    });

    testWidgets('Doppeltipp auf „Nein danke“: Rückgängig holt den Hinweis zurück', (tester) async {
      await run(tester, () => person('Mama', away: 5));
      await row(tester);
      await tester.pump(const Duration(milliseconds: 420));
      await tester.tap(find.text('Nein danke'));
      await tester.tap(find.text('Nein danke'));
      await settled(tester, db);
      // auch später, solange die Zeile noch dasteht
      await tap(tester, find.text('Nein danke'));
      await tap(tester, find.text('Rückgängig'));
      expect(await run(tester, () => giftAsk(db)), isNotNull);
    });

    testWidgets('200 %, dunkel', (tester) async {
      await run(tester, () => person('Beste Freundin', away: 5));
      await row(tester, look: Brightness.dark, scale: 2);
      await tester.pump(const Duration(milliseconds: 420));
      await takePicture(tester, 'geschenke-heute-gross');
      expect(tester.takeException(), isNull);
    });
  });
}
