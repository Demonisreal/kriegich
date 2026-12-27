import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show SystemChannels, rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/history/anxiety_sheet.dart';
import 'package:schritt/features/history/form_sheet.dart';
import 'package:schritt/features/meds/side_effect_sheet.dart';
import 'package:schritt/features/therapy/situation_sheet.dart';
import 'package:schritt/features/today/today.dart' show daysBefore;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';
import 'pictures.dart';

void main() {
  late AppDb db;
  late String today;
  final save = find.widgetWithText(FilledButton, 'Speichern');

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });
  setUp(() async {
    // der Cache hält die Medikamentenliste aus dem vorigen Test
    rootBundle.clear();
    db = await bareDb();
    today = await db.today();
  });
  tearDown(() => db.close());

  Finder spoken(String label) => find.byWidgetPredicate((w) => w is Text && w.semanticsLabel == label);

  Future<void> open(
    WidgetTester tester,
    Future<Object?> Function(BuildContext) then, {
    double scale = 1,
    bool still = false,
    Brightness look = Brightness.light,
  }) async {
    tester.view
      ..physicalSize = const Size(393, 851)
      ..devicePixelRatio = 1;
    tester.platformDispatcher
      ..textScaleFactorTestValue = scale
      ..accessibilityFeaturesTestValue = FakeAccessibilityFeatures(disableAnimations: still);
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      RepaintBoundary(
        key: pictureFrame,
        child: MaterialApp(
          theme: buildTheme(look),
          supportedLocales: const [Locale('de')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(onPressed: () => then(context), child: const Text('auf')),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('auf'));
    for (var i = 0; i < 40 && save.evaluate().isEmpty; i++) {
      await settled(tester, db);
    }
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<String> med(WidgetTester tester, [String name = 'Amlodipin']) async => (await tester.runAsync(
    () => db.saveMed(
      MedsCompanion(name: Value(name), perIntake: const Value(1), startDay: Value(daysBefore(today, 5))),
      [8 * 60],
    ),
  ))!;

  // Knoten, auf die TalkBack springen soll
  List<int> focused(WidgetTester tester) {
    final nodes = <int>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockDecodedMessageHandler<dynamic>(SystemChannels.accessibility, (msg) async {
      final event = msg as Map<dynamic, dynamic>;
      if (event['type'] == 'focus') nodes.add(event['nodeId'] as int);
    });
    addTearDown(() => messenger.setMockDecodedMessageHandler<dynamic>(SystemChannels.accessibility, null));
    return nodes;
  }

  String labelOf(WidgetTester tester, int node) {
    final seen = tester.getSemantics(find.byType(AskLine));
    return seen.id == node ? seen.label : 'anderer Knoten';
  }

  Future<int> count(WidgetTester tester, String table) async =>
      (await tester.runAsync(() => db.customSelect('SELECT * FROM $table').get()))!.length;

  for (final (kind, scale, look) in [
    ('hell', 1.0, Brightness.light),
    ('dunkel', 1.0, Brightness.dark),
    ('200', 2.0, Brightness.light),
  ]) {
    testWidgets('Nebenwirkung, $kind: „Speichern“ führt zur ersten ohne Stärke', (tester) async {
      final semantics = tester.ensureSemantics();
      final nodes = focused(tester);
      final id = await med(tester);
      await open(tester, (context) => showSideEffectSheet(context, db), scale: scale, look: look);
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
      for (final what in ['Übelkeit', 'Müdigkeit']) {
        await tap(tester, find.widgetWithText(ChoiceChip, what));
      }
      await tap(tester, spoken('Übelkeit: leicht'));
      await tester.drag(find.byType(SingleChildScrollView).last, const Offset(0, 3000));
      await tester.pumpAndSettle();
      expect(find.text('Müdigkeit').last.hitTestable(), findsNothing);
      expect(find.byType(AskLine), findsNothing);

      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(find.text('Wie stark ist es?').hitTestable(), findsOneWidget);
      for (final how in ['leicht', 'mittel', 'stark']) {
        expect(spoken('Müdigkeit: $how').hitTestable(), findsOneWidget);
      }
      expect(labelOf(tester, nodes.single), 'Müdigkeit\nWie stark ist es?');
      expect(await count(tester, 'side_effects'), 0);
      expect(tester.takeException(), isNull);
      await takePicture(tester, 'frage_neben_$kind');

      await tap(tester, spoken('Müdigkeit: stark'));
      expect(find.byType(AskLine), findsNothing);
      await tester.tap(save);
      await settled(tester, db);
      final saved = (await tester.runAsync(() => db.sideEffectsOf(id)))!;
      expect({for (final e in saved) e.what: e.strength}, {'Übelkeit': 1, 'Müdigkeit': 3});
      semantics.dispose();
    });

    testWidgets('Angst, $kind: unten ergänzt, „Speichern“ führt zur Stärke zurück', (tester) async {
      final semantics = tester.ensureSemantics();
      final nodes = focused(tester);
      await open(tester, (context) => showAnxietySheet(context, db), scale: scale, look: look);
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
      await tap(tester, find.text('Hinsetzen'));
      await tester.drag(find.byType(SingleChildScrollView).last, const Offset(0, -3000));
      await tester.pumpAndSettle();
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(find.text('Wie stark war die Angst?').hitTestable(), findsOneWidget);
      expect(find.bySemanticsLabel('Stärke 0').hitTestable(), findsOneWidget);
      expect(labelOf(tester, nodes.single), 'Wie stark war die Angst?');
      expect(await count(tester, 'anxiety_log'), 0);
      expect(tester.takeException(), isNull);
      await takePicture(tester, 'frage_angst_$kind');

      await tap(tester, find.bySemanticsLabel('Stärke 6'));
      expect(find.byType(AskLine), findsNothing);
      await tester.tap(save);
      await settled(tester, db);
      expect(await count(tester, 'anxiety_log'), 1);
      semantics.dispose();
    });

    testWidgets('Situation, $kind: unten ergänzt, „Speichern“ führt zum Feld zurück', (tester) async {
      final semantics = tester.ensureSemantics();
      final nodes = focused(tester);
      await open(tester, (context) => showSituationSheet(context, db), scale: scale, look: look);
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
      final behavior = find.byType(TextField).last;
      await tester.ensureVisible(behavior);
      await tester.enterText(behavior, 'Nicht zurückgerufen');
      await tester.pumpAndSettle();
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(find.text('Was ist passiert?').hitTestable(), findsOneWidget);
      expect(find.byType(TextField).first.hitTestable(), findsOneWidget);
      expect(labelOf(tester, nodes.single), 'Was ist passiert?');
      expect(await count(tester, 'situations'), 0);
      expect(tester.takeException(), isNull);
      await takePicture(tester, 'frage_situation_$kind');

      await tester.enterText(find.byType(TextField).first, 'Streit am Telefon');
      await tester.pumpAndSettle();
      expect(find.byType(AskLine), findsNothing);
      await tester.tap(save);
      await settled(tester, db);
      expect(await count(tester, 'situations'), 1);
      semantics.dispose();
    });
  }

  testWidgets('mehrere Mittel, keins gewählt: erst danach gefragt, dann nach der Stärke', (tester) async {
    await med(tester);
    final other = await med(tester, 'Hausmittel');
    await open(tester, (context) => showSideEffectSheet(context, db));
    await tester.enterText(find.byType(TextField), 'Kribbeln');
    await tester.pump();
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.text('Um welches geht es?').hitTestable(), findsOneWidget);
    expect(find.text('Wie stark ist es?'), findsNothing);
    await tap(tester, find.text('Hausmittel'));
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.text('Um welches geht es?'), findsNothing);
    expect(find.text('Wie stark ist es?').hitTestable(), findsOneWidget);
    await tap(tester, spoken('Kribbeln: mittel'));
    await tester.tap(save);
    await settled(tester, db);
    expect((await tester.runAsync(() => db.sideEffectsOf(other)))!.single.strength, 2);
  });

  testWidgets('weniger Bewegung: gleich da, sonst gerollt', (tester) async {
    await med(tester);
    for (final still in [true, false]) {
      await open(tester, (context) => showSideEffectSheet(context, db), still: still);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Übelkeit'));
      final sheet = tester.state<ScrollableState>(
        find.descendant(of: find.byType(FormSheet), matching: find.byType(Scrollable)).first,
      );
      sheet.position.jumpTo(0);
      await tester.pumpAndSettle();
      await tester.tap(save);
      await tester.pump();
      await tester.pump();
      final begun = sheet.position.pixels;
      await tester.pumpAndSettle();
      expect(sheet.position.pixels, greaterThan(0));
      expect(begun, still ? sheet.position.pixels : 0);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('Doppeltipp: fragt einmal, und fertig gewählt steht jede nur einmal da', (tester) async {
    final id = await med(tester);
    await open(tester, (context) => showSideEffectSheet(context, db));
    await tap(tester, find.widgetWithText(ChoiceChip, 'Übelkeit'));
    Future<void> twice() async {
      await tester.tap(save);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tap(save, warnIfMissed: false);
    }

    await twice();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Wie stark ist es?').hitTestable(), findsOneWidget);
    expect(await count(tester, 'side_effects'), 0);
    await tap(tester, spoken('Übelkeit: mittel'));
    await twice();
    await settled(tester, db);
    expect(await tester.runAsync(() => db.sideEffectsOf(id)), hasLength(1));
    expect(find.text('auf').hitTestable(), findsOneWidget);
  });
}
