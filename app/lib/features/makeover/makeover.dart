import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;

import '../../data/db.dart';
import '../../data/makeover.dart';
import '../../src/rust/api/makeover.dart';
import '../today/today.dart' show daysBefore;

const makeoverHeading = 'Zimmer';
const makeoverTitle = 'Zimmer schöner machen';
const makeoverOff = 'Aus heißt: keine Ideen für deine Räume. Angelegte Aufgaben bleiben.';

typedef SketchRoom = ({String kind, String name, List<RoomSketch> ideas});

Future<List<SketchRoom>> loadRooms() async {
  final json = jsonDecode(await rootBundle.loadString('assets/makeover/de.json')) as Map<String, dynamic>;
  return [
    for (final r in json['rooms'] as List)
      (
        kind: r['kind'] as String,
        name: r['name'] as String,
        ideas: [for (final i in r['ideas'] as List) RoomSketch.read(i as Map<String, dynamic>)],
      ),
  ];
}

typedef MakeoverStand = ({bool on, String day, int? drive, List<Started> started});

Future<MakeoverStand> loadMakeover(AppDb db) => db.transaction(() async {
  final day = await db.today();
  final moods = await db.moodsBetween(daysBefore(day, 1), day);
  return (
    on: (await db.prefs()).makeoverOn,
    day: day,
    // heute, sonst gestern
    drive: moods.reversed.map((m) => m.drive).nonNulls.firstOrNull,
    started: await db.startedSketches(),
  );
});

String makeoverLine(MakeoverStand stand) => switch (stand.started.where((s) => s.running).length) {
  _ when !stand.on => 'Aus',
  0 => 'Kleine Ideen für jeden Raum',
  1 => 'Eine Idee läuft',
  final n => '$n Ideen laufen',
};

// nie fällig, das drängt nicht
Future<String> makeoverStatus(AppDb db) async => makeoverLine(await loadMakeover(db));

RoomPick? sketchFor(
  SketchRoom room,
  MakeoverStand stand, {
  required RoomLimits limits,
  required bool quiet,
  required int further,
}) => roomPick(
  ideas: [
    for (final i in room.ideas)
      RoomIdea(
        id: i.title,
        minutes: Uint16List.fromList([for (final s in i.steps) s.minutes]),
        buys: _cents(i),
        drill: i.drill,
        paint: i.paint,
      ),
  ],
  limits: limits,
  today: stand.day,
  drive: stand.drive,
  quiet: quiet,
  taken: [for (final s in stand.started) s.title],
  further: further,
);

Uint32List _cents(RoomSketch sketch) => Uint32List.fromList([for (final b in sketch.buys) b.euros * 100]);

int sketchMinutes(RoomSketch sketch) => roomMinutes(steps: [for (final s in sketch.steps) s.minutes]);

String minutesText(int minutes) => switch (minutes) {
  1 => 'etwa\u00a01\u00a0Minute',
  60 => 'etwa\u00a01\u00a0Stunde',
  > 60 => 'etwa\u00a0${'${minutes / 60}'.replaceFirst('.0', '').replaceFirst('.', ',')}\u00a0Stunden',
  _ => 'etwa\u00a0$minutes\u00a0Minuten',
};

String eurosText(List<int> euros) => switch (roomEuros(buys: [for (final e in euros) e * 100])) {
  0 => '0\u00a0€',
  final about => 'etwa\u00a0$about\u00a0€',
};

List<String> sketchMeta(RoomSketch sketch) => [
  eurosText([for (final b in sketch.buys) b.euros]),
  '${minutesText(sketchMinutes(sketch))}${sketch.buys.isEmpty ? '' : ' ohne\u00a0Einkauf'}',
  sketch.plan.length == 1 ? '1\u00a0Schritt' : '${sketch.plan.length}\u00a0Schritte',
];

String runningText(List<String> titles) => [
  'Steht bei deinen Aufgaben: ${titles.take(3).join(', ')}',
  if (titles.length > 3) 'und ${titles.length - 3}\u00a0mehr',
].join(' ');
