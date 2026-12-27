import 'package:flutter/widgets.dart' show StringCharacters;

import '../../data/db.dart';
import '../../src/rust/api/tasks.dart';
import '../today/today.dart';

const dayShort = ['Mo', 'Di', 'Mi', 'Do', 'Fr', 'Sa', 'So'];

// Komma statt Punkt, der Mittelpunkt trennt schon die Teile der Metazeile
String repeatLabel(RepeatRule r) => switch (r.kind) {
  RepeatKind.once => 'einmalig',
  RepeatKind.daily => 'täglich',
  RepeatKind.weekdays => [
    for (var i = 0; i < 7; i++)
      if (r.weekdays & (1 << i) != 0) dayShort[i],
  ].join(', '),
  RepeatKind.perWeek => '${r.perWeek}× pro Woche',
  RepeatKind.everyNDays => 'alle ${r.everyN} Tage',
  RepeatKind.loose => 'bei Gelegenheit, ${roughly(r.everyN)}',
};

String roughly(int days) => 'etwa alle $days Tage';

String clock(int min) => '${(min ~/ 60).toString().padLeft(2, '0')}:${(min % 60).toString().padLeft(2, '0')}';

// aufgerundet, damit nie „noch 0 Minuten“ dasteht
String aboutMinutes(int secs) => switch ((secs / 60).ceil()) {
  1 => 'noch etwa 1 Minute',
  final n => 'noch etwa $n Minuten',
};

// Einnahmezeit ohne Uhrzeit, in Rust WAKE_SLOT
const wakeSlot = 24 * 60;

String slotLabel(int min) => min == wakeSlot ? 'nach dem Aufwachen' : clock(min);

String slotTitle(int min) => min == wakeSlot ? 'Nach dem Aufwachen' : clock(min);

String slotAt(int min) => min == wakeSlot ? slotLabel(min) : 'um ${clock(min)}';

int bySlot(int a, int b) => (a == wakeSlot ? -1 : a).compareTo(b == wakeSlot ? -1 : b);

bool inQuiet(int min, Setting prefs) {
  final from = prefs.quietFromMin, to = prefs.quietToMin;
  if (from == to) return false;
  return from < to ? min >= from && min < to : min >= from || min < to;
}

const areaLabels = {
  Area.haushalt: 'Haushalt',
  Area.essen: 'Essen',
  Area.koerper: 'Körper',
  Area.kontakt: 'Kontakt',
  Area.sonstiges: 'Sonstiges',
};

const reminderLabels = {
  Reminder.off: 'keine',
  Reminder.gentle: 'sanft',
  Reminder.normal: 'normal',
  Reminder.persistent: 'hartnäckig',
};

const proofLabels = {
  Proof.none: 'keiner',
  Proof.note: 'Notiz',
  Proof.photo: 'Foto',
  Proof.timer: 'Timer',
  Proof.place: 'Ort',
};

String shortDay(String day) {
  final d = DateTime.parse(day);
  return '${dayShort[d.weekday - 1]},\u00a0${d.day}.${d.month}.';
}

int daysFrom(String from, String to) =>
    DateTime.parse('${to}T00:00:00Z').difference(DateTime.parse('${from}T00:00:00Z')).inDays;

String lastDone(String last, String day, {required int every}) => switch (daysFrom(last, day)) {
  0 => 'heute erledigt',
  1 => 'zuletzt gestern',
  final n when n < 14 => 'zuletzt vor $n Tagen',
  // eine große Zahl liest sich wie ein Vorwurf
  final n when n >= every => 'schon länger her',
  final n when n < 60 => 'zuletzt vor ${n ~/ 7} Wochen',
  final n => 'zuletzt vor ${n ~/ 30} Monaten',
};

bool _awayOn(List<Away> aways, String day) =>
    aways.any((a) => a.fromDay.compareTo(day) <= 0 && (a.toDay == null || day.compareTo(a.toDay!) < 0));

// null, wenn sie nicht verschoben ist
String? awayText(DueInfo due, List<Away> aways, String day) => switch (due.nextDay) {
  _ when due.putAway => 'Weggelegt',
  final next? when _awayOn(aways, day) => 'Wieder dran am ${shortDay(next)}',
  _ => null,
};

String? _dueText(Task t, DueInfo due, String day) => switch ((due.due, due.lastDone, due.nextDay)) {
  _ when due.putAway => 'weggelegt',
  // ab 8 Tagen verriete die Zahl nach einer Pause deren Länge
  (DueState.open, final String last, _) when t.repeatKind == RepeatKind.everyNDays && daysFrom(last, day) < 8 =>
    lastDone(last, day, every: t.everyN),
  (DueState.notToday, _, final String next) => switch (daysFrom(day, next)) {
    1 => 'morgen',
    final n => 'in $n Tagen',
  },
  _ => null,
};

const maxCue = 60;

final _lead = RegExp(r"^\s*(?:wenn(?:[\s.…,:]+|$))*(wenn[’'´`]?s(?:\s+|$))?", caseSensitive: false);
final _tail = RegExp(r'[\s.…,:!?]*(?:,\s*dann[\s.…,:!?]*)*$', caseSensitive: false);

String withoutWenn(String typed) => typed.replaceFirstMapped(_lead, (m) => m[1] == null ? '' : 'es ');

// „Wenn“ und „, dann“ setzt die App selbst dazu
String cueText(String typed) =>
    withoutWenn(typed)
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceFirst(_tail, '')
        .characters
        .take(maxCue)
        .string
        // der Schnitt kann hinter einem Komma liegen
        .replaceFirst(_tail, '');

String metaLine(Task t, DueInfo due, String day, {bool cue = true}) => [
  areaLabels[t.area],
  if (cue && t.cue.isNotEmpty) 'Wenn ${t.cue}',
  repeatLabel(ruleOf(t)),
  ?_dueText(t, due, day),
].join(' · ');

// room auf „Heute“, last unter „Haushalt“, wo der Raum schon darübersteht
String choreLine(Task t, {String? room, String? last}) =>
    [?room, ?last, if (t.minutes case final min?) '$min\u00a0min'].join(' · ');
