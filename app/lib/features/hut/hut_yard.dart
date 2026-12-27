import '../../src/rust/api/hut.dart';
import '../scene/pen.dart';
import '../scene/solid.dart';
import 'hut_colors.dart';

// Licht von links vorn oben
const _sun = Vec(-.42, -.6, .68);

// Schattenseiten, für die es schon einen eigenen Ton gibt
const _shady = {
  Tone.snow: Tone.snow2,
  Tone.spruce: Tone.spruce2,
  Tone.larch: Tone.larch2,
  Tone.stone: Tone.mortar,
  Tone.shutter: Tone.shutterSeam,
  Tone.meadow: Tone.meadow2,
};

class HutInk {
  HutInk(HutSeason season, {required this.night, required bool lit})
    : _tones = {
        for (final MapEntry(key: tone, value: c) in hutColors(season, night: night, lit: lit).entries)
          tone: c.toARGB32(),
      };

  final bool night;
  final Map<Tone, int> _tones;

  int plain(Tone tone, [double alpha = 1]) => _tones[tone]! & 0xFFFFFF | (alpha * 255).round() << 24;

  int on(Vec out, Tone tone) {
    if (tone == Tone.glass || tone == Tone.glass2 || tone == Tone.lamp) return plain(tone);
    final shade = ((.55 - out.dot(_sun)) / 1.1).clamp(0.0, 1.0) * (night ? .6 : 1);
    if (_shady[tone] case final dark?) return _between(_tones[tone]!, _tones[dark]!, shade);
    final c = _tones[tone]!;
    return _between(c, _between(0xFF000000, c, .7) + (night ? 0 : 0x000206), shade);
  }
}

int _between(int a, int b, double t) {
  int part(int shift) {
    final from = a >> shift & 0xFF;
    return (from + ((b >> shift & 0xFF) - from) * t).round() << shift;
  }

  return 0xFF000000 | part(16) | part(8) | part(0);
}

/// Nimmt alles auf, was auf der Wiese steht.
class Yard {
  Yard(this.ink);

  final HutInk ink;
  final faces = <Face>[];
  final bodies = <Body>[];

  void face(List<Vec> at, Tone tone) {
    final out = (at[1] - at[0]).cross(at[2] - at[0]).unit;
    faces.add(Face(at, ink.on(out, tone)));
  }

  void box(Vec low, Vec high, Tone tone, {Tone? top}) {
    final (long, deep, tall) = (high.x - low.x, high.y - low.y, high.z - low.z);
    Pane(this, low, const Vec(1, 0)).rect(0, 0, long, tall, tone);
    Pane(this, Vec(high.x, low.y, low.z), const Vec(0, 1)).rect(0, 0, deep, tall, tone);
    Pane(this, Vec(high.x, high.y, low.z), const Vec(-1, 0)).rect(0, 0, long, tall, tone);
    Pane(this, Vec(low.x, high.y, low.z), const Vec(0, -1)).rect(0, 0, deep, tall, tone);
    Pane(this, Vec(low.x, low.y, high.z), const Vec(1, 0), const Vec(0, 1)).rect(0, 0, long, deep, top ?? tone);
  }

  /// Liegender Schnee: oben etwas schmaler als unten.
  void drift(Vec low, Vec high, [double slant = .05]) {
    final (a, b) = ([low, Vec(high.x, low.y, low.z), Vec(high.x, high.y, low.z), Vec(low.x, high.y, low.z)], high.z);
    final top = [
      Vec(low.x + slant, low.y + slant, b),
      Vec(high.x - slant, low.y + slant, b),
      Vec(high.x - slant, high.y - slant, b),
      Vec(low.x + slant, high.y - slant, b),
    ];
    for (var i = 0; i < 4; i++) {
      final k = (i + 1) % 4;
      face([a[i], a[k], top[k], top[i]], Tone.snow);
    }
    face(top, Tone.snow);
  }
}

/// Ebene Seite mit eigenen Maßen: u nach rechts, v nach oben, von außen gesehen.
class Pane {
  Pane(this.yard, this.at, this.right, [this.up = const Vec(0, 0, 1)]);

  final Yard yard;
  final Vec at;
  final Vec right;
  final Vec up;
  late final out = right.cross(up);

  Vec spot(double u, double v, [double off = 0]) => at + right * u + up * v + out * off;

  Pane lifted(double by) => Pane(yard, at + out * by, right, up);

  void shape(List<(double, double)> at, Tone tone) =>
      yard.faces.add(Face([for (final (u, v) in at) spot(u, v)], yard.ink.on(out, tone)));

  void rect(double u, double v, double w, double h, Tone tone) =>
      shape([(u, v), (u + w, v), (u + w, v + h), (u, v + h)], tone);

  /// Steht um [deep] vor der Seite; gibt die Vorderseite zurück.
  Pane box(double u, double v, double w, double h, double deep, Tone tone) {
    final front = lifted(deep)..rect(u, v, w, h, tone);
    Vec at(double du, double dv, double off) => spot(u + du, v + dv, off);
    yard
      ..face([at(0, h, deep), at(w, h, deep), at(w, h, 0), at(0, h, 0)], tone)
      ..face([at(0, 0, 0), at(w, 0, 0), at(w, 0, deep), at(0, 0, deep)], tone)
      ..face([at(0, 0, 0), at(0, 0, deep), at(0, h, deep), at(0, h, 0)], tone)
      ..face([at(w, 0, deep), at(w, 0, 0), at(w, h, 0), at(w, h, deep)], tone);
    return front;
  }
}
