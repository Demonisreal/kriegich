import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/features/history/form_sheet.dart';
import 'package:schritt/theme.dart';

void main() {
  Future<void> open(WidgetTester tester, Widget sheet) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.push<void>(
                context,
                MaterialPageRoute(
                  builder: (_) => Scaffold(
                    body: Builder(
                      builder: (page) => TextButton(
                        onPressed: () => showModalBottomSheet<void>(
                          context: page,
                          showDragHandle: true,
                          isScrollControlled: true,
                          useSafeArea: true,
                          builder: (_) => sheet,
                        ),
                        child: const Text('Blatt'),
                      ),
                    ),
                  ),
                ),
              ),
              child: const Text('Seite'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Seite'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Blatt'));
    await tester.pumpAndSettle();
  }

  Offset grip(WidgetTester tester) => tester.getTopLeft(find.byType(BottomSheet)) + const Offset(400, 24);

  final pulls = <String, Future<void> Function(WidgetTester)>{
    'schnell am Griff': (tester) => tester.flingFrom(grip(tester), const Offset(0, 400), 2000),
    'langsam am Griff': (tester) =>
        tester.timedDragFrom(grip(tester), const Offset(0, 500), const Duration(seconds: 2)),
    'schnell im Inhalt': (tester) => tester.fling(find.text('Name'), const Offset(0, 400), 2000),
  };

  for (final MapEntry(key: way, value: pull) in pulls.entries) {
    testWidgets('Herunterziehen, $way: fragt nach, das Getippte bleibt', (tester) async {
      await open(tester, const _Form());
      await tester.enterText(find.byType(TextField), 'Mühsam getippt');
      await tester.pump();
      await pull(tester);
      await tester.pumpAndSettle();
      expect(find.text('Änderungen verwerfen?'), findsOneWidget);
      await tester.tap(find.text('Weiter bearbeiten'));
      await tester.pumpAndSettle();
      expect(find.text('Mühsam getippt').hitTestable(), findsOneWidget);
    });

    testWidgets('Herunterziehen beim Speichern, $way: nur das Blatt geht zu', (tester) async {
      final saved = Completer<void>();
      await open(tester, _Form(saved: saved.future));
      await tester.enterText(find.byType(TextField), 'x');
      await tester.pump();
      await tester.tap(find.text('Speichern'));
      await tester.pump();
      await pull(tester);
      await tester.pump(const Duration(milliseconds: 50));
      saved.complete();
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('Blatt'), findsOneWidget);
    });
  }

  testWidgets('das Blatt geht schon zu, wenn das Speichern fertig ist: die Seite darunter bleibt', (tester) async {
    final saved = Completer<void>();
    await open(tester, _Form(saved: saved.future, locked: false));
    await tester.tap(find.text('Speichern'));
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byType(BottomSheet), findsOneWidget);
    saved.complete();
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('Blatt'), findsOneWidget);
  });
}

class _Form extends StatefulWidget {
  const _Form({this.saved, this.locked = true});

  final Future<void>? saved;
  final bool locked;

  @override
  State<_Form> createState() => _FormState();
}

class _FormState extends State<_Form> {
  final _name = TextEditingController();
  var _busy = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() => _busy = true);
    await widget.saved;
    if (mounted) closeRoute(context);
  }

  @override
  Widget build(BuildContext context) => FormSheet(
    changed: _name.text.isNotEmpty,
    busy: widget.locked && _busy,
    foot: FilledButton(onPressed: _save, child: const Text('Speichern')),
    children: [
      const SizedBox(height: 200, child: Text('Name')),
      TextField(controller: _name, onChanged: (_) => setState(() {})),
    ],
  );
}
