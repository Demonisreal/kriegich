import 'dart:convert';
import 'dart:io' show zlib;
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;

import '../../data/cause.dart';
import '../scene/relief.dart';
import '../scene/solid.dart';
import 'climb.dart';

// dieselben Töne wie in tools/peaks/preview.py: Wald, Wiese, Fels, Schnee
const _land = [0x7E927C, 0x9FA88F, 0xADABA6, 0xF1F3F3];
const _landDark = [0x43524A, 0x586156, 0x6B6D70, 0xA9B0B6];
const _sun = Vec(-.62, .35, .7);
const _snow = 3;

int _toned(int tone, double by) =>
    0xFF000000 |
    [
      for (final shift in const [16, 8, 0]) math.min(255, ((tone >> shift & 255) * by).round()) << shift,
    ].reduce((a, b) => a | b);

class PeakRelief {
  PeakRelief._({
    required this.way,
    required this.view,
    required this.tilt,
    required this.aim,
    required this.light,
    required this.dark,
    required this.line,
    required this.at,
    required this.gaps,
    required this.stops,
  });

  final String way;

  /// Himmelsrichtung in Grad, aus der man beim Öffnen schaut.
  final double view;
  final double tilt;

  /// Mitte des Geländes, darum dreht es sich.
  final Vec aim;
  final Relief light;
  final Relief dark;
  final List<Vec> line;

  /// Höhe je Wegpunkt, steigt immer.
  final Float64List at;

  /// Hier ist kein Weg eingetragen, je von Höhe bis Höhe.
  final List<(num, num)> gaps;

  /// Je Etappe die Nummer ihres Wegpunkts.
  final List<int> stops;

  /// Stelle auf dem Weg: 12.5 liegt mitten zwischen Punkt 12 und 13.
  double spotAt(double height) {
    var (below, above) = (0, at.length - 1);
    if (height <= at[below]) return 0;
    if (height >= at[above]) return above.toDouble();
    while (above - below > 1) {
      final middle = (below + above) >> 1;
      at[middle] <= height ? below = middle : above = middle;
    }
    return below + (height - at[below]) / (at[above] - at[below]);
  }

  bool pathless(int i) {
    final height = (at[i - 1] + at[i]) / 2;
    return gaps.any((gap) => gap.$1 <= height && height <= gap.$2);
  }

  Vec point(double spot) {
    final i = math.min(spot.floor(), line.length - 2);
    return line[i] + (line[i + 1] - line[i]) * (spot - i);
  }
}

/// [heights] sind die Etappen aus peaks.json. Passt etwas nicht dazu, fliegt ein Fehler.
PeakRelief readRelief(String json, List<int> heights) {
  final file = jsonDecode(json) as Map<String, dynamic>;
  final {
    'way': String way,
    'wide': int wide,
    'high': int high,
    'cell': num cell,
    'row': num row,
    'heights': String packed,
    'cover': String cover,
    'route': Map<String, dynamic> route,
    'stops': List<dynamic> stops,
    'view': num view,
    'tilt': num tilt,
    'lift': num lift,
  } = file;
  void check(bool fine, String what) => fine ? null : throw FormatException(what);

  final steps = Uint8List.fromList(zlib.decode(base64Decode(packed)));
  final kinds = Uint8List.fromList(zlib.decode(base64Decode(cover)));
  check(wide > 1 && high > 1 && steps.length == wide * high * 2, 'Höhen');
  check(kinds.length == wide * high && kinds.every((kind) => kind < _land.length), 'Bewuchs');
  check(cell > 0 && row > 0 && lift > 0 && tilt > 0 && tilt < 60, 'Maße');
  final ground = Float32List(wide * high);
  final bytes = ByteData.sublistView(steps);
  for (var k = 0, height = 0; k < ground.length; k++) {
    if (k % wide == 0) height = 0;
    height = (height + bytes.getUint16(k * 2, Endian.little)) & 0xFFFF;
    ground[k] = height * lift.toDouble();
  }

  Float64List along(String name) => Float64List.fromList([for (final n in route[name] as List) (n as num).toDouble()]);
  final (x, y, z, at) = (along('x'), along('y'), along('z'), along('at'));
  check(at.length > 1 && x.length == at.length && y.length == at.length && z.length == at.length, 'Weg');
  check([for (var i = 1; i < at.length; i++) at[i] > at[i - 1]].every((up) => up), 'Weg fällt');
  final marks = stops.cast<int>();
  check(marks.length == heights.length && marks.first == 0 && marks.last == at.length - 1, 'Etappen');
  check([for (final (i, k) in marks.indexed) at[k] == heights[i]].every((same) => same), 'Etappenhöhen');

  Relief look(List<int> land, {required int wall, required int edge}) => Relief(
    wide: wide,
    high: high,
    cell: cell.toDouble(),
    row: row.toDouble(),
    heights: ground,
    floor: ground.reduce(math.min) - .012 * cell * wide,
    edge: edge,
    ink: (a, b, c, out) {
      final sun = math.max(out.dot(_sun), 0);
      int tone(int k) => _toned(land[kinds[k]], kinds[k] == _snow ? .86 + .18 * sun : .62 + .52 * sun);
      final three = [tone(a), tone(b), tone(c)];
      int mean(int shift) => three.fold(0, (sum, ink) => sum + (ink >> shift & 255)) ~/ 3 << shift;
      return 0xFF000000 | mean(16) | mean(8) | mean(0);
    },
    wall: (out) => _toned(wall, .95 + .1 * out.dot(_sun)),
  );

  return PeakRelief._(
    way: way,
    view: view.toDouble(),
    tilt: tilt * math.pi / 180,
    aim: Vec(wide * cell / 2, (high - 1) * row / 2, ground.fold(0.0, (sum, z) => sum + z) / ground.length),
    light: look(_land, wall: 0xD6D4CF, edge: 0xFF47534B),
    dark: look(_landDark, wall: 0x2D2F33, edge: 0xFF14181A),
    line: [for (var i = 0; i < at.length; i++) Vec(x[i], y[i], z[i] * lift)],
    at: at,
    gaps: [for (final [num from, num to] in file['gaps'] as List? ?? const []) (from, to)],
    stops: marks,
  );
}

/// null, wenn es zu diesem Berg noch kein Gelände gibt oder die Datei kaputt ist.
Future<PeakRelief?> loadRelief(Mountain m) async {
  try {
    final json = await rootBundle.loadString('assets/peaks/relief-${m.id}.json', cache: false);
    final heights = [for (final s in m.stages) s.height];
    return await Isolate.run(() => readRelief(json, heights));
  } catch (e) {
    logCause('Gelände nicht geladen', e);
    return null;
  }
}
