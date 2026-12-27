import 'dart:math' as math;

import 'solid.dart';

/// Kamera auf einem Kreis um [aim]. Bei [turn] 0 steht sie vorn, bei pi hinten.
class Eye {
  Eye({
    required this.turn,
    required this.tilt,
    required this.far,
    required this.aim,
    required this.lens,
    required this.width,
    required this.height,
    required this.middle,
  }) : right = Vec(math.cos(turn), math.sin(turn)),
       fore = Vec(-math.sin(turn) * math.cos(tilt), math.cos(turn) * math.cos(tilt), -math.sin(tilt)) {
    at = aim - fore * far;
    up = right.cross(fore);
  }

  final double turn;
  final double tilt;
  final double far;
  final Vec aim;

  /// So viele Bildeinheiten ist ein Meter in einem Meter Abstand groß.
  final double lens;
  final double width;
  final double height;

  /// Bildhöhe, auf der [aim] liegt.
  final double middle;

  final Vec right;
  final Vec fore;
  late final Vec at;
  late final Vec up;

  static const near = .5;

  bool sees(Vec spot, double wide) {
    final way = spot - at;
    final deep = fore.dot(way);
    if (deep < near - wide) return false;
    final side = width / 2 / lens;
    return right.dot(way).abs() <= math.max(deep, 0) * side + wide * (1 + side);
  }
}
