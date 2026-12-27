import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show PointMode;

import 'package:flutter/semantics.dart' show OrdinalSortKey;
import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import '../scene/pen.dart' show Drawn;
import '../scene/turn_view.dart';
import '../shell/section_card.dart' show roomForSymbol;
import 'climb.dart';
import 'height_bar.dart' show StageList, stageStand;
import 'peak_relief.dart';
import 'peak_sight.dart';

const peakNote = 'Zum Anschauen, nicht zum Wandern.';
const gapNote = 'Wo es gestrichelt ist, gibt es keinen eingezeichneten Weg.';

const _winds = ['Norden', 'Nordosten', 'Osten', 'Südosten', 'Süden', 'Südwesten', 'Westen', 'Nordwesten'];

String peakFrom(double from) => 'Von ${_winds[(from / 45).round() % 8]} gesehen.';

// ohne Artikel, der steht nicht in den Bergdaten
String peakSpoken(Mountain m, int height) {
  final below = m.stages.lastWhere((s) => s.height <= height);
  final where = height >= m.top
      ? 'am Gipfel'
      : below.height < height
      ? 'zwischen ${below.name} und ${nextStage(m, height)!.name}'
      : below.at ?? 'in ${below.name}';
  return '${m.name}. Du bist auf ${metersOf(height)}, $where.';
}

// der Berg mit dem Weg darauf, so breit wie die Karte
class PeakView extends StatefulWidget {
  const PeakView({super.key, required this.mountain, required this.relief, required this.height});

  final Mountain mountain;
  final PeakRelief relief;
  final int height;

  @override
  State<PeakView> createState() => _PeakViewState();
}

class _PeakViewState extends State<PeakView> with TickerProviderStateMixin {
  static const _pad = EdgeInsets.symmetric(horizontal: 7, vertical: 3);
  // SectionCard rückt ihren Inhalt so weit ein
  static const _inset = 16.0;

  late final _walk = AnimationController(vsync: this, duration: const Duration(milliseconds: 600), value: 1);
  late final Tween<double> _leg;
  late final _height = _walk.drive(_leg.chain(CurveTween(curve: easeOutStrong)));

  late final _turning = Turning(
    vsync: this,
    eyeAt: (turn, tilt) => _sightFrom(turn, tilt).eye,
    words: (side) => peakFrom(widget.relief.view - side * 45),
    level: widget.relief.tilt,
    // flacher verschwände der Weg hinter dem Gelände, steiler schrumpft der Berg
    low: widget.relief.tilt,
    high: widget.relief.tilt + .1,
  );
  late final _day = <Drawn>[widget.relief.light];
  late final _night = <Drawn>[widget.relief.dark];

  var _frame = (0.0, 0.0);
  PeakSight? _sight;
  var _from = (0.0, 0.0);

  // beim Drehen sprängen die Schilder von Platz zu Platz, darum kommen sie erst im Stand wieder
  final _resting = ValueNotifier(true);
  Timer? _rest;

  @override
  void initState() {
    super.initState();
    _leg = Tween(begin: widget.height.toDouble(), end: widget.height.toDouble());
    _turning.addListener(_moved);
  }

  @override
  void didUpdateWidget(PeakView old) {
    super.didUpdateWidget(old);
    if (old.height == widget.height) return;
    _leg
      ..begin = _height.value
      ..end = widget.height.toDouble();
    widget.height > old.height && !MediaQuery.disableAnimationsOf(context) ? _walk.forward(from: 0) : _walk.value = 1;
  }

  @override
  void dispose() {
    _rest?.cancel();
    _resting.dispose();
    _turning.dispose();
    _walk.dispose();
    super.dispose();
  }

  void _moved() {
    _resting.value = false;
    _rest?.cancel();
    _rest = Timer(const Duration(milliseconds: 150), () => _resting.value = true);
  }

  // Gelände, Weg und Schilder fragen im selben Bild nach demselben Blick
  PeakSight _sightFrom(double turn, double tilt) {
    final from = (turn, tilt);
    if (_sight case final sight? when _from == from) return sight;
    _from = from;
    return _sight = PeakSight(widget.relief, width: _frame.$1, head: _frame.$2, turn: turn, tilt: tilt);
  }

  Size _signSize(BuildContext context, String words, TextStyle style) {
    final line = TextPainter(
      text: TextSpan(text: words, style: style),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final size = _pad.inflateSize(line.size);
    line.dispose();
    return Size(size.width.ceilToDouble(), size.height.ceilToDouble());
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final still = MediaQuery.disableAnimationsOf(context);
    final PeakView(:mountain, :relief, :height) = widget;
    final style = type.labelSmall!.copyWith(height: 1.3);
    final own = (words: 'Du bist hier, ${metersOf(height)}', spot: relief.spotAt(height.toDouble()), own: true);
    final stages = [
      for (final (i, s) in mountain.stages.indexed)
        (words: '${s.name}, ${metersOf(s.height)}', spot: relief.stops[i].toDouble(), own: false),
    ];
    final marks = [stages.last, own, ...stages.reversed.skip(1)];
    final named = roomForSymbol(context);
    final sizes = [for (final m in marks) _signSize(context, m.words, style)];
    List<Rect?> place(PeakSight sight) =>
        sight.place([for (final (i, m) in marks.indexed) (at: sight.at(m.spot), sign: sizes[i], own: m.own)]);

    return LayoutBuilder(
      builder: (context, box) {
        final frame = (box.maxWidth + 2 * _inset, named ? sizes.first.height + 14 : 8.0);
        if (frame != _frame) {
          _frame = frame;
          _sight = null;
        }
        // nach dem ersten Blick entschieden, sonst käme und ginge die Liste beim Drehen
        final front = PeakSight(relief, width: frame.$1, head: frame.$2);
        final listed =
            !named || [for (final (i, sign) in place(front).indexed) sign == null && !marks[i].own].contains(true);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              height: front.size.height,
              child: OverflowBox(
                minWidth: frame.$1,
                maxWidth: frame.$1,
                child: TurnView(
                  turning: _turning,
                  scene: dark ? _night : _day,
                  sky: p.chip,
                  label: peakSpoken(mountain, height),
                  over: Stack(
                    fit: StackFit.expand,
                    children: [
                      RepaintBoundary(
                        child: ListenableBuilder(
                          listenable: _turning,
                          builder: (context, _) => CustomPaint(
                            painter: _TrailPainter(
                              sight: _sightFrom(_turning.turn, _turning.tilt),
                              height: _height,
                              walked: p.now,
                              ahead: dark ? const Color(0xFFE4E4E8) : const Color(0xFF3C4046),
                              ground: p.ground,
                            ),
                          ),
                        ),
                      ),
                      ValueListenableBuilder(
                        valueListenable: _resting,
                        builder: (context, resting, _) {
                          final sight = _sightFrom(_turning.turn, _turning.tilt);
                          return Stack(
                            children: [
                              if (named)
                                AnimatedOpacity(
                                  opacity: resting ? 1 : 0,
                                  duration: Duration(milliseconds: resting && !still ? 150 : 0),
                                  child: Stack(
                                    children: [
                                      for (final (i, sign) in place(sight).indexed)
                                        if (sign != null)
                                          Positioned.fromRect(
                                            rect: sign,
                                            child: _Sign(marks[i].words, style: style, pad: _pad),
                                          ),
                                    ],
                                  ),
                                ),
                              if (!listed)
                                for (final (i, s) in mountain.stages.indexed)
                                  Positioned.fromRect(
                                    rect: Rect.fromCircle(center: sight.at(stages[i].spot), radius: 20),
                                    child: Semantics(
                                      container: true,
                                      sortKey: OrdinalSortKey(mountain.stages.length - i.toDouble()),
                                      label: '${s.name}\n${stageStand(s, height)}',
                                    ),
                                  ),
                            ],
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ),
            for (final note in [peakNote, if (relief.gaps.isNotEmpty) gapNote])
              Text(note, style: type.bodySmall!.copyWith(color: p.inkSoft)),
            Transform.translate(offset: Offset(named ? -12 : -8, 0), child: TurnButtons(_turning)),
            if (listed) StageList(mountain: mountain, height: height),
          ],
        );
      },
    );
  }
}

class _Sign extends StatelessWidget {
  const _Sign(this.words, {required this.style, required this.pad});

  final String words;
  final TextStyle style;
  final EdgeInsets pad;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: DecoratedBox(
      decoration: BoxDecoration(color: Palette.of(context).ground, borderRadius: BorderRadius.circular(6)),
      child: Padding(
        padding: pad,
        child: Text(words, style: style, softWrap: false),
      ),
    ),
  );
}

class _TrailPainter extends CustomPainter {
  _TrailPainter({
    required this.sight,
    required this.height,
    required this.walked,
    required this.ahead,
    required this.ground,
  }) : super(repaint: height);

  final PeakSight sight;
  final Animation<double> height;
  final Color walked;
  final Color ahead;
  final Color ground;

  @override
  void paint(Canvas canvas, Size size) {
    final PeakSight(:peak, :way, :pieces) = sight;
    final spot = peak.spotAt(height.value);
    final here = sight.at(spot);
    final last = math.min(spot.floor(), pieces.length - 1);

    // sichtbare Stücke als Linie, verdeckte als Punkte alle 4, weglose als Striche alle 10
    (Path, List<Offset>) trace(List<Offset> points, int first) {
      final path = Path();
      final dots = <Offset>[];
      var gone = 0.0;
      var drawn = false;
      for (var i = 1; i < points.length; i++) {
        final (a, b) = (points[i - 1], points[i]);
        final piece = pieces[first + i - 1];
        if (piece == Piece.open) {
          if (!drawn) path.moveTo(a.dx, a.dy);
          path.lineTo(b.dx, b.dy);
          drawn = true;
          continue;
        }
        drawn = false;
        final long = (b - a).distance;
        if (long == 0) continue;
        if (piece == Piece.pathless) {
          for (var at = -(gone % 10); at < long; at += 10) {
            if (at + 4 <= 0) continue;
            final (from, to) = (
              Offset.lerp(a, b, math.max(at, 0) / long)!,
              Offset.lerp(a, b, math.min(at + 4, long) / long)!,
            );
            path
              ..moveTo(from.dx, from.dy)
              ..lineTo(to.dx, to.dy);
          }
          gone += long;
          continue;
        }
        for (var at = 4 - gone % 4; at <= long; at += 4) {
          dots.add(Offset.lerp(a, b, at / long)!);
        }
        gone += long;
      }
      return (path, dots);
    }

    final done = trace([...way.take(last + 1), here], 0);
    final rest = trace([here, ...way.skip(last + 1)], last);
    Paint line(Color color, double width) => Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas
      ..drawPath(rest.$1, line(ground, 3.5))
      ..drawPath(rest.$1, line(ahead, 1.75))
      ..drawPath(done.$1, line(ground, 5.5))
      ..drawPath(done.$1, line(walked, 3.5))
      ..drawPoints(PointMode.points, rest.$2, line(ahead, 1.5))
      ..drawPoints(PointMode.points, done.$2, line(walked, 2));
    void dot(Offset at, double r, Color color) => canvas.drawCircle(at, r, Paint()..color = color);
    for (final k in peak.stops) {
      dot(way[k], stageRim, ground);
      dot(way[k], stageDot, ahead);
      if (peak.at[k] > height.value) dot(way[k], stageDot - 1.5, ground);
    }
    dot(here, ownRim, ground);
    dot(here, ownDot, walked);
  }

  @override
  bool shouldRepaint(_TrailPainter old) =>
      old.sight != sight || old.walked != walked || old.ahead != ahead || old.ground != ground;
}
