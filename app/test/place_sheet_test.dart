import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated_io.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart' show Proof;
import 'package:schritt/data/proofs.dart';
import 'package:schritt/features/proof/place_sheet.dart';
import 'package:schritt/src/rust/api/proof.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/walk/walk.dart';

import 'pictures.dart';
import 'walker.dart';

const Fix sharp = (lat: 0.01, lon: 0.02, accuracyM: 40);
const Fix rough = (lat: 0.01, lon: 0.02, accuracyM: 300);

void main() {
  late FakeWalker walker;
  late StreamController<Fix> fixes;
  // null: Rust urteilt, der gemerkte Ort liegt bei sharp
  PlaceCheck? near;
  final wrote = <ProofDraft>[];
  final kept = <Fix>[];
  final back = <bool>[];
  var broken = false;
  Completer<void>? slow;

  const here = PlaceCheck(verdict: Verdict.inside, meters: 0);
  const far = PlaceCheck(verdict: Verdict.outside, meters: 2040);
  const unsure = PlaceCheck(verdict: Verdict.unsure, meters: 0);

  setUpAll(() async {
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() {
    walker = FakeWalker();
    fixes = StreamController.broadcast();
    near = here;
    wrote.clear();
    kept.clear();
    back.clear();
    broken = false;
    slow = null;
  });

  Future<void> life(WidgetTester tester, AppLifecycleState state) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/lifecycle',
      const StringCodec().encodeMessage('$state'),
      (_) {},
    );
    await tester.pump();
  }

  Future<void> away(WidgetTester tester) async {
    for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      await life(tester, state);
    }
  }

  Future<void> again(WidgetTester tester) async {
    for (final state in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      await life(tester, state);
    }
    await tester.pumpAndSettle();
  }

  Future<void> open(
    WidgetTester tester, {
    String? placeId = 'ort',
    double scale = 1,
    Brightness look = Brightness.light,
  }) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    if (tester.binding.lifecycleState == null) await life(tester, AppLifecycleState.resumed);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(look),
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async => back.add(
                await showPlaceSheet(
                  context,
                  title: 'Fitnessstudio',
                  placeId: placeId,
                  walker: walker,
                  fixes: () => fixes.stream,
                  check: (at) =>
                      near ??
                      proofNear(
                        spotLat: sharp.lat,
                        spotLon: sharp.lon,
                        lat: at.lat,
                        lon: at.lon,
                        accuracyM: at.accuracyM,
                      ),
                  keep: (at) async {
                    await slow?.future;
                    if (broken) throw StateError('voll');
                    kept.add(at);
                  },
                  write: (proof) async {
                    if (broken) throw StateError('voll');
                    wrote.add(proof);
                  },
                ),
              ),
              child: const Text('auf'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('auf'));
    await tester.pumpAndSettle();
  }

  Future<void> at(WidgetTester tester, Fix fix, [PlaceCheck? seen]) async {
    near = seen ?? near;
    fixes.add(fix);
    await tester.pumpAndSettle();
  }

  Future<void> timeUp(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 20));
    await tester.pumpAndSettle();
  }

  final searching = find.text('Standort wird gesucht …');
  final skip = find.text('Ohne Nachweis abhaken');
  final keepHere = find.text('Hier merken und abhaken');

  group('Ort gemerkt', () {
    testWidgets('erst weg, dann da: hakt beim zweiten Standort ohne Tipp ab', (tester) async {
      await open(tester);
      expect(searching, findsOneWidget);
      await at(tester, sharp, far);
      expect(searching, findsOneWidget);
      await at(tester, sharp, here);
      expect((wrote.single.kind, wrote.single.placeId), (Proof.place, 'ort'));
      expect(back, [true]);
      expect(fixes.hasListener, isFalse);
    });

    testWidgets('nur weg: nach 20 Sekunden die Entfernung, „Noch mal“ sucht neu', (tester) async {
      await open(tester);
      await at(tester, sharp, far);
      await timeUp(tester);
      expect(find.text('Du bist noch etwa 2\u00a0km weg.'), findsOneWidget);
      expect(fixes.hasListener, isFalse);
      await tester.tap(find.text('Noch mal'));
      await tester.pumpAndSettle();
      await at(tester, sharp, here);
      expect(wrote, hasLength(1));
    });

    testWidgets('zu ungenau, gar keiner, Fehler der Ortung', (tester) async {
      await open(tester);
      await at(tester, rough, unsure);
      await timeUp(tester);
      expect(find.text('Dein Standort ist gerade zu ungenau.'), findsOneWidget);
      await tester.tap(find.text('Noch mal'));
      await tester.pumpAndSettle();
      await timeUp(tester);
      expect(find.text('Kriegich findet deinen Standort gerade nicht.'), findsOneWidget);
      await tester.tap(find.text('Noch mal'));
      await tester.pumpAndSettle();
      fixes.addError(StateError('weg'));
      await tester.pumpAndSettle();
      expect(find.text('Kriegich findet deinen Standort gerade nicht.'), findsOneWidget);
      expect(wrote, isEmpty);
    });

    testWidgets('ohne Genauigkeit: weit weg heißt zu ungenau, am Ort hakt es ab', (tester) async {
      near = null;
      for (final missing in [0.0, -1.0, double.nan]) {
        await open(tester);
        await at(tester, (lat: 0.04, lon: 0.02, accuracyM: missing));
        await timeUp(tester);
        expect(find.text('Dein Standort ist gerade zu ungenau.'), findsOneWidget, reason: '$missing');
        await tester.tap(find.text('Noch mal'));
        await tester.pumpAndSettle();
        await at(tester, (lat: 0.01, lon: 0.02, accuracyM: missing));
        expect(back.last, isTrue);
      }
      expect(wrote, hasLength(3));

      await open(tester);
      await at(tester, (lat: 0.04, lon: 0.02, accuracyM: 40));
      await timeUp(tester);
      expect(find.text('Du bist noch etwa 3\u00a0km weg.'), findsOneWidget);
    });

    testWidgets('ohne Genauigkeit wird kein Ort gemerkt', (tester) async {
      await open(tester, placeId: null);
      await tester.tap(keepHere);
      await tester.pumpAndSettle();
      await at(tester, (lat: 0.01, lon: 0.02, accuracyM: 0));
      await timeUp(tester);
      expect((kept.length, back.length), (0, 0));
      expect(find.text('Dein Standort ist gerade zu ungenau, um ihn zu merken.'), findsOneWidget);
    });

    testWidgets('nur ungefähr erlaubt: da zählt, weg heißt zu ungenau', (tester) async {
      walker.right = WalkRight.coarse;
      await open(tester);
      expect(walker.calls, isEmpty);
      await at(tester, rough, far);
      await timeUp(tester);
      expect(find.text('Dein Standort ist gerade zu ungenau.'), findsOneWidget);
      await tester.tap(find.text('Genauen Standort erlauben'));
      expect(walker.calls, ['openAppSettings']);
      await away(tester);
      await again(tester);
      expect(find.text('Genauen Standort erlauben'), findsOneWidget);
      walker.right = WalkRight.ready;
      await away(tester);
      await again(tester);
      expect(searching, findsOneWidget);
      await at(tester, sharp, here);
      expect(back, [true]);

      walker.right = WalkRight.coarse;
      await open(tester);
      await at(tester, rough, here);
      expect(wrote, hasLength(2));
    });

    testWidgets('Recht abgelehnt: fragt einmal, in Android erteilt sucht es von selbst', (tester) async {
      walker
        ..right = WalkRight.denied
        ..answer = WalkRight.denied;
      await open(tester);
      expect(find.text('Kriegich darf deinen Standort nicht sehen.'), findsOneWidget);
      await tester.tap(find.text('In Android öffnen'));
      expect(walker.calls, ['ask', 'openAppSettings']);
      await away(tester);
      await again(tester);
      expect(find.text('Kriegich darf deinen Standort nicht sehen.'), findsOneWidget);
      walker.right = WalkRight.ready;
      await away(tester);
      await again(tester);
      expect(searching, findsOneWidget);
      expect(walker.calls, ['ask', 'openAppSettings']);
    });

    testWidgets('Standort am Handy aus', (tester) async {
      walker.right = WalkRight.off;
      await open(tester);
      expect(find.text('Der Standort ist am Handy aus.'), findsOneWidget);
      await tester.tap(find.text('Einschalten'));
      expect(walker.calls, ['openLocation']);
      expect(skip, findsOneWidget);
    });

    testWidgets('verdeckt hört die Suche auf und fängt danach neu an', (tester) async {
      await open(tester);
      expect(fixes.hasListener, isTrue);
      await away(tester);
      expect(fixes.hasListener, isFalse);
      await again(tester);
      expect(searching, findsOneWidget);
      expect(fixes.hasListener, isTrue);
    });

    testWidgets('„Ohne Nachweis abhaken“ geht mitten in der Suche', (tester) async {
      await open(tester);
      await tester.tap(skip);
      await tester.pumpAndSettle();
      expect(wrote.single, same(ProofDraft.none));
      expect(back, [true]);
      expect(fixes.hasListener, isFalse);
    });

    testWidgets('kommt beim Zugehen noch ein Standort, hakt er nichts mehr ab', (tester) async {
      await open(tester);
      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(milliseconds: 20));
      await at(tester, sharp, here);
      expect(wrote, isEmpty);
      expect(back, [false]);
    });

    testWidgets('am Ort, aber nicht gespeichert: der Satz und ein neuer Versuch ohne Suche', (tester) async {
      broken = true;
      await open(tester);
      await at(tester, sharp, here);
      expect(find.text('Du bist da.'), findsOneWidget);
      expect(find.text(notSaved), findsOneWidget);
      broken = false;
      await tester.tap(find.text('Abhaken'));
      await tester.pumpAndSettle();
      expect(wrote.single.kind, Proof.place);
    });

    testWidgets('„Ohne Nachweis“ nicht gespeichert: es sucht nicht zum Schein weiter', (tester) async {
      broken = true;
      await open(tester);
      await tester.tap(skip);
      await tester.pumpAndSettle();
      expect(searching, findsNothing);
      expect(find.text(notSaved), findsOneWidget);
      expect(find.text('Noch mal'), findsOneWidget);
    });

    testWidgets('„Ort neu merken“ ersetzt erst mit dem neuen Standort', (tester) async {
      await open(tester);
      await at(tester, sharp, far);
      await timeUp(tester);
      await tester.tap(find.text('Ort neu merken'));
      await tester.pumpAndSettle();
      expect(find.text('Der neue Ort ersetzt den alten. Bist du gerade dort?'), findsOneWidget);
      expect((kept.length, wrote.length), (0, 0));
      await tester.tap(keepHere);
      await tester.pumpAndSettle();
      await at(tester, sharp);
      expect(kept, [sharp]);
      expect(back, [true]);
    });
  });

  group('noch kein Ort', () {
    testWidgets('öffnen allein fragt nach nichts, gemerkt wird der erste genaue', (tester) async {
      walker.right = WalkRight.denied;
      await open(tester, placeId: null);
      expect(find.text('Noch kein Ort gemerkt. Bist du gerade dort?'), findsOneWidget);
      expect(walker.calls, isEmpty);
      await tester.tap(keepHere);
      await tester.pumpAndSettle();
      expect(walker.calls, ['ask']);
      await at(tester, rough);
      expect(kept, isEmpty);
      await at(tester, sharp);
      expect(kept, [sharp]);
      expect(wrote, isEmpty);
      expect(back, [true]);
    });

    testWidgets('verschwindet das Blatt beim Merken, ist trotzdem abgehakt', (tester) async {
      slow = Completer();
      await open(tester, placeId: null);
      await tester.tap(find.text('Hier merken und abhaken'));
      await tester.pump();
      fixes.add(sharp);
      await tester.pump();
      Navigator.of(tester.element(find.byType(PlaceSheet))).popUntil((route) => route.isFirst);
      await tester.pump(const Duration(milliseconds: 50));
      expect(back, isEmpty);
      slow!.complete();
      await tester.pumpAndSettle();
      expect(kept, [sharp]);
      expect(back, [true]);
      expect(find.text('auf').hitTestable(), findsOneWidget);
    });

    testWidgets('nur ungenaue: nichts gemerkt, „Noch mal“', (tester) async {
      await open(tester, placeId: null);
      await tester.tap(keepHere);
      await tester.pumpAndSettle();
      await at(tester, rough);
      await timeUp(tester);
      expect(find.text('Dein Standort ist gerade zu ungenau, um ihn zu merken.'), findsOneWidget);
      expect(find.text('Noch mal'), findsOneWidget);
      expect(kept, isEmpty);
    });

    testWidgets('nicht gespeichert: zurück zur Frage, mit dem Satz', (tester) async {
      broken = true;
      await open(tester, placeId: null);
      await tester.tap(keepHere);
      await tester.pumpAndSettle();
      await at(tester, sharp);
      expect(find.text(notSaved), findsOneWidget);
      expect(keepHere, findsOneWidget);
      expect(back, isEmpty);
    });

    testWidgets('nach den Android-Einstellungen wird nichts von selbst gemerkt', (tester) async {
      walker
        ..right = WalkRight.denied
        ..answer = WalkRight.denied;
      await open(tester, placeId: null);
      await tester.tap(keepHere);
      await tester.pumpAndSettle();
      walker.right = WalkRight.ready;
      await away(tester);
      await again(tester);
      expect(keepHere, findsOneWidget);
      expect(fixes.hasListener, isFalse);
    });
  });

  for (final (look, scale) in [(Brightness.light, 1.0), (Brightness.dark, 1.0), (Brightness.light, 2.0)]) {
    testWidgets('jeder Zustand passt auf 360 dp, ${look.name} $scale', (tester) async {
      final handle = tester.ensureSemantics();
      Future<void> check(String name) async {
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        await takePicture(tester, 'ort-$name-${look.name}-$scale');
      }

      await open(tester, placeId: null, look: look, scale: scale);
      await check('neu');
      await tester.pumpWidget(const SizedBox());
      await open(tester, look: look, scale: scale);
      await check('suche');
      await at(tester, sharp, far);
      await timeUp(tester);
      await check('weg');
      await tester.pumpWidget(const SizedBox());
      walker.right = WalkRight.coarse;
      await open(tester, look: look, scale: scale);
      await at(tester, rough, far);
      await timeUp(tester);
      await check('ungefaehr');
      handle.dispose();
    });
  }
}
