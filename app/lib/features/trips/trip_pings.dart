import '../../calendar/calendar.dart' show appDayOf;
import '../../data/db.dart';
import '../../notify/notifier.dart' show Notice, firstId;
import '../tasks/labels.dart' show inQuiet;
import 'trips.dart';

const tripPayload = 'trip:';

// eigener Kanal mit Standard-Wichtigkeit
const tripChannel = (id: 'trips', name: 'Losgehen');

// Nummern im Tag, frei zwischen den Bündeln und den Terminen ab 880
const _pack = 870;
const _leave = 871;
const _leavesPerDay = 9;
const beforeLeave = Duration(minutes: 20);

// busy sind die Termine aus dem Kalender, silent die Tage ohne Erinnerungen; um jams kümmert sich JamPlan.kt
List<Notice> tripPings(
  List<Trip> trips,
  Setting prefs,
  DateTime now, {
  List<(DateTime, DateTime)> busy = const [],
  Set<String> jams = const {},
  required bool Function(String day) silent,
}) {
  if (!prefs.tripsOn) return const [];
  String appDay(DateTime at) => appDayOf(at, prefs.dayStartMin);

  final evenings = <DateTime, String>{};
  final leaves = <String, List<(DateTime, String)>>{};
  for (final t in trips) {
    final times = tripTimes(tripFact(t), prefs.timeZone);
    evenings.putIfAbsent(times.pack, () => t.id);
    final at = times.leave.subtract(beforeLeave);
    leaves.putIfAbsent(appDay(at), () => []).add((at, t.id));
  }

  return [
    for (final MapEntry(key: planned, value: id) in evenings.entries)
      if (_packPing(planned, prefs, busy, silent) case (:final at, why: null))
        (
          id: firstId(appDay(at)) + _pack,
          at: at,
          title: 'Morgen hast du etwas vor.',
          body: 'Schau, was mitmuss.',
          channel: tripChannel,
          payload: '$tripPayload$id',
        ),
    for (final MapEntry(key: day, value: list) in leaves.entries)
      for (final (i, (at, id)) in (list..sort((a, b) => a.$1.compareTo(b.$1))).take(_leavesPerDay).indexed)
        if (!jams.contains(id))
          (
            id: firstId(day) + _leave + i,
            at: at,
            title: 'In 20 Minuten geht es los.',
            body: 'Schau kurz, ob du alles hast.',
            channel: tripChannel,
            payload: '$tripPayload$id',
          ),
  ].where((p) => p.at.isAfter(now)).toList()..sort((a, b) => a.at.compareTo(b.at));
}

// wann sich die App zu diesem Weg meldet, null, wenn nichts mehr kommt
String? pingText(
  Trip trip,
  Setting prefs,
  DateTime now, {
  List<(DateTime, DateTime)> busy = const [],
  int jam = 0,
  required bool Function(String day) silent,
}) {
  final times = tripTimes(tripFact(trip), prefs.timeZone);
  String when(DateTime at) => '${onDay(at, now)} um ${clockOf(at)}';

  final leave = times.leave.subtract(beforeLeave + Duration(minutes: jam));
  final (at: pack, :why) = _packPing(times.pack, prefs, busy, silent);
  final told = [
    if (pack.isAfter(now) && why == null) '${when(pack)} zum Einpacken',
    if (leave.isAfter(now)) '${when(leave)} vor dem Losgehen',
  ];
  if (told.isEmpty && !pack.isAfter(now)) return null;
  return [
    if (told.isNotEmpty) 'Kriegich meldet sich ${told.join(' und ')}.',
    if (pack.isAfter(now) && why != null) 'Zum Einpacken kommt nichts, $why.',
  ].join(' ');
}

// hinter laufende Termine geschoben; why sagt, warum am Vorabend nichts kommt
({DateTime at, String? why}) _packPing(
  DateTime planned,
  Setting prefs,
  List<(DateTime, DateTime)> busy,
  bool Function(String day) silent,
) {
  final at = _outOf(busy, planned);
  return (
    at: at,
    why: dateOf(at) != dateOf(planned)
        ? 'bis Mitternacht läuft ein Termin'
        : inQuiet(at.hour * 60 + at.minute, prefs)
        ? 'um ${clockOf(at)} ist Ruhezeit'
        : silent(appDayOf(at, prefs.dayStartMin))
        ? 'an dem Abend sind Erinnerungen aus'
        : null,
  );
}

DateTime _outOf(List<(DateTime, DateTime)> busy, DateTime at) {
  for (final (from, to) in busy) {
    if (!from.isAfter(at) && to.isAfter(at)) return _outOf(busy, to);
  }
  return at;
}
