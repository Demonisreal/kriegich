import 'dart:async';
import 'dart:math' as math;

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/semantics.dart' show SemanticsService;
import 'package:flutter/services.dart' show PlatformException;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../src/rust/api/wake.dart';
import '../../theme.dart';
import '../../wake/wake.dart';
import '../history/form_sheet.dart' show SaveScope;
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../tasks/count_stepper.dart';
import '../tasks/editor_screen.dart' show Edited;
import '../tasks/labels.dart';
import 'extra.dart';
import 'labels.dart';
import 'lens.dart';
import 'target_row.dart';
import 'target_screen.dart';
import 'tones_screen.dart';

// music: neu gewählt, null heißt unverändert
typedef AlarmEdited = ({String id, bool deleted, Set<String>? music});

class AlarmEditorScreen extends StatefulWidget {
  const AlarmEditorScreen({
    super.key,
    required this.db,
    required this.waker,
    required this.vision,
    required this.shelf,
    this.alarm,
    this.at = usualTime,
    this.lens = CameraLens.new,
    this.now = DateTime.now,
  });

  final AppDb db;
  final Waker waker;
  final Vision vision;
  final ToneShelf shelf;
  final AlarmRow? alarm;
  // damit beginnt ein neuer Wecker
  final int at;
  final Lens Function() lens;
  final DateTime Function() now;

  @override
  State<AlarmEditorScreen> createState() => _AlarmEditorScreenState();
}

class _AlarmEditorScreenState extends State<AlarmEditorScreen> {
  late var _time = widget.alarm?.timeMin ?? widget.at;
  // was angetippt ist; nichts heißt jeden Tag, darum steht dann auch nichts da
  late var _days = (widget.alarm?.weekdays ?? 127) % 127;
  late var _targetId = widget.alarm?.targetId;
  late var _shuffle = widget.alarm?.shuffle ?? true;
  late var _escape = widget.alarm?.escapeMin ?? 5;
  late var _count = widget.alarm?.count ?? usualCount;
  late var _gap = widget.alarm?.gapMin ?? usualGap;
  // zuletzt bei „Wie oft“ gewählt, dahin geht es bei kleinerem Abstand zurück
  late var _wish = _count;
  late final _gaps = {...gapSteps, _gap}.toList()..sort();
  List<AlarmRow> _alarms = [];
  List<Thing>? _targets;
  OwnRing? _next;
  // „Wecker in Kriegich“ ist aus, dann klingelt auch dieser nicht
  bool _muted = false;
  // ein Extra-Wecker, der so nicht mehr klingelt
  bool _tight = false;
  late final _only = widget.alarm == null ? null : extraDay(widget.alarm!);
  // schnelles Tippen startet mehrere Prüfungen; nur die letzte darf den Satz setzen
  int _nextRun = 0;
  Timer? _minute;
  // null: noch nicht geladen
  List<WakeTone>? _tones;
  bool _toneless = false;
  final _chosen = ValueNotifier(const <String>{});
  // was in Kotlin steht
  Set<String> _kept = const {};
  bool _tried = false;
  bool _busy = false;
  late final String _start;

  bool get _isNew => widget.alarm == null;

  int get _weekdays => _days == 0 ? 127 : _days;

  @override
  void initState() {
    super.initState();
    _start = _shape();
    _chosen.addListener(_musicChanged);
    widget.shelf.addListener(_repaint);
    _loadTargets();
    _loadAlarms();
    _loadTone();
    _checkNext();
  }

  @override
  void dispose() {
    _minute?.cancel();
    // ein laufendes Kopieren kann noch hineinschreiben, darum kein dispose
    _chosen.removeListener(_musicChanged);
    widget.shelf.removeListener(_repaint);
    super.dispose();
  }

  String _shape() => [_time, _weekdays, _shuffle ? null : _targetId, _escape, _count, _gap].join('\n');

  String? get _missing {
    if (_shuffle && (_targets ?? const []).isEmpty) return 'Richte noch einen Gegenstand ein.';
    if (!_shuffle && _targetId == null) return 'Such dir noch einen Gegenstand aus.';
    return null;
  }

  Future<void> _loadTargets() async {
    final targets = await widget.db.liveTargets();
    if (!mounted) return;
    setState(() {
      _targets = targets;
      if (!targets.any((t) => t.$1.id == _targetId)) _targetId = null;
    });
  }

  Future<void> _loadAlarms() async {
    final alarms = await widget.db.liveAlarms();
    if (mounted) setState(() => _alarms = alarms);
  }

  Future<void> _loadTone() async {
    try {
      final tones = await widget.shelf.tones();
      final kept = (await widget.shelf.choices())[widget.alarm?.id];
      if (!mounted) return;
      setState(() => _tones = tones);
      if (kept != null) _chosen.value = _kept = kept;
    } on PlatformException {
      if (mounted) setState(() => _toneless = true);
    }
  }

  // ein eben hinzugefügtes Lied, dessen Namen der Editor noch nicht kennt
  bool get _unnamed =>
      _chosen.value.difference({standardTone, for (final t in _tones ?? const <WakeTone>[]) t.id}).isNotEmpty;

  void _repaint() => setState(() {});

  Future<void> _musicChanged() async {
    _repaint();
    if (!_unnamed) return;
    try {
      final tones = await widget.shelf.tones();
      if (mounted) setState(() => _tones = tones);
    } on PlatformException catch (e) {
      logCause('Weckmusik nicht gelesen', e);
      if (mounted) setState(() => _toneless = _unnamed);
    }
  }

  void _openTones() => Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => TonesScreen(shelf: widget.shelf, chosen: _chosen),
    ),
  );

  (String, String) _music(List<WakeTone> tones) => switch (musicName(_chosen.value, tones)) {
    null => (mixName, mixHint(tones.length)),
    final name when _chosen.value.contains(standardTone) => (name, standardHint),
    final name when _chosen.value.length == 1 => (name, 'Bei jedem Klingeln dieses Lied.'),
    final name => (name, 'Bei jedem Klingeln ist das nächste davon dran.'),
  };

  WakeAlarm get _own => WakeAlarm(
    id: widget.alarm?.id ?? '',
    targetId: _targetId ?? '',
    timeMin: _time,
    weekdays: _weekdays,
    escapeMin: _escape,
    count: _count,
    gapMin: _gap,
    on_: widget.alarm?.on ?? true,
    only: _only == null ? null : widget.alarm!.onlyDay,
  );

  bool _inTime(Setting prefs) =>
      wakeInTime(alarm: _own, nowMs: widget.now().millisecondsSinceEpoch, timeZone: prefs.timeZone);

  // höchstens zwei Stunden bis zur letzten Weckzeit
  int get _most {
    var n = 1;
    while (wakeSeriesFits(count: n + 1, gapMin: _gap)) {
      n++;
    }
    return n;
  }

  void _setGap(int gap) {
    final before = _count;
    setState(() {
      _gap = gap;
      _count = math.min(_wish, _most);
    });
    if (_count == before) return;
    unawaited(SemanticsService.sendAnnouncement(View.of(context), 'Jetzt ${_times(_count)}.', TextDirection.ltr));
  }

  String _times(int n) => n == 1 ? 'einmal' : '$n-mal';

  Future<void> _checkNext() async {
    if (widget.alarm?.on == false) {
      if (_tight) setState(() => _tight = false);
      return;
    }
    final run = ++_nextRun;
    final prefs = await widget.db.prefs();
    // der erste Wecker schaltet beim Speichern selbst ein
    final alarms = await widget.db.liveAlarms();
    final muted = !prefs.wakeOn && alarms.isNotEmpty;
    final next = await ownRing(widget.waker, _own, prefs.timeZone, widget.now(), extras: extraIds(alarms));
    if (!mounted || run != _nextRun) return;
    setState(() {
      _next = next;
      _muted = muted;
      _tight = !_inTime(prefs);
    });
    // die Restzeit läuft mit, und um 16:30 heißt 16:30 morgen
    _minute?.cancel();
    _minute = Timer(Duration(milliseconds: 60050 - widget.now().millisecondsSinceEpoch % 60000), _checkNext);
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: _time ~/ 60, minute: _time % 60),
      helpText: 'Wecker um',
    );
    if (picked == null) return;
    setState(() => _time = picked.hour * 60 + picked.minute);
    _checkNext();
  }

  void _flipDay(int i) {
    setState(() => _days ^= 1 << i);
    _checkNext();
  }

  Future<void> _openTarget(Thing? target) async {
    final edited = await Navigator.push<Edited>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            TargetScreen(db: widget.db, vision: widget.vision, waker: widget.waker, target: target, lens: widget.lens),
      ),
    );
    if (edited != null && !edited.deleted && !_shuffle) setState(() => _targetId = edited.id);
    await _loadTargets();
  }

  Future<void> _pickEdit(List<Thing> targets) async {
    final target = targets.length == 1 ? targets.single : await chooseTarget(context, widget.db, targets);
    if (target != null && mounted) await _openTarget(target);
  }

  void _trySave() {
    if (_missing == null) {
      _save();
      return;
    }
    setState(() => _tried = true);
  }

  // das Stellen in Android kommt erst nach dem Schließen, hier ist wirklich nichts gespeichert
  void _failed(String what, Object e) {
    logCause(what, e);
    // nach dem Zurück bleibt _busy, sonst ließe sich während der Animation doppelt tippen
    if (!mounted) return;
    setState(() => _busy = false);
    snack(context, notSaved);
  }

  Future<void> _save() async {
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    setState(() => _busy = true);
    try {
      final prefs = await widget.db.prefs();
      if (!_inTime(prefs)) {
        if (!mounted) return;
        setState(() {
          _tight = true;
          _busy = false;
        });
        return;
      }
      final edited = AlarmsCompanion(
        id: _isNew ? const Value.absent() : Value(widget.alarm!.id),
        timeMin: Value(_time),
        weekdays: Value(_weekdays),
        onlyDay: Value(_only == null ? null : widget.alarm!.onlyDay),
        // auch im Zufall gespeichert, die Spalte darf nicht leer sein
        targetId: Value(_targetId ?? _targets!.first.$1.id),
        shuffle: Value(_shuffle),
        escapeMin: Value(_escape),
        count: Value(_count),
        gapMin: Value(_gap),
      );
      final id = await widget.db.saveAlarm(
        _isNew ? edited : await decided(widget.db, widget.alarm!, edited, prefs.timeZone, widget.now()),
      );
      if (mounted) {
        final music = setEquals(_chosen.value, _kept) ? null : _chosen.value;
        closeRoute<AlarmEdited>(context, (id: id, deleted: false, music: music));
      }
    } catch (e) {
      _failed('Wecker nicht gespeichert', e);
    }
  }

  Future<void> _delete() async {
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    setState(() => _busy = true);
    try {
      await widget.db.deleteAlarm(widget.alarm!.id);
      if (mounted) closeRoute<AlarmEdited>(context, (id: widget.alarm!.id, deleted: true, music: null));
    } catch (e) {
      _failed('Wecker nicht gelöscht', e);
    }
  }

  Future<void> _leave() async {
    final discard = await showDialog<bool>(
      context: context,
      animationStyle: modalMotion(context),
      builder: (dialog) => AlertDialog(
        title: const Text('Änderungen verwerfen?'),
        content: const Text('Was du hier geändert hast, ist noch nicht gespeichert.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Weiter bearbeiten')),
          TextButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Verwerfen')),
        ],
      ),
    );
    if (discard == true && mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final note = type.bodySmall!.copyWith(color: p.inkSoft);
    final missing = _tried ? _missing : null;
    final now = widget.now();
    final (line, spoken) = switch (_next) {
      _ when missing != null => (missing, missing),
      _ when _tight => (tooTight, tooTight),
      _ when _muted => (mutedLine, mutedLine),
      final next? => (ringLine(next, now), ringLine(next, now, left: false)),
      null => (null, null),
    };
    final copying = widget.shelf.copyingFor(_chosen);
    final targets = _targets;
    final picked = targets?.where((t) => t.$1.id == _targetId).firstOrNull;
    final edit = switch (targets) {
      [_, ...] when _shuffle => () => _pickEdit(targets),
      _ when !_shuffle && picked != null => () => _openTarget(picked),
      _ => null,
    };

    return SaveScope(
      busy: _busy,
      changed: _shape() != _start || !setEquals(_chosen.value, _kept),
      onLeave: _leave,
      child: Scaffold(
        appBar: AppBar(title: Text(_isNew ? 'Neuer Wecker' : 'Wecker bearbeiten')),
        body: ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (rect) => LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: const [Colors.black, Colors.transparent],
            stops: [1 - 24 / rect.height, 1],
          ).createShader(rect),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24) + sideInset(context),
            children: [
              Panel(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Semantics(
                      container: true,
                      label: 'Uhrzeit ${clock(_time)}, ändern',
                      button: true,
                      excludeSemantics: true,
                      onTap: _pickTime,
                      child: InkWell(
                        onTap: _pickTime,
                        borderRadius: coverRadius,
                        child: Row(
                          children: [
                            Expanded(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  clock(_time),
                                  style: type.displaySmall!.copyWith(
                                    fontSize: 60,
                                    fontWeight: FontWeight.w800,
                                    fontFeatures: const [FontFeature.tabularFigures()],
                                  ),
                                ),
                              ),
                            ),
                            Icon(Icons.edit_rounded, color: p.inkSoft, size: iconSize(context)),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (_only case final day?)
                      Text(_capital(onlyLabel(day)), style: type.titleMedium)
                    else
                      Row(
                        children: [
                          for (var i = 0; i < 7; i++)
                            Expanded(
                              child: _Day(i, on: _days & (1 << i) != 0, onTap: () => _flipDay(i)),
                            ),
                        ],
                      ),
                    if (_days == 0) ...[
                      const SizedBox(height: 8),
                      Semantics(
                        liveRegion: true,
                        child: Text('Klingelt jeden Tag. Tipp Tage an, wenn er nur dann klingeln soll.', style: note),
                      ),
                    ],
                  ],
                ),
              ),
              SectionCard(
                heading: 'Wie oft',
                children: [
                  CountStepper(
                    label: 'Wie oft',
                    count: _count,
                    min: 1,
                    max: _most,
                    text: _times,
                    lessTip: 'Einmal weniger',
                    moreTip: 'Einmal mehr',
                    onChanged: (n) => setState(() => _count = _wish = n),
                  ),
                  if (_count > 1) ...[
                    const Heading('Abstand', padding: EdgeInsets.only(top: 8)),
                    CountStepper(
                      label: 'Abstand',
                      count: _gaps.indexOf(_gap),
                      min: 0,
                      max: _gaps.length - 1,
                      text: (i) => 'alle ${_gaps[i]} Minuten',
                      lessTip: 'Kleinerer Abstand',
                      moreTip: 'Größerer Abstand',
                      onChanged: (i) => _setGap(_gaps[i]),
                    ),
                    Text(
                      ringTimes(_time, _count, _gap),
                      style: type.bodyLarge!.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                    ),
                  ],
                  for (final line in [
                    if (_only != null)
                      ...extraLines(_own, _alarms, _muted ? null : _next)
                    else ...[
                      ...clashLines(_own, _alarms),
                      if (_next case final next? when !_muted) ?cutLine(next),
                    ],
                  ])
                    Semantics(liveRegion: true, child: Text(line, style: note)),
                ],
              ),
              SectionCard(
                heading: 'Zum Ausschalten fotografieren',
                children: [
                  if (targets != null) ...[
                    TargetRow(
                      name: shuffleName,
                      hint: shuffleHint(targets.length, daily: _weekdays == 127),
                      cover: const ShuffleCover(size: 52),
                      picked: _shuffle,
                      onTap: () => setState(() => _shuffle = true),
                    ),
                    for (final (t, refs) in targets)
                      TargetRow(
                        name: t.name,
                        hint: !_shuffle && _targetId == t.id ? 'Jedes Mal dieser.' : null,
                        cover: targetThumb(widget.db, refs),
                        picked: !_shuffle && _targetId == t.id,
                        onTap: () => setState(() {
                          _shuffle = false;
                          _targetId = t.id;
                        }),
                      ),
                  ],
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: targets == null ? null : () => _openTarget(null),
                        icon: Icon(Icons.add_rounded, size: iconSize(context)),
                        label: const Text('Gegenstand', semanticsLabel: 'Neuen Gegenstand einrichten'),
                      ),
                      if (edit != null)
                        OutlinedButton.icon(
                          onPressed: edit,
                          icon: Icon(Icons.edit_rounded, size: iconSize(context)),
                          label: const Text('Bearbeiten', semanticsLabel: 'Gegenstand bearbeiten'),
                        ),
                    ],
                  ),
                ],
              ),
              SectionCard(
                heading: 'Musik',
                children: [
                  if (_toneless)
                    Text('Deine Lieder lassen sich gerade nicht lesen. Der Wecker klingelt trotzdem.', style: note)
                  else if (_tones case final tones?)
                    switch (_music(tones)) {
                      (final name, final hint) => TargetRow(
                        name: name,
                        hint: hint,
                        lines: 3,
                        cover: null,
                        onTap: _openTones,
                      ),
                    },
                  if (copying) Semantics(liveRegion: true, child: Text('Wird kopiert …', style: type.bodyLarge)),
                ],
              ),
              SectionCard(
                heading: '„Geht heute nicht“ nach',
                children: [
                  CountStepper(
                    label: '„Geht heute nicht“ nach',
                    count: _escape,
                    min: 2,
                    max: 15,
                    text: (n) => '$n Min',
                    lessTip: 'Eine Minute weniger',
                    moreTip: 'Eine Minute mehr',
                    onChanged: (n) => setState(() => _escape = n),
                  ),
                  Text(
                    _count > 1
                        ? 'So lange nach der ersten Weckzeit erscheint „Geht heute nicht“, auch in einer Pause.'
                        : 'So lange klingelt es, bevor „Geht heute nicht“ erscheint.',
                    style: note,
                  ),
                ],
              ),
              if (!_isNew) ...[
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: _busy ? null : _delete,
                    icon: const Icon(Icons.delete_outline_rounded),
                    label: const Text('Wecker löschen'),
                  ),
                ),
              ],
            ],
          ),
        ),
        bottomNavigationBar: Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
          child: SafeArea(
            left: false,
            right: false,
            minimum: const EdgeInsets.fromLTRB(20, 8, 20, 16),
            child: Padding(
              padding: sideInset(context),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (line != null) ...[
                    Semantics(
                      liveRegion: true,
                      label: spoken,
                      excludeSemantics: true,
                      child: Text(line, style: type.bodyLarge!.copyWith(color: p.inkSoft)),
                    ),
                    const SizedBox(height: 8),
                  ],
                  FilledButton.icon(
                    onPressed: _busy || copying ? null : _trySave,
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                    icon: Icon(Icons.check_rounded, size: iconSize(context)),
                    label: const Text('Speichern'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String _capital(String word) => word[0].toUpperCase() + word.substring(1);

class _Day extends StatelessWidget {
  const _Day(this.day, {required this.on, required this.onTap});

  final int day;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Semantics(
      container: true,
      label: dayLong[day],
      button: true,
      selected: on,
      excludeSemantics: true,
      onTap: onTap,
      child: InkResponse(
        onTap: onTap,
        radius: 24,
        child: SizedBox(
          height: 48,
          child: Center(
            child: AnimatedContainer(
              duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 150),
              curve: Curves.easeOutCubic,
              width: 38,
              height: 38,
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(color: on ? p.pill : p.ground, shape: BoxShape.circle),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  dayShort[day],
                  style: Theme.of(context).textTheme.labelLarge!.copyWith(color: on ? p.onPill : p.ink),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
