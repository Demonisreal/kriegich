import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart' show Proof;
import 'package:schritt/features/proof/proofs_screen.dart';
import 'package:schritt/theme.dart';

import 'pictures.dart';

KeptProof proof(String day, Proof kind, {String? note, String? photo, int? minutes}) =>
    (day: day, kind: kind, note: note, photo: photo, minutes: minutes);

void main() {
  late Directory dir;
  late StreamController<void> changed;
  late List<KeptProof> rows;
  final calls = <String>[];
  final broken = <String>{};

  setUpAll(() => loadFonts(always: true));
  setUp(() {
    dir = Directory.systemTemp.createTempSync('nachweise');
    addTearDown(() => dir.deleteSync(recursive: true));
    changed = StreamController.broadcast();
    calls.clear();
    broken.clear();
    rows = [
      proof('2026-03-10', Proof.photo, photo: 'photos/proofs/a.jpg'),
      proof('2026-03-08', Proof.note, note: 'Alles aufgehängt, auch die Socken.'),
      proof('2026-03-04', Proof.timer, minutes: 10),
      proof('2026-02-27', Proof.photo),
      proof('2025-12-30', Proof.place),
    ];
  });

  // ein Bild mit Rand, damit man sieht, ob es ganz dasteht
  Future<void> picture(WidgetTester tester) => tester.runAsync(() async {
    final drawn = ui.PictureRecorder();
    Canvas(drawn)
      ..drawPaint(Paint()..color = const Color(0xFF6B7A5E))
      ..drawRect(const Rect.fromLTWH(20, 20, 260, 360), Paint()..color = const Color(0xFFC9D2BC));
    final image = await drawn.endRecording().toImage(300, 400);
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File('${dir.path}/photos/proofs/a.jpg')
      ..createSync(recursive: true)
      ..writeAsBytesSync(png!.buffer.asUint8List());
    // schon geladen, im Testtakt käme das Lesen der Datei nie an
    final loaded = Completer<void>();
    ResizeImage(
      FileImage(file),
      width: 360,
    ).resolve(ImageConfiguration.empty).addListener(ImageStreamListener((_, _) => loaded.complete()));
    await loaded.future;
  });

  Future<void> open(
    WidgetTester tester, {
    double scale = 1,
    Brightness look = Brightness.light,
    Size size = const Size(360, 1400),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    void need(String what) {
      if (broken.contains(what)) throw StateError('voll');
      calls.add(what);
    }

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(look),
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: ProofsScreen(
          title: 'Wäsche waschen',
          today: '2026-03-10',
          dir: dir,
          load: () async {
            need('laden');
            return rows;
          },
          changes: changed.stream,
          dropPhoto: (day) async {
            need('löschen $day');
            final before = rows;
            rows = [for (final r in rows) r.day == day ? proof(day, r.kind) : r];
            changed.add(null);
            return () async {
              need('zurück $day');
              rows = before;
              changed.add(null);
            };
          },
        ),
      ),
    );
    await tester.pump();
    // eine fehlende Datei meldet erst die echte Uhr
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
    await tester.pumpAndSettle();
  }

  final drop = find.text('Foto löschen');

  testWidgets('zeigt jede Art mit Tag, ein anderes Jahr mit Jahreszahl', (tester) async {
    await picture(tester);
    await open(tester);
    for (final text in [
      '10.\u00a0März',
      'Alles aufgehängt, auch die Socken.',
      '10\u00a0Minuten mit Timer',
      'Foto gelöscht',
      '30.\u00a0Dezember 2025',
      'Am gemerkten Ort',
    ]) {
      expect(find.text(text), findsOneWidget);
    }
    expect(drop, findsOneWidget);
  });

  testWidgets('das Foto ist kein Knopf', (tester) async {
    await picture(tester);
    await open(tester);
    expect(tester.getSize(find.byType(RawImage)).height, closeTo(288 * 4 / 3, 1));
    expect(find.ancestor(of: find.byType(Image), matching: find.byType(InkWell)), findsNothing);
    expect(find.ancestor(of: find.byType(Image), matching: find.byType(GestureDetector)), findsNothing);
  });

  testWidgets('„Foto löschen“ geht sofort, Rückgängig holt es zurück', (tester) async {
    await picture(tester);
    await open(tester);
    await tester.tap(drop);
    await tester.pumpAndSettle();
    expect(drop, findsNothing);
    expect(find.text('Foto gelöscht'), findsNWidgets(2));
    expect(find.text('Foto gelöscht.'), findsOneWidget);
    await tester.tap(find.text('Rückgängig'));
    await tester.pumpAndSettle();
    expect(drop, findsOneWidget);
    expect(calls.where((c) => c != 'laden'), ['löschen 2026-03-10', 'zurück 2026-03-10']);
  });

  testWidgets('klappt das Löschen nicht, bleibt das Foto', (tester) async {
    await picture(tester);
    broken.add('löschen 2026-03-10');
    await open(tester);
    await tester.tap(drop);
    await tester.pumpAndSettle();
    expect(find.text(notSaved), findsOneWidget);
    expect(drop, findsOneWidget);
  });

  testWidgets('fehlt die Datei, sagt es ein Satz', (tester) async {
    await open(tester);
    expect(find.text('Das Foto ist nicht auf diesem Handy.'), findsOneWidget);
  });

  testWidgets('leer und nicht geladen', (tester) async {
    rows = [];
    await open(tester);
    expect(find.text('Noch kein Nachweis.'), findsOneWidget);
    broken.add('laden');
    await open(tester);
    changed.add(null);
    await tester.pumpAndSettle();
    expect(find.text('Noch mal versuchen'), findsOneWidget);
    broken.clear();
    rows = [proof('2026-03-08', Proof.note, note: 'Da')];
    await tester.tap(find.text('Noch mal versuchen'));
    await tester.pumpAndSettle();
    expect(find.text('Da'), findsOneWidget);
    expect(find.text('Noch mal versuchen'), findsNothing);
  });

  for (final (look, scale) in [(Brightness.light, 1.0), (Brightness.dark, 1.0), (Brightness.light, 2.0)]) {
    testWidgets('passt auf 360 dp, ${look.name} $scale', (tester) async {
      final handle = tester.ensureSemantics();
      await picture(tester);
      await open(tester, look: look, scale: scale);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      expect(find.bySemanticsLabel('Foto vom 10.\u00a0März löschen'), findsOneWidget);
      await takePicture(tester, 'nachweise-${look.name}-$scale');
      handle.dispose();
    });
  }
}
