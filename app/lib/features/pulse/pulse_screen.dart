import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/pulse.dart';
import '../../data/zone.dart';
import '../../src/rust/api/pulse.dart';
import '../../src/rust/api/tag.dart' show dayAt;
import '../../theme.dart';
import '../../watch/daily.dart';
import '../../watch/watch.dart' show HealthState;
import '../settings/area_row.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../today/today.dart' show daysBefore;
import 'how_sheet.dart';
import 'labels.dart';
import 'notice.dart';
import 'period_card.dart';
import 'today_card.dart';
import 'workout_sheet.dart';
import 'workouts_card.dart';

const _shownDays = 30;

typedef _Stand = ({
  Setting prefs,
  String today,
  bool beats,
  TodayBeat now,
  Map<int, PulsePeriod> periods,
  List<WorkoutRow> workouts,
  WeekMoves? week,
  String line,
});

class PulseScreen extends StatefulWidget {
  const PulseScreen({super.key, required this.db, required this.daily, this.now = DateTime.now});

  final AppDb db;
  final Daily daily;
  final DateTime Function() now;

  @override
  State<PulseScreen> createState() => _PulseScreenState();
}

class _PulseScreenState extends State<PulseScreen> {
  _Stand? _stand;
  var _failed = false;
  var _loads = 0;
  var _busy = false;
  // solange steht „Wird gelesen.“ an der Stelle, an der Mika getippt hat
  var _again = false;
  late final List<StreamSubscription<void>> _changes;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;
  Daily get daily => widget.daily;

  @override
  void initState() {
    super.initState();
    _changes = [
      for (final changed in [db.pulseChanges, db.entries, db.changes]) changed.listen((_) => _load()),
    ];
    _life = AppLifecycleListener(onResume: _resume);
    _load();
    unawaited(daily.refresh(opened: true));
  }

  @override
  void dispose() {
    for (final c in _changes) {
      c.cancel();
    }
    _life.dispose();
    super.dispose();
  }

  Future<void> _resume() async {
    unawaited(_load());
    await refreshZone(db);
    // wer gerade in Samsung Health etwas freigegeben hat, soll es gleich sehen
    unawaited(daily.refresh(soon: true));
  }

  Future<void> _load() async {
    final mine = ++_loads;
    _Stand? stand;
    try {
      stand = await db.transaction(_read);
    } catch (e) {
      logCause('Puls und Bewegung nicht geladen', e);
    }
    if (!mounted || mine != _loads) return;
    setState(() {
      _failed = stand == null;
      _stand = stand;
    });
  }

  Future<_Stand> _read() async {
    final prefs = await db.prefs();
    final now = widget.now();
    final nowMs = now.millisecondsSinceEpoch;
    final today = dayAt(atMs: nowMs, timeZone: prefs.timeZone, dayStartMin: prefs.dayStartMin);
    final worn = await db.wornPulse(nowMs, days: _shownDays);
    final glance = worn.glance();
    // reicht es heute noch nicht, steht gestern da
    final yesterday = glance.awake == null && glance.yesterday != null;
    final workouts = [
      for (final w in await db.workoutsSince(daysBefore(today, _shownDays - 1)))
        if (w.deletedAt == null) w,
    ];
    return (
      prefs: prefs,
      today: today,
      beats: await db.anyPulse(),
      now: (
        glance: glance,
        yesterday: yesterday,
        line: worn.line(day: yesterday ? daysBefore(today, 1) : today),
        dayStart: prefs.dayStartMin,
      ),
      periods: {
        for (final days in const [7, _shownDays]) days: worn.period(days: days),
      },
      workouts: workouts,
      week: movesThisWeek(moves: [for (final w in workouts) moveFact(w)], today: today),
      line: await moveStatus(db, now: now),
    );
  }

  Future<void> _write(Future<void> Function() save) async {
    if (_busy) return;
    _busy = true;
    try {
      await save();
    } catch (e) {
      logCause('Schalter nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    } finally {
      _busy = false;
    }
  }

  Future<void> _show(bool on) => _write(() async {
    await db.savePrefs(SettingsCompanion(pulseShown: Value(on)));
    if (!mounted) return;
    if (on) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
    } else {
      snack(context, numbersHidden, undo: () => _show(true));
    }
  });

  Future<void> _retry() async {
    if (_again) return;
    setState(() => _again = true);
    await daily.refresh(soon: true);
    if (mounted) setState(() => _again = false);
  }

  Future<void> _workout(WorkoutRow w) async {
    if (_busy) return;
    _busy = true;
    try {
      await showWorkout(context, db, w, numbers: _stand!.prefs.pulseShown);
    } finally {
      _busy = false;
    }
  }

  void _how() => showHow(context, daily);

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: daily,
    builder: (context, _) {
      final stand = _stand;
      return SectionPage(
        title: moveHeading,
        photo: 'bewegung',
        line: stand?.line,
        children: [
          if (_failed) LoadFailed(onRetry: _load),
          if (stand != null)
            if (stand.prefs.pulseOn)
              ..._cards(stand)
            else
              AreaRow(name: moveHeading, off: pulseOff, on: false, onChanged: (_) => _write(() => daily.setOn(true))),
        ],
      );
    },
  );

  List<Widget> _cards(_Stand s) {
    final numbers = s.prefs.pulseShown;
    final invited = daily.unasked(bodyKinds);
    final there = s.beats || s.workouts.isNotEmpty;
    final reads = daily.allows(DailyKind.pulse);
    final period = s.periods[_shownDays]!;
    // mit einem fehlenden Recht käme heute nichts mehr „von allein“
    final beatCard = s.beats && (reads || s.now.glance.arrived);
    return [
      ?_state(s, invited: invited, there: there),
      if (beatCard) TodayCard(s.now, numbers: numbers, missing: !reads && !invited ? _missing(_pulse) : null),
      if (s.workouts.isNotEmpty)
        WorkoutsCard(
          s.workouts,
          week: s.week,
          today: s.today,
          onOpen: _workout,
          missing: !daily.allows(DailyKind.workouts) && !invited ? _missing(_training) : null,
        ),
      if (period.awake != null || period.asleep != null) PeriodCard(s.periods, numbers: numbers),
      if (there) const Padding(padding: EdgeInsets.only(top: 6), child: SoftNote(justNumbers)),
      Align(
        alignment: Alignment.centerLeft,
        child: Wrap(
          spacing: 4,
          children: [
            if (there)
              TextButton.icon(
                onPressed: () => _show(!numbers),
                icon: Icon(numbers ? Icons.visibility_off_rounded : Icons.visibility_rounded, size: iconSize(context)),
                label: Text(numbers ? 'Zahlen ausblenden' : 'Zahlen zeigen'),
              ),
            if (daily.phone == HealthState.ready)
              TextButton.icon(
                onPressed: _how,
                icon: Icon(Icons.help_outline_rounded, size: iconSize(context)),
                label: const Text('Woher kommt das?'),
              ),
          ],
        ),
      ),
    ];
  }

  // was noch fehlt oder schiefging, über den Karten; null, wenn alles läuft
  Widget? _state(_Stand s, {required bool invited, required bool there}) {
    if (_again) return const Notice(readingNow);
    if (daily.failed(bodyKinds)) {
      return Notice(
        readFailed,
        action: (name: 'Noch mal versuchen', spoken: null, icon: Icons.refresh_rounded, tap: _retry),
      );
    }
    switch (daily.phone) {
      case null:
        return there ? null : const Notice(readingNow);
      case HealthState.missing:
        return const Notice('Auf diesem Handy gibt es Health Connect nicht.');
      case HealthState.outdated:
        return Notice(
          'Health Connect fehlt oder ist zu alt.',
          action: (
            name: 'Im Play Store öffnen',
            spoken: 'Health Connect im Play Store öffnen',
            icon: Icons.open_in_new_rounded,
            tap: daily.watch.source.openStore,
          ),
        );
      case HealthState.denied || HealthState.ready:
    }
    if (invited) {
      return Notice(
        inviteText,
        note: inviteHow,
        first: true,
        action: (name: 'Von der Uhr holen', spoken: null, icon: Icons.watch_rounded, tap: () => daily.ask(bodyKinds)),
      );
    }
    final (reads, moves) = (daily.allows(DailyKind.pulse), daily.allows(DailyKind.workouts));
    if (!reads && !moves && daily.blocked(DailyKind.pulse) == daily.blocked(DailyKind.workouts)) {
      return _missing(_both, card: true);
    }
    final notes = [
      if (!reads && !s.now.glance.arrived) _missing(_pulse, card: true),
      if (!moves && s.workouts.isEmpty) _missing(_training, card: true),
      if (reads && !s.beats)
        if (daily.reading)
          const Notice(readingNow)
        else
          Notice(
            s.workouts.isEmpty ? nothingEver : noBeatEver,
            action: (name: 'So geht es', spoken: null, icon: Icons.help_outline_rounded, tap: _how),
          ),
    ];
    return notes.isEmpty ? null : Column(children: notes);
  }

  static const _pulse = ('deinen Puls', DailyKind.pulse);
  static const _training = ('dein Training', DailyKind.workouts);
  static const _both = ('deinen Puls und dein Training', DailyKind.pulse);

  Widget _missing((String, DailyKind) gap, {bool card = false}) {
    final (what, kind) = gap;
    final blocked = daily.blocked(kind);
    return Notice(
      blocked ? '${notAllowed(what)} $askNoMore' : notAllowed(what),
      card: card,
      action: blocked
          ? (
              name: 'In Android öffnen',
              spoken: 'Health Connect in Android öffnen',
              icon: Icons.open_in_new_rounded,
              tap: daily.watch.source.openSettings,
            )
          : (
              name: 'Erlauben',
              spoken: 'Lesen von der Uhr erlauben',
              icon: Icons.check_rounded,
              tap: () => daily.ask(bodyKinds),
            ),
    );
  }
}
