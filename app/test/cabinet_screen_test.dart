import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/cabinet.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/cabinet/cabinet.dart';
import 'package:schritt/features/cabinet/cabinet_screen.dart';
import 'package:schritt/features/cabinet/cabinet_sheet.dart';
import 'package:schritt/features/food/in_shop_screen.dart' show screenChannel;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  const day = '2027-03-10';

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    rootBundle.clear();
    db = await dbOn(day);
    await db.savePrefs(const SettingsCompanion(cabinetOn: Value(true), foodOn: Value(true)));
  });
  tearDown(() => db.close());

  Future<void> put(
    String name, {
    CabinetKind kind = CabinetKind.remedy,
    String? expires,
    CabinetPlace? place = CabinetPlace.bath,
    String placeName = '',
  }) => db.saveCabinet((kind: kind, name: name, place: place, placeName: placeName, expires: expires));

  Future<void> shelf() async {
    await put('Beispielin', expires: '2027-02');
    await put('Wundsalbe Muster', expires: '2026-11', place: null);
    await put('Nasenspray', expires: '2028-06');
    await put('Augentropfen', place: CabinetPlace.fridge);
    await put('Pflaster', kind: CabinetKind.supply, place: CabinetPlace.other, placeName: 'Rucksack');
    await put('Kompressen', kind: CabinetKind.supply, expires: '2031-01');
    await put('Mullbinden', kind: CabinetKind.supply);
    for (final r in await db.liveCabinet()) {
      if (r.name == 'Mullbinden') await db.missCabinet(r);
    }
  }

  Future<void> open(
    WidgetTester tester, {
    double scale = 1,
    Brightness look = Brightness.light,
    Size size = const Size(360, 2400),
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
        home: CabinetScreen(db: db),
      ),
    );
    await settled(tester, db);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f.first);
    await tester.pumpAndSettle();
    await tester.tap(f.first);
    await settled(tester, db);
  }

  Finder chip(String word) =>
      find.descendant(of: find.byType(CabinetSheet), matching: find.widgetWithText(ChoiceChip, word));
  Finder spoken(String label) => find.byWidgetPredicate((w) => w is Text && w.semanticsLabel == label);
  Future<List<CabinetRow>> live(WidgetTester tester) async => (await tester.runAsync(db.liveCabinet))!;
  final save = find.widgetWithText(FilledButton, 'Speichern');

  for (final (kind, scale, look) in [
    ('hell', 1.0, Brightness.light),
    ('dunkel', 1.0, Brightness.dark),
    ('200', 2.0, Brightness.light),
  ]) {
    testWidgets('Bilder, $kind: leer, voll, Blatt neu und zum Ändern', (tester) async {
      final size = Size(360, scale == 2 ? 5200 : 2000);
      await open(tester, scale: scale, look: look, size: size);
      expect(find.text(cabinetEmpty), findsOneWidget);
      expect(find.text('Pflaster'), findsOneWidget);
      await takePicture(tester, 'apotheke_leer_$kind');
      await tester.runAsync(shelf);
      await open(tester, scale: scale, look: look, size: size);
      expect(find.text('Abgelaufen'), findsOneWidget);
      await takePicture(tester, 'apotheke_voll_$kind');
      await tap(tester, find.widgetWithText(FilledButton, 'Eintragen'));
      await takePicture(tester, 'apotheke_blatt_neu_$kind');
      await tester.enterText(find.widgetWithText(TextField, 'Etwas anderes'), 'Ibu');
      await settled(tester, db);
      await tap(tester, chip('Juni'));
      await tap(tester, save);
      expect(find.text('Es fehlt noch das Jahr.'), findsOneWidget);
      await takePicture(tester, 'apotheke_blatt_jahr_fehlt_$kind');
      await open(tester, scale: scale, look: look, size: size);
      await tap(tester, find.text('Kompressen'));
      await takePicture(tester, 'apotheke_blatt_aendern_$kind');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('eintragen: Name, Monat und Ort landen in der Zeile, das nächste Mal steht der Ort schon da', (
    tester,
  ) async {
    await open(tester);
    await tap(tester, find.widgetWithText(FilledButton, 'Eintragen'));
    await tap(tester, save);
    expect(find.text('Tipp etwas an oder schreib einen Namen.'), findsOneWidget);
    await tap(tester, chip('Nasenspray'));
    await tap(tester, chip('Mai'));
    await tap(tester, chip('2029'));
    await tap(tester, chip('Bad'));
    await tap(tester, save);
    expect(find.text('Eingetragen: Nasenspray'), findsOneWidget);
    expect(find.text('Bis Ende Mai 2029, Bad'), findsOneWidget);
    final row = (await live(tester)).single;
    expect((row.kind, row.expires, row.place, row.missing), (CabinetKind.remedy, '2029-05', CabinetPlace.bath, false));
    await tap(tester, find.widgetWithText(FilledButton, 'Eintragen'));
    expect(tester.widget<ChoiceChip>(chip('Bad')).selected, isTrue);
    expect(tester.widget<ChoiceChip>(chip('Weiß ich nicht')).selected, isTrue);
  });

  testWidgets('ein Vorschlag aus „Was oft dazugehört“ öffnet das Blatt mit Name und Art', (tester) async {
    await open(tester);
    await tap(tester, spoken('Pflaster eintragen'));
    expect(tester.widget<ChoiceChip>(chip('Verband oder Gerät')).selected, isTrue);
    await tap(tester, save);
    expect((await live(tester)).single.kind, CabinetKind.supply);
    expect(spoken('Pflaster eintragen'), findsNothing);
  });

  testWidgets('„Ist weg“ nimmt die Zeile weg, „Rückgängig“ bringt sie wieder', (tester) async {
    await tester.runAsync(shelf);
    await open(tester);
    await tap(tester, spoken('Beispielin ist weg'));
    expect(find.text('Weg: Beispielin'), findsOneWidget);
    expect((await live(tester)).map((r) => r.name), isNot(contains('Beispielin')));
    await tap(tester, find.text('Rückgängig'));
    expect((await live(tester)).map((r) => r.name), contains('Beispielin'));
  });

  testWidgets('zwei Abgelaufene gehen zusammen weg und zusammen zurück', (tester) async {
    await tester.runAsync(shelf);
    await open(tester);
    expect(find.text(cabinetToss), findsOneWidget);
    await tap(tester, find.text('Beide sind weg'));
    expect(find.text('Abgelaufen'), findsNothing);
    expect(await live(tester), hasLength(5));
    await tap(tester, find.text('Rückgängig'));
    expect(await live(tester), hasLength(7));
  });

  testWidgets('Fehlendes kommt mit festem Wort auf die Einkaufsliste, einmal', (tester) async {
    await tester.runAsync(() async {
      await shelf();
      await put('Eigenes Dings', kind: CabinetKind.supply);
      await db.missCabinet((await db.liveCabinet()).firstWhere((r) => r.name == 'Eigenes Dings'));
    });
    await open(tester);
    expect(find.text('Auf die Einkaufsliste'), findsOneWidget);
    await tap(tester, find.text('Auf die Einkaufsliste'));
    expect(find.text('Auf der Liste: Mullbinden'), findsOneWidget);
    final list = (await tester.runAsync(() => db.select(db.shopping).get()))!;
    expect(list, hasLength(1));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1100)));
    await tap(tester, find.text('Auf die Einkaufsliste'));
    expect(find.text('Steht schon auf der Liste.'), findsOneWidget);
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(foodOn: Value(false))));
    await settled(tester, db);
    expect(find.text('Auf die Einkaufsliste'), findsNothing);
  });

  testWidgets('ein Doppeltipp auf die Einkaufsliste lässt „Rückgängig“ stehen', (tester) async {
    await tester.runAsync(shelf);
    await open(tester);
    final add = find.text('Auf die Einkaufsliste');
    await tester.ensureVisible(add);
    await tester.pumpAndSettle();
    await tester.tap(add);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(add);
    await settled(tester, db);
    expect(find.text('Steht schon auf der Liste.'), findsNothing);
    await tap(tester, find.text('Rückgängig'));
    expect((await tester.runAsync(() => db.select(db.shopping).get()))!.where((s) => s.deletedAt == null), isEmpty);
  });

  testWidgets('ein unlesbarer Monat fehlt in Zeile und Blatt', (tester) async {
    await tester.runAsync(() async {
      await put('Beispielin', expires: '2027-13');
      await put('Mustertropfen', expires: 'bald');
    });
    await open(tester);
    expect(find.text('Bad'), findsNWidgets(2));
    await tap(tester, find.text('Beispielin'));
    expect(tester.widget<ChoiceChip>(chip('Weiß ich nicht')).selected, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('„Fehlt“ und „Ist wieder da“ im Kreis', (tester) async {
    await tester.runAsync(() => put('Kompressen', kind: CabinetKind.supply, expires: '2031-01'));
    await open(tester);
    await tap(tester, find.text('Kompressen'));
    await tap(tester, find.widgetWithText(OutlinedButton, 'Fehlt'));
    expect((await live(tester)).single.missing, isTrue);
    await tap(tester, spoken('Kompressen ist wieder da'));
    await tap(tester, save);
    expect(find.text('Wieder da: Kompressen'), findsOneWidget);
    expect((await live(tester)).single.missing, isFalse);
  });

  testWidgets('„Noch eine Packung“ legt eine zweite Zeile an, die erste bleibt', (tester) async {
    await tester.runAsync(() => put('Nasenspray', expires: '2028-06'));
    await open(tester);
    await tap(tester, find.text('Nasenspray'));
    expect(find.widgetWithText(OutlinedButton, 'Fehlt'), findsNothing);
    await tap(tester, find.widgetWithText(OutlinedButton, 'Noch eine Packung'));
    expect(tester.widget<ChoiceChip>(chip('Weiß ich nicht')).selected, isTrue);
    await tap(tester, save);
    expect(
      {for (final r in await live(tester)) (r.name, r.expires)},
      {('Nasenspray', '2028-06'), ('Nasenspray', null)},
    );
  });

  testWidgets('aus: nur der Schalter, kein Name', (tester) async {
    await tester.runAsync(() async {
      await shelf();
      await db.savePrefs(const SettingsCompanion(cabinetOn: Value(false)));
    });
    await open(tester);
    expect(find.text('Aus'), findsOneWidget);
    expect(find.text('Nasenspray'), findsNothing);
    await tap(tester, find.byType(SwitchListTile));
    expect(find.text('Nasenspray'), findsOneWidget);
  });

  testWidgets('die Seite zu öffnen macht „Heute“ für 90 Tage ruhig', (tester) async {
    await tester.runAsync(
      () => db.customStatement(
        'INSERT INTO cabinet_items (id, kind, name, expires, updated_at) '
        "VALUES ('alt', 'remedy', 'Beispielin', '2026-11', '2026-01-01T00:00:00.000Z')",
      ),
    );
    expect(await tester.runAsync(() => db.cabinetSpeaks(day)), isTrue);
    await open(tester);
    expect(await tester.runAsync(() => db.cabinetSpeaks(day)), isFalse);
    expect(await tester.runAsync(() => db.cabinetSpeaks('2027-06-20')), isTrue);
  });

  testWidgets('scheitert das Schreiben, bleibt die Zeile und der Satz steht da', (tester) async {
    await tester.runAsync(() async {
      await shelf();
      await db.customStatement(
        "CREATE TRIGGER voll BEFORE UPDATE ON cabinet_items BEGIN SELECT RAISE(ABORT, 'voll'); END",
      );
    });
    await open(tester);
    await tap(tester, spoken('Beispielin ist weg'));
    expect(find.text(notSaved), findsOneWidget);
    expect(await live(tester), hasLength(7));
  });

  testWidgets('beim Tippen kommen Treffer, ein angetippter steht im Feld', (tester) async {
    await open(tester);
    await tap(tester, find.widgetWithText(FilledButton, 'Eintragen'));
    final before = find.descendant(of: find.byType(CabinetSheet), matching: find.byType(ChoiceChip)).evaluate().length;
    await tester.enterText(find.widgetWithText(TextField, 'Etwas anderes'), 'Cital');
    await settled(tester, db);
    await takePicture(tester, 'apotheke_blatt_treffer_hell');
    final hit = find.descendant(
      of: find.descendant(of: find.byType(CabinetSheet), matching: find.byType(ChoiceChip)),
      matching: find.textContaining(RegExp('^Cital')),
    );
    expect(hit, findsAtLeast(1));
    expect(
      find.descendant(of: find.byType(CabinetSheet), matching: find.byType(ChoiceChip)).evaluate().length,
      inInclusiveRange(before + 1, before + 5),
    );
    final name = tester.widget<Text>(hit.first).data!;
    await tap(tester, hit);
    await tap(tester, save);
    expect((await live(tester)).single.name, name);
  });

  testWidgets('wer „Ist wieder da“ abbricht, ändert nichts', (tester) async {
    await tester.runAsync(shelf);
    await open(tester);
    await tap(tester, spoken('Mullbinden ist wieder da'));
    await tap(tester, chip('Küche'));
    await tester.binding.handlePopRoute();
    await settled(tester, db);
    await tap(tester, find.text('Verwerfen'));
    expect(find.byType(CabinetSheet), findsNothing);
    final row = (await live(tester)).firstWhere((r) => r.name == 'Mullbinden');
    expect((row.missing, row.place), (true, CabinetPlace.bath));
  });

  testWidgets('Seite und Blatt decken den Bildschirm ab, danach nicht mehr, und keine Snackbar bleibt', (tester) async {
    final covers = <bool>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(screenChannel, (call) async {
      covers.add(call.arguments as bool);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(screenChannel, null));
    await tester.runAsync(shelf);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => CabinetScreen(db: db))),
              child: const Text('auf'),
            ),
          ),
        ),
      ),
    );
    await tap(tester, find.text('auf'));
    expect(covers, [true]);
    await tap(tester, spoken('Beispielin ist weg'));
    expect(find.text('Weg: Beispielin'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settled(tester, db);
    expect(covers, [true, false]);
    expect(find.textContaining('Beispielin'), findsNothing);
  });

  for (final (scale, look) in [(1.0, Brightness.light), (1.0, Brightness.dark), (2.0, Brightness.light)]) {
    testWidgets('TalkBack, Tippflächen und Kontrast: ${look.name}, $scale', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(shelf);
      await open(tester, scale: scale, look: look, size: Size(360, 2400 * scale));
      Future<void> check() async {
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        expect(tester.takeException(), isNull);
      }

      await check();
      expect(find.bySemanticsLabel(RegExp(r'^Nasenspray\W+Bis Ende Juni 2028, Bad')), findsOneWidget);
      for (final heading in ['Abgelaufen', 'Mittel', 'Verband und Geräte', 'Fehlt']) {
        expect(tester.getSemantics(find.text(heading)), isSemantics(isHeader: true), reason: heading);
      }
      await tap(tester, find.text('Kompressen'));
      await check();
      semantics.dispose();
    });
  }
}
