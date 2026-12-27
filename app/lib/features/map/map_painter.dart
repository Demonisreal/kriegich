import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart' show DeviceGestureSettings;
import 'package:material_ui/material_ui.dart';

import '../../src/rust/api/walks.dart';
import '../../theme.dart';
import '../shell/section_page.dart' show panelRadius;

// Linien in Metern, wie Rust sie liefert; only nimmt nur diese Nummern
Path wayPath(Strokes strokes, {bool Function(int i)? only}) {
  final path = Path();
  final Strokes(:xy, :counts) = strokes;
  var at = 0;
  for (var i = 0; i < counts.length; i++) {
    final end = at + counts[i] * 2;
    if (only == null || only(i)) {
      path.moveTo(xy[at], xy[at + 1]);
      for (var n = at + 2; n < end; n += 2) {
        path.lineTo(xy[n], xy[n + 1]);
      }
    }
    at = end;
  }
  return path;
}

// Straßen einmal je Zeichnung in Pfade, beim Zoomen ändert sich nur die Strichbreite
class WayLines {
  WayLines(this.sketch, Strokes? streets) {
    if (sketch.onStreets && streets != null) {
      final been = Uint8List(streets.counts.length);
      for (final i in sketch.walked) {
        been[i] = 1;
      }
      grey = wayPath(streets, only: (i) => been[i] == 0);
      walked = wayPath(streets, only: (i) => been[i] == 1);
    }
    own = wayPath(sketch.own);
  }

  final Sketch sketch;
  Path? grey;
  Path? walked;
  late final Path own;
}

const edge = 14.0;

// so viele dp hat ein Meter, wenn alles ins Bild passt
double fitting(Sketch sketch, Size size) =>
    math.min((size.width - 2 * edge) / sketch.width, (size.height - 2 * edge) / sketch.height);

class WaysPainter extends CustomPainter {
  WaysPainter({required this.lines, required this.zoom, required this.been, required this.open}) : super(repaint: zoom);

  final WayLines lines;
  final ValueListenable<double> zoom;
  final Color been;
  final Color open;

  @override
  void paint(Canvas canvas, Size size) {
    final Sketch(:left, :top, :width, :height) = lines.sketch;
    final fit = fitting(lines.sketch, size);
    // nah dran etwas kräftiger, aber nicht im selben Maß
    final thin = 1.2 * math.sqrt(zoom.value) / zoom.value / fit;
    Paint pen(Color color, double width) => Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = width
      ..color = color;
    canvas
      ..translate(size.width / 2, size.height / 2)
      ..scale(fit)
      ..translate(-left - width / 2, -top - height / 2);
    if (lines.grey case final grey?) canvas.drawPath(grey, pen(open, thin)..strokeCap = StrokeCap.butt);
    // eine Straße liegt über der eigenen Linie, die ist um ein paar Meter ungenau
    for (final path in [lines.own, ?lines.walked]) {
      canvas.drawPath(path, pen(been, 2 * thin));
    }
  }

  @override
  bool shouldRepaint(WaysPainter old) => old.lines != lines || old.been != been || old.open != open;
}

const boardHeight = 280.0;
// so nah kommt „Näher“ höchstens, ein 50-m-Stück ist dann gut 100 dp lang
const _closest = 2.2;

class WaysBoard extends StatefulWidget {
  const WaysBoard({super.key, required this.sketch, required this.streets});

  final Sketch sketch;
  final Strokes? streets;

  @override
  State<WaysBoard> createState() => _WaysBoardState();
}

class _WaysBoardState extends State<WaysBoard> {
  late var _lines = WayLines(widget.sketch, widget.streets);
  final _view = TransformationController();
  final _zoom = ValueNotifier(1.0);
  int _fingers = 0;

  @override
  void initState() {
    super.initState();
    _view.addListener(() => _zoom.value = _view.value.getMaxScaleOnAxis());
  }

  @override
  void didUpdateWidget(WaysBoard old) {
    super.didUpdateWidget(old);
    if (widget.sketch == old.sketch && widget.streets == old.streets) return;
    _lines = WayLines(widget.sketch, widget.streets);
    final Sketch(:left, :top, :width, :height) = old.sketch;
    final now = widget.sketch;
    if ((left, top, width, height) != (now.left, now.top, now.width, now.height)) _view.value = Matrix4.identity();
  }

  @override
  void dispose() {
    _view.dispose();
    _zoom.dispose();
    super.dispose();
  }

  void _closer(Size size, double most) {
    final by = math.min(2.0, most / _zoom.value);
    final (x, y) = (size.width / 2, size.height / 2);
    _view.value = Matrix4.identity()
      ..translateByDouble(x, y, 0, 1)
      ..scaleByDouble(by, by, 1, 1)
      ..translateByDouble(-x, -y, 0, 1)
      ..multiply(_view.value);
  }

  void _touched(int fingers) {
    if (fingers != _fingers) setState(() => _fingers = fingers);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final media = MediaQuery.of(context);
    return LayoutBuilder(
      builder: (context, box) {
        final size = Size(box.maxWidth, boardHeight);
        final most = math.max(2.0, _closest / fitting(widget.sketch, size));
        return ValueListenableBuilder(
          valueListenable: _zoom,
          builder: (context, zoom, drawing) {
            // herangeholt oder mit zwei Fingern gehört die Bewegung der Zeichnung, sonst der Seite
            final grab = zoom > 1.01 || _fingers > 1;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  container: true,
                  image: true,
                  label: widget.sketch.onStreets
                      ? 'Zeichnung deiner Wege. Wo du schon warst, sind die Straßen dicker und orange.'
                      : 'Zeichnung deiner Wege.',
                  excludeSemantics: true,
                  child: ClipRRect(
                    borderRadius: panelRadius,
                    child: ColoredBox(
                      color: p.chip,
                      child: Listener(
                        onPointerDown: (_) => _touched(_fingers + 1),
                        onPointerUp: (_) => _touched(_fingers - 1),
                        onPointerCancel: (_) => _touched(_fingers - 1),
                        child: MediaQuery(
                          data: grab
                              ? media.copyWith(gestureSettings: const DeviceGestureSettings(touchSlop: 1))
                              : media,
                          child: InteractiveViewer(
                            transformationController: _view,
                            maxScale: most,
                            minScale: 1,
                            child: drawing!,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                Wrap(
                  spacing: 4,
                  children: [
                    TextButton.icon(
                      onPressed: zoom < most - 0.01 ? () => _closer(size, most) : null,
                      icon: Icon(Icons.zoom_in_rounded, size: iconSize(context)),
                      label: const Text('Näher'),
                    ),
                    TextButton.icon(
                      onPressed: zoom > 1.01 ? () => _view.value = Matrix4.identity() : null,
                      icon: Icon(Icons.zoom_out_map_rounded, size: iconSize(context)),
                      label: const Text('Ganz zeigen'),
                    ),
                  ],
                ),
              ],
            );
          },
          child: RepaintBoundary(
            child: CustomPaint(
              size: size,
              // in vollem `ring` höbe sich Gegangenes im Hellen kaum noch ab
              painter: WaysPainter(lines: _lines, zoom: _zoom, been: p.now, open: Color.lerp(p.chip, p.ring, 0.9)!),
            ),
          ),
        );
      },
    );
  }
}
