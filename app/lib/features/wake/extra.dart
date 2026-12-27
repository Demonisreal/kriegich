import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/trips.dart';
import '../../src/rust/api/trip.dart';
import '../../src/rust/api/wake.dart';
import '../../theme.dart';
import '../../wake/wake.dart';
import '../tasks/editor_screen.dart' show Edited;
import '../tasks/labels.dart' show clock;
import '../trips/trips.dart';
import 'labels.dart';
import 'lens.dart';
import 'target_screen.dart';

const notArmed = 'Der Wecker ließ sich nicht stellen. Schließ Kriegich und öffne es neu.';

// trip null: den Weg gibt es nicht mehr; next null: anpassen geht nicht, warum, steht in why
typedef MovedExtra = ({AlarmRow alarm, Trip? trip, TripExtra? next, String? why});

Map<String, MovedExtra> movedExtras(List<AlarmRow> alarms, List<Trip> trips, String timeZone, DateTime now) {
  final nowMs = now.millisecondsSinceEpoch;
  final moved = <String, MovedExtra>{};
  for (final a in alarms) {
    if (!a.on || a.tripId == null || extraDay(a) == null) continue;
    if (!wakeInTime(alarm: wakeAlarm(a), nowMs: nowMs, timeZone: timeZone)) continue;
    final trip = trips.where((t) => t.id == a.tripId).firstOrNull;
    if (trip == null) {
      moved[a.id] = (alarm: a, trip: null, next: null, why: 'Den Weg dazu gibt es nicht mehr.');
      continue;
    }
    final times = tripTimes(tripFact(trip), timeZone);
    if (a.tripStart?.isAtSameMomentAs(times.start) ?? false) continue;
    final next = tripExtra(trip: tripFact(trip), nowMs: nowMs, timeZone: timeZone);
    if (a.tripStart == null && next?.day == a.onlyDay && next?.timeMin == a.timeMin) continue;
    moved[a.id] = next != null && !next.tooClose
        ? (alarm: a, trip: trip, next: next, why: null)
        : (
            alarm: a,
            trip: trip,
            next: null,
            why: !times.fromBed
                ? 'Anpassen geht nicht, der Weg beginnt nicht mehr am Morgen.'
                : times.start.isAfter(now) && next == null
                ? 'Anpassen geht noch nicht, der Weg ist mehr als 7 Tage hin.'
                : tooTight,
          );
  }
  return moved;
}

String movedLine(MovedExtra m) {
  final at = clock(m.alarm.timeMin);
  if (m.next?.day == m.alarm.onlyDay) return 'Dein Extra-Wecker steht noch auf $at.';
  return 'Dein Extra-Wecker steht noch auf $at ${_onDay(extraDay(m.alarm)!)}.';
}

String _onDay(DateTime day) => 'am ${day.day}. ${months[day.month - 1]}';

// wer ihn selbst speichert, hat sich entschieden, dann fragt die App nicht mehr nach
Future<AlarmsCompanion> decided(AppDb db, AlarmRow alarm, AlarmsCompanion edited, String timeZone, DateTime now) async {
  final trip = extraDay(alarm) == null
      ? null
      : (await db.tripsAfter(now)).where((t) => t.id == alarm.tripId).firstOrNull;
  return edited.copyWith(
    tripId: Value(trip?.id),
    tripStart: Value(trip == null ? null : tripTimes(tripFact(trip), timeZone).start),
  );
}

// der nächste übliche an diesem Tag, sonst der zuletzt geänderte
AlarmRow? usualFor(List<AlarmRow> alarms, TripExtra extra) {
  final usual = [
    for (final a in alarms)
      if (extraDay(a) == null) a,
  ];
  int after(AlarmRow a) => (a.timeMin - extra.timeMin) % (24 * 60);
  final sameDay = [
    for (final a in usual)
      if (a.on && a.weekdays & _bit(extra.day) != 0) a,
  ]..sort((a, b) => after(a).compareTo(after(b)));
  return sameDay.firstOrNull ?? (usual..sort((a, b) => b.updatedAt.compareTo(a.updatedAt))).firstOrNull;
}

int _bit(String day) => 1 << (DateTime.parse(day).weekday - 1);

class ExtraNote extends StatelessWidget {
  const ExtraNote(this.moved, {super.key, this.soft, required this.onAdjust, required this.onDrop});

  final MovedExtra moved;
  final Color? soft;
  final VoidCallback onAdjust;
  final VoidCallback onDrop;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final at = clock(moved.alarm.timeMin);
    Widget button(IconData icon, String word, String spoken, VoidCallback onTap) => TextButton.icon(
      onPressed: onTap,
      style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
      icon: Icon(icon, size: iconSize(context)),
      label: Text(word, semanticsLabel: spoken),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(movedLine(moved), style: type.bodyLarge),
        if (moved.why case final why?)
          Text(why, style: type.bodyMedium!.copyWith(color: soft ?? Palette.of(context).inkSoft)),
        Wrap(
          spacing: 4,
          children: [
            if (moved.next case final next?)
              button(Icons.update_rounded, 'Anpassen', 'Extra-Wecker auf ${clock(next.timeMin)} anpassen', onAdjust),
            button(Icons.delete_outline_rounded, 'Löschen', 'Extra-Wecker um $at löschen', onDrop),
          ],
        ),
      ],
    );
  }
}

// stellt, verschiebt und löscht Extra-Wecker für die Wege- und die Wecker-Seite
class ExtraDesk {
  const ExtraDesk(
    this.context, {
    required this.db,
    required this.waker,
    required this.vision,
    required this.arm,
    required this.now,
    this.lens = CameraLens.new,
  });

  final BuildContext context;
  final AppDb db;
  final Waker waker;
  final Vision vision;
  final Future<bool> Function() arm;
  final DateTime Function() now;
  final Lens Function() lens;

  void _say(String text, {VoidCallback? undo}) {
    if (context.mounted) snack(context, text, undo: undo);
  }

  Future<bool> _write(Future<void> Function() change) async {
    try {
      await change();
      return true;
    } on Exception catch (e) {
      logCause('Extra-Wecker nicht gespeichert', e);
      _say(notSaved);
      return false;
    }
  }

  // klappt es nicht, klingelt ein gesperrter noch, und das Nachsehen danach sagt es
  Future<void> _release(String? alarmId) async {
    try {
      await waker.release(alarmId);
    } on Exception catch (e) {
      logCause('Wecker nicht freigegeben', e);
    }
  }

  Future<bool> _hasTarget() async {
    if ((await db.liveTargets()).isNotEmpty) return true;
    if (!context.mounted) return false;
    final edited = await Navigator.push<Edited>(
      context,
      MaterialPageRoute(
        builder: (_) => TargetScreen(db: db, vision: vision, waker: waker, lens: lens),
      ),
    );
    return edited != null && !edited.deleted;
  }

  // old: vorhandener, der auf die neue Zeit geht
  Future<void> set(Trip trip, {AlarmRow? old}) async {
    final prefs = await db.prefs();
    TripExtra? wanted() {
      final extra = tripExtra(trip: tripFact(trip), nowMs: now().millisecondsSinceEpoch, timeZone: prefs.timeZone);
      return extra == null || extra.tooClose ? null : extra;
    }

    if (wanted() == null) return _say(tooTight);
    if (!await _hasTarget()) return;
    final extra = wanted();
    if (extra == null) return _say(tooTight);

    final alarms = await db.liveAlarms();
    final things = {for (final (t, _) in await db.liveTargets()) t.id};
    final like = old ?? usualFor(alarms, extra);
    final known = things.contains(like?.targetId);
    final change = AlarmsCompanion(
      timeMin: Value(extra.timeMin),
      weekdays: Value(_bit(extra.day)),
      onlyDay: Value(extra.day),
      tripId: Value(trip.id),
      tripStart: Value(tripTimes(tripFact(trip), prefs.timeZone).start),
      on: const Value(true),
      targetId: Value(known ? like!.targetId : things.first),
      shuffle: Value(!known || like!.shuffle),
      escapeMin: Value(like?.escapeMin ?? 5),
      count: Value(old?.count ?? 1),
      gapMin: Value(old?.gapMin ?? 5),
    );
    final own = WakeAlarm(
      id: old?.id ?? '',
      targetId: change.targetId.value,
      timeMin: extra.timeMin,
      weekdays: change.weekdays.value,
      escapeMin: change.escapeMin.value,
      count: change.count.value,
      gapMin: change.gapMin.value,
      on_: true,
      only: extra.day,
    );
    final ring = await ownRing(waker, own, prefs.timeZone, now());
    final lines = [
      if (!prefs.wakeOn) _offLine(alarms.where((a) => a.on && a.id != old?.id && _inTime(a, prefs))),
      ...extraLines(own, alarms, ring),
    ];
    if (lines.isNotEmpty) {
      if (!context.mounted || !await _agreed(extra, lines, switchOn: !prefs.wakeOn)) return;
      if (wanted() == null) return _say(tooTight);
    }

    late final String id;
    final saved = await _write(
      () => db.transaction(() async {
        if (!prefs.wakeOn) await db.setWakeOn(true);
        id = await db.saveAlarm(old == null ? change : change.copyWith(id: Value(old.id)));
      }),
    );
    if (!saved) return;
    Future<void> undo() async {
      if (old != null && !_inTime(old, prefs)) return _say(tooTight);
      await _rearmed(() async {
        await (old == null ? db.deleteAlarm(id) : db.saveAlarm(old.toCompanion(false)));
        if (!prefs.wakeOn) await db.setWakeOn(false);
      }, release: prefs.wakeOn ? id : null);
    }

    if (!prefs.wakeOn || old != null) await _release(prefs.wakeOn ? id : null);
    if (!await arm()) return _say(notArmed, undo: undo);
    final row = (await db.liveAlarms()).where((a) => a.id == id).firstOrNull;
    if (row == null) return;
    final List<Locked> locked;
    try {
      locked = await waker.locked();
    } on Exception catch (e) {
      logCause('Extra-Wecker nicht nachgesehen', e);
      return _say(notArmed, undo: undo);
    }
    final next = await ownRing(waker, wakeAlarm(row), prefs.timeZone, now(), edited: true);
    if (next != null) {
      final extras = extraIds(await db.liveAlarms());
      return _say(behindLine(next, row, extras: extras) ?? ringLine(next, now()), undo: undo);
    }
    final still = lockNote(locked.where((l) => l.alarmId == id));
    if (still != null) return _say(still, undo: undo);
    await undo();
    _say(tooTight);
  }

  Future<void> _rearmed(Future<void> Function() change, {required String? release}) async {
    if (!await _write(change)) return;
    await _release(release);
    if (!await arm()) _say(notArmed);
  }

  bool _inTime(AlarmRow a, Setting prefs) =>
      wakeInTime(alarm: wakeAlarm(a), nowMs: now().millisecondsSinceEpoch, timeZone: prefs.timeZone);

  static String _offLine(Iterable<AlarmRow> others) {
    final times = {
      for (final a in others.toList()..sort((a, b) => a.timeMin.compareTo(b.timeMin)))
        [alarmSpan(a), if (extraDay(a) case final day?) _onDay(day)].join(' '),
    };
    return [
      'Deine Wecker sind aus.',
      if (times.isNotEmpty) 'Schaltest du sie ein, klingeln auch: ${times.join(', ')}.',
    ].join(' ');
  }

  Future<bool> _agreed(TripExtra extra, List<String> lines, {required bool switchOn}) async =>
      await showDialog<bool>(
        context: context,
        animationStyle: modalMotion(context),
        builder: (dialog) => AlertDialog(
          title: Text('Wecker für ${clock(extra.timeMin)} stellen?'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 8,
              children: [for (final line in lines) Text(line)],
            ),
          ),
          actions: [
            TextButton.icon(
              onPressed: () => Navigator.pop(dialog, false),
              icon: Icon(Icons.close_rounded, size: iconSize(dialog)),
              label: const Text('Abbrechen'),
            ),
            TextButton.icon(
              onPressed: () => Navigator.pop(dialog, true),
              icon: Icon(switchOn ? Icons.alarm_on_rounded : Icons.alarm_add_rounded, size: iconSize(dialog)),
              label: Text(switchOn ? 'Einschalten' : 'Stellen'),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> drop(AlarmRow alarm) async {
    if (!await _write(() => db.deleteAlarm(alarm.id))) return;
    await _release(alarm.id);
    Future<void> undo() async {
      if (!_inTime(alarm, await db.prefs())) return _say(tooTight);
      await _rearmed(() => db.restoreAlarm(alarm.id), release: alarm.id);
      await _music(() => waker.restoreChoice(alarm.id));
    }

    if (!await arm()) {
      return _say('Gespeichert, aber nicht gestellt. Schließ Kriegich und öffne es neu.', undo: undo);
    }
    await _music(() => waker.dropChoice(alarm.id));
    final still = lockNote((await lockedOrNull(waker) ?? const []).where((l) => l.alarmId == alarm.id));
    _say(still ?? 'Gelöscht: Wecker ${alarm.count == 1 ? 'um ' : ''}${alarmSpan(alarm)}', undo: undo);
  }

  Future<void> _music(Future<void> Function() change) async {
    try {
      await change();
    } on Exception catch (e) {
      logCause('Musik eines Weckers nicht gespeichert', e);
    }
  }
}
