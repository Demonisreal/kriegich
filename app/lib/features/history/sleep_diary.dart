import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../src/rust/api/therapy.dart' show SleepTimes, sleepMinutes;
import '../../theme.dart';
import '../shell/pick_time.dart';
import '../shell/suggestions.dart' show MarkedChip;
import '../../watch/watch.dart';
import '../settings/watch_panel.dart';
import '../tasks/count_stepper.dart';
import '../tasks/labels.dart' show clock;
import 'evening_check.dart' show MoodPills;
import 'form_sheet.dart';
import 'labels.dart' show restedWords;

const nightQuestion = 'Wie war die Nacht?';
const nightWatched = 'Von der Uhr: eingeschlafen und aufgewacht. Tipp beide an, wenn du deine Zeiten eintragen willst.';
const nightChanged = 'Tipp beide Zeiten an, wenn du deine eintragen willst.';
const nightOwn = 'Jetzt stehen deine Zeiten da.';
const nightMismatch = 'Die Zeiten passen nicht zusammen. Schau noch mal bei ‚ins Bett‘ und ‚aufgestanden‘.';

// times null heißt löschen
typedef DiaryNight = ({SleepTimes? times, int? latencyMin, int? wakings, int? awakeMin, int? rested, bool own});

// ohne onUndo keine Snackbar, dafür gibt es eine gelöschte Nacht für das Rückgängig im Abend-Check zurück
Future<SleepRow?> showSleepDiary(
  BuildContext context,
  AppDb db,
  String day, {
  String title = nightQuestion,
  Watch? watch,
  VoidCallback? onUndo,
}) async {
  final prefs = await db.prefs();
  final (_, slept) = await db.dayLog(day);
  if (!context.mounted) return null;
  SleepRow? before;
  final night = await showModalBottomSheet<DiaryNight>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    sheetAnimationStyle: modalMotion(context),
    builder: (_) => SleepDiary(
      day: day,
      title: title,
      timeZone: prefs.timeZone,
      start: slept,
      watch: watch,
      plan: prefs.sleepPlanOn,
      onSave: (night) async {
        // die Uhr kann gekommen sein, während das Sheet offen war
        before = (await db.dayLog(day)).$2;
        final times = night.times;
        if (times == null) return db.restoreSleep(day, null);
        await db.saveSleepDiary(
          day,
          times,
          latencyMin: night.latencyMin,
          wakings: night.wakings,
          awakeMin: night.awakeMin,
          rested: night.rested,
          own: night.own,
        );
      },
    ),
  );
  if (night == null) return null;
  final deleted = night.times == null;
  if (onUndo != null && context.mounted) {
    snack(
      context,
      deleted ? 'Gelöscht.' : 'Eingetragen.',
      undo: () async {
        await db.undoSleep(day, before);
        onUndo();
        await watch?.refresh(soon: true);
      },
    );
  }
  return deleted ? before : null;
}

class SleepDiary extends StatefulWidget {
  const SleepDiary({
    super.key,
    required this.day,
    this.title = nightQuestion,
    required this.timeZone,
    required this.onSave,
    this.start,
    this.watch,
    this.plan = false,
  });

  final String day;
  final String title;
  final String timeZone;
  final Future<void> Function(DiaryNight night) onSave;
  final SleepRow? start;
  // holt die Nacht ins offene Sheet
  final Watch? watch;
  // das Schlafprogramm zählt nur eigene Zeiten
  final bool plan;

  @override
  State<SleepDiary> createState() => _SleepDiaryState();
}

class _SleepDiaryState extends State<SleepDiary> {
  late SleepRow? _start = widget.start;
  // Minuten ab 0:00
  late int? _bed = _minuteOf(_start?.bedAt);
  late int? _up = _minuteOf(_start?.upAt);
  // Fünf-Minuten-Schritte
  late int? _latency = _fives(_start?.latencyMin);
  late int? _awake = _fives(_start?.awakeMin);
  late int? _wakings = _start?.wakings;
  late int? _rested = _start?.rested;
  var _mismatch = false;
  var _busy = false;
  var _failed = false;
  // eine selbst gewählte Uhrzeit überschreibt die Uhr erst wieder auf „Von der Uhr holen“
  var _bedPicked = false;
  var _upPicked = false;
  late final AppLifecycleListener _life;

  bool get _picked => _bedPicked || _upPicked;
  bool get _own => _bedPicked && _upPicked;

  bool get _changed =>
      _picked ||
      _bed != _minuteOf(_start?.bedAt) ||
      _up != _minuteOf(_start?.upAt) ||
      _latency != _fives(_start?.latencyMin) ||
      _awake != _fives(_start?.awakeMin) ||
      _wakings != _start?.wakings ||
      _rested != _start?.rested;

  String get _lead => switch (_start) {
    SleepRow(watchMin: _?, timesOwn: false) when widget.plan && _own => nightOwn,
    SleepRow(source: SleepSource.watch) =>
      widget.plan ? nightWatched : 'Die Zeiten sind von der Uhr. Ändere, was nicht stimmt.',
    SleepRow(watchMin: _?, timesOwn: false) when widget.plan => nightChanged,
    _ => 'Nötig sind nur die zwei Uhrzeiten.',
  };

  @override
  void initState() {
    super.initState();
    widget.watch?.addListener(_fill);
    // die Freigabe in Samsung Health liegt in einer anderen App
    _life = AppLifecycleListener(onResume: () => widget.watch?.refresh(soon: true));
  }

  @override
  void dispose() {
    widget.watch?.removeListener(_fill);
    _life.dispose();
    super.dispose();
  }

  Future<void> _fill() async {
    if (_picked || _start?.bedAt != null) return;
    final (_, night) = await widget.watch!.db.dayLog(widget.day);
    if (!mounted || _picked || night?.source != SleepSource.watch) return;
    _change(() {
      _start = night;
      _bed = _minuteOf(night!.bedAt);
      _up = _minuteOf(night.upAt);
      _awake ??= _fives(night.awakeMin);
    });
  }

  void _fetch() {
    _bedPicked = _upPicked = false;
    widget.watch!.setOn(true);
  }

  static int? _minuteOf(DateTime? at) => at == null ? null : at.hour * 60 + at.minute;

  static int? _fives(int? minutes) => minutes == null ? null : minutes ~/ 5;

  // unberührt bleiben 43 min 43 und werden nicht zu 40
  static int? _exact(int? fives, int? before) => fives == null
      ? null
      : fives == _fives(before)
      ? before
      : fives * 5;

  // die gespeicherten Zeiten, solange niemand etwas daran ändert
  SleepTimes? get _kept => switch (_start) {
    SleepRow(:final bedAt?, :final upAt?, :final minutes, :final latencyMin, :final awakeMin)
        when _bed == _minuteOf(bedAt) &&
            _up == _minuteOf(upAt) &&
            _latency == _fives(latencyMin) &&
            _awake == _fives(awakeMin) =>
      SleepTimes(bedAtMs: bedAt.millisecondsSinceEpoch, upAtMs: upAt.millisecondsSinceEpoch, minutes: minutes),
    _ => null,
  };

  Future<int?> _pick(String help, int start) async {
    final picked = await pickTime(
      context,
      from: TimeOfDay(hour: start ~/ 60, minute: start % 60),
      help: help,
    );
    return picked == null ? null : picked.hour * 60 + picked.minute;
  }

  Future<void> _pickBed() async {
    final min = await _pick('Ins Bett', _bed ?? 23 * 60);
    if (min == null || !mounted) return;
    _change(() {
      _bed = min;
      _bedPicked = true;
    });
  }

  Future<void> _pickUp() async {
    final min = await _pick('Aufgestanden', _up ?? 7 * 60);
    if (min == null || !mounted) return;
    _change(() {
      _up = min;
      _upPicked = true;
    });
  }

  void _change(VoidCallback set) => setState(() {
    set();
    _mismatch = false;
  });

  void _save() {
    final latency = _exact(_latency, _start?.latencyMin);
    final awake = _exact(_awake, _start?.awakeMin);
    final times =
        _kept ??
        sleepMinutes(
          day: widget.day,
          bedMin: _bed!,
          upMin: _up!,
          timeZone: widget.timeZone,
          latencyMin: latency ?? 0,
          awakeMin: awake ?? 0,
        );
    if (times == null) {
      return setState(() {
        _mismatch = true;
        _failed = false;
      });
    }
    _finish((
      times: times,
      latencyMin: latency,
      wakings: _wakings,
      awakeMin: awake,
      rested: _rested,
      // ohne Zeiten vorher sind beide von ihm, auch wenn die Uhr nichts gefunden hat
      own: _own || _start?.bedAt == null,
    ));
  }

  void _delete() => _finish((times: null, latencyMin: null, wakings: null, awakeMin: null, rested: null, own: false));

  Future<void> _finish(DiaryNight night) async {
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      await widget.onSave(night);
      if (mounted) closeRoute<DiaryNight>(context, night);
    } catch (e) {
      logCause('Nacht nicht gespeichert', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    String minutes(int n) => '${n * 5} min';

    return FormSheet(
      changed: _changed,
      busy: _busy,
      failed: _failed,
      foot: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_mismatch)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Semantics(liveRegion: true, child: Text(nightMismatch, style: type.bodyLarge)),
            ),
          FilledButton.icon(
            onPressed: _busy || _bed == null || _up == null ? null : _save,
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            icon: Icon(Icons.check_rounded, size: iconSize(context)),
            label: const Text('Speichern'),
          ),
          if (_start case SleepRow(source: SleepSource.diary || SleepSource.watch)) ...[
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: _busy ? null : _delete,
              icon: const Icon(Icons.delete_outline_rounded),
              label: const Text('Eintrag löschen'),
            ),
          ],
        ],
      ),
      children: [
        Semantics(header: true, child: Text(widget.title, style: type.headlineSmall)),
        const SizedBox(height: 4),
        Semantics(
          liveRegion: _start != widget.start || widget.plan && _own,
          child: Text(_lead, style: type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft)),
        ),
        if (widget.watch case final watch? when _start?.bedAt == null)
          ListenableBuilder(
            listenable: watch,
            builder: (context, _) => watch.possible
                ? Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton.icon(
                        onPressed: _fetch,
                        icon: Icon(Icons.watch_rounded, size: iconSize(context)),
                        label: const Text('Von der Uhr holen', semanticsLabel: 'Schlaf von der Uhr holen'),
                      ),
                    ),
                  )
                : WatchPanel(watch, padding: const EdgeInsets.only(top: 12)),
          ),
        const Heading('Ins Bett'),
        _TimeChip(name: 'Ins Bett', min: _bed, onTap: _pickBed),
        const Heading('Bis zum Einschlafen'),
        ClearableStepper(
          label: 'Bis zum Einschlafen',
          count: _latency,
          max: 48,
          start: 3,
          startLess: 0,
          text: minutes,
          lessTip: 'Fünf Minuten weniger bis zum Einschlafen',
          moreTip: 'Fünf Minuten mehr bis zum Einschlafen',
          onChanged: (n) => _change(() => _latency = n),
        ),
        const Heading('Wach geworden'),
        ClearableStepper(
          label: 'Wach geworden',
          count: _wakings,
          max: 20,
          start: 1,
          startLess: 0,
          text: (n) => n == 0 ? 'gar nicht' : '$n-mal',
          lessTip: 'Einmal weniger wach',
          moreTip: 'Einmal mehr wach',
          onChanged: (n) => setState(() => _wakings = n),
        ),
        const Heading('Wach gelegen'),
        ClearableStepper(
          label: 'Wach gelegen',
          count: _awake,
          max: 72,
          start: 2,
          startLess: 0,
          text: minutes,
          lessTip: 'Fünf Minuten weniger wach gelegen',
          moreTip: 'Fünf Minuten mehr wach gelegen',
          onChanged: (n) => _change(() => _awake = n),
        ),
        const Heading('Aufgestanden'),
        _TimeChip(name: 'Aufgestanden', min: _up, onTap: _pickUp),
        const Heading('Erholung'),
        MoodPills(words: restedWords, picked: _rested, onPick: (v) => setState(() => _rested = v)),
      ],
    );
  }
}

class _TimeChip extends StatelessWidget {
  const _TimeChip({required this.name, required this.min, required this.onTap});

  final String name;
  final int? min;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: MarkedChip(
        Icons.schedule_rounded,
        min == null ? 'Uhrzeit wählen' : clock(min!),
        spoken: min == null ? '$name, Uhrzeit wählen' : '$name ${clock(min!)}, ändern',
        onPressed: onTap,
      ),
    );
  }
}
