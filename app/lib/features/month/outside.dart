import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/month.dart';
import '../../src/rust/api/walks.dart';
import '../../theme.dart';
import '../../walk/walk.dart';
import '../map/map_painter.dart';

typedef Town = ({StreetNet net, Strokes streets});

// null: keine Straßendatei, dann bleiben die Linien
Future<Town?> readTown(Walker? walker) async {
  try {
    final file = await walker?.streets();
    final net = file == null ? null : await StreetNet.read(file: file);
    return net == null ? null : (net: net, streets: await net.strokes());
  } catch (e) {
    logCause('Straßen nicht gelesen', e);
    return null;
  }
}

Future<Sketch?> monthSketch(MonthLines lines, Town? town) async {
  if (town != null) {
    final known = await town.net.sketch(lines: lines.before);
    final since = await town.net.sketch(lines: [...lines.before, ...lines.shown]);
    final gained = {...?since?.walked}.difference({...?known?.walked});
    if (gained.isNotEmpty) return _pieces(town.streets, gained);
  }
  return sketchAlone(lines: lines.shown);
}

// wie MIN_SIDE in walk_map.rs, sonst füllte ein kurzes Stück das ganze Bild
const _leastSide = 300.0;

Sketch _pieces(Strokes streets, Set<int> which) {
  final xy = <double>[];
  final counts = <int>[];
  var at = 0;
  for (final (i, count) in streets.counts.indexed) {
    final end = at + count * 2;
    if (which.contains(i)) {
      xy.addAll(Float32List.sublistView(streets.xy, at, end));
      counts.add(count);
    }
    at = end;
  }
  final own = Strokes(xy: Float32List.fromList(xy), counts: Uint32List.fromList(counts));
  final edges = wayPath(own).getBounds();
  final frame = Rect.fromCenter(
    center: edges.center,
    width: math.max(edges.width, _leastSide),
    height: math.max(edges.height, _leastSide),
  );
  return Sketch(
    left: frame.left,
    top: frame.top,
    width: frame.width,
    height: frame.height,
    own: own,
    onStreets: false,
    walked: Uint32List(0),
  );
}

class OutsideDrawing extends StatelessWidget {
  const OutsideDrawing(this.lines, {super.key});

  // null, solange noch gerechnet wird
  final WayLines? lines;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return SizedBox(
      width: double.infinity,
      height: boardHeight,
      child: switch (lines) {
        null => null,
        final lines => Semantics(
          container: true,
          image: true,
          label: 'Zeichnung deiner Wege.',
          child: RepaintBoundary(
            child: CustomPaint(
              painter: WaysPainter(lines: lines, zoom: const AlwaysStoppedAnimation(1), been: p.now, open: p.ring),
            ),
          ),
        ),
      },
    );
  }
}
