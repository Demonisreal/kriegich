import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/features/history/check_fields.dart';
import 'package:schritt/features/history/evening_check.dart';
import 'package:schritt/features/history/labels.dart';
import 'package:schritt/features/history/scale_part.dart';
import 'package:schritt/src/rust/api/therapy.dart' show Substance;
import 'package:schritt/theme.dart';

void main() {
  setUpAll(() async {
    final figtree = FontLoader('Figtree');
    for (final cut in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) {
      figtree.addFont(rootBundle.load('assets/fonts/Figtree-$cut.ttf'));
    }
    await figtree.load();
  });

  // so breit wie der Inhalt eines Sheets auf einem üblichen Handy
  Future<void> show(WidgetTester tester, Widget picks, double scale, {double width = 320}) async {
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: width, child: picks),
          ),
        ),
      ),
    );
  }

  Finder pill(String word) => find.widgetWithText(ChoiceChip, word);
  // die gefüllte Fläche, nicht nur der Bereich, der Tipps annimmt
  Rect filled(WidgetTester tester, String word) =>
      tester.getRect(find.descendant(of: pill(word), matching: find.byType(Material)).first);

  void unbroken(WidgetTester tester) {
    for (final text in tester.renderObjectList<RenderParagraph>(
      find.descendant(of: find.byType(ChoiceChip), matching: find.byType(RichText)),
    )) {
      final word = text.text.toPlainText();
      expect(text.getMinIntrinsicWidth(double.infinity), lessThanOrEqualTo(text.size.width + .01), reason: word);
      expect(text.didExceedMaxLines, isFalse, reason: word);
    }
  }

  const lists = {
    'Stimmung': moodWords,
    'Antrieb': driveWords,
    'Stunde': sessionWords,
    'Appetit': appetiteWords,
    'Erholung': restedWords,
    'Beschwerden': ['keine', ...strengthNames],
    'aufgedreht': ['ja', 'nein'],
  };
  for (final MapEntry(key: name, value: words) in lists.entries) {
    for (final scale in [1.0, 1.15, 1.3, 2.0]) {
      testWidgets('$name bei ${(scale * 100).round()} %: 48 hoch, kein Wort gebrochen', (tester) async {
        await show(tester, MoodPills(words: words, picked: 1, onPick: (_) {}), scale);
        unbroken(tester);
        final rects = [for (final word in words) filled(tester, word)];
        for (final r in rects) {
          expect(r.height, greaterThanOrEqualTo(48));
          expect(r.right, lessThanOrEqualTo(320));
        }
        for (final (i, word) in words.indexed) {
          final text = tester.renderObject<RenderParagraph>(
            find.descendant(of: pill(word), matching: find.byType(RichText)),
          );
          expect(rects[i].width - text.getMinIntrinsicWidth(double.infinity), greaterThanOrEqualTo(10), reason: word);
        }
        // „ziemlich“ hätte bei 115 % kaum noch Rand
        if (scale == 1.15) expect(rects.last.top, name == 'Stunde' ? greaterThan(rects.first.top) : 0);
        if (scale == 1) {
          for (final (i, r) in rects.indexed) {
            expect([r.left, r.top, r.width], [closeTo(i * 64.8, .1), 0, closeTo(60.8, .1)]);
            expect(r.height, rects.first.height);
            expect(tester.getCenter(find.text(words[i])).dx, closeTo(r.center.dx, .6));
          }
        }
        if (scale == 2) expect(rects.last.top, words.length > 2 ? greaterThan(rects.first.top) : 0);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('Fünferauswahl bricht um, sobald ein Wort nicht mehr in seine Spalte passt', (tester) async {
    // „ziemlich“ ist das längste
    for (final (width, row) in [(320.0, true), (270.0, false)]) {
      await show(
        tester,
        MoodPills(words: sessionWords, picked: null, onPick: (_) {}),
        1,
        width: width,
      );
      expect(filled(tester, 'ganz').top == filled(tester, 'gar nicht').top, row, reason: '$width');
      unbroken(tester);
    }
    expect(filled(tester, 'wenig').left - filled(tester, 'gar nicht').right, 8);
    expect(filled(tester, 'ganz').top - filled(tester, 'gar nicht').bottom, 8);
  });

  testWidgets('noch mal tippen hebt die Wahl auf', (tester) async {
    final picks = <int?>[];
    await show(tester, MoodPills(words: moodWords, picked: 2, onPick: picks.add), 1);
    await tester.tap(find.text('schwer'));
    await tester.tap(find.text('sehr gut'));
    expect(picks, [null, 5]);
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets('0 bis 10 steht in zwei Reihen zu sechs und fünf, ${(scale * 100).round()} %', (tester) async {
      await show(tester, ScaleChips(about: 'Stärke', picked: 3, onPick: (_) {}), scale);
      final rects = [for (var n = 0; n <= 10; n++) filled(tester, '$n')];
      for (final (n, r) in rects.indexed) {
        expect(r.shortestSide, greaterThanOrEqualTo(48), reason: '$n');
        expect(r.left, closeTo(n % 6 * 54, .1), reason: '$n');
        expect(r.top, n < 6 ? 0 : rects.first.bottom + 4, reason: '$n');
      }
      unbroken(tester);
    });
  }

  testWidgets('im schmalen Fenster hat 0 bis 10 vier Spalten, jede Zahl bleibt 48 breit', (tester) async {
    await show(tester, ScaleChips(about: 'Stärke', picked: 3, onPick: (_) {}), 1, width: 280);
    for (var n = 0; n <= 10; n++) {
      expect(filled(tester, '$n').shortestSide, greaterThanOrEqualTo(48), reason: '$n');
    }
    expect(filled(tester, '4').left, 0);
  });

  testWidgets('Konsum vom Tag davor bricht im Chip um statt abzureißen', (tester) async {
    final row = ConsumptionRow(
      amounts: const {},
      before: const {Substance.caffeine: 2, Substance.alcohol: 1, Substance.nicotine: 12},
      yesterday: true,
      onChanged: (_) {},
    );
    for (final (scale, height) in [(1.0, 17), (2.0, 60)]) {
      await show(tester, row, scale);
      final text = find.textContaining('Wie am Tag davor: 2\u00a0Tassen');
      final lines = tester.renderObject<RenderParagraph>(find.descendant(of: text, matching: find.byType(RichText)));
      expect(lines.didExceedMaxLines, isFalse);
      expect(lines.size.height, greaterThan(height));
      expect(tester.takeException(), isNull);
    }
  });
}
