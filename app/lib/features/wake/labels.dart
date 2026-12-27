import 'dart:math' as math;

import '../../data/db.dart';
import '../../src/rust/api/wake.dart';
import '../../wake/wake.dart';
import '../tasks/labels.dart';

const months = [
  'Januar',
  'Februar',
  'März',
  'April',
  'Mai',
  'Juni',
  'Juli',
  'August',
  'September',
  'Oktober',
  'November',
  'Dezember',
];

const dayLong = ['Montag', 'Dienstag', 'Mittwoch', 'Donnerstag', 'Freitag', 'Samstag', 'Sonntag'];

// ab drei Tagen am Stück „Mo–Fr“, sonst einzeln
String daysLabel(int weekdays) {
  if (weekdays == 127) return 'täglich';
  final parts = <String>[];
  var i = 0;
  while (i < 7) {
    if (weekdays & (1 << i) == 0) {
      i++;
      continue;
    }
    var end = i;
    while (end < 6 && weekdays & (1 << (end + 1)) != 0) {
      end++;
    }
    if (end - i >= 2) {
      parts.add('${dayShort[i]}–${dayShort[end]}');
    } else {
      for (var d = i; d <= end; d++) {
        parts.add(dayShort[d]);
      }
    }
    i = end + 1;
  }
  return parts.join(', ');
}

String onlyLabel(DateTime day) => 'nur am ${day.day}. ${months[day.month - 1]}';

String daysOf(AlarmRow a) => switch (extraDay(a)) {
  final day? => onlyLabel(day),
  null => daysLabel(a.weekdays),
};

// einzelne Minuten sind nur bei kurzen Abständen ein Unterschied
const gapSteps = [3, 4, 5, 6, 7, 8, 9, 10, 15, 20, 25, 30, 35, 40, 45, 50, 55, 60];

// so beginnt ein neuer Wecker
const usualTime = 6 * 60 + 30;
const usualCount = 4;
const usualGap = 5;

// ab der üblichen Zeit in halben Stunden die erste, zu der sonst keiner klingelt
int freeTime(List<AlarmRow> alarms) {
  WakeAlarm at(int timeMin) => WakeAlarm(
    id: '',
    targetId: '',
    timeMin: timeMin,
    weekdays: 127,
    escapeMin: 5,
    count: usualCount,
    gapMin: usualGap,
    on_: true,
  );
  for (var later = 0; later < _dayMin; later += 30) {
    final time = (usualTime + later) % _dayMin;
    if (clashLines(at(time), alarms).isEmpty) return time;
  }
  return usualTime;
}

// klingelt zu dieser Uhrzeit, an welchen Tagen auch immer, auch wenn er gerade aus ist
bool ringsAt(AlarmRow a, int timeMin) => (timeMin - a.timeMin) % _dayMin <= (a.count - 1) * a.gapMin;

const mutedLine = 'Klingelt erst, wenn „Wecker in Kriegich“ an ist.';

const shuffleName = 'Jedes Mal etwas anderes';

// auf der Karte des Weckers, wo bei einem festen Gegenstand dessen Name steht
String shuffleLabel(int targets) => switch (targets) {
  0 => 'Gegenstand fehlt',
  1 => 'Bisher nur ein Gegenstand',
  _ => shuffleName,
};

String shuffleHint(int targets, {required bool daily}) => switch (targets) {
  0 => 'Richte dafür zuerst einen Gegenstand ein.',
  1 => 'Bisher hast du einen Gegenstand. Mit einem zweiten wechselt es ab.',
  2 => 'Die beiden wechseln sich ab. Ab dem dritten weißt du vorher nicht, welcher kommt.',
  _ =>
    '${daily ? 'Jeden Tag' : 'Jedes Mal'} einer von deinen $targets Gegenständen. '
        'Welcher, siehst du erst beim Klingeln.',
};

const mixName = 'Alle Lieder im Wechsel';
const standardName = 'Standardton';
const standardHint = 'Der Weckton deines Handys.';

String mixHint(int songs) => switch (songs) {
  0 => 'Ohne eigene Lieder klingelt der Standardton.',
  1 => 'Bisher hast du ein Lied. Mit einem zweiten wechselt es ab.',
  _ => 'Bei jedem Klingeln ist das nächste Lied dran.',
};

// null: im Wechsel, auch wenn es die gewählten Lieder nicht mehr gibt
String? musicName(Set<String> chosen, List<WakeTone> tones) {
  if (chosen.contains(standardTone)) return standardName;
  final songs = tones.where((t) => chosen.contains(t.id)).toList();
  return switch (songs) {
    [] => null,
    [final song] => song.name,
    _ => '${songs.length} Lieder',
  };
}

// von den gewählten Liedern ist keins mehr da; more: es gibt noch andere
String? lostLine(List<AlarmRow> users, {required bool more}) {
  if (users.isEmpty) return null;
  final now = more ? 'alle Lieder im Wechsel' : 'den Standardton';
  if (users.length > 3) return '${users.length} Wecker spielen jetzt $now.';
  final times = _joined([
    ...{for (final a in users) clock(a.timeMin)},
  ]);
  return users.length == 1 ? 'Dein Wecker um $times spielt jetzt $now.' : 'Deine Wecker um $times spielen jetzt $now.';
}

const _dayMin = 24 * 60;

String _nth(int timeMin, int gapMin, int i) => clock((timeMin + i * gapMin) % _dayMin);

// „06:30“, eine Reihe „06:30 bis 06:45“
String alarmSpan(AlarmRow a) =>
    a.count == 1 ? clock(a.timeMin) : '${clock(a.timeMin)} bis ${_nth(a.timeMin, a.gapMin, a.count - 1)}';

String ringTimes(int timeMin, int count, int gapMin) {
  final first = [for (var i = 0; i < math.min(count, 6); i++) _nth(timeMin, gapMin, i)].join(', ');
  return count > 6 ? '$first … bis ${_nth(timeMin, gapMin, count - 1)}' : first;
}

String _clocks(List<AlarmRow> alarms) => _joined([for (final a in alarms) clock(a.timeMin)]);

String _joined(List<String> times) {
  times = [...times];
  final last = times.removeLast();
  return times.isEmpty ? last : '${times.join(', ')} und $last';
}

String _photo(int others) => 'Ein Foto beendet dann ${others == 1 ? 'beide' : 'alle'}.';

String _waitsFor(List<String> times) =>
    'Diese Reihe wartet, solange '
    '${times.length == 1 ? 'der Wecker um ${_joined(times)} noch läuft' : 'die Wecker um ${_joined(times)} noch laufen'}. '
    '${_photo(times.length)}';

String _extraWaits(List<String> times) =>
    'Dieser Wecker wartet, solange '
    '${times.length == 1 ? 'der Wecker um ${_joined(times)} noch klingelt' : 'die Wecker um ${_joined(times)} noch klingeln'}. '
    '${_photo(times.length)}';

String _onlyAfter(List<String> times, {required bool series}) =>
    '${series ? 'Diese Reihe' : 'Dieser Wecker'} klingelt nur, wenn '
    '${times.length == 1 ? 'der Wecker um ${_joined(times)} dann schon vorbei ist' : 'die Wecker um ${_joined(times)} dann schon vorbei sind'}.';

// Rust sagt, wer sich überschneidet; wer später anfängt, fällt aus oder wartet auf das Ende
List<String> clashLines(WakeAlarm own, List<AlarmRow> alarms) {
  final ids = wakeOverlaps(
    alarms: [
      own,
      for (final a in alarms)
        if (a.id != own.id) wakeAlarm(a),
    ],
    id: own.id,
  );
  // eine Reihe dauert höchstens 2,5 Stunden, ab einem halben Tag war also der andere zuerst dran
  int after(AlarmRow a) => (a.timeMin - own.timeMin) % _dayMin;
  final hit = alarms.where((a) => ids.contains(a.id)).toList()..sort((a, b) => after(a).compareTo(after(b)));
  final extra = dayOnly(own.only) != null;
  bool usual(AlarmRow a) => extraDay(a) == null;
  bool other(AlarmRow a) => usual(a) == extra;
  final same = hit.where((a) => after(a) == 0 && !other(a)).toList();
  bool ahead(AlarmRow a) => after(a) >= _dayMin ~/ 2;
  final next = extra ? hit.where((a) => after(a) > 0 && !ahead(a) && usual(a)).firstOrNull : null;
  final later = hit.where((a) => after(a) > 0 && !ahead(a) && !other(a)).toList();
  final earlier = hit.where((a) => ahead(a) && !other(a)).toList();
  // nach der letzten Weckzeit der früheren klingelt es noch 30 Minuten, erst danach ist die spätere dran
  final ownLast = (own.count - 1) * own.gapMin;
  int last(AlarmRow a) => after(a) + (a.count - 1) * a.gapMin;
  bool waitsForOwn(AlarmRow a) => a.count > 1 && last(a) >= ownLast + 30;
  bool ownWaits(AlarmRow a) => own.count > 1 && ownLast >= last(a) - _dayMin + 30;
  final waiting = later.where(waitsForOwn).toList();
  final late = later.where((a) => !waitsForOwn(a)).toList();
  final before = earlier.where(ownWaits).toList();
  final blocked = earlier.where((a) => !ownWaits(a)).toList();
  final series = own.count > 1;
  return [
    if (same.isNotEmpty)
      'Um ${clock(own.timeMin)} gibt es schon einen Wecker. Am selben Tag klingelt nur '
          '${same.every((a) => a.count == own.count) ? 'der ältere' : 'der mit mehr Weckzeiten'}.',
    if (hit.any((a) => after(a) == 0 && other(a)))
      extra
          ? 'Um ${clock(own.timeMin)} gibt es schon einen Wecker. Dann zählt nur sein Gegenstand.'
          : 'Um ${clock(own.timeMin)} gibt es schon einen Extra-Wecker. Dann zählt nur der Gegenstand ${series ? 'dieser Reihe' : 'dieses Weckers'}.',
    if (next != null) _taken(next),
    if (!extra)
      for (final a in hit.where((a) => ahead(a) && !usual(a)))
        'Klingelt der Extra-Wecker um ${clock(a.timeMin)} dann noch, übernimmt '
            '${series ? 'diese Reihe. Dann zählt nur ihr' : 'dieser. Dann zählt nur sein'} Gegenstand.',
    if (!extra)
      for (final a in hit.where((a) => after(a) > 0 && !ahead(a) && !usual(a)))
        'Der Extra-Wecker um ${clock(a.timeMin)} wartet, solange ${series ? 'diese Reihe' : 'dieser'} noch klingelt. ${_photo(1)}',
    if (extra && hit.any((a) => ahead(a) && usual(a)))
      _extraWaits([
        for (final a in hit)
          if (ahead(a) && usual(a)) clock(a.timeMin),
      ]),
    if (late.isNotEmpty)
      '${late.length == 1 ? 'Der Wecker um ${_clocks(late)} klingelt' : 'Die Wecker um ${_clocks(late)} klingeln'} '
          'nur, wenn ${series ? 'die Reihe' : 'dieser'} dann schon vorbei ist.',
    if (waiting.isNotEmpty)
      '${waiting.length == 1 ? 'Die Reihe um ${_clocks(waiting)} wartet' : 'Die Reihen um ${_clocks(waiting)} warten'}, '
          'solange ${series ? 'diese Reihe' : 'dieser Wecker'} noch läuft. ${_photo(waiting.length)}',
    if (before.isNotEmpty) _waitsFor([for (final a in before) clock(a.timeMin)]),
    if (blocked.isNotEmpty) _onlyAfter([for (final a in blocked) clock(a.timeMin)], series: series),
  ];
}

String _taken(AlarmRow by) =>
    'Klingelt es dann noch, übernimmt '
    '${by.count > 1 ? 'die Reihe um ${clock(by.timeMin)}. Dann zählt nur ihr' : 'der Wecker um ${clock(by.timeMin)}. Dann zählt nur sein'} '
    'Gegenstand.';

// knapp gestellt übernimmt diesmal der gesperrte, der Satz für jede Woche wäre dann falsch
List<String> extraLines(WakeAlarm own, List<AlarmRow> alarms, OwnRing? ring) => [
  ...clashLines(own, [
    for (final a in alarms)
      if (ring == null || !ring.cut.any((l) => l.alarmId == a.id)) a,
  ]),
  if (ring != null) ?cutLine(ring),
];

// Klingeltermine sind feste Zeitpunkte, angezeigt in der Zone des Handys
DateTime local(int atMs) => DateTime.fromMillisecondsSinceEpoch(atMs);

int _daysTo(int atMs, DateTime now) {
  final (at, today) = (local(atMs), now.toLocal());
  // in UTC gerechnet, sonst hat der Tag der Zeitumstellung nur 23 Stunden
  return DateTime.utc(at.year, at.month, at.day).difference(DateTime.utc(today.year, today.month, today.day)).inDays;
}

// „heute“, „morgen“, sonst der kurze Wochentag
String dayWord(int atMs, DateTime now) => switch (_daysTo(atMs, now)) {
  0 => 'heute',
  1 => 'morgen',
  _ => dayShort[local(atMs).weekday - 1],
};

String ringClock(int atMs) {
  final t = local(atMs);
  return clock(t.hour * 60 + t.minute);
}

String _stillRing(Iterable<Locked> hit) {
  final last = ringClock(hit.map((l) => l.lastMs).reduce(math.max));
  return hit.length > 1
      ? 'Die Wecker bis $last klingeln'
      : hit.single.lastMs > hit.single.atMs
      ? 'Die Reihe bis $last klingelt'
      : 'Der Wecker um $last klingelt';
}

// null, wenn kein laufender oder gesperrter Termin die Änderung aufhält
String? lockNote(Iterable<Locked> hit) => hit.isEmpty ? null : '${_stillRing(hit)} noch. Die Änderung gilt danach.';

Future<List<WakeSlot>> slotsOf(List<AlarmRow> alarms, String timeZone, DateTime now, {int days = 8}) => wakeNextSlots(
  alarms: [for (final a in alarms) wakeAlarm(a)],
  nowMs: now.millisecondsSinceEpoch,
  timeZone: timeZone,
  days: days,
  max: 4000,
);

// was gerade läuft und was gesperrt ist, weiß nur Kotlin; klemmt der Kanal, rechnet Dart allein
Future<int?> nextRing(Waker waker, List<AlarmRow> alarms, String timeZone, DateTime now) async {
  final slots = await loudSlots(waker, alarms, timeZone, now);
  try {
    return await waker.nextRing(slots, extras: extraIds(alarms));
  } on Exception {
    return slots.firstOrNull?.atMs;
  }
}

// Termine, die Kotlin nicht annimmt oder schon ausgelassen hat
Future<List<WakeSlot>> silentSlots(Waker waker, List<AlarmRow> alarms, String timeZone, DateTime now) async {
  try {
    final (frozen, dropped) = (await waker.locked(), await waker.dropped());
    // je Wecker einzeln, sonst verdeckt der eine den anderen zur selben Zeit
    final slots = [
      for (final a in alarms) ...await slotsOf([a], timeZone, now, days: 3),
    ];
    return [
      for (final s in slots)
        if (isSilent(s, frozen, dropped, now)) s,
    ];
  } on Exception {
    return const [];
  }
}

// je Wecker einzeln, sonst verdeckt ein ausgelassener den anderen zur selben Zeit
Future<List<WakeSlot>> loudSlots(Waker? waker, List<AlarmRow> alarms, String timeZone, DateTime now) async {
  final silent = {
    if (waker != null)
      for (final s in await silentSlots(waker, alarms, timeZone, now)) (s.alarmId, s.atMs),
  };
  if (silent.isEmpty) return slotsOf(alarms, timeZone, now);
  return [
    for (final a in alarms)
      for (final s in await slotsOf([a], timeZone, now))
        if (!silent.contains((s.alarmId, s.atMs))) s,
  ]..sort((a, b) => a.atMs.compareTo(b.atMs));
}

// klemmt der Kanal zu Kotlin, rechnet die Anzeige mit Dart allein
Future<List<Locked>?> lockedOrNull(Waker waker) async {
  try {
    return await waker.locked();
  } on Exception {
    return null;
  }
}

// before: was von diesem Wecker schon feststeht und vorher noch klingelt; cut: welche gesperrten ihn unterbrechen;
// behind: was dann noch laufen kann
typedef OwnRing = ({int atMs, List<Locked> before, List<Locked> cut, List<Locked> behind});

// wann dieser eine Wecker klingelt; edited: gerade gespeichert, was jetzt noch gesperrt ist, klingelt wie bisher
Future<OwnRing?> ownRing(
  Waker waker,
  WakeAlarm own,
  String timeZone,
  DateTime now, {
  bool edited = false,
  Set<String> extras = const {},
}) async {
  final slots = await wakeNextSlots(
    alarms: [own],
    nowMs: now.millisecondsSinceEpoch,
    timeZone: timeZone,
    // fällt heute aus, liegt der nächste bei einem einzigen Tag eine Woche weiter
    days: 9,
    max: 4000,
  );
  var all = const <Locked>[];
  var dropped = const <Dropped>[];
  try {
    all = await waker.locked();
    dropped = await waker.dropped();
  } on Exception {
    // klemmt der Kanal, rechnet die Anzeige mit Dart allein
  }
  // vor dem Speichern hält nur ein laufender auf, einen gesperrten gibt die Wecker-Seite frei
  final frozen = all.where((l) => l.alarmId == own.id && (edited || l.atMs <= now.millisecondsSinceEpoch)).toList();
  final others = [
    for (final l in all)
      if (l.alarmId != own.id && (dayOnly(own.only) != null || !extras.contains(l.alarmId))) l,
  ];
  bool stands(WakeSlot s) => frozen.any((l) => l.atMs == s.atMs);
  final next = slots.where((s) => !isSilent(s, frozen, dropped, now) && !(edited && stands(s))).firstOrNull;
  if (next == null) return null;
  final free = !stands(next) && next.atMs <= now.add(lockTime).millisecondsSinceEpoch;
  // nach der letzten Weckzeit klingelt es noch 30 Minuten
  final end = next.atMs + ((own.count - 1) * own.gapMin + 30) * 60000;
  return (
    atMs: next.atMs,
    before: stands(next) ? const <Locked>[] : frozen,
    cut: [
      if (free)
        for (final l in others)
          if (l.atMs >= next.atMs && l.atMs < end) l,
    ],
    behind: [
      if (!stands(next))
        for (final l in others)
          if (l.atMs < next.atMs && l.lastMs + 30 * 60000 > next.atMs) l,
    ],
  );
}

// null, wenn ihn kein anderer aufhält; eine Reihe holt nach, was nach dem Ende der anderen noch kommt
String? behindLine(OwnRing ring, AlarmRow own, {Set<String> extras = const {}}) {
  if (ring.behind.isEmpty) return null;
  if (extraDay(own) != null) {
    final usual = [
      for (final l in ring.behind)
        if (!extras.contains(l.alarmId)) ringClock(l.atMs),
    ];
    if (usual.isNotEmpty) return _extraWaits(usual);
  }
  final times = [for (final l in ring.behind) ringClock(l.atMs)];
  final ends = ring.behind.map((l) => l.lastMs).reduce(math.max) + 30 * 60000;
  final waits = own.count > 1 && ring.atMs + (own.count - 1) * own.gapMin * 60000 >= ends;
  return waits ? _waitsFor(times) : _onlyAfter(times, series: own.count > 1);
}

// null, wenn kein gesperrter dazwischenkommt
String? cutLine(OwnRing ring) {
  if (ring.cut.isEmpty) return null;
  final first = ring.cut.reduce((a, b) => b.atMs < a.atMs ? b : a);
  final at = ringClock(first.atMs);
  return first.lastMs > first.atMs
      ? 'Diesmal übernimmt die Reihe um $at, sobald sie dran ist. Dann zählt nur ihr Gegenstand.'
      : 'Diesmal übernimmt der Wecker um $at, sobald er dran ist. Dann zählt nur sein Gegenstand.';
}

// atMs fällt aus, again klingelt wieder; ein Extra-Wecker hat danach keinen Termin mehr
typedef Pause = ({int atMs, int? again});

// left: false lässt die Restzeit weg, TalkBack läse sie sonst jede Minute neu vor
String ringLine(OwnRing ring, DateTime now, {bool left = true}) {
  final when = whenRings(ring.atMs, now);
  if (ring.before.isNotEmpty) return '${_stillRing(ring.before)} noch wie bisher, danach $when.';
  return left ? 'Klingelt $when, ${timeLeft(ring.atMs, now)}.' : 'Klingelt $when.';
}

// „morgen um 06:30“, „am Samstag um 09:00“
String whenRings(int atMs, DateTime now) {
  final weekday = dayLong[local(atMs).weekday - 1];
  final day = switch (_daysTo(atMs, now)) {
    0 => 'heute',
    1 => 'morgen',
    < 7 => 'am $weekday',
    _ => 'nächsten $weekday',
  };
  return '$day um ${ringClock(atMs)}';
}

// echte Zeit, in der Nacht der Zeitumstellung also nicht der Abstand der Uhrzeiten; ab übermorgen in Tagen
String timeLeft(int atMs, DateTime now) {
  if (_daysTo(atMs, now) case final days when days > 1) return 'in $days Tagen';
  final ms = atMs - now.millisecondsSinceEpoch;
  return ms < 60000 ? 'in weniger als 1 Minute' : 'in ${_span((ms / 60000).ceil())}';
}

// so viel Platz hält die Seite für die Restzeit frei, sonst rutscht bei großer Schrift zur vollen Stunde alles
const widestLeft = 'in 23 Stunden 59 Minuten';

// steht unter der Überschrift; der Umbruch ist fest, damit die Zeile beim Herunterzählen nicht springt
String nextLine(int atMs, DateTime now) => 'Klingelt ${whenRings(atMs, now)},\n${timeLeft(atMs, now)}';

String _named(Ahead slot) =>
    slot.lastMs == slot.atMs ? 'Der Wecker um ${ringClock(slot.atMs)}' : 'Die Reihe um ${ringClock(slot.atMs)}';

// next: was in den nächsten Stunden noch klingelt; again: wann dieser wieder dran ist
String offLine(Ahead slot, DateTime now, {Ahead? next, int? again}) => switch ((next, again)) {
  (final next?, _) => '${_named(slot)} ist aus. Um ${ringClock(next.atMs)} klingelt noch einer.',
  (_, final again?) => '${_named(slot)} ist aus und klingelt wieder ${whenRings(again, now)}.',
  _ => '${_named(slot)} ist aus.',
};

String quitLine(Ahead slot) => '${_named(slot)} ist aus, auch an den nächsten Tagen.';

const tooLate = 'Zu spät, seine Uhrzeit ist schon da.';
const tooTight = 'Dafür ist es zu knapp.';

// welche Wecker gerade einen Termin auslassen, den ihre Einstellung noch kennt, und wann sie wieder klingeln
Future<Map<String, Pause>> pauses(List<AlarmRow> alarms, List<Dropped> off, String timeZone, DateTime now) async {
  final paused = <String, Pause>{};
  for (final a in alarms.where((a) => a.on && off.any((o) => o.alarmId == a.id))) {
    bool gone(WakeSlot s) => off.contains((alarmId: a.id, atMs: s.atMs));
    // fällt der einzige Tag aus, liegt der nächste eine Woche weiter
    final slots = await slotsOf([a], timeZone, now, days: 9);
    final first = slots.where(gone).firstOrNull;
    final again = slots.where((s) => !gone(s)).firstOrNull;
    if (first != null && (again != null || extraDay(a) != null)) {
      paused[a.id] = (atMs: first.atMs, again: again?.atMs);
    }
  }
  return paused;
}

String _span(int min) => [
  if (min >= 60) min < 120 ? '1 Stunde' : '${min ~/ 60} Stunden',
  if (min % 60 != 0) min % 60 == 1 ? '1 Minute' : '${min % 60} Minuten',
].join(' ');
