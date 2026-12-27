import 'dart:typed_data';
import 'dart:ui' show Vertices;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import 'eye.dart';
import 'pen.dart';

class ScenePainter extends CustomPainter {
  ScenePainter({required this.scene, required this.eye, required this.sky}) : super(repaint: eye);

  final List<Drawn> scene;
  final ValueListenable<Eye> eye;
  final Color sky;

  // ein Puffer für alle, gemalt wird immer nacheinander
  static final _pen = Pen();

  @override
  void paint(Canvas canvas, Size size) {
    final from = eye.value;
    canvas
      ..clipRect(Offset.zero & size)
      ..drawColor(sky, BlendMode.src)
      ..scale(size.width / from.width);
    _pen.clear();
    for (final drawn in scene) {
      drawn.draw(from, _pen);
    }
    final vertices = Vertices.raw(
      VertexMode.triangles,
      Float32List.sublistView(_pen.at, 0, _pen.corners * 2),
      colors: Int32List.sublistView(_pen.ink, 0, _pen.corners),
    );
    canvas.drawVertices(vertices, BlendMode.dst, Paint());
    vertices.dispose();
  }

  @override
  bool shouldRepaint(ScenePainter old) => old.scene != scene || old.sky != sky || old.eye != eye;
}
