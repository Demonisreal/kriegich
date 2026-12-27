import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show Uint32List;

import '../../data/climb.dart';
import '../../data/db.dart';
import '../../src/rust/api/climb.dart';
import '../../src/rust/api/tag.dart' show dayAt;

const climbHeading = 'Bergtour';
const climbOff = 'Aus heißt: Die Bergtour ruht. Deine Höhe und deine Gipfel bleiben gespeichert.';
const noPeakYet = 'Such dir einen Berg aus';

// stehen beim ersten Besuch da: kurz, mittel, lang
const firstPeaks = ['brocken', 'jenner', 'watzmann'];

typedef PeakPhoto = ({
  String file,
  String title,
  String author,
  String? notice,
  String license,
  Uri licenseUrl,
  Uri page,
});

// at steht nur bei Etappen: „am Watzmannhaus“; halfway liegt auf halber Höhe davor
typedef Stage = ({String name, String? at, int height, PeakPhoto? photo, PeakPhoto? halfway});

// name „Watzmann“, on „auf dem Watzmann“, to „Zum Watzmann“
class Mountain {
  const Mountain({
    required this.id,
    required this.name,
    required this.on,
    required this.to,
    this.line,
    required this.stages,
  });

  final String id;
  final String name;
  final String on;
  final String to;
  final String? line;
  // Tal zuerst, Gipfel zuletzt
  final List<Stage> stages;

  int get top => stages.last.height;

  Peak get peak => Peak(id: id, heights: Uint32List.fromList([for (final s in stages) s.height]));
}

PeakPhoto? _photo(Object? json) => switch (json) {
  final Map<String, dynamic> j => (
    file: j['file'] as String,
    title: j['title'] as String,
    author: j['author'] as String,
    notice: j['notice'] as String?,
    license: j['license'] as String,
    licenseUrl: Uri.parse(j['license_url'] as String),
    page: Uri.parse(j['page'] as String),
  ),
  _ => null,
};

List<Mountain> readMountains(String json) => [
  for (final m in (jsonDecode(json) as List).cast<Map<String, dynamic>>())
    Mountain(
      id: m['id'] as String,
      name: m['name'] as String,
      on: m['on'] as String,
      to: m['to'] as String,
      line: m['line'] as String?,
      stages: [
        for (final s in (m['stops'] as List).cast<Map<String, dynamic>>())
          (
            name: s['name'] as String,
            at: s['at'] as String?,
            height: s['height'] as int,
            photo: _photo(s['photo']),
            halfway: _photo(s['halfway']),
          ),
      ],
    ),
];

Future<List<Mountain>> loadMountains() async => readMountains(await rootBundle.loadString('assets/peaks/peaks.json'));

typedef ClimbStand = ({bool on, List<Mountain> mountains, GoalBook book, Climb climb, String day, int todayM});

Future<ClimbStand> loadClimb(AppDb db, List<Mountain> mountains, DateTime now) => db.transaction(() async {
  final Setting(:climbOn, :timeZone, :dayStartMin) = await db.prefs();
  final book = await db.climbBook();
  String dayFrom(int startMin) => dayAt(atMs: now.millisecondsSinceEpoch, timeZone: timeZone, dayStartMin: startMin);
  // nach Mitternacht gehört der Abend davor noch zu heute
  final (appDay, today) = (dayFrom(dayStartMin), dayFrom(0));
  return (
    on: climbOn,
    mountains: mountains,
    book: book,
    climb: climbNow(peaks: [for (final m in mountains) m.peak], book: book),
    // gezählt wird je Kalendertag
    day: today,
    todayM: [
      for (final d in book.days)
        if (d.day.compareTo(appDay) >= 0 && d.day.compareTo(today) <= 0) climbMeters(steps: d.count),
    ].fold(0, (sum, m) => sum + m),
  );
});

extension Standing on ClimbStand {
  Mountain? of(String? id) => mountains.where((m) => m.id == id).firstOrNull;

  Mountain? get mountain => of(climb.now?.peak);

  bool summited(Mountain m) => climb.summits.any((s) => s.goal == m.id);

  // wo Mika gerade geht, gibt es nichts zu wählen
  bool open(Mountain m) =>
      (climb.now?.peak != m.id || climb.now!.top) &&
      climbChoose(peaks: [for (final o in mountains) o.peak], book: book, peak: m.id, today: day) != null;

  List<Mountain> allOpen() => mountains.where(open).toList();
}

Mountain anyOf(List<Mountain> open) => open[math.Random().nextInt(open.length)];

String metersOf(int height) => '$height\u00a0m';

Future<String> climbStatus(AppDb db, DateTime now) async {
  if (!(await db.prefs()).climbOn) return 'Aus';
  final stand = await loadClimb(db, await loadMountains(), now);
  return switch (stand.mountain) {
    null => noPeakYet,
    final m => '${m.name}, ${metersOf(stand.climb.now!.height)}',
  };
}

Stage? nextStage(Mountain m, int height) => m.stages.where((s) => s.height > height).firstOrNull;

// die höchste Etappe, die zwischen zwei Ständen lag; der Gipfel hat einen eigenen Satz
Stage? stageBetween(Mountain m, int from, int to) =>
    m.stages.where((s) => s.at != null && s.height > from && s.height <= to).lastOrNull;

typedef WayPhoto = ({String where, int height, PeakPhoto photo});

// was erreicht ist, das Neueste zuerst
List<WayPhoto> wayPhotos(Mountain m, int height) {
  final photos = <WayPhoto>[];
  var above = 0;
  for (final stop in climbStops(peak: m.peak, height: height)) {
    if (!stop.reached) break;
    final stage = m.stages[above];
    if (!stop.halfway) above++;
    if (stop.halfway ? stage.halfway : stage.photo case final photo?) {
      photos.add((where: stop.halfway ? 'Unterwegs' : stage.name, height: stop.height, photo: photo));
    }
  }
  return [...photos.reversed];
}
