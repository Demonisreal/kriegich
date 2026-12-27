import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/features/history/charts.dart';
import 'package:schritt/theme.dart';

import 'pictures.dart';

void main() {
  // die Testschrift ist viel breiter als Figtree
  setUpAll(() => loadFonts(always: true));

  for (final scale in [1.0, 1.5, 2.0]) {
    testWidgets('die Tage unter dem Diagramm stehen in einer Zeile, Schrift $scale', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: const Center(
            child: SizedBox(
              width: 296,
              child: Bars(first: '2026-09-24', last: '2026-12-23', values: [1, 2, 3]),
            ),
          ),
        ),
      );
      final days = tester.renderObjectList<RenderParagraph>(find.byType(RichText));
      expect(days, hasLength(2));
      for (final day in days) {
        expect(day.size.height, lessThan(13 * scale * 2), reason: day.text.toPlainText());
      }
    });
  }
}
