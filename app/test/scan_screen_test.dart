import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/features/food/scan_screen.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';
import 'pictures.dart';

const salt = '4006381333931';
// 13 Ziffern, die Prüfziffer stimmt nicht
const smudged = '4006381333932';
// vom Markt selbst vergeben, etwa an der Theke
const counter = '2912345678905';

// amerikanische Packung, 12 Ziffern
const soup = '036000291452';

const aim = 'Halt nur eine Packung in den Rahmen. Der Strichcode wird von selbst gelesen.';
const fromStore = 'Diese Nummer hat der Laden selbst vergeben. Geh zurück und trag das Lebensmittel selbst ein.';

class SettingsWaker extends FakeWaker {
  var settings = 0;
  // hält die Frage nach dem Recht fest, bis der Test sie freigibt
  Completer<void>? hold;

  @override
  Future<bool> cameraAllowed() async {
    await hold?.future;
    return camera;
  }

  @override
  Future<void> openAppSettings() async => settings++;
}

void main() {
  late FakeScanners scanners;
  late SettingsWaker waker;
  final checked = <String>[];
  // was die Seite zurückgab, je Öffnen einmal
  final found = <String?>[];

  setUpAll(() => loadFonts(always: true));
  setUp(() {
    scanners = FakeScanners();
    waker = SettingsWaker();
    checked.clear();
    found.clear();
  });

  ({String? ean, bool store}) check(String digits) {
    checked.add(digits);
    return (
      ean: digits == salt
          ? digits
          : digits == soup
          ? '0$digits'
          : null,
      store: digits == counter,
    );
  }

  // der Weg vom Gerät, samt den Zwischenschritten, die Flutter selbst ergänzt
  Future<void> life(WidgetTester tester, AppLifecycleState state) => tester.binding.defaultBinaryMessenger
      .handlePlatformMessage('flutter/lifecycle', const StringCodec().encodeMessage('$state'), (_) {});

  Future<void> open(
    WidgetTester tester, {
    double scale = 1,
    Brightness look = Brightness.light,
    Size size = const Size(360, 892),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    // Android meldet das gleich beim Start
    if (tester.binding.lifecycleState == null) await life(tester, AppLifecycleState.resumed);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(look),
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => found.add(
              await Navigator.push<String>(
                context,
                MaterialPageRoute(
                  builder: (_) => ScanScreen(check: check, waker: waker, scanner: scanners.call),
                ),
              ),
            ),
            child: const Text('Topf'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Topf'));
    await tester.pumpAndSettle();
  }

  final byHand = find.text('Nummer eintippen');
  final take = find.widgetWithText(FilledButton, 'Nummer übernehmen');

  group('Lesen', () {
    testWidgets('zehn Meldungen, eine Nummer', (tester) async {
      await open(tester);
      expect(find.text(aim), findsOneWidget);
      expect(scanners.live, hasLength(1));
      for (var i = 0; i < 5; i++) {
        scanners.show(salt);
      }
      await tester.pump();
      for (var i = 0; i < 5; i++) {
        scanners.show(salt);
      }
      await tester.pumpAndSettle();
      expect(found, [salt]);
      expect(checked, [salt]);
      expect(find.text('Topf'), findsOneWidget);
      expect(scanners.live, isEmpty);
    });

    testWidgets('verwischt gelesen passiert nichts, die richtige danach gilt', (tester) async {
      await open(tester);
      scanners.show(smudged);
      await tester.pumpAndSettle();
      expect(find.text(aim), findsOneWidget);
      expect(found, isEmpty);
      scanners.show(salt);
      await tester.pumpAndSettle();
      expect(found, [salt]);
    });

    testWidgets('eine Nummer vom Markt bringt nichts zurück und sagt warum', (tester) async {
      await open(tester);
      scanners.show(counter);
      await tester.pumpAndSettle();
      expect(find.text(fromStore), findsOneWidget);
      expect(found, isEmpty);
      scanners.show(salt);
      await tester.pumpAndSettle();
      expect(found, [salt]);
    });

    testWidgets('der Satz zur Laden-Nummer geht, sobald sie nicht mehr im Bild ist', (tester) async {
      await open(tester);
      await tester.pump(const Duration(seconds: 14));
      // solange die Packung im Rahmen liegt, meldet die Kamera sie immer wieder
      for (var i = 0; i < 10; i++) {
        scanners.show(counter);
        await tester.pump(const Duration(seconds: 1));
        expect(find.text(fromStore), findsOneWidget);
      }
      await tester.pump(const Duration(seconds: 8));
      expect(find.text(aim), findsOneWidget);
      // gelesen hat sie ja etwas, die 15 Sekunden zählen neu
      await tester.pump(const Duration(seconds: 7));
      expect(find.textContaining('Noch nichts erkannt.'), findsOneWidget);
    });

    testWidgets('zurückgegeben wird die geprüfte Nummer, nicht die gelesene', (tester) async {
      await open(tester);
      scanners.show(soup);
      await tester.pumpAndSettle();
      expect(checked, [soup]);
      expect(found, ['0$soup']);
    });

    testWidgets('Zurück bringt nichts und schließt die Kamera', (tester) async {
      await open(tester);
      await tester.tap(find.byType(BackButton));
      await tester.pump();
      scanners.show(salt);
      await tester.pumpAndSettle();
      expect(found, [null]);
      expect(scanners.live, isEmpty);
    });

    testWidgets('das Licht geht an und aus und steht als Wort da', (tester) async {
      await open(tester);
      await tester.tap(find.text('Licht an'));
      await tester.pumpAndSettle();
      expect(scanners.all.last.torchOn, isTrue);
      await tester.tap(find.text('Licht aus'));
      await tester.pumpAndSettle();
      expect(scanners.all.last.torchOn, isFalse);
      expect(find.text('Licht an'), findsOneWidget);
    });

    testWidgets('kommt lange nichts, steht einmal ein anderer Satz da', (tester) async {
      await open(tester);
      await tester.pump(const Duration(seconds: 14));
      expect(find.text(aim), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining('Noch nichts erkannt.'), findsOneWidget);
      expect(scanners.live, hasLength(1));
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('dann noch mal versuchen: neue Kamera, die alte ist zu', (tester) async {
      await open(tester);
      expect(find.text('Noch mal versuchen'), findsNothing);
      await tester.pump(const Duration(seconds: 15));
      await tester.tap(find.text('Noch mal versuchen'));
      await tester.pumpAndSettle();
      expect(scanners.asked, hasLength(2));
      expect(scanners.live, [scanners.all.last]);
      expect(find.text(aim), findsOneWidget);
      expect(find.text('Noch mal versuchen'), findsNothing);
      await tester.pump(const Duration(seconds: 14));
      expect(find.text(aim), findsOneWidget);
      scanners.show(salt);
      await tester.pumpAndSettle();
      expect(found, [salt]);
    });

    testWidgets('quer mit allen drei Knöpfen ist der Rahmen noch ganz da', (tester) async {
      await open(tester, size: const Size(780, 360));
      await tester.tap(find.text('Licht an'));
      await tester.pump(const Duration(seconds: 15));
      expect(find.text('Noch mal versuchen'), findsOneWidget);
      expect(
        tester.getRect(find.byType(AspectRatio)).bottom,
        lessThan(tester.getRect(find.byType(OutlinedButton).first).top),
      );
    });

    testWidgets('jeder neue Satz wird vorgelesen', (tester) async {
      await open(tester);
      void says(String text) =>
          expect(tester.getSemantics(find.textContaining(text)), isSemantics(isLiveRegion: true), reason: text);
      says(aim);
      await tester.pump(const Duration(seconds: 15));
      says('Noch nichts erkannt.');
      scanners.show(counter);
      await tester.pump();
      says(fromStore);
      await tester.tap(byHand);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), smudged);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      says('Die Nummer stimmt so noch nicht.');
    });
  });

  group('Eintippen', () {
    testWidgets('zurückgegeben wird die geprüfte Nummer, nicht die getippte', (tester) async {
      await open(tester);
      await tester.tap(byHand);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), soup);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(checked, [soup]);
      expect(found, ['0$soup']);
    });

    testWidgets('Zurück fragt, bevor getippte Ziffern weg sind', (tester) async {
      await open(tester);
      await tester.tap(byHand);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '400638');
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Weiter bearbeiten'));
      await tester.pumpAndSettle();
      expect(find.text('400638'), findsOneWidget);
    });

    testWidgets('nur Ziffern, auch mit den Lücken von der Packung', (tester) async {
      await open(tester);
      await tester.tap(byHand);
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(take).onPressed, isNull);
      await tester.enterText(find.byType(TextField), '4 006381 333931');
      await tester.pump();
      await tester.tap(take);
      await tester.tap(take, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(found, [salt]);
      expect(scanners.live, isEmpty);
    });

    testWidgets('stimmt sie nicht, bleibt das Feld mit einem Satz stehen', (tester) async {
      await open(tester);
      await tester.tap(byHand);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), smudged);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.textContaining('Die Nummer stimmt so noch nicht.'), findsOneWidget);
      expect(find.text(smudged), findsOneWidget);
      await tester.enterText(find.byType(TextField), counter);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text(fromStore), findsOneWidget);
      await tester.enterText(find.byType(TextField), salt);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(found, [salt]);
    });

    testWidgets('was die Kamera derweil liest, zählt nicht', (tester) async {
      await open(tester);
      await tester.tap(byHand);
      await tester.pumpAndSettle();
      scanners.show(salt);
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
      expect(found, isEmpty);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text(aim), findsOneWidget);
      scanners.show(salt);
      await tester.pumpAndSettle();
      expect(found, [salt]);
    });
  });

  group('Ohne Kamera', () {
    testWidgets('kein Recht: Satz, Einstellungen, Eintippen; erlaubt geht sie nach der Rückkehr auf', (tester) async {
      scanners.allowed = waker.camera = false;
      await open(tester);
      expect(find.textContaining('Kriegich darf die Kamera nicht nutzen.'), findsOneWidget);
      expect(find.text('Licht an'), findsNothing);
      await tester.tap(find.text('In Android öffnen'));
      expect(waker.settings, 1);

      await life(tester, AppLifecycleState.paused);
      await life(tester, AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.textContaining('Kriegich darf die Kamera nicht nutzen.'), findsOneWidget);
      expect(scanners.asked, hasLength(1));

      await life(tester, AppLifecycleState.paused);
      scanners.allowed = waker.camera = true;
      await life(tester, AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text(aim), findsOneWidget);
      expect(scanners.live, hasLength(1));
    });

    testWidgets('die Frage nach dem Recht macht die Seite kurz inaktiv, nach einem Nein fragt sie nicht wieder', (
      tester,
    ) async {
      scanners
        ..allowed = false
        ..hold = Completer();
      waker.camera = false;
      await open(tester);
      await life(tester, AppLifecycleState.inactive);
      scanners.hold!.complete();
      await life(tester, AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(scanners.asked, hasLength(1));
      expect(find.textContaining('Kriegich darf die Kamera nicht nutzen.'), findsOneWidget);
    });

    testWidgets('nach einem Ja ist genau eine Kamera offen', (tester) async {
      scanners.hold = Completer();
      waker.camera = false;
      await open(tester);
      await life(tester, AppLifecycleState.inactive);
      waker.camera = true;
      scanners.hold!.complete();
      await life(tester, AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text(aim), findsOneWidget);
      expect(scanners.live, hasLength(1));
      expect(scanners.live.single, scanners.all.last);
    });

    testWidgets('kaputt: Satz, noch mal versuchen, Eintippen', (tester) async {
      scanners.broken = true;
      await open(tester);
      expect(find.textContaining('Die Kamera geht gerade nicht.'), findsOneWidget);
      await tester.tap(find.text('Noch mal versuchen'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Die Kamera geht gerade nicht.'), findsOneWidget);
      scanners.broken = false;
      await tester.tap(find.text('Noch mal versuchen'));
      await tester.pumpAndSettle();
      expect(find.text(aim), findsOneWidget);
      expect(scanners.live, hasLength(1));

      await tester.tap(byHand);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), salt);
      await tester.pump();
      await tester.tap(take);
      await tester.pumpAndSettle();
      expect(found, [salt]);
    });
  });

  group('Der Wecker geht vor', () {
    for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      testWidgets('${state.name} schließt die Kamera sofort, resumed öffnet sie wieder', (tester) async {
        await open(tester);
        await tester.tap(find.text('Licht an'));
        await tester.pump();
        final before = scanners.all.single;
        final closing = life(tester, state);
        // ohne ein weiteres Bild, der Klingel-Bildschirm braucht sie gleich
        expect(before.live, isFalse);
        await closing;
        scanners.all.first.seen.add(salt);
        await tester.pump();
        expect(found, isEmpty);

        await life(tester, AppLifecycleState.resumed);
        await tester.pumpAndSettle();
        expect(scanners.live, [scanners.all.last]);
        expect(find.text('Licht an'), findsOneWidget);
        scanners.show(salt);
        await tester.pumpAndSettle();
        expect(found, [salt]);
      });
    }

    for (final (name, wait, code) in [('Nichts erkannt', 15, smudged), ('vom Laden', 1, counter)]) {
      testWidgets('nach der Rückkehr fängt der Satz von vorn an: $name', (tester) async {
        await open(tester);
        scanners.show(code);
        await tester.pump(Duration(seconds: wait));
        expect(find.text(aim), findsNothing);
        await life(tester, AppLifecycleState.inactive);
        await life(tester, AppLifecycleState.resumed);
        await tester.pumpAndSettle();
        expect(find.text(aim), findsOneWidget);
      });
    }

    testWidgets('klingelt es beim Öffnen, bleibt keine Kamera offen', (tester) async {
      scanners.hold = Completer();
      await open(tester);
      expect(find.text('Kamera startet …'), findsOneWidget);
      await life(tester, AppLifecycleState.inactive);
      scanners.hold!.complete();
      await tester.pumpAndSettle();
      expect(scanners.live, isEmpty);
    });

    testWidgets('schnelle Wechsel: nie mehr als eine, am Ende keine', (tester) async {
      scanners.hold = Completer();
      await open(tester);
      for (var i = 0; i < 6; i++) {
        await life(tester, i.isEven ? AppLifecycleState.inactive : AppLifecycleState.paused);
        await life(tester, AppLifecycleState.resumed);
        if (i == 3) scanners.hold!.complete();
        expect(scanners.live.length, lessThan(2));
      }
      await tester.pumpAndSettle();
      expect(scanners.live, [scanners.all.last]);
      await life(tester, AppLifecycleState.inactive);
      await tester.pumpAndSettle();
      expect(scanners.live, isEmpty);
      for (final scanner in scanners.asked) {
        expect(scanner.closed, isTrue);
      }
    });

    testWidgets('sofort zurück und wieder weg: nach resumed und inactive geht keine mehr auf', (tester) async {
      await open(tester);
      final all = [
        life(tester, AppLifecycleState.inactive),
        life(tester, AppLifecycleState.resumed),
        life(tester, AppLifecycleState.inactive),
      ];
      await all.wait;
      await tester.pumpAndSettle();
      expect(scanners.live, isEmpty);
    });

    testWidgets('Zurück, während sie noch öffnet', (tester) async {
      scanners.hold = Completer();
      await open(tester);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      scanners.hold!.complete();
      await tester.pumpAndSettle();
      expect(scanners.live, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('weggegangen, während die Rückkehr noch läuft', (tester) async {
      await open(tester);
      await life(tester, AppLifecycleState.inactive);
      waker.hold = Completer();
      await life(tester, AppLifecycleState.resumed);
      await tester.pumpWidget(const SizedBox());
      waker.hold!.complete();
      await tester.pumpAndSettle();
      expect(scanners.live, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('kommt die Seite erst auf, wenn es schon klingelt, wartet sie', (tester) async {
      await life(tester, AppLifecycleState.inactive);
      await open(tester);
      expect(scanners.asked, isEmpty);
      await life(tester, AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(scanners.live, hasLength(1));
    });
  });

  for (final (kind, look, scale, size) in [
    ('hell', Brightness.light, 1.0, const Size(360, 780)),
    ('dunkel', Brightness.dark, 1.0, const Size(360, 780)),
    ('200', Brightness.light, 2.0, const Size(360, 780)),
    ('quer', Brightness.light, 1.0, const Size(780, 360)),
  ]) {
    testWidgets('jeder Zustand: Tippflächen, Namen, kein Überlauf, $kind', (tester) async {
      final semantics = tester.ensureSemantics();
      Future<void> shot(String name) async {
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: name);
        await takePicture(tester, 'scan_${name}_$kind');
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await expectLater(tester, meetsGuideline(textContrastGuideline));
      }

      Future<void> again() async {
        await tester.pumpWidget(const SizedBox());
        await open(tester, scale: scale, look: look, size: size);
      }

      scanners.picture = const _Shelf();
      scanners.hold = Completer();
      await open(tester, scale: scale, look: look, size: size);
      await shot('startet');
      scanners.hold!.complete();
      await shot('bereit');
      await tester.tap(find.text('Licht an'));
      await tester.pump(const Duration(seconds: 15));
      await shot('nichts_erkannt');
      scanners.show(counter);
      await shot('vom_laden');
      await tester.tap(byHand);
      await shot('eintippen');
      await tester.enterText(find.byType(TextField), smudged);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await shot('stimmt_nicht');
      scanners.broken = true;
      await again();
      await shot('kaputt');
      scanners
        ..broken = false
        ..allowed = false;
      await again();
      await shot('kein_recht');
      semantics.dispose();
    });
  }
}

// links fast weiß, rechts fast schwarz: der Rahmen muss auf beidem zu sehen sein
class _Shelf extends StatelessWidget {
  const _Shelf();

  @override
  Widget build(BuildContext context) => Row(
    children: [
      for (final tone in [const Color(0xFFF7F5F0), const Color(0xFF8A7F70), const Color(0xFF0C0B0A)])
        Expanded(
          child: ColoredBox(color: tone, child: const SizedBox.expand()),
        ),
    ],
  );
}
