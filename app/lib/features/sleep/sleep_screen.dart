import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/naps.dart';
import '../../data/pulse.dart';
import '../../data/sleep_plan.dart';
import '../../data/zone.dart';
import '../../src/rust/api/sleep_plan.dart';
import '../../src/rust/api/tag.dart' show dayAt;
import '../../src/rust/api/wake.dart' show WakeSlot;
import '../../theme.dart';
import '../../wake/wake.dart' show Waker, extraDay;
import '../../watch/samsung.dart';
import '../../watch/watch.dart';
import '../help/hotlines.dart';
import '../history/form_sheet.dart';
import '../history/labels.dart' show sleepHeading;
import '../history/sleep_diary.dart';
import '../settings/area_row.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../shell/suggestions.dart';
import '../tasks/labels.dart' show clock, daysFrom;
import '../today/today.dart' show Today, daysBefore;
import '../wake/labels.dart' show ringsAt, silentSlots;
import 'labels.dart';
import 'naps_sheet.dart';
import 'nights_part.dart';
import 'old_nights.dart';
import 'older_nights_screen.dart';
import 'praxis_part.dart';
import 'rules.dart';
import 'week_part.dart';

const _readDays = 28;
const _silentDays = 14;
const _shownNights = 30;

// Stand der Kachel unter „Mehr“, nie hervorgehoben
Future<({String text, bool due})> sleepStatus(AppDb db, {required DateTime now}) async {
  final prefs = await db.prefs();
  if (prefs.sleepOn) {
    final (_, night) = await db.dayLog(_appDay(prefs, now));
    if (night != null) return (text: '$lastNightHeading ${longText(night.minutes)}', due: false);
  }
  if (!prefs.sleepPlanOn) return (text: prefs.sleepOn ? 'Wann und wie lange' : 'Aus', due: false);
  final program = await db.runningProgram();
  if (program == null) return (text: notStarted, due: false);
  return (text: 'Aufstehen ${clock((await db.nextMorning(program, prefs, now)).up)}', due: false);
}

String _appDay(Setting p, DateTime at) =>
    dayAt(atMs: at.millisecondsSinceEpoch, timeZone: p.timeZone, dayStartMin: p.dayStartMin);

// der letzte Tag vor den dreißig gezeigten
String _olderThan(String day) => daysBefore(day, _shownNights);

typedef _Stand = ({
  Setting prefs,
  String day,
  List<SleepRow> nights,
  // die dreißig gezeigten, mit Nickerchen
  List<SleptDay> shown,
  // Puls und Sauerstoff der letzten Nacht
  int? bpm,
  int? oxygen,
  // vor den dreißig gezeigten
  bool older,
  SleepProgram? program,
  // das jüngste, auch wenn es beendet ist
  SleepProgram? last,
  // nur, solange eines läuft
  SleepMorning? morning,
  // zur Aufstehzeit gibt es keinen Wecker
  bool noAlarm,
  // nur davor
  SleepStart? start,
  PraxisReason? reason,
});

class SleepScreen extends StatefulWidget {
  const SleepScreen({
    super.key,
    required this.db,
    this.live,
    required this.onWake,
    this.onNewAlarm,
    this.watch,
    this.waker,
    this.samsung = const SamsungHealth(),
    this.now = DateTime.now,
  });

  final AppDb db;
  // meldet um 04:00 den neuen Tag
  final ValueListenable<Today?>? live;
  // wechselt zum Punkt „Wecker“, die Seite schließt sich vorher selbst
  final VoidCallback onWake;
  // öffnet dort den Editor mit dieser Uhrzeit, gestellt wird erst mit „Speichern“
  final ValueChanged<int>? onNewAlarm;
  final Watch? watch;
  // weiß, welche Termine ausfallen
  final Waker? waker;
  final SamsungSource samsung;
  final DateTime Function() now;

  @override
  State<SleepScreen> createState() => _SleepScreenState();
}

class _SleepScreenState extends State<SleepScreen> {
  _Stand? _stand;
  var _failed = false;
  var _loads = 0;
  var _busy = false;
  final _draft = RuleDraft();
  // Minuten ab 12:00 des Vortags, null: die übliche Zeit
  int? _up;
  var _tooEarly = false;
  late final StreamSubscription<void> _changes;
  late final StreamSubscription<void> _entries;
  late final StreamSubscription<void> _beats;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.changes.listen((_) => _load());
    _entries = db.entries.listen((_) => _load());
    _beats = db.pulseChanges.listen((_) => _load());
    widget.live?.addListener(_load);
    _life = AppLifecycleListener(onResume: _resume);
    _load();
  }

  @override
  void dispose() {
    _changes.cancel();
    _entries.cancel();
    _beats.cancel();
    widget.live?.removeListener(_load);
    _life.dispose();
    _draft.dispose();
    super.dispose();
  }

  Future<void> _resume() async {
    unawaited(_load());
    await refreshZone(db);
    // wer gerade in Samsung Health den Schlaf freigegeben hat, soll die Nacht gleich sehen
    unawaited(widget.watch?.refresh(soon: true));
  }

  Future<String> _today() async => _appDay(await db.prefs(), widget.now());

  Future<void> _load() async {
    final mine = ++_loads;
    _Stand? stand;
    try {
      final silent = await _silent();
      stand = await db.transaction(() => _read(silent));
    } catch (e) {
      logCause('Schlaf nicht geladen', e);
    }
    if (!mounted || mine != _loads) return;
    setState(() {
      _failed = stand == null;
      _stand = stand;
    });
  }

  static int _clockMin(int fromNoon) => (fromNoon + 12 * 60) % (24 * 60);

  Future<List<WakeSlot>> _silent() async {
    final waker = widget.waker;
    if (waker == null) return const [];
    final prefs = await db.prefs();
    return prefs.wakeOn ? silentSlots(waker, await db.liveAlarms(), prefs.timeZone, widget.now()) : const [];
  }

  Future<_Stand> _read(List<WakeSlot> silent) async {
    final prefs = await db.prefs();
    final day = _appDay(prefs, widget.now());
    final program = await db.runningProgram();
    // 13 Wochen bis gestern, ein verlängertes Programm kann älter sein
    final quarter = daysBefore(day, 91);
    final from = program == null || program.startDay.compareTo(quarter) > 0 ? quarter : program.startDay;
    final nights = await db.sleepBetween(from, day);
    final facts = [for (final n in nights) planNight(n)];
    final last = program ?? await db.latestProgram();
    final read = last?.quietDays ?? const {};
    final measured = prefs.pulseOn && prefs.pulseShown;
    return (
      prefs: prefs,
      day: day,
      nights: nights,
      shown: await db.sleptBetween(daysBefore(day, _shownNights - 1), day),
      bpm: measured ? (await db.wornPulse(widget.now().millisecondsSinceEpoch, days: 1)).asleep(day: day) : null,
      oxygen: measured ? (await db.oxygenBetween(day, day)).firstOrNull?.percent : null,
      older: await db.sleptUntil(_olderThan(day)),
      program: program,
      last: last,
      morning: program == null ? null : await db.nextMorning(program, prefs, widget.now(), silent: silent),
      noAlarm:
          program != null &&
          !(await db.liveAlarms()).any((a) => extraDay(a) == null && ringsAt(a, _clockMin(program.upMin))),
      start: program == null
          ? sleepStart(nights: facts, earlier: await db.sleepFloors(), today: day, timeZone: prefs.timeZone)
          : null,
      reason: sleepPraxis(
        nights: facts,
        started: program?.startDay,
        today: day,
      ).where((r) => read[r.name] == null || daysFrom(read[r.name]!, day) >= _readDays).firstOrNull,
    );
  }

  // save gibt zurück, was „Rückgängig“ tut; ein zweiter Tipp zählt erst, wenn der neue Stand dasteht
  Future<void> _write(String done, Future<Future<void> Function()> Function() save) async {
    if (_busy) return;
    _busy = true;
    try {
      final undo = await save();
      if (mounted) snack(context, done, undo: () => _undo(undo));
      await _load();
    } catch (e) {
      logCause('Schlaf nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    } finally {
      _busy = false;
    }
  }

  Future<void> _undo(Future<void> Function() undo) async {
    try {
      await undo();
    } catch (e) {
      logCause('Schlaf nicht zurückgenommen', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _start(int up, int floor) async {
    if (!_draft.takeOwn()) return;
    await _write('Angefangen.', () async {
      final day = await _today();
      final id = await db.startProgram(
        day: day,
        until: sleepUntil(today: day),
        up: up,
        floor: floor,
        rules: _draft.picked,
        quiet: (await db.latestProgram())?.quietDays ?? const {},
      );
      return () => db.dropProgram(id);
    });
  }

  Future<void> _end(SleepProgram p) => _write('Beendet.', () async {
    await db.endProgram(p.id, await _today());
    return () => db.endProgram(p.id, null);
  });

  Future<void> _longer(SleepProgram p) => _write('Läuft sechs Wochen weiter.', () async {
    await db.setProgramUntil(p.id, sleepUntil(until: p.untilDay, today: await _today()));
    return () => db.setProgramUntil(p.id, p.untilDay);
  });

  Future<void> _markRead(SleepProgram p, PraxisReason reason) =>
      _write('Der Hinweis kommt frühestens in vier Wochen wieder.', () async {
        await db.setQuiet(p.id, {...p.quietDays, reason.name: await _today()});
        return () => db.setQuiet(p.id, p.quietDays);
      });

  Future<void> _sleepOn() => _write('Schlaf ist an.', () async {
    Future<void> set(bool on) async {
      await db.savePrefs(SettingsCompanion(sleepOn: Value(on)));
      unawaited(widget.watch?.refresh());
    }

    await set(true);
    return () => set(false);
  });

  // ohne Snackbar, danach kann Android noch nach dem Recht fragen
  Future<void> _fetch() async {
    if (_busy) return;
    _busy = true;
    try {
      await widget.watch!.setOn(true);
    } catch (e) {
      logCause('Uhr nicht eingeschaltet', e);
      if (mounted) snack(context, notSaved);
    } finally {
      _busy = false;
    }
  }

  Future<void> _diaryOn(Setting p) => _write('Das Schlaftagebuch ist an.', () async {
    Future<void> set(bool sleep, bool diary) async {
      await db.savePrefs(SettingsCompanion(sleepOn: Value(sleep), sleepDiaryOn: Value(diary)));
      unawaited(widget.watch?.refresh());
    }

    await set(true, true);
    return () => set(p.sleepOn, p.sleepDiaryOn);
  });

  Future<void> _planOn() => _write('Das Schlafprogramm ist an.', () async {
    await db.savePrefs(const SettingsCompanion(sleepPlanOn: Value(true)));
    return () => db.savePrefs(const SettingsCompanion(sleepPlanOn: Value(false)));
  });

  Future<void> _rules(SleepProgram p) async {
    final rules = await showRules(context, p.ruleList, onSave: (rules) => db.setSleepRules(p.id, rules));
    if (rules == null || !mounted) return;
    snack(context, 'Gespeichert.', undo: () => _undo(() => db.setSleepRules(p.id, p.ruleList)));
  }

  Future<void> _night([String? on]) async {
    if (_busy) return;
    _busy = true;
    try {
      final today = await _today();
      final day = on ?? today;
      if (!mounted) return;
      await showSleepDiary(
        context,
        db,
        day,
        title: day == today ? nightQuestion : nightTo(day, today),
        watch: widget.watch,
        onUndo: () {},
      );
    } catch (e) {
      logCause('Nacht nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    } finally {
      _busy = false;
    }
  }

  Future<void> _open(SleptDay slept) async {
    if (_busy) return;
    if (slept.naps.isNotEmpty) {
      _busy = true;
      var night = false;
      try {
        final today = await _today();
        if (mounted) night = await showNaps(context, db, slept, today: today);
      } finally {
        _busy = false;
      }
      if (!night) return;
    }
    await _night(slept.day);
  }

  Future<void> _readOld() async {
    final added = await showOldNights(context, db, source: widget.samsung, now: widget.now);
    if (added == null) return;
    final until = _olderThan(await _today());
    if (!mounted) return;
    final days = [for (final n in added.nights) n.day, for (final n in added.naps) n.day];
    final older = days.any((d) => d.compareTo(until) <= 0);
    snack(context, oldSaved(added), undo: older ? _seeOlder : null, word: 'Ansehen');
  }

  Future<void> _seeOlder() async {
    final until = _olderThan(await _today());
    if (!mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => OlderNightsScreen(db: db, until: until, onNight: _open),
      ),
    );
  }

  Future<void> _pickUp(SleepBase base) async {
    final now = (_up ?? base.usualUp) + 12 * 60;
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: now ~/ 60 % 24, minute: now % 60),
      helpText: 'Aufstehen',
      initialEntryMode: TimePickerEntryMode.dialOnly,
    );
    if (picked == null || !mounted) return;
    // der Abstand zur üblichen Zeit, höchstens ein halber Tag in jede Richtung
    final later = (picked.hour * 60 + picked.minute - 12 * 60 - base.usualUp + 12 * 60) % (24 * 60) - 12 * 60;
    setState(() {
      _tooEarly = later < 0;
      if (later >= 0) _up = base.usualUp + later;
    });
  }

  Future<void> _leave() async {
    if (!ModalRoute.of(context)!.isCurrent) return;
    if (await askDiscard(context) && mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final stand = _stand;
    return ListenableBuilder(
      listenable: _draft.own,
      builder: (context, page) => PopScope(
        canPop: _draft.own.text.trim().isEmpty,
        onPopInvokedWithResult: (popped, _) {
          if (!popped) _leave();
        },
        child: page!,
      ),
      child: SectionPage(
        title: sleepHeading,
        photo: 'schlaf',
        line: switch (stand?.prefs) {
          null => null,
          Setting(sleepOn: true) => nightTo(stand!.day),
          Setting(:final sleepPlanOn) => sleepPlanOn ? null : 'Aus',
        },
        children: [
          if (_failed) LoadFailed(onRetry: _load),
          if (stand != null) ...[
            if (stand.prefs.sleepOn)
              ..._nights(stand)
            else
              AreaRow(name: sleepHeading, off: sleepOff, on: false, onChanged: (_) => _sleepOn()),
            if (!stand.prefs.sleepPlanOn)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: AreaRow(name: sleepPlanName, off: sleepPlanOff, on: false, onChanged: (_) => _planOn()),
              )
            else ...[
              const Heading(sleepPlanName, padding: EdgeInsets.fromLTRB(4, 28, 4, 8)),
              SoftNote(stand.program == null ? notStarted : _weekOf(stand.program!, stand.day)),
              if (stand.reason case final reason?)
                ReasonCard(
                  reason,
                  onRead: stand.last == null ? null : () => _markRead(stand.last!, reason),
                  onHelp: () => openHotlines(context, db: db),
                ),
              if (stand.program case final p?) ..._running(stand, p) else ..._before(stand),
            ],
          ],
        ],
      ),
    );
  }

  List<Widget> _nights(_Stand s) {
    final month = {for (final n in s.shown) n.day: n};
    return [
      LastNight(
        month[s.day],
        day: s.day,
        onOpen: _night,
        onNaps: _open,
        watch: widget.watch,
        onFetch: _fetch,
        bpm: s.bpm,
        oxygen: s.oxygen,
      ),
      if (month.isEmpty)
        const SoftNote(nothingYet)
      else
        NightsPart(month, key: const ValueKey('nächte'), day: s.day, onNight: _open),
      if (s.older)
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: _seeOlder,
            icon: Icon(Icons.history_rounded, size: iconSize(context)),
            label: const Text(seeOlder),
          ),
        ),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: _readOld,
          icon: Icon(Icons.file_open_rounded, size: iconSize(context)),
          label: const Text(readOld),
        ),
      ),
    ];
  }

  static String _weekOf(SleepProgram p, String day) {
    final weeks = (daysFrom(p.startDay, p.untilDay) + 7) ~/ 7;
    return planWeekText((daysFrom(p.startDay, day) ~/ 7 + 1).clamp(1, weeks), weeks);
  }

  bool _diaryOff(_Stand s) => !s.prefs.sleepOn || !s.prefs.sleepDiaryOn;

  SleepRow? _lastNight(_Stand s) => s.nights.where((n) => n.day == s.day).firstOrNull;

  Widget _diaryCard(_Stand s) => _Card(
    children: [
      Text(diaryNeeded, style: Theme.of(context).textTheme.titleMedium),
      FilledButton.icon(
        onPressed: () => _diaryOn(s.prefs),
        icon: Icon(Icons.check_rounded, size: iconSize(context)),
        label: const Text('Einschalten', semanticsLabel: 'Schlaftagebuch einschalten'),
      ),
    ],
  );

  List<Widget> _before(_Stand s) {
    final type = Theme.of(context).textTheme;
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
        child: Text(planIntro, style: type.bodyLarge),
      ),
      const SoftNote(stayLonger),
      const SoftNote(seeDoctor),
      if (_diaryOff(s))
        _diaryCard(s)
      else if (s.start!.base case final base?)
        ..._setUp(base)
      else
        _Card(
          children: [
            Text(nightsMissing(s.start!.missing), style: type.titleMedium),
            if (s.prefs.watchOn || s.nights.any((n) => n.watchMin != null)) Text(watchKnows, style: type.bodyLarge),
            // fehlt sie ganz, steht der Knopf dafür schon oben
            if (_lastNight(s) case final night?)
              if (night.timesOwn)
                Text(nightThere, style: type.bodyLarge)
              else
                FilledButton.icon(
                  onPressed: _night,
                  icon: Icon(Icons.edit_rounded, size: iconSize(context)),
                  label: const Text(addNight),
                ),
          ],
        ),
      const PraxisSigns(),
    ];
  }

  List<Widget> _setUp(SleepBase base) {
    final type = Theme.of(context).textTheme;
    final usual = base.usualUp;
    final up = _up == null || _up! < usual ? usual : _up!;
    final times = {
      for (final later in const [0, 30, 60]) usual + later,
      up,
    };
    return [
      SectionCard(
        heading: upQuestion,
        children: [
          Text(usualText(base.medUp, base.medInBed), style: type.bodyLarge),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final t in times)
                PickChip(
                  upClock(t),
                  selected: t == up,
                  onSelected: (_) => setState(() {
                    _up = t;
                    _tooEarly = false;
                  }),
                ),
              MarkedChip(Icons.schedule_rounded, ownTime, onPressed: () => _pickUp(base)),
            ],
          ),
          if (_tooEarly || usual != base.medUp)
            Semantics(
              liveRegion: _tooEarly,
              child: Text(notEarlier(usual, base.floor), style: type.bodyLarge),
            ),
          if (sleepCovers(up: up, base: base)) Text(notShorter, style: type.bodyLarge),
        ],
      ),
      SectionCard(heading: rulesQuestion, children: [RulePicker(_draft)]),
      Padding(
        padding: const EdgeInsets.only(top: 6, bottom: 20),
        child: FilledButton.icon(
          onPressed: () => _start(up, base.floor),
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
          icon: Icon(Icons.check_rounded, size: iconSize(context)),
          label: const Text('Anfangen'),
        ),
      ),
    ];
  }

  Widget _earlier(SleepProgram p, List<PastWeek> weeks) => Align(
    alignment: Alignment.centerLeft,
    child: OutlinedButton.icon(
      onPressed: () => Navigator.push(
        context,
        MaterialPageRoute<void>(builder: (_) => EarlierWeeksScreen(weeks, floor: p.floorMin)),
      ),
      icon: Icon(Icons.history_rounded, size: iconSize(context)),
      label: const Text(earlierWeeks),
    ),
  );

  List<Widget> _running(_Stand s, SleepProgram p) {
    final type = Theme.of(context).textTheme;
    final soft = type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft);
    final SleepMorning(:up, :alarm) = s.morning!;
    final over = s.day.compareTo(p.untilDay) > 0;
    final silent = s.nights.every((n) => daysFrom(n.day, s.day) >= _silentDays);
    final weeks = pastWeeks(p, s.nights, s.day, s.prefs.timeZone);
    final rules = p.ruleList;
    return [
      if (over)
        SectionCard(
          heading: planOver,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: () => _longer(p),
                  icon: Icon(Icons.event_repeat_rounded, size: iconSize(context)),
                  label: const Text(planLonger),
                ),
                OutlinedButton.icon(
                  onPressed: () => _end(p),
                  icon: Icon(Icons.stop_rounded, size: iconSize(context)),
                  label: const Text('Beenden', semanticsLabel: 'Schlafprogramm beenden'),
                ),
              ],
            ),
          ],
        ),
      _Card(
        children: [
          Text(upFrom(up), style: type.headlineSmall!.copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
          Text(lateBed(p.floorMin), style: type.bodyLarge),
          Text(stayLonger, style: soft),
          if (alarm != null) ...[
            const SizedBox(height: 4),
            Text(earlyAlarm(alarm, up), style: type.titleMedium),
            OutlinedButton.icon(
              onPressed: () {
                Navigator.pop(context);
                widget.onWake();
              },
              icon: Icon(Icons.alarm_rounded, size: iconSize(context)),
              label: const Text('Wecker ansehen'),
            ),
          ] else if (s.noAlarm && !over)
            if (widget.onNewAlarm case final open?) ...[
              const SizedBox(height: 4),
              OutlinedButton.icon(
                onPressed: () {
                  Navigator.pop(context);
                  open(_clockMin(p.upMin));
                },
                icon: Icon(Icons.alarm_add_rounded, size: iconSize(context)),
                label: Text(newAlarm(p.upMin)),
              ),
            ],
        ],
      ),
      if (_diaryOff(s))
        _diaryCard(s)
      else if (_lastNight(s)?.timesOwn == false)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: _night,
              icon: Icon(Icons.edit_rounded, size: iconSize(context)),
              label: const Text(addNight),
            ),
          ),
        ),
      SectionCard(
        heading: rulesHeading,
        children: [
          if (rules.isEmpty) Text(noRules, style: soft),
          for (final r in rules) Text(r, style: type.bodyLarge),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: () => _rules(p),
              icon: Icon(Icons.edit_rounded, size: iconSize(context)),
              label: Text(rules.isEmpty ? 'Aussuchen' : 'Ändern', semanticsLabel: 'Regeln ändern'),
            ),
          ),
        ],
      ),
      SectionCard(
        heading: broodHeading,
        children: [Text(broodText, style: type.bodyLarge)],
      ),
      const Padding(padding: EdgeInsets.only(top: 6), child: SoftNote(badNights)),
      if (silent) ...[
        SoftNote(nothingNew(p.upMin)),
        if (weeks.isNotEmpty) Padding(padding: const EdgeInsets.only(bottom: 10), child: _earlier(p, weeks)),
      ] else if (weeks.isNotEmpty)
        SectionCard(
          heading: lastWeekHeading,
          children: [
            WeekLines(weeks.first.week, floor: p.floorMin),
            if (weeks.length > 1) _earlier(p, weeks.sublist(1)),
          ],
        ),
      const PraxisSigns(),
      if (!over)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => _end(p),
            icon: Icon(Icons.stop_rounded, size: iconSize(context)),
            label: const Text('Beenden', semanticsLabel: 'Schlafprogramm beenden'),
          ),
        ),
    ];
  }
}

// Karte ohne eigene Überschrift
class _Card extends StatelessWidget {
  const _Card({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Panel(
    padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
    child: SizedBox(
      width: double.infinity,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 8, children: children),
    ),
  );
}
