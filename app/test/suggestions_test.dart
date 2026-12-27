import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated_io.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/features/shell/suggestions.dart';
import 'package:schritt/src/rust/api/therapy.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';

void main() {
  setUpAll(() async {
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    final figtree = FontLoader('Figtree');
    for (final cut in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) {
      figtree.addFont(rootBundle.load('assets/fonts/Figtree-$cut.ttf'));
    }
    await figtree.load();
  });

  Future<void> show(WidgetTester tester, Widget child, {double scale = 1}) {
    tester.view.physicalSize = const Size(1080, 4000);
    tester.view.devicePixelRatio = 3;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    return tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(
          body: Padding(padding: const EdgeInsets.all(20), child: child),
        ),
      ),
    );
  }

  final lists = {
    'Skills ab der Schwelle': skillsHigh,
    'Skills darunter': skillsLow,
    'Aktivitäten': activityIdeas,
    'Gefühle der Karte': cardFeelings,
    'Drang': cardUrges,
    'Auslöser': anxietyTriggers,
    'Hilfreiches': anxietyHelp,
    'Gefühle': feelings,
    'Tageswörter': dayWords,
    'Gegenstände': wakeTargets,
    'Termine': apptTitles,
    'Teilschritte': stepIdeas,
    'Daran merke ich es': planSigns,
    'Das hat schon geholfen': planHelp,
    'Da rufe ich an': planPeople,
    'Wenn': cueIdeas,
    for (final MapEntry(:key, :value) in noteIdeas.entries) 'Notizen $key': value,
    for (final MapEntry(:key, :value) in rewardIdeas.entries) 'Belohnung $key': value,
  };

  testWidgets('WordPicks: jedes gewählte Wort ist ein Chip und abwählbar', (tester) async {
    var picked = ['Kribbeln'];
    var names = const ['Übelkeit', 'Müdigkeit'];
    final text = TextEditingController();
    addTearDown(text.dispose);
    late StateSetter redraw;
    await show(
      tester,
      StatefulBuilder(
        builder: (context, setState) {
          redraw = setState;
          return WordPicks(
            label: 'x',
            names: names,
            picked: picked,
            text: text,
            onPick: (word, on) => setState(() => picked = toggled(picked, word, on)),
          );
        },
      ),
    );
    text.addListener(() => redraw(() {}));
    Future<void> type(String word) async {
      await tester.enterText(find.byType(TextField), word);
      await tester.pump();
    }

    bool chosen(String word) => tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, word)).selected;

    await type('übelkeit');
    // ausgeschrieben zählt es schon, also zeigt es auch der Chip
    expect(chosen('Übelkeit'), isTrue);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(picked, ['Kribbeln', 'Übelkeit']);
    await type('müdigkeit');
    await tester.tap(find.widgetWithText(ChoiceChip, 'Müdigkeit'));
    await tester.pump();
    expect(withTyped(picked, text.text), ['Kribbeln', 'Übelkeit']);
    expect(chosen('Müdigkeit'), isFalse);

    // was der Aufrufer behält, bleibt sichtbar, auch wenn es kein Vorschlag mehr ist
    redraw(() => names = const []);
    await tester.pump();
    for (final word in ['Kribbeln', 'Übelkeit']) {
      expect(chosen(word), isTrue);
      await tester.tap(find.widgetWithText(ChoiceChip, word));
      await tester.pump();
    }
    expect(picked, isEmpty);
  });

  test('nichts doppelt, passt in die Felder', () {
    for (final MapEntry(:key, :value) in lists.entries) {
      expect({for (final v in value) v.toLowerCase()}, hasLength(value.length), reason: key);
      for (final v in value) {
        expect(v.length, lessThanOrEqualTo(40), reason: '$key: $v');
      }
    }
  });

  test('Belastende Drang-Felder werden nie vorgeschlagen, auch nicht nach dem Entfernen', () {
    for (final urge in ['Selbstverletzung', 'Suizidgedanken', 'Substanzen']) {
      expect(cardUrges, isNot(contains(urge)));
    }
  });

  test('Terminvorschläge bekommen die passende Art', () {
    ApptKind kind(String title) => switch (title) {
      'Psychiatrische Praxis' => ApptKind.psychiatry,
      'Therapie' => ApptKind.therapy,
      _ => ApptKind.other,
    };
    for (final t in apptTitles) {
      expect(apptKind(title: t), kind(t), reason: t);
    }
    expect(noteIdeas.keys, unorderedEquals(ApptKind.values));
  });

  testWidgets('Doppeltipp trägt einmal ein, der Chip bleibt stehen; nach dem Löschen geht er wieder', (tester) async {
    final have = <String>['tee kochen'];
    var added = 0;
    late StateSetter redraw;
    await show(
      tester,
      StatefulBuilder(
        builder: (context, set) {
          redraw = set;
          return AddChips(names: skillsLow, have: [...have], onAdd: (_) => added++);
        },
      ),
    );
    expect(find.text('Tee kochen'), findsNothing);
    final spot = tester.getCenter(find.text('Musik hören'));
    await tester.tapAt(spot);
    await tester.pump();
    await tester.tapAt(spot);
    await tester.pump();
    expect(added, 1);
    expect(find.bySemanticsLabel('Musik hören, eingetragen'), findsOneWidget);

    redraw(() => have.add('Musik hören'));
    await tester.pump();
    redraw(() => have.remove('Musik hören'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tapAt(spot);
    expect(added, 2);
  });

  testWidgets('scheitert das Eintragen, verschwindet der Haken wieder', (tester) async {
    var full = true;
    final have = <String>[];
    await show(
      tester,
      Scaffold(
        body: AddChips(
          names: skillsLow,
          have: have,
          onAdd: (name) async => full ? throw StateError('voll') : have.add(name),
        ),
      ),
    );
    await tester.tap(find.text('Musik hören'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text(notSaved), findsOneWidget);
    expect(find.bySemanticsLabel('Musik hören eintragen'), findsOneWidget);
    full = false;
    await tester.tap(find.text('Musik hören'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(have, ['Musik hören']);
  });

  testWidgets('wächst die Liste darüber, trifft der Doppeltipp nicht den Nachbarn', (tester) async {
    final have = <String>[];
    await show(
      tester,
      StatefulBuilder(
        builder: (context, set) => Column(
          children: [
            for (final name in have) SizedBox(height: 56, child: Text(name)),
            AddChips(names: skillsHigh, have: [...have], onAdd: (name) => set(() => have.add(name))),
          ],
        ),
      ),
    );
    final last = tester.getCenter(find.text(skillsHigh.last));
    await tester.tapAt(last);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tapAt(last);
    await tester.pump(const Duration(milliseconds: 500));
    expect(have, [skillsHigh.last]);
  });

  testWidgets('sind alle Vorschläge genommen, fehlt auch die Überschrift; Gelöschtes kommt zurück', (tester) async {
    Widget chips(List<String> have) =>
        AddChips(heading: const Text('Oft gefragt'), names: const ['Dosis', 'Rezept'], have: have, onAdd: (_) {});
    await show(tester, chips(['dosis', 'Rezept']));
    expect(find.text('Oft gefragt'), findsNothing);
    await show(tester, chips(['Rezept']));
    expect(find.text('Oft gefragt'), findsOneWidget);
    expect(find.text('Dosis'), findsOneWidget);
    expect(find.text('Rezept'), findsNothing);
  });

  testWidgets('Chip füllt das Feld, noch ein Tipp holt den eigenen Text zurück', (tester) async {
    final text = TextEditingController(text: 'Fahrstuhl');
    addTearDown(text.dispose);
    await show(tester, FillChips(names: anxietyTriggers, text: text));
    await tester.tap(find.text('Bahn'));
    await tester.pump();
    await tester.tap(find.text('Arbeit'));
    await tester.pump();
    expect(text.text, 'Arbeit');
    await tester.tap(find.text('Arbeit'));
    await tester.pump();
    expect(text.text, 'Fahrstuhl');
  });

  testWidgets('bei 200 % auf 360 dp steht jeder Vorschlag ganz da', (tester) async {
    for (final names in [
      ...lists.values,
      ['Kartoffeln mit Quark'],
    ]) {
      await show(tester, AddChips(key: UniqueKey(), names: names, have: const [], onAdd: (_) {}), scale: 2);
      for (final n in names) {
        final label = tester.renderObject<RenderParagraph>(
          find.descendant(of: find.text(n), matching: find.byType(RichText)),
        );
        expect(label.didExceedMaxLines, isFalse, reason: n);
        expect(label.getMaxIntrinsicHeight(label.size.width), lessThanOrEqualTo(label.size.height + .01), reason: n);
        expect(label.getMinIntrinsicWidth(double.infinity), lessThanOrEqualTo(label.size.width + .01), reason: n);
      }
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('bei 200 % wächst der Chip mit, wenn der Vorschlag nur mit Symbol nicht mehr in eine Zeile passt', (
    tester,
  ) async {
    const name = 'Handtücher wechseln';
    for (var room = 200.0; room <= 320; room += 5) {
      await show(
        tester,
        Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: room,
            child: AddChips(key: UniqueKey(), names: const [name], have: const [], onAdd: (_) {}),
          ),
        ),
        scale: 2,
      );
      final label = tester.renderObject<RenderParagraph>(
        find.descendant(of: find.text(name), matching: find.byType(RichText)),
      );
      final needed = label.getMaxIntrinsicHeight(label.size.width);
      expect(label.size.height, greaterThanOrEqualTo(needed - .01), reason: 'Platz $room');
      expect(tester.takeException(), isNull);
    }
  });
}
