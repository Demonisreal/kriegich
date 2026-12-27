import 'dart:math' as math;
import 'dart:ui' show Offset, Rect, Size;

import '../scene/eye.dart';
import '../scene/relief.dart';
import 'peak_relief.dart';

const _side = 8.0;
const _foot = 8.0;

const ownDot = 7.0;
const ownRim = 9.5;
const stageDot = 3.25;
const stageRim = 4.75;

enum Piece { open, hidden, pathless }

// Kamera auf den Berg, dazu der Weg im Bild und welche seiner Stücke verdeckt sind oder fehlen
class PeakSight {
  // head ist der Platz über dem Berg, den das Schild am Gipfel braucht
  factory PeakSight(PeakRelief peak, {required double width, required double head, double turn = 0, double? tilt}) {
    final land = peak.light;
    Eye eye(double turn, double tilt, {double lens = 1, double width = 0, double height = 0, double middle = 0}) => Eye(
      turn: turn,
      tilt: tilt,
      far: 3.6 * math.max(land.wide * land.cell, land.back),
      aim: peak.aim,
      lens: lens,
      width: width,
      height: height,
      middle: middle,
    );
    tilt ??= peak.tilt;
    final front = land.reach(eye(0, peak.tilt));
    final seen = turn == 0 && tilt == peak.tilt ? front : land.reach(eye(turn, tilt));
    double fill(double left, double right) => (width / 2 - _side) / math.max(-left, right);
    // die Bildhöhe kommt immer vom ersten Blick, sonst rutscht beim Drehen die Seite
    final tall = (front.bottom - front.top) * fill(front.left, front.right);
    final lens = math.min(fill(seen.left, seen.right), tall / (seen.bottom - seen.top));
    final height = head + tall + _foot;
    final middle = height - _foot - seen.bottom * lens;
    return PeakSight._(peak, eye(turn, tilt, lens: lens, width: width, height: height, middle: middle));
  }

  PeakSight._(this.peak, this.eye)
    : pieces = [
        for (var i = 1; i < peak.line.length; i++)
          peak.pathless(i)
              ? Piece.pathless
              : peak.light.hides((peak.line[i - 1] + peak.line[i]) * .5, eye.at)
              ? Piece.hidden
              : Piece.open,
      ] {
    way = [for (var i = 0; i < peak.line.length; i++) at(i.toDouble())];
  }

  final PeakRelief peak;
  final Eye eye;
  final List<Piece> pieces;
  late final List<Offset> way;

  Size get size => Size(eye.width, eye.height);

  Offset at(double spot) {
    final (x, y) = eye.spot(peak.point(spot));
    return Offset(x, y);
  }

  // Je Punkt ein Platz für sein Schild, der Gipfel zuerst; null, wo keiner frei ist
  List<Rect?> place(List<({Offset at, Size sign, bool own})> marks) {
    final spots = [for (var i = 0; i < marks.length; i++) _spots(marks, i)];
    final now = <Rect?>[];
    var best = <Rect?>[for (final _ in marks) null];
    var least = double.infinity;
    // alle zusammen, sonst nimmt das erste Schild dem nächsten den einzigen Platz
    void lay(double cost) {
      if (cost >= least) return;
      if (now.length == marks.length) {
        best = [...now];
        least = cost;
        return;
      }
      final i = now.length;
      for (final (box, extra) in spots[i]) {
        if (now.any((there) => there != null && there.inflate(3).overlaps(box))) continue;
        now.add(box);
        lay(cost + extra);
        now.removeLast();
      }
      now.add(null);
      // die eigene Höhe steht auch über dem Bild, sie fällt zuerst weg
      lay(cost + (marks[i].own ? 500 : 1000));
      now.removeLast();
    }

    lay(0);
    return best;
  }

  // Plätze um den Punkt, dazu, wie sehr sie stören; der erste ist der liebste
  List<(Rect, double)> _spots(List<({Offset at, Size sign, bool own})> marks, int i) {
    final (:at, :sign, :own) = marks[i];
    final Size(width: w, height: h) = sign;
    final near = own ? 14.0 : 9.0;
    final spots = <(Rect, double)>[];
    for (final (gap, far) in [(near, 0), (near + 12, 8)]) {
      final aslant = gap * .6;
      for (final (rank, corner) in [
        if (i == 0) Offset(-w / 2, -h - gap),
        Offset(gap, -h / 2),
        Offset(-gap - w, -h / 2),
        Offset(aslant, -h - aslant),
        Offset(-aslant - w, -h - aslant),
        Offset(aslant, aslant),
        Offset(-aslant - w, aslant),
        if (i > 0) Offset(-w / 2, -h - gap),
        Offset(-w / 2, gap),
      ].indexed) {
        final to = at + corner;
        final box = Offset(to.dx.clamp(4, math.max(4, eye.width - 4 - w)), to.dy) & sign;
        if (box.top < 2 || box.bottom > eye.height - 2 || box.right > eye.width - 4) continue;
        if (marks.any((m) => _apart(box, m.at) < (m.own ? ownRim : stageRim) + 1)) continue;
        // sonst hielte man es für das Schild des Nachbarn
        final away = _apart(box, at) - .5;
        if (marks.any((m) => _apart(box, m.at) < away)) continue;
        spots.add((box, way.where(box.contains).length + far + rank * .1));
      }
    }
    return spots..sort((a, b) => a.$2.compareTo(b.$2));
  }
}

double _apart(Rect box, Offset at) =>
    (at - Offset(at.dx.clamp(box.left, box.right), at.dy.clamp(box.top, box.bottom))).distance;
