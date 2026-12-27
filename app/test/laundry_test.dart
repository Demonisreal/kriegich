import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/features/wardrobe/laundry.dart';
import 'package:schritt/features/wardrobe/wardrobe.dart';
import 'package:schritt/src/rust/api/wardrobe.dart';
import 'package:schritt/theme.dart';

import 'pictures.dart';

const hint = 'Nach Farbe sortiert. Neue rote oder dunkle Sachen wäschst du die ersten Male lieber allein.';

void main() {
  setUpAll(() => loadFonts(always: true));

  final clothes = {
    for (final (name, care) in [
      ('Hemd', null),
      ('Jeans', null),
      ('T-Shirt', null),
      ('Langarmshirt', null),
      ('Wollpullover', null),
      ('Sneaker', null),
      ('Donaudampfschifffahrtsgesellschaftsshirt', null),
      ('Top', null),
      ('Bluse', Care.hand),
      ('Anzughose', Care.clean),
    ])
      name: draftCloth(
        name,
        ClothPart.top,
        photo: '',
        today: '2026-12-24',
      ).copyWith(id: name, care: Value(care), tone: name == 'Hemd' ? const Value(Tone.color) : const Value.absent()),
  };
  const full = Basket(
    loads: [
      WashLoad(tone: Tone.dark, care: Care.c30, ids: ['Jeans', 'Langarmshirt']),
      WashLoad(tone: Tone.light, care: Care.c30, ids: ['T-Shirt']),
    ],
    rest: ['Bluse', 'Anzughose', 'Hemd'],
    alone: ['Wollpullover', 'Sneaker'],
    colorless: ['Donaudampfschifffahrtsgesellschaftsshirt', 'Top'],
  );

  Future<void> show(
    WidgetTester tester,
    Basket basket, {
    ValueChanged<List<String>>? onWashed,
    void Function(String id, Tone tone)? onTone,
    Brightness look = Brightness.light,
    double scale = 1,
  }) async {
    tester.view.physicalSize = Size(360, scale == 1 ? 1400 : 2600);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: buildTheme(look),
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: Scaffold(
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [Laundry(basket: basket, clothes: clothes, onWashed: onWashed, onTone: onTone ?? (_, _) {})],
          ),
        ),
      ),
    );
  }

  testWidgets('leerer Korb: ein Satz, kein Hinweis', (tester) async {
    await show(tester, const Basket(loads: [], rest: [], alone: [], colorless: []));
    expect(find.text('Der Wäschekorb ist leer.'), findsOneWidget);
    expect(find.text(hint), findsNothing);
  });

  testWidgets('Ladungen nach Farbe, der Hinweis steht einmal unter der ersten', (tester) async {
    final washed = <List<String>>[];
    await show(tester, full, onWashed: washed.add);
    expect(find.text('Dunkel, 30 Grad: 2 Sachen'), findsOneWidget);
    expect(find.text('Hell, 30 Grad: 1 Sache'), findsOneWidget);
    expect(find.text('Etikett fehlt noch'), findsNothing);
    final said = tester.getRect(find.text(hint));
    expect(said.top, greaterThan(tester.getRect(find.text('Gewaschen').first).bottom));
    expect(said.bottom, lessThan(tester.getRect(find.text('Hell, 30 Grad: 1 Sache')).top));
    await tester.tap(find.text('Gewaschen').first);
    expect(washed, [
      ['Jeans', 'Langarmshirt'],
    ]);
  });

  testWidgets('Farbe fehlt noch: drei Chips, ein Tipp meldet die Farbe', (tester) async {
    final semantics = tester.ensureSemantics();
    final told = <(String, Tone)>[];
    await show(tester, full, onTone: (id, tone) => told.add((id, tone)));
    expect(find.byType(ChoiceChip), findsNWidgets(6));
    await tester.tap(find.bySemanticsLabel('Top: Dunkel'));
    await tester.tap(find.bySemanticsLabel('Donaudampfschifffahrtsgesellschaftsshirt: Bunt'));
    expect(told, [('Top', Tone.dark), ('Donaudampfschifffahrtsgesellschaftsshirt', Tone.color)]);
    semantics.dispose();
  });

  testWidgets('Lieber einzeln: ein Satz zum Etikett für alle, jede Sache mit eigenem Knopf', (tester) async {
    final semantics = tester.ensureSemantics();
    final washed = <List<String>>[];
    await show(tester, full, onWashed: washed.add);
    expect(find.text('Lieber einzeln'), findsOneWidget);
    expect(find.text('Schau hier kurz aufs Etikett.'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Wollpullover gewaschen'));
    await tester.tap(find.bySemanticsLabel('Bluse gewaschen'));
    expect(washed, [
      ['Wollpullover'],
      ['Bluse'],
    ]);
    expect(find.text('Nur Handwäsche'), findsOneWidget);
    expect(find.text('Reinigung'), findsOneWidget);
    // zu wenig Buntes für eine Ladung
    expect(find.text('Bunt, 30 Grad'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('hell, dunkel, 200 %: nichts läuft über, Tippflächen und Kontrast stimmen', (tester) async {
    for (final (name, look, scale) in [
      ('waesche_hell', Brightness.light, 1.0),
      ('waesche_dunkel', Brightness.dark, 1.0),
      ('waesche_200', Brightness.light, 2.0),
    ]) {
      await show(tester, full, onWashed: (_) {}, look: look, scale: scale);
      expect(tester.takeException(), isNull, reason: name);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      await takePicture(tester, name);
    }
  });
}
