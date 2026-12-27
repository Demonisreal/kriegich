import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/walks.dart';
import 'package:schritt/features/map/map_painter.dart';
import 'package:schritt/features/month/month_screen.dart';
import 'package:schritt/features/month/outside.dart';
import 'package:schritt/src/rust/api/walks.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/walk/walk.dart' show Walker;

import 'fakes.dart';
import 'pictures.dart';
import 'walker.dart';

const _november = '2026-11-01';

// die Straßendatei kommt erst, wenn der Test es will
class _LateWalker extends FakeWalker {
  final gate = Completer<void>();

  @override
  Future<Uint8List?> streets() async {
    await gate.future;
    return super.streets();
  }
}

String lineOf(List<(double, double)> points) => jsonEncode([
  [
    for (final (lat, lon) in points) [lat, lon],
  ],
]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DatedDb db;
  late FakeWalker walker;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });
  setUp(() async {
    rootBundle.clear();
    db = await dbOn('2026-12-03');
    await db.savePrefs(const SettingsCompanion(monthOn: Value(true), mapOn: Value(true)));
    walker = FakeWalker();
  });
  tearDown(() => db.close());

  Future<T> ask<T>(WidgetTester tester, Future<T> Function() what) async => (await tester.runAsync(what)) as T;

  Future<void> walk(String id, List<(double, double)> along, DateTime at) =>
      db.addWalk(id, NewWalk(startedMs: at.millisecondsSinceEpoch, line: lineOf(along)));

  Future<void> show(
    WidgetTester tester, {
    Walker? from,
    double scale = 1,
    double wide = 360,
    double tall = 1000,
    Brightness look = Brightness.light,
  }) async {
    tester.view.physicalSize = Size(wide, tall);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      RepaintBoundary(
        key: pictureFrame,
        child: MaterialApp(
          key: UniqueKey(),
          debugShowCheckedModeBanner: false,
          theme: buildTheme(look),
          home: MonthScreen(db: db, month: _november, walker: from ?? walker),
        ),
      ),
    );
    await settled(tester, db);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await settled(tester, db);
  }

  final drawing = find.byWidgetPredicate((w) => w is CustomPaint && w.painter is WaysPainter);

  Sketch drawn(WidgetTester tester) => (tester.widget<CustomPaint>(drawing).painter! as WaysPainter).lines.sketch;

  Future<void> until(WidgetTester tester, Finder f) async {
    for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
      await settled(tester, db);
    }
    expect(f, findsOneWidget);
  }

  testWidgets('ohne Straßendatei die Linien aus diesem Monat, ohne Wege kein Abschnitt', (tester) async {
    await ask(tester, () => walk('dez', amTeich, DateTime(2026, 12, 2, 15)));
    await show(tester);
    expect(find.text('Draußen'), findsNothing);
    await ask(tester, () => walk('nov', ahornweg, DateTime(2026, 11, 5, 15)));
    await show(tester);
    await until(tester, drawing);
    expect(find.text('Draußen'), findsOneWidget);
    expect(drawn(tester).own.counts, [2]);
  });

  testWidgets('mit Straßendatei nur die Stücke, die im Oktober noch fehlten', (tester) async {
    walker.net = sampleStreets();
    await ask(tester, () async {
      await walk('okt', ahornweg, DateTime(2026, 10, 5, 15));
      await walk('nov', [...ahornweg, ...amTeich.skip(1)], DateTime(2026, 11, 5, 15));
      await walk('dez', ahornweg, DateTime(2026, 12, 2, 15));
    });
    await show(tester);
    await until(tester, drawing);
    // die zwei Stücke von „Am Teich“, Ost-West dazwischen fehlt
    final Sketch(:own, :width, :height) = drawn(tester);
    expect(own.counts, [2, 2]);
    expect({for (var n = 0; n < own.xy.length; n += 2) own.xy[n].round()}, hasLength(1));
    // ein kurzes Stück füllt nicht das ganze Bild
    expect((width, height), (300, 300));
  });

  test('alle Straßen schon gegangen oder außerhalb der Datei: die Linien', () async {
    final town = await readTown(walker..net = sampleStreets());
    final known = lineOf(ahornweg);
    expect((await monthSketch((before: [known], shown: [known]), town))!.own.counts, [2]);
    final far = lineOf([(3.0, 4.0), (3.001, 4.0), (3.001, 4.001)]);
    expect((await monthSketch((before: [], shown: [far]), town))!.own.counts, [3]);
  });

  testWidgets('kein Straßenname und keine Zahl, weder zu sehen noch für TalkBack', (tester) async {
    final handle = tester.ensureSemantics();
    walker.net = sampleStreets();
    await ask(tester, () => walk('nov', [...ahornweg, ...amTeich.skip(1)], DateTime(2026, 11, 5, 15)));
    await show(tester);
    await until(tester, drawing);
    await tap(tester, find.text('Bearbeiten'));
    final said = <String>[
      for (final t in tester.widgetList<RichText>(find.byType(RichText))) t.text.toPlainText(),
      for (final node in find.semantics.byPredicate((_) => true).evaluate()) ...[
        node.label,
        node.value,
        node.hint,
        node.tooltip,
      ],
    ];
    expect(said, contains('Zeichnung deiner Wege.'));
    expect(said, contains('Weglassen: Zeichnung'));
    expect(said.where((s) => s.contains(RegExp('Ahornweg|Teich'))), isEmpty);
    expect({...said.where((s) => s.contains(RegExp(r'\d')))}, {'2026'});
    handle.dispose();
  });

  testWidgets('ein „Weglassen“ für alles, auch nach dem nächsten Öffnen, Rückgängig holt es zurück', (tester) async {
    await ask(tester, () async {
      await walk('a', ahornweg, DateTime(2026, 11, 5, 15));
      await walk('b', amTeich, DateTime(2026, 11, 9, 15));
    });
    await show(tester);
    await until(tester, drawing);
    expect(find.text('Weglassen'), findsNothing);
    await tap(tester, find.text('Bearbeiten'));
    await tap(tester, find.text('Weglassen'));
    expect(find.text('Zeichnung weggelassen.'), findsOneWidget);
    expect(find.text('Draußen'), findsNothing);
    await tap(tester, find.text('Rückgängig'));
    await until(tester, drawing);
    await tap(tester, find.text('Weglassen'));
    await show(tester);
    expect(find.text('Draußen'), findsNothing);
    expect(drawing, findsNothing);
    // der Weg selbst bleibt
    expect(await ask(tester, db.liveWalks), hasLength(2));
  });

  testWidgets('das Heft steht schon da, während die Straßen noch gelesen werden', (tester) async {
    final late = _LateWalker()..net = sampleStreets();
    await ask(tester, () => walk('nov', ahornweg, DateTime(2026, 11, 5, 15)));
    await show(tester, from: late);
    expect(find.text('Draußen'), findsOneWidget);
    expect(drawing, findsNothing);
    final before = tester.getSize(find.byType(OutsideDrawing));
    late.gate.complete();
    await until(tester, drawing);
    // nichts rutscht nach
    expect(tester.getSize(find.byType(OutsideDrawing)), before);
  });

  testWidgets('scheitert das nächste Laden, kommt die angefangene Zeichnung trotzdem', (tester) async {
    final late = _LateWalker()..net = sampleStreets();
    await ask(tester, () => walk('nov', ahornweg, DateTime(2026, 11, 5, 15)));
    await show(tester, from: late);
    await ask(tester, () => db.customStatement('DROP TABLE watched'));
    db.markTablesUpdated({db.walks});
    await settled(tester, db);
    late.gate.complete();
    await until(tester, drawing);
  });

  testWidgets('Straßendatei nicht lesbar: die Linien', (tester) async {
    walker.broken.add('streets');
    await ask(tester, () => walk('nov', ahornweg, DateTime(2026, 11, 5, 15)));
    await show(tester);
    await until(tester, drawing);
    expect(drawn(tester).own.counts, [2]);
  });

  testWidgets('kaputte Linie: ein Satz statt der Zeichnung', (tester) async {
    await ask(
      tester,
      () => db.addWalk('nov', NewWalk(startedMs: DateTime(2026, 11, 5).millisecondsSinceEpoch, line: '[')),
    );
    await show(tester);
    await until(tester, find.text('Die Zeichnung lässt sich gerade nicht zeigen.'));
    expect(drawing, findsNothing);
  });

  testWidgets('20.000 Punkte halten die Oberfläche nicht auf', (tester) async {
    final long = [
      for (var i = 0; i < 20000; i++) (10 + 0.004 * math.sin(i / 700), 20 + 0.004 * math.sin(i / 450) + i * 1e-7),
    ];
    await ask(tester, () => walk('nov', long, DateTime(2026, 11, 5, 15)));
    await show(tester);
    await until(tester, drawing);
    final sketch = drawn(tester);
    expect(sketch.own.counts, [20000]);
    // alles vor dem Pfad rechnet Rust daneben
    final took = [for (var i = 0; i < 5; i++) (Stopwatch()..start(), WayLines(sketch, null)).$1.elapsedMilliseconds]
      ..sort();
    debugPrint('Pfad aus 20.000 Punkten: $took ms');
    expect(took.first, lessThan(100));
  });

  for (final (name, look, scale, wide) in [
    ('hell', Brightness.light, 1.0, 360.0),
    ('dunkel', Brightness.dark, 1.0, 360.0),
    ('200', Brightness.light, 2.0, 320.0),
  ]) {
    testWidgets('$name: kein Überlauf, Tippflächen, Namen', (tester) async {
      final handle = tester.ensureSemantics();
      final town = madeUpTown();
      walker.net = town.file;
      await ask(tester, () async {
        await walk('okt', town.route([for (var x = 2; x < 5; x++) (x, 2)]), DateTime(2026, 10, 5, 15));
        await walk(
          'nov',
          town.route([
            for (var x = 2; x < 6; x++) (x, 2),
            for (var y = 2; y < 8; y++) (6, y),
            for (var x = 6; x < 11; x++) (x, 8),
            for (var y = 8; y >= 4; y--) (11, y),
          ]),
          DateTime(2026, 11, 5, 15),
        );
        await db
            .into(db.pots)
            .insert(
              PotsCompanion.insert(
                id: newId(),
                day: '2026-11-03',
                name: 'Linsensuppe',
                servings: 2,
                parts: '[]',
                updatedAt: DateTime.now(),
              ),
            );
      });
      Future<void> check(String shot) async {
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await takePicture(tester, 'monat-draussen-$shot-$name');
      }

      await show(tester, scale: scale, wide: wide, look: look, tall: scale == 1 ? 1000 : 1500);
      await until(tester, drawing);
      await check('heft');
      await tap(tester, find.text('Bearbeiten'));
      await check('bearbeiten');
      handle.dispose();
    });
  }
}
