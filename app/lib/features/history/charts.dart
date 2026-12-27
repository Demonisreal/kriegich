import 'package:flutter/foundation.dart' show listEquals, setEquals;
import 'package:material_ui/material_ui.dart';

import '../../src/rust/api/pulse.dart' show pulseScale;
import '../../theme.dart';
import '../shell/section_card.dart' show roomForSymbol;
import '../tasks/labels.dart' show shortDay;
import '../today/today.dart';
import 'evening_check.dart';

// Palette.line ginge auf der grauen Karte unter
Color _guide(Palette p) => p.ring.withValues(alpha: 0.35);

// Stimmung und Antrieb je Tag oder Woche, 1 unten bis 5 oben; ein Platz ohne Wert unterbricht die Linie
class MoodChart extends StatelessWidget {
  const MoodChart({
    super.key,
    required this.first,
    required this.last,
    required this.mood,
    required this.drive,
    this.marks = const [],
  });

  final String first;
  final String last;
  final List<double?> mood;
  final List<double?> drive;
  // Plätze in mood mit einer senkrechten Linie
  final List<int> marks;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final small = Theme.of(context).textTheme.bodySmall!.copyWith(color: p.inkSoft);
    return ExcludeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(moodWords.last, style: small),
          const SizedBox(height: 6),
          SizedBox(
            height: 120,
            child: CustomPaint(
              painter: _Lines(mood: mood, drive: drive, marks: marks, ink: p.ink, soft: p.inkSoft, line: _guide(p)),
            ),
          ),
          const SizedBox(height: 6),
          Text(moodWords.first, style: small),
          const SizedBox(height: 4),
          _Ends(first: first, last: last),
        ],
      ),
    );
  }
}

// Puls auf fester Höhe, sonst sähen fünf Schläge Unterschied wie ein Berg aus; ends steht links und rechts darunter
class PulseChart extends StatelessWidget {
  const PulseChart({super.key, required this.awake, this.asleep = const [], required this.ends});

  final List<int?> awake;
  final List<int?> asleep;
  final (String, String) ends;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final small = Theme.of(context).textTheme.bodySmall!.copyWith(color: p.inkSoft);
    final (left, right) = ends;
    final scale = pulseScale();
    List<double?> heights(List<int?> beats) => [for (final b in beats) b?.toDouble()];
    return ExcludeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('schneller', style: small),
          const SizedBox(height: 6),
          SizedBox(
            height: 120,
            child: CustomPaint(
              painter: _Lines(
                mood: heights(awake),
                drive: heights(asleep),
                marks: const [],
                low: scale.low,
                high: scale.high,
                guides: 4,
                ink: p.ink,
                soft: p.inkSoft,
                line: _guide(p),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text('langsamer', style: small),
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(child: Text(left, style: small)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(right, textAlign: TextAlign.end, style: small),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class Bars extends StatelessWidget {
  const Bars({
    super.key,
    required this.first,
    required this.last,
    required this.values,
    this.open = const {},
    this.goal,
    this.height = 96,
  });

  // erster und letzter Tag des Zeitraums, für die Beschriftung darunter
  final String first;
  final String last;
  // null ist eine Lücke, etwa eine Woche ohne Eintrag
  final List<int?> values;
  // Plätze in values, an denen etwas fehlt
  final Set<int> open;
  final int? goal;
  final double height;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return ExcludeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: height,
            child: CustomPaint(
              painter: _Bars(
                values,
                open: open,
                goal: goal,
                bar: p.ink,
                soft: p.inkSoft,
                ground: p.chip,
                line: _guide(p),
              ),
            ),
          ),
          const SizedBox(height: 4),
          _Ends(first: first, last: last),
        ],
      ),
    );
  }
}

enum ChartMark { goal, open }

// erklärt, was in den Balken anders aussieht als sonst
class ChartKey extends StatelessWidget {
  const ChartKey(this.mark, this.text, {super.key});

  final ChartMark mark;
  final String text;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final small = Theme.of(context).textTheme.bodySmall!.copyWith(color: p.inkSoft);
    final line = MediaQuery.textScalerOf(context).scale(small.fontSize!) * small.height!;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 16,
            height: line,
            child: Center(
              child: switch (mark) {
                ChartMark.goal => Container(width: 16, height: 2, color: p.inkSoft),
                ChartMark.open => Container(
                  width: 10,
                  height: 12,
                  decoration: BoxDecoration(border: Border.all(color: p.ink, width: 1.5)),
                ),
              },
            ),
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: small)),
        ],
      ),
    );
  }
}

// einzelne Werte an ihrem Tag, ohne Skala; labels schreibt je Punkt Tag und Wert darunter
class PointChart extends StatelessWidget {
  const PointChart({
    super.key,
    required this.min,
    required this.max,
    required this.points,
    required this.first,
    required this.last,
    this.labels,
  });

  final double min;
  final double max;
  final List<({String day, double value})> points;
  final String first;
  final String last;
  final List<String>? labels;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final span = _daysTo(last);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ExcludeSemantics(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: 96,
                child: CustomPaint(
                  painter: _Points(
                    [
                      for (final q in points)
                        Offset(span == 0 ? 0.5 : _daysTo(q.day) / span, (max - q.value) / (max - min)),
                    ],
                    ink: p.ink,
                    line: _guide(p),
                  ),
                ),
              ),
              const SizedBox(height: 4),
              _Ends(first: first, last: last),
            ],
          ),
        ),
        // unter den Punkten selbst lägen die Zahlen ab etwa sechs übereinander
        if (labels case final texts?) ...[
          const SizedBox(height: 8),
          for (final (i, q) in points.indexed.toList().reversed)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text(
                '${dayAndMonth(q.day)} · ${texts[i]}',
                style: type.bodyMedium!.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
              ),
            ),
        ],
      ],
    );
  }

  int _daysTo(String day) => DateTime.parse('${day}T00:00:00Z').difference(DateTime.parse('${first}T00:00:00Z')).inDays;
}

// „24. November“ bräche bei großer Schrift um
String Function(String day) endName(BuildContext context) => roomForSymbol(context) ? dayAndMonth : shortDay;

class _Ends extends StatelessWidget {
  const _Ends({required this.first, required this.last});

  final String first;
  final String last;

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft);
    final named = endName(context);
    return Row(
      children: [
        Expanded(child: Text(named(first), style: small)),
        if (last != first) ...[
          const SizedBox(width: 8),
          Expanded(
            child: Text(named(last), textAlign: TextAlign.end, style: small),
          ),
        ],
      ],
    );
  }
}

class _Lines extends CustomPainter {
  _Lines({
    required this.mood,
    required this.drive,
    required this.marks,
    this.low = 1,
    this.high = 5,
    this.guides = 5,
    required this.ink,
    required this.soft,
    required this.line,
  });

  final List<double?> mood;
  final List<double?> drive;
  final List<int> marks;
  final int low;
  final int high;
  final int guides;
  final Color ink;
  final Color soft;
  final Color line;

  @override
  void paint(Canvas canvas, Size size) {
    const pad = 4.0;
    final guide = Paint()
      ..color = line
      ..strokeWidth = 1;
    for (var i = 0; i < guides; i++) {
      final y = _y(low + (high - low) * i / (guides - 1), size.height, pad);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), guide);
    }
    final mark = Paint()
      ..color = soft
      ..strokeWidth = 1;
    for (final i in marks) {
      final x = _x(i, mood.length, size.width);
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), mark);
    }
    final dense = mood.length > 31;
    _series(canvas, size, drive, soft, width: dense ? 1 : 1.5, dot: dense ? 1.5 : 2.5);
    _series(canvas, size, mood, ink, width: dense ? 1.75 : 2.5, dot: dense ? 2 : 4);
  }

  double _y(num v, double h, double pad) => pad + (high - v) / (high - low) * (h - 2 * pad);

  // Mitte des Tagesplatzes, wie bei den Balken
  double _x(int i, int n, double w) => (i + 0.5) * w / n;

  void _series(
    Canvas canvas,
    Size size,
    List<double?> values,
    Color color, {
    required double width,
    required double dot,
  }) {
    final stroke = Paint()
      ..color = color
      ..strokeWidth = width
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    final fill = Paint()..color = color;
    final path = Path();
    var open = false;
    for (final (i, v) in values.indexed) {
      if (v == null) {
        open = false;
        continue;
      }
      final at = Offset(_x(i, values.length, size.width), _y(v, size.height, 4));
      open ? path.lineTo(at.dx, at.dy) : path.moveTo(at.dx, at.dy);
      open = true;
      canvas.drawCircle(at, dot, fill);
    }
    canvas.drawPath(path, stroke);
  }

  @override
  bool shouldRepaint(_Lines old) =>
      !listEquals(old.mood, mood) ||
      !listEquals(old.drive, drive) ||
      !listEquals(old.marks, marks) ||
      old.ink != ink ||
      old.soft != soft ||
      old.line != line;
}

// at in Anteilen der Fläche, von links oben
class _Points extends CustomPainter {
  _Points(this.at, {required this.ink, required this.line});

  final List<Offset> at;
  final Color ink;
  final Color line;

  @override
  void paint(Canvas canvas, Size size) {
    const pad = 4.0;
    final guide = Paint()
      ..color = line
      ..strokeWidth = 1;
    for (final y in [pad, size.height - pad]) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), guide);
    }
    final spots = [
      for (final o in at) Offset(pad + o.dx * (size.width - 2 * pad), pad + o.dy * (size.height - 2 * pad)),
    ];
    final dense = spots.length > 31;
    final fill = Paint()..color = ink;
    for (final s in spots) {
      canvas.drawCircle(s, dense ? 2 : 4, fill);
    }
    canvas.drawPath(
      Path()..addPolygon(spots, false),
      Paint()
        ..color = ink
        ..strokeWidth = dense ? 1.75 : 2.5
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_Points old) => !listEquals(old.at, at) || old.ink != ink || old.line != line;
}

class _Bars extends CustomPainter {
  _Bars(
    this.values, {
    required this.open,
    required this.goal,
    required this.bar,
    required this.soft,
    required this.ground,
    required this.line,
  });

  final List<int?> values;
  final Set<int> open;
  final int? goal;
  final Color bar;
  final Color soft;
  final Color ground;
  final Color line;

  @override
  void paint(Canvas canvas, Size size) {
    final n = values.length;
    final most = [...values, goal].fold(0, (a, b) => b != null && b > a ? b : a);
    final slot = size.width / n;
    // breite Blöcke bei wenigen Wochen wirken schwerer als die Zahl dahinter
    final w = (slot * 0.7).clamp(1.0, 14.0);
    final r = Radius.circular((w / 2).clamp(0.0, 3.0));
    final fill = Paint()..color = bar;
    // die Ziellinie braucht oben Platz, wenn nichts darüber liegt
    final room = goal == null ? size.height : size.height - 3;
    RRect block(int i, int v, {double inset = 0}) {
      // ein einzelnes Erledigt soll neben vielen noch zu sehen sein
      final h = (v / most * room).clamp(3.0, size.height);
      final at = Rect.fromLTWH(i * slot + (slot - w) / 2, size.height - h, w, h).deflate(inset);
      return RRect.fromRectAndCorners(at, topLeft: r, topRight: r);
    }

    final y = goal == null ? null : size.height - goal! / most * room;
    void rule(double from, double to, Color color) => canvas.drawLine(
      Offset(from, y!),
      Offset(to, y),
      Paint()
        ..color = color
        ..strokeWidth = 2,
    );
    if (y != null) rule(0, size.width, soft);

    for (final (i, v) in values.indexed) {
      if (v == null || v == 0) continue;
      if (open.contains(i)) {
        final edge = Paint()
          ..color = bar
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5;
        canvas.drawRRect(block(i, v, inset: 0.75), edge);
        continue;
      }
      canvas.drawRRect(block(i, v), fill);
      // auf dem Balken in der Farbe der Karte, dort ginge die Linie sonst unter
      if (goal != null && v > goal!) rule(i * slot + (slot - w) / 2, i * slot + (slot + w) / 2, ground);
    }
    canvas.drawLine(
      Offset(0, size.height),
      Offset(size.width, size.height),
      Paint()
        ..color = line
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(_Bars old) =>
      !listEquals(old.values, values) ||
      !setEquals(old.open, open) ||
      old.goal != goal ||
      old.bar != bar ||
      old.soft != soft ||
      old.ground != ground ||
      old.line != line;
}
