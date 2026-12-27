import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show immutable, setEquals;

import '../../src/rust/api/hut.dart';
import '../scene/eye.dart';
import '../scene/grove.dart';
import '../scene/pen.dart';
import '../scene/solid.dart';
import 'hut.dart';
import 'hut_around.dart';
import 'hut_solid.dart';
import 'hut_yard.dart';

@immutable
class HutScene {
  const HutScene({required this.parts, required this.season, required this.night, this.lit = false});

  final Set<HutPart> parts;
  final HutSeason season;
  final bool night;
  final bool lit;

  @override
  bool operator ==(Object other) =>
      other is HutScene &&
      season == other.season &&
      night == other.night &&
      lit == other.lit &&
      setEquals(parts, other.parts);

  @override
  int get hashCode => Object.hash(Object.hashAllUnordered(parts), season, night, lit);
}

const hutTilt = .12;

/// Alles, was der Zeichner für [scene] braucht, von hinten nach vorn.
List<Drawn> hutSpace(HutScene scene) {
  final ink = HutInk(scene.season, night: scene.night, lit: scene.lit);
  final (yard, land) = (Yard(ink), HutLand(ink, scene.season));
  HutHouse(yard, scene.parts, scene.season).build();
  land.plant(yard);
  return [...land.backdrop(), Grove(yard.faces, yard.bodies)];
}

Future<List<Drawn>> hutSpaceAside(HutScene scene) => Isolate.run(() => hutSpace(scene));

Eye hutEye(double turn, [double tilt = hutTilt]) => Eye(
  turn: turn,
  tilt: tilt,
  far: 24,
  aim: const Vec(0, 0, 1.7),
  lens: hutLens,
  width: 412,
  height: 309,
  middle: 200,
);

double degrees(double of) => of * math.pi / 180;
