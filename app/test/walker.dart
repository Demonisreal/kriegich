import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart' show PlatformException;
import 'package:schritt/walk/walk.dart';

// Ortung, Rohdateien und Straßendatei ohne Handy
class FakeWalker implements Walker {
  var right = WalkRight.ready;
  // was Mika auf die Frage von Android antwortet
  var answer = WalkRight.ready;
  final raw = <String, List<String>>{};
  String? now;
  var spotted = false;
  var starts = true;
  Uint8List? net;
  Uint8List? picked;
  final calls = <String>[];
  // letzte Zeile der Rohdatei; null: abgebrochen
  String? closing = 'ende';
  var stuck = false;
  // Aufnahmen, zu denen der Schlüssel fehlt
  final locked = <String>{};
  // Aufnahmen, die sich gerade nicht lesen lassen
  final jammed = <String>{};
  // Methoden, die gerade scheitern
  final broken = <String>{};
  final told = StreamController<void>.broadcast();
  // hält stop an, solange der Test es will
  Completer<void>? hold;
  // was die Aufnahme bis zum Ende geschrieben hat
  var track = <String>[];

  void _call(String what) {
    calls.add(what);
    if (broken.contains(what)) throw PlatformException(code: 'failed');
  }

  @override
  Stream<void> get changes => told.stream;

  // was die Ortung gerade meldet, gibt der Test einzeln ab
  final spots = StreamController<Fix>.broadcast();

  @override
  Stream<Fix> fixes() => spots.stream;

  @override
  Future<WalkRight> state() async => right;

  @override
  Future<WalkRight> ask() async {
    _call('ask');
    return right = answer;
  }

  @override
  Future<void> openLocation() async => _call('openLocation');

  @override
  Future<void> openAppSettings() async => _call('openAppSettings');

  @override
  Future<bool> start(String id) async {
    _call('start');
    if (starts) now = id;
    return starts;
  }

  @override
  Future<void> stop() async {
    _call('stop');
    await hold?.future;
    end();
  }

  // auch über die Meldung oder von selbst
  void end() {
    if (now case final id?) raw[id] = [...track, ?closing];
    track = [];
    now = null;
    spotted = false;
  }

  @override
  Future<String?> running() async => now;

  @override
  Future<bool> found() async => spotted;

  @override
  Future<bool> failing() async => stuck;

  @override
  Future<List<String>> pending() async => [...raw.keys];

  @override
  Future<List<String>> read(String id) async {
    _call('read');
    if (jammed.contains(id)) throw PlatformException(code: 'failed');
    if (locked.contains(id)) throw const UnreadableWalk();
    return raw[id]!;
  }

  @override
  Future<void> drop(String id) async {
    _call('drop');
    raw.remove(id);
  }

  @override
  Future<Uint8List?> streets() async {
    if (broken.contains('streets')) throw PlatformException(code: 'failed');
    return net;
  }

  @override
  Future<Uint8List?> pickStreets() async {
    _call('pickStreets');
    return picked;
  }

  @override
  Future<void> saveStreets(Uint8List file) async {
    _call('saveStreets');
    net = file;
  }

  @override
  Future<void> dropStreets() async {
    _call('dropStreets');
    net = null;
  }
}

Uint8List sampleStreets() => File('../crates/domain/fixtures/walks/beispiel.kwg').readAsBytesSync();

// alle 5 Sekunden ein Punkt, höchstens 10 m weiter; points sind Grad in einer erfundenen Gegend
List<String> trackAlong(List<(double, double)> points, {DateTime? at}) {
  final rows = <String>[];
  var ms = (at ?? DateTime(2026, 12, 20, 15)).millisecondsSinceEpoch;
  for (var i = 0; i + 1 < points.length; i++) {
    final ((lat, lon), (toLat, toLon)) = (points[i], points[i + 1]);
    final steps = (math.max((toLat - lat).abs(), (toLon - lon).abs()) / 0.00008).ceil();
    for (var n = i == 0 ? 0 : 1; n <= steps; n++) {
      rows.add('$ms,${lat + (toLat - lat) * n / steps},${lon + (toLon - lon) * n / steps},5.0');
      ms += 5000;
    }
  }
  return rows;
}

// Straßen der Beispieldatei
const ahornweg = [(0.01, 0.02), (0.01, 0.0204)];
const amTeich = [(0.01, 0.0204), (0.0108, 0.0204)];

const _names = ['Ahornweg', 'Am Teich', 'Birkenpfad', 'Lindenhof', 'Zur Mühle', 'Kirschallee', 'Drosselgang'];

// ein erfundenes Städtchen: schiefe Gassen auf 1,5 km, Stücke unter 50 m
({Uint8List file, List<(double, double)> Function(List<(int, int)> stops) route}) madeUpTown({int side = 14}) {
  (double, double) corner(int x, int y) => (
    10 + (y * 0.001 + math.sin(x * 1.7 + y * 0.6) * 0.00022),
    20 + (x * 0.001 + math.cos(y * 1.3 + x * 0.4) * 0.00025),
  );
  String deg((double, double) at) => '${at.$1.toStringAsFixed(6)},${at.$2.toStringAsFixed(6)}';
  final rows = StringBuffer();
  void street(int way, int from, int to, (double, double) a, (double, double) b) {
    const parts = 4;
    for (var n = 0; n < parts; n++) {
      (double, double) on(int n) => (a.$1 + (b.$1 - a.$1) * n / parts, a.$2 + (b.$2 - a.$2) * n / parts);
      rows.write('$way:$from:$to:$n\tresidential\t${_names[way % _names.length]}\t${deg(on(n))};${deg(on(n + 1))}\n');
    }
  }

  for (var y = 0; y < side; y++) {
    for (var x = 0; x < side; x++) {
      final id = y * side + x + 1;
      // ein paar Lücken, sonst sähe es aus wie Karopapier
      if (x + 1 < side && (x * 7 + y * 3) % 11 != 0) street(y + 1, id, id + 1, corner(x, y), corner(x + 1, y));
      if (y + 1 < side && (x * 5 + y * 2) % 9 != 0) street(100 + x, id, id + side, corner(x, y), corner(x, y + 1));
    }
  }
  final head =
      'KRGWEGE\t1\t9.999000\t19.999000\t${(10 + side * 0.001).toStringAsFixed(6)}\t${(20 + side * 0.001).toStringAsFixed(6)}\n';
  return (file: utf8.encode('$head$rows'), route: (stops) => [for (final (x, y) in stops) corner(x, y)]);
}
