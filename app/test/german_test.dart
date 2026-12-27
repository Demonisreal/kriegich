import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/german.dart';

void main() {
  testWidgets('hinter einem Blatt sagt TalkBack „Hintergrund“, der Rest bleibt deutsch', (tester) async {
    late BuildContext inside;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('de'),
        supportedLocales: const [Locale('de')],
        localizationsDelegates: germanDelegates,
        home: Builder(
          builder: (context) {
            inside = context;
            return const Text('da');
          },
        ),
      ),
    );
    // schon im ersten Bild, der Wecker wartet nicht
    expect(find.text('da'), findsOneWidget);
    final words = MaterialLocalizations.of(inside);
    expect(words.backButtonTooltip, 'Zurück');
    expect(words.formatFullDate(DateTime(2026, 12, 24)), 'Donnerstag, 24. Dezember 2026');
    final handle = tester.ensureSemantics();
    showModalBottomSheet<void>(context: inside, builder: (_) => const SizedBox(height: 100));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Hintergrund'), findsOneWidget);
    expect(find.bySemanticsLabel('Gitter'), findsNothing);
    handle.dispose();
  });
}
