import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart' show Proof;
import 'package:schritt/data/proofs.dart';
import 'package:schritt/features/proof/labels.dart';
import 'package:schritt/features/proof/proof_sheet.dart';
import 'package:schritt/theme.dart';

import 'pictures.dart';

void main() {
  final wrote = <ProofDraft>[];
  // je Schließen einmal
  final back = <bool>[];
  var broken = false;
  Completer<void>? slow;
  var started = 0;

  setUpAll(() => loadFonts(always: true));
  setUp(() {
    wrote.clear();
    back.clear();
    broken = false;
    slow = null;
    started = 0;
  });

  Future<void> write(ProofDraft proof) async {
    await slow?.future;
    if (broken) throw StateError('voll');
    wrote.add(proof);
  }

  Future<void> open(
    WidgetTester tester,
    Future<bool> Function(BuildContext context) sheet, {
    double scale = 1,
    Brightness look = Brightness.light,
    Size size = const Size(360, 780),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(look),
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: Scaffold(
          body: Builder(
            builder: (context) =>
                TextButton(onPressed: () async => back.add(await sheet(context)), child: const Text('auf')),
          ),
        ),
      ),
    );
    await tester.tap(find.text('auf'));
    await tester.pumpAndSettle();
  }

  group('Notiz', () {
    Future<bool> note(BuildContext context) => showNoteSheet(context, title: 'Zähne putzen', write: write);
    final field = find.byType(TextField);
    final tick = find.text('Abhaken');

    testWidgets('leer hakt ein Tipp ohne Nachweis ab, die Tastatur bleibt unten', (tester) async {
      await open(tester, note);
      expect(tester.testTextInput.isVisible, isFalse);
      await tester.tap(tick);
      await tester.pumpAndSettle();
      expect(wrote.single, same(ProofDraft.none));
      expect(back, [true]);
    });

    testWidgets('Text geht ohne Leerzeichen am Rand mit, nur Leerzeichen zählen als leer', (tester) async {
      await open(tester, note);
      await tester.enterText(field, '  Morgens und abends ');
      await tester.tap(tick);
      await tester.pumpAndSettle();
      expect((wrote.single.kind, wrote.single.note), (Proof.note, 'Morgens und abends'));

      await open(tester, note);
      await tester.enterText(field, '   ');
      await tester.tap(tick);
      await tester.pumpAndSettle();
      expect(wrote.last, same(ProofDraft.none));
    });

    testWidgets('ein Vorschlag füllt das Feld, noch ein Tipp holt den eigenen Text zurück', (tester) async {
      await open(tester, note);
      await tester.enterText(field, 'Mit der neuen Bürste');
      await tester.tap(find.text(noteChips.first));
      await tester.pump();
      expect(tester.widget<TextField>(field).controller!.text, noteChips.first);
      await tester.tap(find.widgetWithText(ChoiceChip, noteChips.first));
      await tester.pump();
      expect(tester.widget<TextField>(field).controller!.text, 'Mit der neuen Bürste');
      await tester.tap(find.text(noteChips[1]));
      await tester.pump();
      await tester.tap(tick);
      await tester.pumpAndSettle();
      expect(wrote.single.note, noteChips[1]);
    });

    testWidgets('mehr als 280 Zeichen nimmt das Feld nicht', (tester) async {
      await open(tester, note);
      await tester.enterText(field, 'a' * 400);
      expect(tester.widget<TextField>(field).controller!.text, hasLength(280));
    });

    testWidgets('scheitert das Schreiben, bleiben Sheet und Text, danach geht es', (tester) async {
      broken = true;
      await open(tester, note);
      await tester.enterText(field, 'Lange geputzt');
      await tester.tap(tick);
      await tester.pumpAndSettle();
      expect(find.text(notSaved), findsOneWidget);
      expect(find.text('Lange geputzt'), findsOneWidget);
      expect(back, isEmpty);
      broken = false;
      await tester.tap(tick);
      await tester.pumpAndSettle();
      expect(wrote.single.note, 'Lange geputzt');
      expect(back, [true]);
    });

    testWidgets('zwei schnelle Tipps haken einmal ab, solange geschrieben wird, geht es nicht zu', (tester) async {
      slow = Completer();
      await open(tester, note);
      await tester.tap(tick);
      await tester.tap(tick, warnIfMissed: false);
      await tester.pump();
      await tester.tapAt(const Offset(180, 20));
      await tester.pumpAndSettle();
      expect(find.byType(NoteSheet), findsOneWidget);
      slow!.complete();
      await tester.pumpAndSettle();
      expect(wrote, hasLength(1));
      expect(back, [true]);
    });

    testWidgets('Zurück ohne Text hakt nichts ab, mit Text fragt es nach', (tester) async {
      await open(tester, note);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(wrote, isEmpty);
      expect(back, [false]);

      await open(tester, note);
      await tester.enterText(field, 'Fast fertig');
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Änderungen verwerfen?'), findsOneWidget);
      await tester.tap(find.text('Weiter bearbeiten'));
      await tester.pumpAndSettle();
      expect(find.text('Fast fertig'), findsOneWidget);
    });
  });

  group('Verschwindet beim Schreiben', () {
    final sheets = <String, (String, Future<bool> Function(BuildContext))>{
      'Notiz': ('Abhaken', (c) => showNoteSheet(c, title: 'Zähne putzen', write: write)),
      'Timer': (
        'Ohne Timer abhaken',
        (c) => showTimerSheet(c, title: 'Rausgehen', minutes: 10, start: () async {}, write: write),
      ),
    };
    for (final MapEntry(key: kind, value: (word, sheet)) in sheets.entries) {
      for (final works in [true, false]) {
        testWidgets('$kind, ${works ? 'geschrieben' : 'gescheitert'}: die Antwort stimmt, die Seite bleibt', (
          tester,
        ) async {
          slow = Completer();
          broken = !works;
          await open(tester, sheet);
          await tester.tap(find.text(word));
          await tester.pump();
          Navigator.of(tester.element(find.text(word))).popUntil((route) => route.isFirst);
          await tester.pump(const Duration(milliseconds: 50));
          expect(back, isEmpty);
          slow!.complete();
          await tester.pumpAndSettle();
          expect(back, [works]);
          expect(find.text('auf').hitTestable(), findsOneWidget);
        });
      }

      testWidgets('$kind, unter einem Fenster: nur das Blatt geht', (tester) async {
        slow = Completer();
        await open(tester, sheet);
        await tester.tap(find.text(word));
        await tester.pump();
        unawaited(
          showDialog<void>(
            context: tester.element(find.text(word)),
            builder: (_) => const AlertDialog(title: Text('Wecker')),
          ),
        );
        await tester.pump(const Duration(milliseconds: 400));
        slow!.complete();
        await tester.pumpAndSettle();
        expect(back, [true]);
        expect(find.text(word), findsNothing);
        expect(find.text('Wecker'), findsOneWidget);
      });
    }
  });

  group('Herunterziehen', () {
    Future<bool> note(BuildContext context) => showNoteSheet(context, title: 'Zähne putzen', write: write);
    Offset grip(WidgetTester tester) => tester.getTopLeft(find.byType(BottomSheet)) + const Offset(180, 24);
    final pulls = <String, Future<void> Function(WidgetTester)>{
      'schnell am Griff': (tester) => tester.flingFrom(grip(tester), const Offset(0, 400), 2000),
      'langsam am Griff': (tester) =>
          tester.timedDragFrom(grip(tester), const Offset(0, 500), const Duration(seconds: 2)),
      'schnell im Inhalt': (tester) =>
          tester.fling(find.text('Zähne putzen'), const Offset(0, 400), 2000, warnIfMissed: false),
    };
    for (final MapEntry(key: way, value: pull) in pulls.entries) {
      testWidgets('$way: mit Notiz fragt es nach, der Text bleibt', (tester) async {
        await open(tester, note);
        await tester.enterText(find.byType(TextField), 'Fast fertig');
        await tester.pump();
        await pull(tester);
        await tester.pumpAndSettle();
        expect(find.text('Änderungen verwerfen?'), findsOneWidget);
        await tester.tap(find.text('Weiter bearbeiten'));
        await tester.pumpAndSettle();
        expect(find.text('Fast fertig').hitTestable(), findsOneWidget);
        expect(back, isEmpty);
      });

      testWidgets('$way beim Schreiben: es bleibt und ist danach abgehakt', (tester) async {
        slow = Completer();
        await open(tester, note);
        await tester.enterText(find.byType(TextField), 'Lange geputzt');
        await tester.pump();
        await tester.tap(find.text('Abhaken'));
        await tester.pump();
        await pull(tester);
        await tester.pumpAndSettle();
        expect(find.byType(NoteSheet), findsOneWidget);
        expect(back, isEmpty);
        slow!.complete();
        await tester.pumpAndSettle();
        expect(wrote.single.note, 'Lange geputzt');
        expect(back, [true]);
      });
    }
  });

  group('Timer', () {
    Future<bool> Function(BuildContext) timer({int minutes = 10, String? running}) =>
        (context) => showTimerSheet(
          context,
          title: '10 Minuten rausgehen',
          minutes: minutes,
          running: running,
          start: () async {
            if (broken) throw StateError('voll');
            started++;
          },
          write: write,
        );

    testWidgets('„Los“ startet und hakt nichts ab', (tester) async {
      await open(tester, timer());
      expect(find.textContaining('10\u00a0Minuten. Danach'), findsOneWidget);
      await tester.tap(find.text('Los'));
      await tester.pumpAndSettle();
      expect((started, wrote.length), (1, 0));
      expect(back, [false]);
    });

    testWidgets('„Ohne Timer abhaken“ hakt ohne Nachweis ab', (tester) async {
      await open(tester, timer(minutes: 1));
      expect(find.textContaining('1\u00a0Minute. Danach'), findsOneWidget);
      await tester.tap(find.text('Ohne Timer abhaken'));
      await tester.pumpAndSettle();
      expect(started, 0);
      expect(wrote.single, same(ProofDraft.none));
      expect(back, [true]);
    });

    testWidgets('läuft schon einer, gibt es kein „Los“', (tester) async {
      await open(tester, timer(running: 'Lesen'));
      expect(find.text('Gerade läuft schon ein Timer für „Lesen“.'), findsOneWidget);
      expect(find.text('Los'), findsNothing);
      expect(find.text('Ohne Timer abhaken'), findsOneWidget);
    });

    testWidgets('startet er nicht, bleibt das Sheet mit dem Satz offen', (tester) async {
      broken = true;
      await open(tester, timer());
      await tester.tap(find.text('Los'));
      await tester.pumpAndSettle();
      expect(find.text(notSaved), findsOneWidget);
      expect(back, isEmpty);
    });
  });

  for (final (look, scale) in [(Brightness.light, 1.0), (Brightness.dark, 1.0), (Brightness.light, 2.0)]) {
    testWidgets('passt auf 360 dp, ${look.name} $scale', (tester) async {
      final handle = tester.ensureSemantics();
      Future<void> check(String name) async {
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await takePicture(tester, '$name-${look.name}-$scale');
        await tester.pumpWidget(const SizedBox());
      }

      await open(
        tester,
        (c) => showNoteSheet(c, title: 'Zähne putzen', write: write),
        look: look,
        scale: scale,
      );
      await tester.tap(find.text(noteChips[1]));
      await tester.pumpAndSettle();
      await check('notiz');
      await open(
        tester,
        (c) => showTimerSheet(c, title: '10 Minuten rausgehen', minutes: 10, start: () async {}, write: write),
        look: look,
        scale: scale,
      );
      await check('timer');
      await open(
        tester,
        (c) => showTimerSheet(
          c,
          title: 'Fenster im Wohnzimmer putzen',
          minutes: 10,
          running: '10 Minuten rausgehen',
          start: () async {},
          write: write,
        ),
        look: look,
        scale: scale,
      );
      await check('timer-belegt');
      await open(
        tester,
        (c) => showTimerSheet(
          c,
          title: 'Fenster im Wohnzimmer putzen',
          minutes: 10,
          round: true,
          start: () async {},
          write: write,
        ),
        look: look,
        scale: scale,
      );
      expect(find.text('Gerade läuft schon eine Aufräum-Runde.'), findsOneWidget);
      expect(find.text('Los'), findsNothing);
      await check('timer-runde');
      handle.dispose();
    });
  }

  test('Entfernung nur grob', () {
    expect([160, 324, 974, 976, 1499, 2100].map(distanceText), [
      'etwa 150\u00a0m',
      'etwa 300\u00a0m',
      'etwa 950\u00a0m',
      'etwa 1\u00a0km',
      'etwa 1\u00a0km',
      'etwa 2\u00a0km',
    ]);
  });
}
