import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart';

import '../data/cause.dart';
import '../data/db.dart';
import '../data/trips.dart';
import '../features/trips/trips.dart' show tripFact, tripTimes;
import '../weather/weather.dart';

// ein Weg über die Autobahn, gerechnet ohne Stau
typedef JamWay = ({
  String id,
  DateTime leave,
  DateTime at,
  List<String> roads,
  (double, double)? from,
  (double, double)? to,
});

// shift gilt bis until; roads, vague und unsure wie Look in Jam.kt
typedef JamStand = ({
  int shift,
  DateTime until,
  int minutes,
  List<String> roads,
  List<String> shut,
  List<String> vague,
  List<String> unsure,
  DateTime? seen,
  DateTime? tried,
});

abstract class JamService {
  Future<void> give(List<JamWay> ways);

  Future<Map<String, JamStand>> state();

  // kommt zurück, wenn nachgesehen ist, auch ohne Netz
  Future<void> look(List<String> ids);

  Stream<void> get changes;
}

// abgerufen und gerechnet wird in Kotlin (jam/), auch wenn die App zu ist
class PluginJams implements JamService {
  PluginJams() {
    _jam.setMethodCallHandler((call) async => _changed.add(null));
  }

  static const _jam = MethodChannel('schritt/jam');
  final _changed = StreamController<void>.broadcast();

  @override
  Stream<void> get changes => _changed.stream;

  @override
  Future<void> give(List<JamWay> ways) => _jam.invokeMethod('give', [
    for (final w in ways)
      {
        'id': w.id,
        'leaveMs': w.leave.millisecondsSinceEpoch,
        'atMs': w.at.millisecondsSinceEpoch,
        'roads': w.roads,
        'from': _pair(w.from),
        'to': _pair(w.to),
      },
  ]);

  @override
  Future<Map<String, JamStand>> state() async => {
    for (final s in (await _jam.invokeListMethod<Map<Object?, Object?>>('state'))!)
      s['id'] as String: (
        shift: s['shift'] as int,
        until: _at(s['untilMs'])!,
        minutes: s['minutes'] as int,
        roads: _names(s['roads']),
        shut: _names(s['shut']),
        vague: _names(s['vague']),
        unsure: _names(s['unsure']),
        seen: _at(s['seenMs']),
        tried: _at(s['triedMs']),
      ),
  };

  @override
  Future<void> look(List<String> ids) => _jam.invokeMethod('look', ids);

  static List<double>? _pair((double, double)? spot) => spot == null ? null : [spot.$1, spot.$2];

  static List<String> _names(Object? list) => (list as List).cast<String>();

  static DateTime? _at(Object? ms) => ms == 0 ? null : DateTime.fromMillisecondsSinceEpoch(ms as int);
}

// der Start ist der Ort des Wetterfotos
class Jams {
  Jams(this._service, this.weather) {
    _service.changes.listen((_) => _changed.add(const {}));
  }

  final JamService _service;
  final Weather weather;
  final _changed = StreamController<Set<String>>.broadcast();
  var _given = const <JamWay>[];
  Place? _from;

  // dabei die Wege, für die der alte Stand nicht mehr gilt
  Stream<Set<String>> get changes => _changed.stream;

  bool get moved => weather.place != _from;

  // um diese Wege kümmert sich ab jetzt Kotlin, auch um „In 20 Minuten geht es los.“
  Future<Set<String>> give(List<Trip> trips, List<WayRow> known, String zone) async {
    await weather.ready;
    final from = _from = weather.place;
    final byId = {for (final w in known) w.id: w};
    final ways = [
      for (final t in trips)
        if (byId[t.wayId] case final way? when wayRoads(way).isNotEmpty)
          if (tripTimes(tripFact(t), zone) case final times)
            (id: t.id, leave: times.leave, at: t.at, roads: wayRoads(way), from: _spot(from), to: _spot(wayPlace(way))),
    ];
    final before = _given;
    // scheitert die Übergabe, ist auch der alte Stand weg
    _given = const [];
    await _service.give(ways);
    final other = {
      for (final (these, those) in [(ways, before), (before, ways)])
        for (final w in these)
          if (!those.any((o) => _same(o, w))) w.id,
    };
    _given = ways;
    if (other.isNotEmpty) _changed.add(other);
    return {for (final w in ways) w.id};
  }

  // ohne Stand rechnet die App wie ohne Stau
  Future<Map<String, JamStand>> stands() async {
    try {
      return await _service.state();
    } catch (e) {
      logCause('Stau nicht gelesen', e);
      return const {};
    }
  }

  Future<void> look(List<String> ids) => _service.look(ids);

  static bool _same(JamWay a, JamWay b) =>
      (a.id, a.leave, a.at, a.from, a.to) == (b.id, b.leave, b.at, b.from, b.to) && listEquals(a.roads, b.roads);

  static (double, double)? _spot(Place? place) => place == null ? null : (place.lat, place.lon);
}
