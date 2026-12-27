import 'dart:convert';

import 'package:device_calendar_plus/device_calendar_plus.dart' as device;

import '../data/cause.dart';
import '../data/db.dart';
import '../features/today/today.dart' show nextDay, ruleOf;
import '../src/rust/api/tasks.dart';
import '../src/rust/api/wall.dart' show WallEntry;

const localName = 'Kriegich';
// so hieß er früher
const _oldLocalName = 'schritt';

class Cal {
  const Cal({required this.id, required this.name, required this.account, required this.writable, required this.local});

  final String id;
  final String name;
  final String account;
  final bool writable;
  // ACCOUNT_TYPE_LOCAL, ohne Abgleich mit Google
  final bool local;

  bool get isSchritt => local && (name == localName || name == _oldLocalName);
}

class CalEvent {
  const CalEvent({
    required this.id,
    required this.calendarId,
    required this.title,
    required this.start,
    required this.end,
    this.allDay = false,
    this.free = false,
    this.canceled = false,
    this.declined = const [],
  });

  final String id;
  final String calendarId;
  final String title;
  final DateTime start;
  final DateTime end;
  final bool allDay;
  final bool free;
  final bool canceled;
  // E-Mail-Adressen der Teilnehmer, die abgesagt haben
  final List<String> declined;
}

class DayEvent {
  const DayEvent({required this.start, required this.end, required this.title, this.free = false});

  final DateTime start;
  final DateTime end;
  final String title;
  // steht in Heute, zählt aber nicht als belegt
  final bool free;
}

// device_calendar_plus ist vor 1.0, alles davon läuft hier durch
abstract class Calendars {
  Future<bool> permitted();

  Future<bool> requestPermission();

  Future<void> openSettings();

  Future<List<Cal>> list();

  Future<List<CalEvent>> events(DateTime from, DateTime to, List<String> ids);

  // null, wenn es den Termin nicht mehr gibt
  Future<CalEvent?> find(String eventId);

  Future<String> create(String calendarId, String title, DateTime start, DateTime end);

  Future<void> update(String eventId, String title, DateTime start, DateTime end);

  Future<void> delete(String eventId);

  Future<String> createLocal();
}

class PluginCalendars implements Calendars {
  final _plugin = device.DeviceCalendar.instance;

  @override
  Future<bool> permitted() async => await _plugin.hasPermissions() == device.CalendarPermissionStatus.granted;

  @override
  Future<bool> requestPermission() async =>
      await _plugin.requestPermissions() == device.CalendarPermissionStatus.granted;

  @override
  Future<void> openSettings() => _plugin.openAppSettings();

  @override
  Future<List<Cal>> list() async => [
    for (final c in await _plugin.listCalendars())
      Cal(id: c.id, name: c.name, account: c.accountName ?? '', writable: !c.readOnly, local: c.accountType == 'LOCAL'),
  ];

  @override
  Future<List<CalEvent>> events(DateTime from, DateTime to, List<String> ids) async {
    // eine leere Liste hieße beim Paket: alle Kalender
    if (ids.isEmpty) return const [];
    return [for (final e in await _plugin.listEvents(from, to, calendarIds: ids)) calEvent(e)];
  }

  @override
  Future<CalEvent?> find(String eventId) async {
    final e = await _plugin.getEvent(eventId);
    return e == null ? null : calEvent(e);
  }

  // ohne Erinnerung, sonst klingelt der Kalender zusätzlich zu schritt
  @override
  Future<String> create(String calendarId, String title, DateTime start, DateTime end) =>
      _plugin.createEvent(calendarId: calendarId, title: title, startDate: start, endDate: end, reminders: const []);

  @override
  Future<void> update(String eventId, String title, DateTime start, DateTime end) =>
      _plugin.updateEvent(instanceId: eventId, title: title, startDate: start, endDate: end);

  @override
  Future<void> delete(String eventId) => _plugin.deleteEvent(instanceId: eventId);

  @override
  Future<String> createLocal() => _plugin.createCalendar(name: localName);
}

CalEvent calEvent(device.Event e) => CalEvent(
  id: e.eventId,
  calendarId: e.calendarId,
  title: e.title,
  start: e.startDate,
  end: e.endDate,
  allDay: e.isAllDay,
  free: e.availability == device.EventAvailability.free,
  canceled: e.status == device.EventStatus.canceled,
  declined: [
    for (final a in e.attendees ?? const <device.Attendee>[])
      if (a.status == device.AttendeeStatus.declined && a.emailAddress != null) a.emailAddress!,
  ],
);

List<String> readIds(Setting p) => (jsonDecode(p.readCalendarIds) as List).cast<String>();

List<String> keywords(Setting p) => [
  for (final k in p.calKeywords.split(','))
    if (k.trim().isNotEmpty) k.trim().toLowerCase(),
];

// Gerätezeit; die Zone in den Einstellungen folgt dem Gerät
DateTime dayStart(String day, int dayStartMin) {
  final d = DateTime.parse(day);
  return DateTime(d.year, d.month, d.day, 0, dayStartMin);
}

// Umkehrung von dayStart: 01:00 bei Grenze 04:00 gehört noch zum Vortag
String appDayOf(DateTime at, int dayStartMin) {
  final t = at.toLocal();
  // mit der Wanduhr gerechnet, bei der Zeitumstellung läge sonst eine Stunde am falschen Tag
  return DateTime.utc(t.year, t.month, t.day, t.hour, t.minute - dayStartMin).toIso8601String().substring(0, 10);
}

// 01:00 gehört bei Tagesgrenze 04:00 ans Ende des App-Tags, liegt also schon im nächsten Kalendertag
DateTime _at(String day, int min, int dayStartMin) {
  final d = DateTime.parse(day);
  return DateTime(d.year, d.month, d.day + (min < dayStartMin ? 1 : 0), 0, min);
}

Future<List<CalEvent>> _read(Calendars cal, AppDb db, List<String> ids, DateTime from, DateTime to) async {
  if (!await cal.permitted()) return const [];
  final own = await db.ownEventIds();
  final accounts = {for (final c in await cal.list()) c.id: c.account.trim().toLowerCase()};
  return [
    // ganztägige (Urlaub, Geburtstage) zählen nicht als Termin
    for (final e in await cal.events(from, to, ids))
      if (!e.allDay && !e.canceled && !own.contains(e.id) && !_declined(e, accounts[e.calendarId])) e,
  ];
}

// Mika steht mit der Adresse des Kontos in der Teilnehmerliste; ein lokaler Kalender hat keine
bool _declined(CalEvent e, String? account) =>
    account != null && account.isNotEmpty && e.declined.any((mail) => mail.trim().toLowerCase() == account);

Future<List<DayEvent>> todayEvents(Calendars cal, AppDb db, List<String> ids) async {
  final p = await db.prefs();
  final day = await db.today();
  final events = await _read(cal, db, ids, dayStart(day, p.dayStartMin), dayStart(nextDay(day), p.dayStartMin));
  return [for (final e in events) DayEvent(start: e.start, end: e.end, title: e.title, free: e.free)]
    ..sort((a, b) => a.start.compareTo(b.start));
}

// was schon läuft, fehlt; dorthin lässt sich kein Weg mehr planen
Future<List<DayEvent>> upcomingEvents(Calendars cal, AppDb db, List<String> ids, DateTime from, DateTime to) async => [
  for (final e in await _read(cal, db, ids, from, to))
    if (!e.start.isBefore(from) && e.start.isBefore(to))
      DayEvent(start: e.start, end: e.end, title: e.title, free: e.free),
]..sort((a, b) => a.start.compareTo(b.start));

Future<List<(DateTime, DateTime)>> busy(Calendars cal, AppDb db, List<String> ids, DateTime from, DateTime to) async =>
    [
      for (final e in await _read(cal, db, ids, from, to))
        if (!e.free) (e.start, e.end),
    ];

// nur Zeitpunkte, nie ein Titel; null heißt, es wurde kein Kalender gelesen
Future<List<WallEntry>?> wallEntries(Calendars cal, AppDb db, DateTime from, DateTime to) async {
  final p = await db.prefs();
  final ids = readIds(p);
  if (!p.calendarOn || ids.isEmpty) return null;
  try {
    if (!await cal.permitted()) return null;
    final own = await db.ownEventIds();
    final accounts = {for (final c in await cal.list()) c.id: c.account.trim().toLowerCase()};
    final found = <(DateTime, bool)>[
      for (final a in await db.liveAppointments()) (a.at.toLocal(), false),
      for (final e in await cal.events(from, to, ids))
        if (!e.canceled && !_declined(e, accounts[e.calendarId])) ...[
          (e.start.toLocal(), !e.allDay && !own.contains(e.id)),
          for (final day in _laterDays(e)) (day, false),
        ],
    ];
    return [
      for (final (at, shown) in found)
        if (!at.isBefore(from) && at.isBefore(to)) WallEntry(atMs: at.millisecondsSinceEpoch, shown: shown),
    ];
  } catch (e) {
    logCause('Kalender für die Wand nicht gelesen', e);
    return null;
  }
}

// jeder Tag nach dem ersten, an dem der Termin noch läuft
Iterable<DateTime> _laterDays(CalEvent e) sync* {
  final (start, end) = (e.start.toLocal(), e.end.toLocal());
  for (var n = 1; ; n++) {
    final day = DateTime(start.year, start.month, start.day + n);
    if (!day.isBefore(end)) return;
    yield day;
  }
}

Future<String> ensureLocalCalendar(Calendars cal) async =>
    (await cal.list()).where((c) => c.isSchritt).firstOrNull?.id ?? await cal.createLocal();

typedef _Slot = ({String title, DateTime start, DateTime end, int min, bool single});

// einmalig, alle N Tage und pro Woche stünden sonst an jedem Tag bis zum Erledigen drin
const _single = {RepeatKind.once, RepeatKind.everyNDays, RepeatKind.perWeek};

Map<(String, String), _Slot> _wanted(
  List<Task> tasks,
  Map<String, List<String>> done,
  Map<String, List<Away>> aways,
  List<String> days,
  int dayStartMin,
) {
  final want = <(String, String), _Slot>{};
  for (final t in tasks) {
    final min = t.timeMin;
    if (!t.calendarSync || min == null || t.repeatKind == RepeatKind.loose) continue;
    final single = _single.contains(t.repeatKind);
    var open = false;
    for (final day in days) {
      final due = dueInfo(
        rule: ruleOf(t),
        start: t.startDay,
        day: day,
        done: done[t.id] ?? const [],
        aways: aways[t.id] ?? const [],
      ).due;
      if (due == DueState.notToday || (due == DueState.open && single && open)) continue;
      open |= due == DueState.open;
      final start = _at(day, min, dayStartMin);
      want[(t.id, day)] = (
        title: due == DueState.done ? '${t.title} (erledigt)' : t.title,
        start: start,
        end: start.add(const Duration(minutes: 30)),
        min: min,
        single: single,
      );
    }
  }
  return want;
}

// fasst nur Termine aus CalLinks an und schreibt nur, was sich geändert hat
Future<void> syncTasks(AppDb db, Calendars cal) async {
  final p = await db.prefs();
  final today = await db.today();
  var links = await db.linksFrom(today);
  // aus und nichts mehr eingetragen: dann bleibt der Kalender ganz unberührt
  if (!p.calendarOn && links.every((l) => l.gone)) return;
  if (!await cal.permitted()) return;
  final target = p.targetCalendarId;
  final writable = p.calendarOn && target != null && (await cal.list()).any((c) => c.id == target && c.writable);
  final days = [today];
  while (days.length < 14) {
    days.add(nextDay(days.last));
  }
  final done = <String, List<String>>{};
  for (final c in await db.liveCompletions()) {
    done.putIfAbsent(c.taskId, () => []).add(c.localDay);
  }
  final want = writable
      ? _wanted(await db.liveTasks(), done, await db.aways(), days, p.dayStartMin)
      : <(String, String), _Slot>{};

  // ein offener Termin von früher wandert mit, statt dass jeden Tag ein neuer dazukommt; gone und moved wandern mit
  final linked = {for (final l in links) (l.taskId, l.localDay)};
  for (final (taskId, day) in [
    for (final MapEntry(:key, :value) in want.entries)
      if (value.single && !linked.contains(key)) key,
  ]) {
    final last = await db.lastLinkBefore(taskId, today);
    if (last == null || linked.any((k) => k.$1 == taskId)) continue;
    // seitdem erledigt, dann ist das eine neue Runde mit eigenem Termin
    if ((done[taskId] ?? const []).any((d) => d.compareTo(last.localDay) >= 0 && d.compareTo(today) < 0)) continue;
    await db.moveLink(last, day);
    linked.add((taskId, day));
  }
  links = await db.linksFrom(today);

  final shown = {
    for (final e in await cal.events(dayStart(today, p.dayStartMin), dayStart(nextDay(days.last), p.dayStartMin), [
      ...{for (final l in links) l.calendarId, ?target},
    ]))
      e.id: e,
  };

  for (final l in links) {
    final key = (l.taskId, l.localDay);
    final slot = want.remove(key);
    if (l.gone) continue;
    try {
      // nicht im Fenster heißt nicht gelöscht, er kann verschoben oder von gestern mitgewandert sein
      final e = shown[l.eventId] ?? await cal.find(l.eventId);
      // genau auf der Zeit der Aufgabe ist nie verschoben, auch wenn markWritten nach dem letzten update fehlt
      final onSlot =
          e != null && slot != null && e.start.isAtSameMomentAs(slot.start) && e.end.isAtSameMomentAs(slot.end);
      if (e == null) {
        await db.markGone(l);
      } else if (slot == null || l.calendarId != target) {
        await cal.delete(e.id);
        await db.dropLink(l);
        if (slot != null) want[key] = slot;
      } else if (!onSlot &&
          (l.moved ||
              e.start.millisecondsSinceEpoch != l.wroteStartMs ||
              e.end.millisecondsSinceEpoch != l.wroteEndMs) &&
          l.taskMin == slot.min) {
        // von Hand verschoben: die Zeit gehört Mika, bis er die Uhrzeit der Aufgabe ändert
        if (!l.moved) await db.markMoved(l);
        if (e.title != slot.title) await cal.update(e.id, slot.title, e.start, e.end);
      } else {
        final stale = e.title != slot.title || !onSlot;
        if (stale) await cal.update(e.id, slot.title, slot.start, slot.end);
        // auch ohne Schreiben: Mika kann die Aufgabe genau auf die Zeit gestellt haben, auf die er den Termin zog
        if (l.moved ||
            l.taskMin != slot.min ||
            l.wroteStartMs != slot.start.millisecondsSinceEpoch ||
            l.wroteEndMs != slot.end.millisecondsSinceEpoch) {
          await db.markWritten(l, slot.start, slot.end, slot.min);
        }
      }
    } on device.DeviceCalendarException {
      // ein Termin, der sich nicht mehr anfassen lässt, soll nicht jeden weiteren Abgleich abbrechen
      await db.markGone(l);
    }
  }
  for (final MapEntry(key: (taskId, day), value: slot) in want.entries) {
    final id = await cal.create(target!, slot.title, slot.start, slot.end);
    await db.saveLink(taskId, day, target, id, slot.start, slot.end, slot.min);
  }
}
