import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/features/climb/climb.dart';
import 'package:schritt/features/climb/height_bar.dart';
import 'package:schritt/features/climb/peak_relief.dart';
import 'package:schritt/features/climb/peak_sight.dart';
import 'package:schritt/features/climb/peak_view.dart';
import 'package:schritt/features/scene/pen.dart';
import 'package:schritt/features/scene/relief.dart' show Spotting;
import 'package:schritt/features/scene/scene_painter.dart';
import 'package:schritt/features/scene/turn_view.dart';
import 'package:schritt/features/shell/section_card.dart';
import 'package:schritt/theme.dart';

import 'pictures.dart';

// Ecken vorn links, vorn rechts, hinten links, hinten rechts und höchster Punkt, aus tools/peaks/preview.py
const _corners = {
  'aconcagua': (3328, 3123, 4653, 3257, 6961),
  'aetna': (481, 353, 1461, 1406, 3403),
  'alpspitze': (805, 1596, 1935, 2125, 2665),
  'benediktenwand': (1213, 599, 1479, 1169, 1800),
  'birkkarspitze': (1010, 1226, 1051, 1661, 2749),
  'brocken': (689, 632, 799, 517, 1141),
  'denali': (2253, 2721, 2232, 2992, 6190),
  'dom': (1845, 2170, 3487, 3200, 4546),
  'dufourspitze': (1930, 3231, 1598, 2634, 4634),
  'eiger': (1992, 901, 3751, 1928, 3967),
  'feldberg': (1074, 1036, 1144, 991, 1493),
  'fichtelberg': (1097, 910, 1009, 906, 1216),
  'fuji': (995, 951, 1350, 1227, 3776),
  'grosser_arber': (685, 937, 834, 851, 1456),
  'grosser_rachel': (763, 757, 771, 1224, 1452),
  'grossglockner': (1560, 2782, 1951, 2226, 3798),
  'grossvenediger': (2068, 1614, 2698, 2004, 3657),
  'hochkoenig': (1107, 1211, 1247, 1874, 2941),
  'hochstaufen': (465, 534, 470, 1105, 1771),
  'hoher_dachstein': (619, 821, 2416, 1640, 2995),
  'hoher_sonnblick': (2248, 1635, 2061, 2080, 3186),
  'jenner': (622, 1457, 2244, 1871, 2329),
  'k2': (4954, 5438, 5637, 7061, 8611),
  'kilimandscharo': (1117, 1809, 3741, 2146, 5895),
  'lusen': (787, 776, 928, 920, 1373),
  'maedelegabel': (1672, 925, 1864, 2249, 2645),
  'matterhorn': (2914, 3008, 2774, 2871, 4478),
  'mont_blanc': (1310, 936, 3064, 3274, 4806),
  'mount_everest': (5460, 2342, 6818, 5559, 8849),
  'nebelhorn': (915, 1256, 1373, 1539, 2224),
  'ortler': (2031, 2337, 3370, 2000, 3905),
  'piz_bernina': (2640, 1864, 2970, 3125, 4048),
  'rotwand': (1121, 1159, 1542, 1705, 1884),
  'saentis': (1202, 1055, 1583, 1261, 2502),
  'schafberg': (603, 538, 751, 947, 1782),
  'schesaplana': (1666, 2072, 2168, 1737, 2965),
  'teide': (1118, 723, 2054, 2297, 3715),
  'toedi': (2769, 2154, 2190, 2320, 3612),
  'triglav': (648, 1218, 1371, 672, 2864),
  'watzmann': (654, 833, 1180, 1344, 2713),
  'wendelstein': (1038, 1247, 1266, 1442, 1838),
  'wildspitze': (2136, 2346, 3144, 2943, 3768),
  'zuckerhuetl': (1402, 1664, 2483, 2691, 3507),
  'zugspitze': (2179, 693, 2417, 1566, 2962),
};

final _mountains = readMountains(File('assets/peaks/peaks.json').readAsStringSync());

String _file(Mountain m) => File('assets/peaks/relief-${m.id}.json').readAsStringSync();
List<int> _heights(Mountain m) => [for (final s in m.stages) s.height];
Mountain _named(String id) => _mountains.firstWhere((m) => m.id == id);

class _Circles extends Fake implements Canvas {
  var last = Offset.zero;
  final paths = <Rect>[];

  @override
  void drawPath(Path path, Paint paint) => paths.add(path.getBounds());

  @override
  void drawPoints(ui.PointMode mode, List<Offset> points, Paint paint) {}

  @override
  void drawCircle(Offset at, double radius, Paint paint) => last = at;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final reliefs = {for (final m in _mountains) m.id: readRelief(_file(m), _heights(m))};

  setUpAll(() => loadFonts(always: true));

  test('alle 44 Dateien, Ecken und höchster Punkt wie in Python', () {
    expect(reliefs.keys.toSet(), _corners.keys.toSet());
    for (final m in _mountains) {
      final PeakRelief(light: land, :line, :stops) = reliefs[m.id]!;
      final lift = (jsonDecode(_file(m)) as Map)['lift'] as num;
      final last = land.heights.length - 1;
      final seen = [0, land.wide - 1, last - land.wide + 1, last].map((k) => (land.heights[k] / lift).round());
      final (a, b, c, d, top) = _corners[m.id]!;
      expect([...seen, (land.heights.reduce(math.max) / lift).round()], [a, b, c, d, top], reason: m.id);
      expect(stops, hasLength(m.stages.length));
      // liegt der Weg überall auf dem Gelände, stimmen auch die Teilung der Zellen und der Versatz
      for (final at in line) {
        expect(land.heightAt(at.x, at.y), closeTo(at.z, land.cell * .06), reason: m.id);
      }
    }
    expect(reliefs['watzmann']!.at.last, 2713);
  });

  test('jede Etappe trifft ihren Punkt, dazwischen geht es nur aufwärts', () {
    for (final m in _mountains) {
      final relief = reliefs[m.id]!;
      expect([for (final h in _heights(m)) relief.spotAt(h.toDouble())], relief.stops);
      var before = -1.0;
      for (var h = m.stages.first.height; h <= m.top; h++) {
        final spot = relief.spotAt(h.toDouble());
        expect(spot, greaterThan(before), reason: '${m.id}, $h');
        before = spot;
      }
      expect(relief.spotAt(0), 0);
      expect(relief.spotAt(9000), relief.stops.last);
    }
  });

  test('ohne Weg gestrichelt, sonst Linie oder Punkte', () {
    final pathless = {
      for (final m in _mountains)
        if (reliefs[m.id]!.gaps.isNotEmpty) m.id: reliefs[m.id]!,
    };
    expect(pathless.keys, unorderedEquals(['eiger', 'toedi', 'piz_bernina', 'k2']));
    for (final relief in pathless.values) {
      final sight = PeakSight(relief, width: 380, head: 38);
      final loose = [for (var i = 1; i < relief.line.length; i++) relief.pathless(i)];
      expect([for (final piece in sight.pieces) piece == Piece.pathless], loose);
      expect(loose, contains(true));
    }
    expect(pathless['eiger']!.gaps.last.$2, 3967);
  });

  test('Dateien ohne Feld für Lücken gehen weiter', () {
    final m = _named('eiger');
    final file = jsonDecode(_file(m)) as Map<String, dynamic>..remove('gaps');
    final relief = readRelief(jsonEncode(file), _heights(m));
    expect(relief.gaps, isEmpty);
    expect(PeakSight(relief, width: 380, head: 38).pieces, isNot(contains(Piece.pathless)));
  });

  test('kaputte Dateien fallen auf', () {
    final m = _named('watzmann');
    final json = _file(m);
    void broken(void Function(Map<String, dynamic>) change) {
      final file = jsonDecode(json) as Map<String, dynamic>;
      change(file);
      expect(() => readRelief(jsonEncode(file), _heights(m)), throwsA(anything));
    }

    broken((f) => f.remove('cover'));
    broken((f) => f['wide'] = 111);
    broken((f) => f['heights'] = (f['heights'] as String).substring(0, 4000));
    broken((f) => f['cover'] = f['heights']);
    broken((f) => (f['route']['at'] as List)[5] = 0);
    broken((f) => (f['route']['x'] as List).removeLast());
    broken((f) => f['stops'] = [0, 543]);
    broken((f) => f['lift'] = 0);
    expect(() => readRelief(json.substring(0, 9000), _heights(m)), throwsA(anything));
    expect(() => readRelief(json, const [670, 1931, 2713]), throwsA(anything));
  });

  testWidgets('laden geht im Isolate, ohne Datei kommt null', (tester) async {
    final m = _named('jenner');
    final (there, missing) = (await tester.runAsync(() async {
      final elsewhere = Mountain(id: 'nirgendwo', name: '', on: '', to: '', stages: m.stages);
      return (await loadRelief(m), await loadRelief(elsewhere));
    }))!;
    expect(there!.way, 'über das Carl-von-Stahl-Haus');
    expect(missing, isNull);
  });

  test('Satz für TalkBack', () {
    final m = _named('watzmann');
    expect(peakSpoken(m, 670), 'Watzmann. Du bist auf 670\u00a0m, in Ramsau.');
    expect(peakSpoken(m, 1446), 'Watzmann. Du bist auf 1446\u00a0m, zwischen Ramsau und Watzmannhaus.');
    expect(peakSpoken(m, 1930), 'Watzmann. Du bist auf 1930\u00a0m, am Watzmannhaus.');
    expect(peakSpoken(m, 2713), 'Watzmann. Du bist auf 2713\u00a0m, am Gipfel.');
    expect(
      [14, 350, -45, 200, 90].map((from) => peakFrom(from.toDouble())),
      ['Norden', 'Norden', 'Nordwesten', 'Süden', 'Osten'].map((wind) => 'Von $wind gesehen.'),
    );
  });

  test('Schilder bleiben im Rahmen, überdecken sich nicht und keinen Punkt', () {
    for (final m in _mountains) {
      final relief = reliefs[m.id]!;
      for (final width in const [328.0, 380.0]) {
        for (var turn = 0; turn < 8; turn++) {
          final sight = PeakSight(
            relief,
            width: width,
            head: 38,
            turn: turn * math.pi / 4,
            tilt: relief.tilt + (turn.isOdd ? .1 : 0),
          );
          expect(sight.size.height, closeTo(PeakSight(relief, width: width, head: 38).size.height, .001));
          for (var share = 0; share <= 10; share++) {
            final low = m.stages.first.height;
            final own = relief.spotAt(low + (m.top - low) * share / 10);
            final marks = [
              for (final spot in [relief.stops.last.toDouble(), own, ...relief.stops.reversed.skip(1)])
                (at: sight.at(spot.toDouble()), sign: const Size(150, 24), own: spot == own),
            ];
            final signs = sight.place(marks);
            final there = signs.nonNulls.toList();
            for (final (i, sign) in there.indexed) {
              expect((Offset.zero & sight.size).expandToInclude(sign), Offset.zero & sight.size);
              expect(there.skip(i + 1).any(sign.overlaps), isFalse);
              expect(marks.any((mark) => sign.contains(mark.at)), isFalse);
            }
            for (final (i, sign) in signs.indexed) {
              if (sign == null) continue;
              double apart(Offset at) =>
                  (at - Offset(at.dx.clamp(sign.left, sign.right), at.dy.clamp(sign.top, sign.bottom))).distance;
              // jedes Schild steht am nächsten bei seinem eigenen Punkt
              expect(marks.every((mark) => apart(mark.at) >= apart(marks[i].at) - .5), isTrue, reason: m.id);
            }
          }
          expect(sight.way.every((at) => (Offset.zero & sight.size).contains(at)), isTrue);
        }
      }
    }
  });

  Future<void> show(
    WidgetTester tester,
    Mountain m,
    int height, {
    Brightness look = Brightness.light,
    double width = 412,
    double scale = 1,
    bool still = false,
    double tall = 900,
  }) async {
    tester.view
      ..physicalSize = Size(width, tall) * 3
      ..devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildTheme(look),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale), disableAnimations: still),
          child: child!,
        ),
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: RepaintBoundary(
              key: pictureFrame,
              child: SectionCard(
                heading: m.name,
                children: [PeakView(key: ValueKey(m.id), mountain: m, relief: reliefs[m.id]!, height: height)],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> shoot(WidgetTester tester, String name) => tester.runAsync(() async {
    final box = pictureFrame.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final png = await (await box.toImage(pixelRatio: 6)).toByteData(format: ui.ImageByteFormat.png);
    File('$pictures/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
  });

  Turning turning(WidgetTester tester) => tester.widget<TurnView>(find.byType(TurnView)).turning;

  int partWay(Mountain m) => (m.stages.first.height + .38 * (m.top - m.stages.first.height)).round();

  for (final look in Brightness.values) {
    testWidgets('alle Berge, ${look.name}', (tester) async {
      for (final m in _mountains) {
        for (final (size, width, scale) in const [('', 412.0, 1.0), ('-360', 360.0, 1.3), ('-gross', 360.0, 2.0)]) {
          await show(tester, m, partWay(m), look: look, width: width, scale: scale);
          expect(tester.takeException(), isNull);
          expect(find.text(peakNote), findsOneWidget);
          expect(find.text(gapNote), reliefs[m.id]!.gaps.isEmpty ? findsNothing : findsOneWidget);
          if (scale == 2) {
            expect(find.textContaining('Du bist hier'), findsNothing);
            expect(find.byType(StageList), findsOneWidget);
          }
          if (pictures == null) continue;
          await shoot(tester, '${m.id}-${look.name}$size');
        }
      }
    });
  }

  testWidgets('rundum', (tester) async {
    for (final id in const ['watzmann', 'brocken', 'jenner', 'schafberg']) {
      final m = _named(id);
      await show(tester, m, partWay(m), still: true);
      for (var side = 1; side < 8; side++) {
        await tester.tap(find.text('Drehen'));
        await tester.pump(const Duration(milliseconds: 160));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        if (pictures != null) await shoot(tester, 'rundum-$id-$side');
      }
      turning(tester).by(math.pi / 4, .1);
      await tester.pump(const Duration(milliseconds: 160));
      await tester.pumpAndSettle();
      if (pictures != null) await shoot(tester, 'rundum-$id-8');
    }
  });

  testWidgets('wie oft unter dem Bild die Liste steht', (tester) async {
    for (final (width, scale) in const [(412.0, 1.0), (360.0, 1.0), (360.0, 1.3)]) {
      final listed = <String, int>{};
      for (final m in _mountains) {
        for (var tenth = 0; tenth <= 10; tenth++) {
          final low = m.stages.first.height;
          await show(tester, m, low + (m.top - low) * tenth ~/ 10, width: width, scale: scale, still: true);
          if (find.byType(StageList).evaluate().isNotEmpty) listed[m.id] = (listed[m.id] ?? 0) + 1;
        }
      }
      debugPrint('${width.round()} dp, Schrift $scale: Liste in $listed von je 11 Höhen');
      expect(listed.values.fold(0, (sum, n) => sum + n), lessThan(_mountains.length * (scale == 1 ? 2 : 5)));
    }
  });

  testWidgets('neue Höhenmeter: der Punkt geht einmal hinauf, bei reduzierter Bewegung nicht', (tester) async {
    final m = _named('watzmann');
    await show(tester, m, 900);
    expect(tester.hasRunningAnimations, isFalse);
    ScenePainter land() => tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((paint) => paint.painter)
        .whereType<ScenePainter>()
        .single;
    final before = land();
    await show(tester, m, 1100);
    expect(tester.hasRunningAnimations, isTrue);
    // das Gelände bleibt dabei stehen
    expect(land().shouldRepaint(before), isFalse);
    await tester.pump(const Duration(milliseconds: 601));
    await tester.pump();
    expect(tester.hasRunningAnimations, isFalse);
    await show(tester, m, 1300, still: true);
    expect(tester.hasRunningAnimations, isFalse);
  });

  // zeichnet nur auf, was gemalt würde; last ist die Mitte des größten Punkts
  _Circles trailOf(WidgetTester tester) {
    final trail = find.byWidgetPredicate((w) => w is CustomPaint && '${w.painter.runtimeType}' == '_TrailPainter');
    final spy = _Circles();
    tester.widget<CustomPaint>(trail).painter!.paint(spy, tester.getSize(trail));
    return spy;
  }

  Offset ownDotOf(WidgetTester tester) => trailOf(tester).last;

  testWidgets('mit Lücke reicht der Weg vom Tal bis zum eigenen Punkt und weiter zum Gipfel', (tester) async {
    for (final id in const ['eiger', 'toedi', 'piz_bernina', 'k2']) {
      final m = _named(id);
      for (final height in [..._heights(m).skip(1), partWay(m)]) {
        await show(tester, m, height, still: true);
        final [ahead, _, walked, _] = trailOf(tester).paths;
        expect(walked.height, greaterThan(0), reason: '$id, $height');
        if (height < m.top) expect(ahead.height, greaterThan(0), reason: '$id, $height');
      }
    }
  });

  double fade(WidgetTester tester) => tester
      .widget<AnimatedOpacity>(find.descendant(of: find.byType(PeakView), matching: find.byType(AnimatedOpacity)))
      .opacity;

  testWidgets('drehen: Punkt und Weg laufen mit, die Schilder kommen im Stand wieder', (tester) async {
    final m = _named('watzmann');
    final relief = reliefs[m.id]!;
    await show(tester, m, 1446);
    final card = tester.getRect(find.byType(SectionCard));
    final (from, sign) = (ownDotOf(tester), tester.getRect(find.text('Gipfel, 2713\u00a0m')));
    final finger = await tester.startGesture(tester.getCenter(find.byType(TurnView)));
    await finger.moveBy(const Offset(30, 0));
    await finger.moveBy(const Offset(100, 0));
    await tester.pump();
    final at = turning(tester);
    expect(at.turn, isNot(0));
    expect(ownDotOf(tester), isNot(from));
    final (x, y) = at.value.spot(relief.point(relief.spotAt(1446)));
    expect(ownDotOf(tester), within(distance: .01, from: Offset(x, y)));
    expect(fade(tester), 0);

    // auch wenn der Finger liegen bleibt
    await tester.pump(const Duration(milliseconds: 160));
    expect(fade(tester), 1);
    await finger.moveBy(const Offset(0, 400));
    expect(at.tilt, closeTo(relief.tilt + .1, .001));
    await finger.moveBy(const Offset(0, -900));
    expect(at.tilt, relief.tilt);
    await finger.up();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 160));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byType(SectionCard)), card);

    await tester.tap(find.text('Zurückdrehen'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 160));
    await tester.pumpAndSettle();
    expect((ownDotOf(tester) - from).distance, lessThan(.01));
    expect(tester.getRect(find.text('Gipfel, 2713\u00a0m')), sign);
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('senkrecht über dem Berg scrollt die Seite', (tester) async {
    await show(tester, _named('watzmann'), 1446, tall: 300);
    await tester.dragFrom(tester.getCenter(find.byType(TurnView)), const Offset(10, -120));
    await tester.pumpAndSettle();
    expect(tester.state<ScrollableState>(find.byType(Scrollable)).position.pixels, greaterThan(60));
    expect(turning(tester).turn, 0);
  });

  testWidgets('mitten im Drehen geschlossen: nichts läuft weiter', (tester) async {
    await show(tester, _named('watzmann'), 1446);
    await tester.fling(find.byType(TurnView), const Offset(-120, 0), 2000);
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('TalkBack: ein Satz fürs Bild, danach die Etappen vom Gipfel abwärts', (tester) async {
    final semantics = tester.ensureSemantics();
    await show(tester, _named('watzmann'), 1446);
    Iterable<String> read() => tester.semantics.simulatedAccessibilityTraversal().map((node) => node.label);
    const stages = ['Gipfel\n2713\u00a0m', 'Watzmannhaus\n1930\u00a0m', 'Ramsau\n670\u00a0m, erreicht'];
    const said = 'Watzmann. Du bist auf 1446\u00a0m, zwischen Ramsau und Watzmannhaus.';
    expect(read(), ['Watzmann', '$said Von Norden gesehen.', ...stages, peakNote, 'Drehen']);
    await tester.tap(find.text('Drehen'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 160));
    await tester.pumpAndSettle();
    expect(tester.takeAnnouncements().map((a) => a.message), ['Von Nordwesten gesehen.']);
    expect(read(), ['Watzmann', '$said Von Nordwesten gesehen.', ...stages, peakNote, 'Drehen', 'Zurückdrehen']);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    semantics.dispose();
  });

  test('Aufwand je Bild', () {
    for (final id in const ['watzmann', 'fichtelberg', 'benediktenwand']) {
      final relief = reliefs[id]!;
      final (pen, land, sight) = (Pen(), <int>[], <int>[]);
      var most = 0;
      for (var i = 0; i < 400; i++) {
        final watch = Stopwatch()..start();
        final PeakSight(:eye) = PeakSight(relief, width: 380, head: 38, turn: i * .0317);
        final aimed = watch.elapsedMicroseconds;
        pen.clear();
        relief.light.draw(eye, pen);
        if (i >= 100) {
          sight.add(aimed);
          land.add(watch.elapsedMicroseconds - aimed);
        }
        most = math.max(most, pen.corners ~/ 3);
      }
      expect(most, lessThan(35000));
      land.sort();
      sight.sort();
      final watch = Stopwatch()..start();
      readRelief(_file(_named(id)), _heights(_named(id)));
      debugPrint(
        '$id: Gelände Mitte ${land[150]} µs, 95 % ${land[285]} µs, Blick und Weg ${sight[150]} µs, '
        'höchstens $most Dreiecke, gelesen in ${watch.elapsedMilliseconds} ms',
      );
    }
  });
}
