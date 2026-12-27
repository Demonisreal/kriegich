import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/theme.dart';

import 'pictures.dart';

double ratio(Color a, Color b) {
  final (la, lb) = (a.computeLuminance(), b.computeLuminance());
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

void main() {
  setUpAll(() => loadFonts(always: true));

  test('der leere Haken hält auf Grund, Karte und Player 3:1', () {
    for (final p in [Palette.light, Palette.dark]) {
      for (final under in [p.ground, p.chip, p.player]) {
        expect(ratio(p.ring, under), greaterThanOrEqualTo(3));
      }
    }
  });

  test('Nebenangaben halten auf Grund und Karte 4,5:1', () {
    for (final p in [Palette.light, Palette.dark]) {
      expect(ratio(p.inkSoft, p.ground), greaterThanOrEqualTo(4.5));
      expect(ratio(p.inkSoft, p.chip), greaterThanOrEqualTo(4.5));
    }
  });

  for (final (text, width, scale, talkBack, beside) in [
    ('Übernommen', 412.0, 1.0, false, true),
    ('Übernommen', 360.0, 1.0, false, true),
    ('Übernommen', 412.0, 1.0, true, true),
    ('Übernommen', 360.0, 2.0, false, false),
    ('Gelöscht: Spülmaschine ausräumen und Töpfe von Hand abwaschen', 360.0, 1.0, false, false),
    ('Gelöscht: Spülmaschine ausräumen und Töpfe von Hand abwaschen', 412.0, 1.0, false, false),
  ]) {
    testWidgets('„Rückgängig“ ${beside ? 'neben' : 'unter'} „$text“, $width dp, Schrift $scale, TalkBack $talkBack', (
      tester,
    ) async {
      tester.view
        ..physicalSize = Size(width, 800)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      late BuildContext page;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(accessibleNavigation: talkBack, textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) {
                page = context;
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      snack(page, text, undo: () {});
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final said = tester.getRect(find.text(text));
      final undo = tester.getRect(find.text('Rückgängig'));
      if (beside) {
        expect(undo.center.dy, moreOrLessEquals(said.center.dy, epsilon: 1));
        expect(said.height, lessThan(30));
      } else {
        expect(undo.top, greaterThanOrEqualTo(said.bottom));
      }
    });
  }
}
