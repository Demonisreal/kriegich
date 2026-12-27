import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../calendar/calendar.dart';
import '../data/car.dart';
import '../data/cause.dart';
import '../data/db.dart';
import '../data/focus.dart';
import '../data/money.dart';
import '../data/signs.dart' show isOrder;
import '../data/trips.dart';
import '../features/car/due.dart' show carNotices, carTimes;
import '../features/money/deadline.dart' show deadlineNotices, deadlineTimes;
import '../features/tasks/labels.dart' show inQuiet;
import '../features/today/today.dart';
import '../features/trips/trip_pings.dart' show beforeLeave, tripPings;
import '../jam/jam.dart';
import '../src/rust/api/late.dart' show daySpan;
import '../src/rust/api/motivation.dart';
import '../src/rust/api/remind.dart';
import '../src/rust/api/tag.dart' show dayAt;
import '../wake/wake.dart';
import 'notifier.dart';
import 'texts.dart';

// Android nimmt je App 500 Alarme an, plan() braucht davon höchstens 450
const _mostNotices = 40;
// das Setzen aller Pings kann dauern, was so bald kommt, geht vor
const _soonest = Duration(minutes: 15);
// so weit zurück kann ein stiller Tag eine Frist noch schieben
const _quietBack = 11;

typedef _Due = ({Ping ping, String? payload});

// löscht alle geplanten Pings und setzt sie neu, was gilt, entscheidet plan() in Rust
class Replanner {
  Replanner(
    this.db,
    this.notifier,
    this.calendars, {
    this.waker,
    this.vision,
    this.dir,
    this.jams,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final AppDb db;
  final Notifier notifier;
  final Calendars calendars;
  // ohne waker bleibt der Wecker außen vor
  final Waker? waker;
  final Vision? vision;
  final Directory? dir;
  // ohne jams bleibt jeder Weg ohne Stauwarnung
  final Jams? jams;
  final DateTime Function() _now;
  late final Future<PingTexts> _texts = PingTexts.load();
  StreamSubscription<void>? _changes;
  Timer? _soon;
  // wann die erste noch nicht geplante Änderung kam
  DateTime? _changed;
  // zwei zugleich schrieben dieselbe targets.json
  Future<bool> _arming = Future.value(true);
  bool _busy = false;
  bool _again = false;
  // was beim Plugin liegt; null heißt unbekannt, dann wird alles neu gesetzt
  List<_Due>? _last;
  var _lastNotices = const <Notice>[];
  bool? _lastExact;
  Armed? _armed;
  // gesperrt: neu geplant wird erst nach dem Entsperren, die gesetzten Alarme laufen weiter
  bool held = false;
  // beim Einspielen, _unlock darf das nicht aufheben
  bool _stopped = false;
  Completer<void>? _running;

  void start() {
    _changes = db.changes.listen((_) {
      _changed ??= _now();
      _soon?.cancel();
      _soon = Timer(const Duration(milliseconds: 500), replan);
    });
    jams?.weather.addListener(_moved);
  }

  // der Startort steht nicht in der Datenbank
  void _moved() {
    if (jams!.moved) unawaited(replan());
  }

  void dispose() {
    jams?.weather.removeListener(_moved);
    _changes?.cancel();
    _soon?.cancel();
  }

  // kommt zurück, wenn nichts mehr plant, oder nach within
  Future<void> stop({Duration within = const Duration(seconds: 10)}) async {
    _stopped = true;
    dispose();
    await Future.wait([_arming, if (_busy) _running!.future]).timeout(within, onTimeout: () => []);
  }

  void resume() {
    if (!_stopped) return;
    _stopped = false;
    start();
    unawaited(replan());
  }

  Future<void> replan() async {
    if (held || _stopped) return;
    if (_busy) {
      _again = true;
      return;
    }
    _busy = true;
    final running = _running = Completer<void>();
    try {
      do {
        _again = false;
        await _wake();
        await _run();
        // CalLinks stehen nicht in db.changes, das Schreiben stößt also kein neues Planen an
        await syncTasks(db, calendars);
      } while (_again && !_stopped);
    } finally {
      _busy = false;
      running.complete();
      // auch nach einem Fehler: die Änderung, die währenddessen kam, soll nicht verloren gehen
      if (_again) unawaited(replan());
    }
  }

  // ohne auf Pings und Kalender zu warten; false: die Änderung ist nicht gestellt
  Future<bool> arm() async => !held && await _wake();

  // zuerst und für sich: ein früher Rücksprung oder Fehler in _run darf den Wecker nicht verhindern
  Future<bool> _wake() => _arming = _arming.then((_) => _armNow());

  Future<bool> _armNow() async {
    final waker = this.waker;
    if (waker == null || _stopped) return false;
    final now = _now();
    // Kotlin nimmt einen fälligen Termin nur 60 Sekunden lang an
    final oldest = now.subtract(const Duration(seconds: 58));
    final changed = _changed;
    _changed = null;
    final since = changed == null || changed.isAfter(now)
        ? now
        : changed.isBefore(oldest)
        ? oldest
        : changed;
    try {
      _armed = await armWake(db, waker, vision!, dir!, await db.prefs(), now, since: since, last: _armed);
      wakeFailed.value = false;
      return true;
    } catch (e, stack) {
      wakeFailed.value = true;
      _changed = since;
      // was in Kotlin steht, ist jetzt unklar
      _armed = null;
      debugPrintStack(stackTrace: stack, label: 'Wecker nicht gestellt: ${causeOf(e)}');
      return false;
    }
  }

  Future<void> _run() async {
    final (prefs, tasks, meds, appts, alarms, alarmOff, day, motivation) = await db.transaction(() async {
      final prefs = await db.prefs();
      final tasks = await db.allTasks();
      final appts = prefs.apptsOn ? await db.liveAppointments() : const <Appointment>[];
      final alarms = waker == null ? const <AlarmRow>[] : (await db.activeWake()).alarms;
      final day = dayAt(atMs: _now().millisecondsSinceEpoch, timeZone: prefs.timeZone, dayStartMin: prefs.dayStartMin);
      final motivation = await motivationInput(db, day, tasks: tasks);
      return (prefs, tasks, await db.liveMeds(), appts, alarms, await db.alarmOff(day), day, motivation);
    });
    // vor allem anderen, der frühe Ausstieg unten gilt nur für das Plugin
    final driven = await _jams(prefs);
    String appDay(DateTime at) =>
        dayAt(atMs: at.millisecondsSinceEpoch, timeZone: prefs.timeZone, dayStartMin: prefs.dayStartMin);
    // zwei Stunden vorher, aus der Ruhezeit heraus schon am Vorabend, wie prep_at in Rust
    bool toldYesterday(DateTime start) {
      final at = start.subtract(const Duration(hours: 2)).toLocal();
      return appDay(start) == day && (appDay(at) != day || inQuiet(at.hour * 60 + at.minute, prefs));
    }

    try {
      await notifier.clearPast(
        day,
        prep: appts.any((a) => a.at.isAfter(_now()) && toldYesterday(a.at)),
        leave: appDay(_now().subtract(beforeLeave)) != day,
      );
    } catch (e) {
      logCause('Alte Erinnerungen nicht weggeräumt', e);
    }
    final run = await _session(prefs);
    final focus = run == null ? null : _focus(run, tasks, motivation);
    if (focus == null) {
      try {
        await notifier.clearFocus();
      } catch (e) {
        logCause('Ping zum Timer nicht weggeräumt', e);
      }
    }
    final spans = await busyAhead(db, calendars, prefs, _now());

    final notices = await _notices(prefs, day, spans, motivation, driven);
    // vor dem ersten Tagesziel gibt es sonst nichts zu erinnern
    final input = motivation == null
        ? null
        : RemindInput(
            nowMs: _now().millisecondsSinceEpoch,
            timeZone: prefs.timeZone,
            dayStartMin: prefs.dayStartMin,
            quietFromMin: prefs.quietFromMin,
            quietToMin: prefs.quietToMin,
            firstDay: motivation.firstDay,
            goals: motivation.goals,
            goalDays: motivation.goalDays,
            auto: motivation.auto,
            events: motivation.events,
            remindersOn: prefs.remindersOn,
            tasks: [
              for (final (i, t) in tasks.indexed)
                RemindTask(
                  id: t.id,
                  facts: motivation.tasks[i],
                  level: Level.values.byName(t.reminderLevel.name),
                  timeMin: t.timeMin,
                  order: isOrder(t.title, meds),
                ),
            ],
            busy: [
              for (final (start, end) in spans)
                Busy(fromMs: start.millisecondsSinceEpoch, toMs: end.millisecondsSinceEpoch),
            ],
            meds: motivation.meds,
            medsOn: motivation.medsOn,
            preps: [
              for (final a in appts)
                if (a.at.isAfter(_now())) PrepFact(id: a.id, atMs: a.at.millisecondsSinceEpoch),
            ],
            alarms: [for (final a in alarms) wakeAlarm(a)],
            alarmOffMs: alarmOff?.millisecondsSinceEpoch,
            openedMs: prefs.openedAt?.millisecondsSinceEpoch,
            small: motivation.small,
            focus: focus,
          );
    final pings = input == null ? const <Ping>[] : await plan(input: input);
    final behind = input == null ? const <List<String>>[] : await pingMeds(input: input);
    final texts = await _texts;
    final exact = await notifier.canExact();
    // eine Sekunde Luft: das Plugin wirft bei Zeiten, die beim Setzen schon vorbei sind
    final cut = _now().millisecondsSinceEpoch + 1000;
    final starts = {for (final a in appts) a.id: a.at};
    final due = [
      for (final (i, ping) in pings.indexed)
        if (ping.atMs > cut)
          (ping: ping, payload: pingPayload(ping, behind[i], appt: starts[ping.taskIds.firstOrNull])),
    ];
    bool ahead(Notice n) => n.at.millisecondsSinceEpoch > cut;
    final own = notices.where(ahead).take(_mostNotices).toList();
    final left = _last?.where((p) => p.ping.atMs > cut).toList();
    // das Plugin schreibt bei jedem Setzen die ganze Liste neu, darum nur bei echter Änderung
    if (left != null &&
        exact == _lastExact &&
        _same(due, left) &&
        listEquals(own, _lastNotices.where(ahead).toList())) {
      return;
    }

    _last = null;
    await notifier.cancelPending();
    final placed = <Notice>[];
    Future<void> place(Iterable<Notice> some) async {
      for (final notice in some) {
        try {
          await notifier.scheduleNotice(notice, exact: exact);
          placed.add(notice);
        } catch (e) {
          logCause('Meldung nicht gestellt', e);
        }
      }
    }

    final soon = _now().add(_soonest);
    await place(own.where((n) => n.at.isBefore(soon)));
    final set = <_Due>[];
    for (final one in due) {
      try {
        await notifier.schedule(one.ping, texts.of(one.ping), exact: exact, payload: one.payload);
        set.add(one);
      } catch (e) {
        logCause('Erinnerung nicht gestellt', e);
      }
    }
    await place(own.where((n) => !n.at.isBefore(soon)));
    // Kotlin hält Abstand zu den Medikamenten, die stehen erst jetzt
    if (driven.isNotEmpty) {
      final kept = await _jams(prefs);
      if (!kept.containsAll(driven)) {
        final back = await _notices(prefs, day, spans, motivation, kept);
        await place(back.where((n) => ahead(n) && !own.contains(n)).take(_mostNotices));
      }
    }
    _last = set;
    _lastNotices = placed;
    _lastExact = exact;
  }

  Future<FocusRun?> _session(Setting prefs) async {
    try {
      return await db.transaction(() async {
        try {
          final run = await db.focusRun();
          if (run != null) daySpan(day: run.localDay, timeZone: prefs.timeZone, dayStartMin: prefs.dayStartMin);
          return run;
        } catch (e) {
          logCause('Timer unlesbar, wird entfernt', e);
          await db.stopFocus();
          return null;
        }
      });
    } catch (e) {
      logCause('Unlesbarer Timer nicht entfernt', e);
      return null;
    }
  }

  // null, wenn es nichts mehr abzuhaken gibt, der Ping verspräche es sonst trotzdem
  FocusFact? _focus(FocusRun run, List<Task> tasks, MotivationInput? motivation) {
    final i = tasks.indexWhere((t) => t.id == run.taskId && t.deletedAt == null);
    if (i < 0 || (motivation?.tasks[i].done.any((d) => d.day == run.localDay) ?? false)) return null;
    return FocusFact(taskId: tasks[i].id, day: run.localDay, endsAtMs: run.endsAt.millisecondsSinceEpoch);
  }

  // jeder Bereich für sich; was hier scheitert, hält Medikamente und Erinnerungen nicht auf
  Future<List<Notice>> _notices(
    Setting prefs,
    String day,
    List<(DateTime, DateTime)> spans,
    MotivationInput? motivation,
    Set<String> driven,
  ) async {
    final now = _now();
    Future<Map<String, DateTime?>> quiet() => quietDays(db, day, now, motivation);

    Future<List<Notice>> trips() async {
      final ahead = await db.tripsAfter(now);
      if (ahead.isEmpty) return const [];
      return tripPings(ahead, prefs, now, busy: spans, jams: driven, silent: (await quiet()).containsKey);
    }

    Future<List<Notice>> deadlines() async {
      final items = await db.liveMoneyItems();
      if (items.isEmpty) return const [];
      return deadlineNotices(deadlineTimes(items: items, prefs: prefs, silent: await quiet(), now: now));
    }

    Future<List<Notice>> car() async {
      final plaque = await db.plaqueToPing(now);
      if (plaque == null) return const [];
      return carNotices(carTimes(plaque, prefs: prefs, silent: await quiet(), now: now));
    }

    return [
      if (prefs.tripsOn) ...await _area('Wege', trips),
      if (prefs.moneyOn && prefs.remindersOn) ...await _area('Fristen', deadlines),
      if (prefs.carOn && prefs.remindersOn) ...await _area('Auto', car),
    ]..sort((a, b) => a.at.compareTo(b.at));
  }

  // nimmt Kotlin sie nicht an, meldet sich die App zum Losgehen wie ohne Autobahn
  Future<Set<String>> _jams(Setting prefs) async {
    final jams = this.jams;
    if (jams == null) return const {};
    try {
      final ahead = prefs.tripsOn ? await db.tripsAfter(_now()) : const <Trip>[];
      return await jams.give(ahead, ahead.isEmpty ? const [] : await db.liveWays(), prefs.timeZone);
    } catch (e) {
      logCause('Stau nicht geplant', e);
      return const {};
    }
  }

  Future<List<Notice>> _area(String name, Future<List<Notice>> Function() read) async {
    try {
      return await read();
    } catch (e) {
      logCause('$name nicht geplant', e);
      return const [];
    }
  }
}

// 31 Tage, damit auch die dünnen Pings ab Tag 7 Termine meiden
Future<List<(DateTime, DateTime)>> busyAhead(AppDb db, Calendars calendars, Setting prefs, DateTime now) async =>
    prefs.calendarOn ? await busy(calendars, db, readIds(prefs), now, now.add(const Duration(days: 31))) : const [];

Future<Map<String, DateTime?>> quietDays(AppDb db, String day, DateTime now, MotivationInput? motivation) async {
  final events = await db.liveTokenEvents();
  final days = _quietDays(events, from: daysBefore(calendarDay(now), _quietBack));
  final tapped = events.any((e) => e.kind == TokenKind.quiet && e.forDay == day);
  // ob ein Ruhetag heute wirklich gilt, weiß nur Rust; quietToday zählte auch die kleinere Ansicht mit
  if (motivation != null && !tapped && !(await standing(input: motivation)).restToday) days.remove(day);
  return days;
}

// Tag und seit wann er still ist, null: schon vorher geplant
Map<String, DateTime?> _quietDays(List<TokenEvent> events, {required String from}) {
  final days = <String, DateTime?>{};
  for (final e in events) {
    if (e.kind == TokenKind.rescue || e.forDay.compareTo(from) < 0) continue;
    days.putIfAbsent(e.forDay, () => e.onDay == e.forDay ? e.createdAt : null);
  }
  return days;
}

bool _same(List<_Due> a, List<_Due> b) {
  if (a.length != b.length) return false;
  for (final (i, (ping: p, :payload)) in a.indexed) {
    final q = b[i].ping;
    // auch der Payload: ein neuer Termin zur selben Zeit löst den gelöschten ab
    if (payload != b[i].payload ||
        p.id != q.id ||
        p.atMs != q.atMs ||
        p.kind != q.kind ||
        p.count != q.count ||
        p.evening != q.evening) {
      return false;
    }
  }
  return true;
}
