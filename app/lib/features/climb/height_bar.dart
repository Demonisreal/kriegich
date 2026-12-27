import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import '../shell/section_card.dart' show roomForSymbol;
import 'climb.dart';

const _least = 200.0;
const _most = 300.0;
// so weit müssen zwei Etappen auseinanderliegen, damit ihre zwei Zeilen Platz haben
const _apart = 44.0;
const _end = 20.0;
const _scale = 58.0;
const _gap = 14.0;

// senkrecht und maßstäblich nach Höhe; mit großer Schrift eine Liste
class HeightBar extends StatelessWidget {
  const HeightBar({super.key, required this.mountain, required this.height});

  final Mountain mountain;
  final int height;

  static double _tall(Mountain m) {
    final heights = [for (final s in m.stages) s.height];
    final closest = [for (var i = 1; i < heights.length; i++) heights[i] - heights[i - 1]].reduce(math.min);
    return ((heights.last - heights.first) * _apart / closest + 2 * _end).clamp(_least, _most);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final down = [...mountain.stages.reversed];
    if (!roomForSymbol(context)) return StageList(mountain: mountain, height: height);
    double scaled(double width) => withText(context, width);
    final low = mountain.stages.first.height;
    double up(int at) => (at - low) / (mountain.top - low);
    return SizedBox(
      height: scaled(_tall(mountain)),
      child: CustomPaint(
        painter: _BarPainter(
          x: scaled(_scale) + _gap,
          end: scaled(_end),
          stages: [for (final s in down) (up(s.height), s.height <= height)],
          now: up(height),
          walked: p.now,
          ahead: p.ring,
          ground: p.chip,
        ),
        child: CustomMultiChildLayout(
          delegate: _Beside(
            x: scaled(_scale),
            end: scaled(_end),
            stages: [for (final s in down) up(s.height)],
            now: up(height),
          ),
          children: [
            for (final (i, s) in down.indexed) LayoutId(id: i, child: _StageLabel(s, height)),
            LayoutId(
              id: 'now',
              // steht schon als Satz darüber
              child: ExcludeSemantics(
                child: Text(
                  metersOf(height),
                  style: type.titleSmall!.copyWith(color: p.ink, fontWeight: FontWeight.w700),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class StageList extends StatelessWidget {
  const StageList({super.key, required this.mountain, required this.height});

  final Mountain mountain;
  final int height;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 12,
    children: [for (final s in mountain.stages.reversed) _StageLabel(s, height)],
  );
}

String stageStand(Stage s, int height) => s.height <= height ? '${metersOf(s.height)}, erreicht' : metersOf(s.height);

class _StageLabel extends StatelessWidget {
  const _StageLabel(this.stage, this.height);

  final Stage stage;
  final int height;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return MergeSemantics(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(stage.name, style: type.titleMedium!.copyWith(height: 1.2)),
          Text(
            stageStand(stage, height),
            style: type.bodySmall!.copyWith(color: Palette.of(context).inkSoft, height: 1.3),
          ),
        ],
      ),
    );
  }
}

double _y(double tall, double end, double up) => tall - end - up * (tall - 2 * end);

class _Beside extends MultiChildLayoutDelegate {
  _Beside({required this.x, required this.end, required this.stages, required this.now});

  final double x;
  final double end;
  final List<double> stages;
  final double now;

  @override
  void performLayout(Size size) {
    final left = x + 2 * _gap;
    var free = 0.0;
    for (final (i, up) in stages.indexed) {
      final box = layoutChild(i, BoxConstraints(maxWidth: size.width - left));
      // liegt eine Hütte dicht unter dem Gipfel, rückt ihr Name ein Stück nach unten
      final top = math.max(free, _y(size.height, end, up) - box.height / 2);
      positionChild(i, Offset(left, top));
      free = top + box.height + 2;
    }
    final box = layoutChild('now', BoxConstraints(maxWidth: x));
    positionChild('now', Offset(x - box.width, _y(size.height, end, now) - box.height / 2));
  }

  @override
  bool shouldRelayout(_Beside old) => old.x != x || old.end != end || old.now != now || !listEquals(old.stages, stages);
}

class _BarPainter extends CustomPainter {
  _BarPainter({
    required this.x,
    required this.end,
    required this.stages,
    required this.now,
    required this.walked,
    required this.ahead,
    required this.ground,
  });

  final double x;
  final double end;
  final List<(double, bool)> stages;
  final double now;
  final Color walked;
  final Color ahead;
  final Color ground;

  @override
  void paint(Canvas canvas, Size size) {
    Offset at(double up) => Offset(x, _y(size.height, end, up));
    void line(double from, double to, Color color, double width) => canvas.drawLine(
      at(from),
      at(to),
      Paint()
        ..color = color
        ..strokeWidth = width
        ..strokeCap = StrokeCap.round,
    );
    line(0, 1, ahead, 2.5);
    line(0, now, walked, 5);
    for (final (up, reached) in stages) {
      canvas.drawCircle(at(up), 7, Paint()..color = reached ? walked : ahead);
      if (!reached) canvas.drawCircle(at(up), 4.5, Paint()..color = ground);
    }
    canvas
      ..drawCircle(at(now), 9.5, Paint()..color = ground)
      ..drawCircle(at(now), 7, Paint()..color = walked);
  }

  @override
  bool shouldRepaint(_BarPainter old) =>
      old.x != x ||
      old.end != end ||
      old.now != now ||
      old.walked != walked ||
      old.ahead != ahead ||
      old.ground != ground ||
      !listEquals(old.stages, stages);
}
