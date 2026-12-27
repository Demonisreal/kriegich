import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/trips.dart';
import '../../src/rust/api/wake.dart' show wakeInTime;
import '../../notify/notifier.dart';
import '../../symbols.dart';
import '../../theme.dart';
import '../../wake/wake.dart';
import '../settings/missing.dart';
import '../settings/settings_group.dart';
import '../shell/section_page.dart';
import '../tasks/editor_screen.dart' show Edited;
import 'alarm_editor_screen.dart';
import 'extra.dart';
import 'labels.dart';
import 'lens.dart';
import 'target_row.dart';
import 'target_screen.dart';
import 'tones_screen.dart';

class WakeScreen extends StatefulWidget {
  const WakeScreen({
    super.key,
    required this.db,
    required this.notifier,
    required this.waker,
    required this.vision,
    required this.arm,
    this.fresh,
    this.selected = true,
    this.lens = CameraLens.new,
    this.now = DateTime.now,
  });

  final AppDb db;
  final Notifier notifier;
  final Waker waker;
  final Vision vision;
  // stellt sofort; false: hat nicht geklappt
  final Future<bool> Function() arm;
  // Uhrzeit, mit der der Editor für einen neuen Wecker gleich aufgeht
  final ValueNotifier<int?>? fresh;
  final bool selected;
  final Lens Function() lens;
  final DateTime Function() now;

  @override
  State<WakeScreen> createState() => _WakeScreenState();
}

class _WakeScreenState extends State<WakeScreen> {
  bool? _on;
  List<AlarmRow> _alarms = [];
  Map<String, String> _names = {};
  List<Thing> _things = [];
  bool _news = false;
  Map<String, String> _photos = {};
  String? _status;
  // nächste Weckzeit, solange der Schalter an ist
  int? _next;
  ({int left, int month})? _quota;
  int? _songs;
  // was fest gewählt ist, nach Wecker
  Map<String, String> _music = {};
  late final _shelf = ToneShelf(widget.waker, widget.db);
  WakeRights? _rights;
  // wer aus den Android-Einstellungen zurückkommt, soll den neuen Stand sehen
  late final AppLifecycleListener _life;
  Timer? _stale;
  Near _near = _nothing;
  Map<String, Pause> _paused = {};
  // Extra-Wecker, deren Weg sich geändert hat
  Map<String, MovedExtra> _extras = {};
  var _changing = false;
  // Wecker, die gerade klingeln
  Set<String> _ringing = {};
  Timer? _settling;
  Timer? _minute;
  var _ticking = false;
  var _hidden = false;

  static const Near _nothing = (rings: [], off: []);

  @override
  void initState() {
    super.initState();
    _shelf.addListener(_loadSongs);
    wakeFailed.addListener(_repaint);
    widget.fresh?.addListener(_openFresh);
    WidgetsBinding.instance.addPostFrameCallback((_) => _openFresh());
    _load();
    _check();
    _life = AppLifecycleListener(
      onResume: () {
        _check();
        _load();
      },
      onHide: () {
        _hidden = true;
        _tick();
      },
      onShow: () {
        _hidden = false;
        _repaint();
        _tick();
      },
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _ticking = TickerMode.valuesOf(context).enabled;
    _tick();
  }

  @override
  void didUpdateWidget(WakeScreen old) {
    super.didUpdateWidget(old);
    if (!widget.selected || old.selected) return;
    _check();
    _load();
  }

  @override
  void dispose() {
    _stale?.cancel();
    _settling?.cancel();
    _minute?.cancel();
    wakeFailed.removeListener(_repaint);
    widget.fresh?.removeListener(_openFresh);
    _shelf.removeListener(_loadSongs);
    _life.dispose();
    super.dispose();
  }

  void _repaint() => setState(() {});

  // die Restzeit zählt zur vollen Minute weiter, verdeckt oder im Hintergrund nicht
  void _tick() {
    _minute?.cancel();
    if (!_ticking || _hidden || _next == null && _near.rings.isEmpty) return;
    _minute = Timer(Duration(milliseconds: 60050 - widget.now().millisecondsSinceEpoch % 60000), () {
      _repaint();
      _tick();
    });
  }

  Future<void> _load() async {
    final prefs = await widget.db.prefs();
    final alarms = await widget.db.liveAlarms();
    final targets = await widget.db.liveTargets();
    final news = await widget.db.shuffleNews();
    final now = widget.now();
    final near = await _readNear();
    final paused = await pauses(alarms, near.off, prefs.timeZone, now);
    final extras = !prefs.wakeOn
        ? const <String, MovedExtra>{}
        : movedExtras(alarms, await widget.db.tripsAfter(now), prefs.timeZone, now);
    final frozen = await lockedOrNull(widget.waker) ?? const [];
    String? status;
    int? until;
    if (prefs.wakeOn) {
      until = await nextRing(widget.waker, alarms, prefs.timeZone, now);
    } else {
      // was schon läuft, klingelt trotz Schalter weiter
      // die letzte Weckzeit klingelt bis zu 30 Minuten, eine Uhrzeit wäre hier falsch
      final still = frozen.any((l) => l.nextMs != null);
      if (still) until = frozen.map((l) => l.lastMs).reduce(math.max);
      status = switch (until) {
        final last? => 'Aus ab ${ringClock(last + 60000)}.',
        null when frozen.isEmpty => 'Aus. Kein Wecker klingelt.',
        null => 'Aus. Der laufende Wecker klingelt noch.',
      };
      // wann er endet, weiß hier niemand, ein Foto beendet ihn jederzeit
      if (frozen.isNotEmpty) until ??= now.add(const Duration(minutes: 1)).millisecondsSinceEpoch;
    }
    if (!mounted) return;
    setState(() {
      _on = prefs.wakeOn;
      _near = near;
      _paused = paused;
      _extras = extras;
      _ringing = {
        for (final l in frozen)
          if (l.atMs <= now.millisecondsSinceEpoch) l.alarmId,
      };
      _status = status;
      _next = prefs.wakeOn ? until : null;
      _alarms = alarms..sort((a, b) => a.timeMin.compareTo(b.timeMin));
      _things = targets;
      _news = news && targets.length > 1 && alarms.any((a) => a.shuffle);
      _names = {for (final (t, _) in targets) t.id: t.name};
      _photos = {for (final (t, refs) in targets) t.id: ?refs.firstOrNull?.thumbPath};
    });
    _tick();
    final opens = until == null ? 0 : until - offTime.inMilliseconds;
    _refreshAfter(
      [
        ?until,
        // ab dann steht er oben zum Ausmachen
        if (opens > now.millisecondsSinceEpoch) opens,
        for (final s in near.rings) s.atMs,
        for (final s in near.off) s.atMs,
      ].fold<int?>(null, (first, at) => first == null ? at : math.min(first, at)),
      now,
    );
    _loadQuota();
    _loadSongs();
  }

  // klemmt der Kanal, gibt es oben nichts auszumachen, der Rest steht trotzdem da
  Future<Near> _readNear() async {
    try {
      return await widget.waker.near();
    } on Exception catch (e) {
      logCause('Nahe Wecker nicht gelesen', e);
      return _nothing;
    }
  }

  // eine Sekunde später, dann hat Kotlin die Weckzeit schon übernommen
  void _refreshAfter(int? atMs, DateTime now) {
    _stale?.cancel();
    if (atMs == null) return;
    final left = math.max(0, atMs - now.millisecondsSinceEpoch);
    _stale = Timer(Duration(milliseconds: left + 1000), _load);
  }

  // kommt aus Kotlin; klemmt der Kanal, bleibt die Liste trotzdem stehen
  Future<void> _loadQuota() async {
    ({int left, int month})? quota;
    try {
      quota = await widget.waker.emergencyLeft();
    } on PlatformException {
      quota = null;
    }
    if (mounted) setState(() => _quota = quota);
  }

  Future<void> _loadSongs() async {
    int? songs;
    var music = const <String, String>{};
    try {
      final tones = await _shelf.tones();
      songs = tones.length;
      music = {for (final MapEntry(:key, :value) in (await _shelf.choices()).entries) key: ?musicName(value, tones)};
    } on PlatformException catch (e) {
      logCause('Weckmusik nicht gelesen', e);
    }
    if (!mounted) return;
    setState(() {
      _songs = songs;
      _music = music;
    });
  }

  void _openTones() => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => TonesScreen(shelf: _shelf)));

  Future<void> _check() async {
    final rights = await wakeRights(widget.notifier, widget.waker);
    if (mounted) setState(() => _rights = rights);
  }

  void _note(Iterable<Locked> hit) {
    final note = lockNote(hit);
    if (note != null && mounted) snack(context, note);
  }

  // erst stellen, dann ansagen
  Future<bool> _arm({VoidCallback? undo}) async {
    await _load();
    if (!await widget.arm()) {
      if (mounted) snack(context, 'Gespeichert, aber nicht gestellt. Schließ Kriegich und öffne es neu.', undo: undo);
      return false;
    }
    await _load();
    return true;
  }

  // klappt es nicht, klingelt ein gesperrter noch, und die Seite sagt es
  Future<void> _release(String? alarmId) async {
    try {
      await widget.waker.release(alarmId);
    } on Exception catch (e) {
      logCause('Wecker nicht freigegeben', e);
    }
  }

  Future<bool> _save(Future<void> Function() change) async {
    try {
      await change();
      return true;
    } on Exception catch (e) {
      logCause('Wecker nicht gespeichert', e);
      await _load();
      if (mounted) snack(context, notSaved);
      return false;
    }
  }

  Future<void> _switch(bool on) async {
    setState(() => _on = on);
    if (!await _save(() => widget.db.setWakeOn(on))) return;
    // auch beim Einschalten: wer neu stellt, will heute geweckt werden
    await _release(null);
    if (!await _arm()) return;
    if (!on) _note(await widget.waker.locked());
  }

  Future<void> _switchAlarm(AlarmRow a, bool on) async {
    if (on && !await _inTime(a)) {
      if (mounted) snack(context, tooTight);
      return;
    }
    final next = on ? null : (await _readNear()).rings.where((s) => s.alarmId == a.id).firstOrNull;
    if (!await _save(() => widget.db.saveAlarm(AlarmsCompanion(id: Value(a.id), on: Value(on))))) return;
    await _release(a.id);
    if (!await _arm()) return;
    if (on) {
      if (_on == true) await _sayNext(a.copyWith(on: true));
      return;
    }
    final still = (await widget.waker.locked()).where((l) => l.alarmId == a.id);
    if (next == null || still.isNotEmpty) return _note(still);
    if (!mounted) return;
    if (extraDay(a) != null) {
      final line = offLine(next, widget.now(), next: _near.rings.firstOrNull);
      return snack(context, line, undo: () => _switchAlarm(a, true));
    }
    snack(context, quitLine(next), word: 'Nur ${dayWord(next.atMs, widget.now())}', undo: () => _onlyThis(a, next));
  }

  Future<bool> _inTime(AlarmRow a) async => wakeInTime(
    alarm: wakeAlarm(a),
    nowMs: widget.now().millisecondsSinceEpoch,
    timeZone: (await widget.db.prefs()).timeZone,
  );

  Future<void> _extra(Future<void> Function(ExtraDesk desk) change) async {
    if (_changing) return;
    _changing = true;
    try {
      await change(
        ExtraDesk(
          context,
          db: widget.db,
          waker: widget.waker,
          vision: widget.vision,
          arm: () async {
            final armed = await widget.arm();
            await _load();
            return armed;
          },
          now: widget.now,
          lens: widget.lens,
        ),
      );
      await _load();
    } catch (e) {
      logCause('Extra-Wecker nicht geändert', e);
      if (mounted) snack(context, notArmed);
    } finally {
      _changing = false;
    }
  }

  Future<void> _onlyThis(AlarmRow a, Ahead next) async {
    if (!await _save(() => widget.db.saveAlarm(AlarmsCompanion(id: Value(a.id), on: const Value(true))))) return;
    if (await _arm()) await _turnOff(next);
  }

  // danach steht hier vielleicht schon der nächste, ein Doppeltipp träfe ihn mit
  void _once(Future<void> Function() change) {
    if (_settling?.isActive ?? false) return;
    _settling = Timer(const Duration(milliseconds: 600), () {});
    unawaited(change());
  }

  Future<void> _turnOff(Ahead slot) async {
    final own = (alarmId: slot.alarmId, atMs: slot.atMs);
    if (!await _tell(() => widget.waker.turnOff(own)) || !mounted) return;
    final next = _near.rings.firstOrNull;
    snack(
      context,
      offLine(slot, widget.now(), next: next, again: _paused[slot.alarmId]?.again),
      undo: () => _turnOn(own),
    );
  }

  Future<void> _turnOn(Dropped slot) async {
    if (!await _tell(() => widget.waker.turnOn(slot))) return;
    final alarm = _alarms.where((a) => a.id == slot.alarmId).firstOrNull;
    if (alarm != null && alarm.on && _on == true) await _sayNext(alarm);
  }

  // Kotlin hat es dann schon übernommen; das Planen danach holt nach, was zur selben Minute zurückstand
  Future<bool> _tell(Future<bool> Function() change) async {
    var done = false;
    try {
      done = await change();
      if (!done && mounted) snack(context, tooLate);
    } on Exception catch (e) {
      logCause('Wecker nicht umgestellt', e);
      if (mounted) snack(context, notSaved);
    }
    await _load();
    if (!done) return false;
    await widget.arm();
    await _load();
    return true;
  }

  Future<void> _sayNext(AlarmRow a, {bool edited = false}) async {
    final prefs = await widget.db.prefs();
    final now = widget.now();
    final next = await ownRing(
      widget.waker,
      wakeAlarm(a),
      prefs.timeZone,
      now,
      edited: edited,
      extras: extraIds(_alarms),
    );
    if (!mounted) return;
    if (next != null) {
      snack(context, behindLine(next, a, extras: extraIds(_alarms)) ?? ringLine(next, now));
    } else if (extraDay(a) != null) {
      snack(context, tooTight);
    }
  }

  Future<void> _openThings() async {
    final target = await chooseTarget(context, widget.db, _things);
    if (target == null || !mounted) return;
    await Navigator.push<Edited>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            TargetScreen(db: widget.db, vision: widget.vision, waker: widget.waker, target: target, lens: widget.lens),
      ),
    );
    await _load();
  }

  Future<void> _closeNews() async {
    await widget.db.closeShuffleNews();
    await _load();
  }

  Future<bool> _keepMusic(Future<void> Function() change) async {
    try {
      await change();
      return true;
    } on PlatformException catch (e) {
      logCause('Musik eines Weckers nicht gespeichert', e);
      return false;
    } finally {
      await _loadSongs();
    }
  }

  void _openFresh() {
    final at = widget.fresh?.value;
    if (at == null || !mounted) return;
    widget.fresh!.value = null;
    unawaited(_openAlarm(null, at: at));
  }

  Future<void> _openAlarm(AlarmRow? alarm, {int? at}) async {
    final edited = await Navigator.push<AlarmEdited>(
      context,
      MaterialPageRoute(
        builder: (_) => AlarmEditorScreen(
          db: widget.db,
          waker: widget.waker,
          vision: widget.vision,
          shelf: _shelf,
          alarm: alarm,
          at: at ?? freeTime(_alarms),
          lens: widget.lens,
          now: widget.now,
        ),
      ),
    );
    if (edited == null) return _load();
    if (alarm != null && await _moved(alarm)) await _release(alarm.id);
    Future<void> undo() async {
      await widget.db.restoreAlarm(edited.id);
      final music = _keepMusic(() => widget.waker.restoreChoice(edited.id));
      final armed = await _arm();
      if (await music || !armed || !mounted) return;
      snack(context, 'Der Wecker ist wieder da, seine Musik nicht. Wähl sie noch mal aus.');
    }

    // erst nach dem Stellen abwarten, klingeln muss er auch, wenn die Musik klemmt
    final music = switch (edited.music) {
      final tones? => _keepMusic(() => widget.waker.chooseTones(edited.id, tones)),
      null => null,
    };
    final armed = await _arm(undo: edited.deleted ? undo : null);
    if (edited.deleted) await _keepMusic(() => widget.waker.dropChoice(edited.id));
    final sung = await music ?? true;
    if (!armed || !mounted) return;
    if (!sung) return snack(context, 'Der Wecker ist gespeichert, die Musik nicht. Wähl sie noch mal aus.');
    final saved = _alarms.where((a) => a.id == edited.id).firstOrNull;
    if (saved != null && saved.on && _on == true) return _sayNext(saved, edited: true);
    final note = lockNote((await widget.waker.locked()).where((l) => l.alarmId == edited.id));
    if (!mounted) return;
    if (edited.deleted) {
      snack(context, note ?? 'Gelöscht: Wecker ${alarm!.count == 1 ? 'um ' : ''}${alarmSpan(alarm)}', undo: undo);
    } else if (note != null) {
      snack(context, note);
    } else if (_on == false) {
      snack(context, 'Gespeichert. $mutedLine');
    }
  }

  // Gegenstand und Musik eines gesperrten Termins bleiben, seine Zeit nicht
  Future<bool> _moved(AlarmRow old) async {
    final saved = (await widget.db.liveAlarms()).where((a) => a.id == old.id).firstOrNull;
    (int, int, int, int)? times(AlarmRow? a) => a == null ? null : (a.timeMin, a.weekdays, a.count, a.gapMin);
    return times(saved) != times(old);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final note = type.bodySmall!.copyWith(color: p.inkSoft);
    final on = _on;
    final now = widget.now();
    final next = _near.rings.firstOrNull;
    // ist die letzte Änderung nicht gestellt, verspricht die Seite keine Zeit; in der Karte steht sie schon
    final line = switch (_next) {
      null => _status ?? (on == true ? 'Keiner gestellt' : null),
      final at when wakeFailed.value || at == next?.atMs => null,
      final at => nextLine(at, now),
    };
    final quota = _quota;
    final rights = _rights;
    final open = rights == null ? const <Widget>[] : _missing(context, rights);

    return SectionPage(
      title: 'Wecker',
      photo: 'wecker',
      line: line,
      widest: _next == null ? null : widestLeft,
      children: [
        if (on != null) ...[
          if (next != null) _NextRing(slot: next, now: now, onOff: () => _once(() => _turnOff(next))),
          if (wakeFailed.value)
            Panel(
              due: true,
              child: Semantics(
                liveRegion: true,
                child: Text(
                  'Deine letzte Änderung ist vielleicht nicht gestellt. Schließ Kriegich und öffne es neu. '
                  'Steht das dann noch hier, stell dir für morgen einen anderen Wecker.',
                  style: type.bodyLarge,
                ),
              ),
            ),
          if (open.isNotEmpty)
            Panel(
              due: true,
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(header: true, child: Text('Damit er klingelt', style: type.titleMedium)),
                  for (final right in open) ...[const SizedBox(height: 10), right],
                ],
              ),
            ),
          if (!on && _alarms.isNotEmpty)
            Panel(
              due: true,
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Alle Wecker sind ausgeschaltet.', style: type.titleMedium),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: () => _switch(true),
                    icon: Icon(Icons.alarm_on_rounded, size: iconSize(context)),
                    label: const Text('Einschalten'),
                  ),
                ],
              ),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 14),
              // höchstens eine Schwarz-Pille, sie gehört dann dem Ausmachen
              child: (next == null ? FilledButton.icon : OutlinedButton.icon)(
                onPressed: () => _openAlarm(null),
                icon: Icon(Icons.add_rounded, size: iconSize(context)),
                label: const Text('Wecker'),
              ),
            ),
          ),
          if (_alarms.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
              child: Text(
                'Noch keine Wecker. Zum Ausschalten fotografierst du später einen Gegenstand.',
                style: type.bodyLarge!.copyWith(color: p.inkSoft),
              ),
            ),
          if (_news)
            Panel(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${_alarms.where((a) => a.shuffle).length == 1 ? 'Dein Wecker wechselt' : 'Deine Wecker wechseln'} '
                    'jetzt zwischen deinen ${_things.length} Gegenständen. Lösch, was es nicht mehr gibt.',
                    style: type.bodyLarge,
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: _openThings,
                        icon: Icon(Icons.edit_rounded, size: iconSize(context)),
                        label: const Text('Gegenstände'),
                      ),
                      TextButton.icon(
                        onPressed: _closeNews,
                        icon: Icon(Icons.check_rounded, size: iconSize(context)),
                        label: const Text('Alles klar'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          for (final a in _alarms)
            _AlarmTile(
              alarm: a,
              // ein zurückgeholter Wecker kann auf einen inzwischen gelöschten Gegenstand zeigen
              target: a.shuffle ? shuffleLabel(_names.length) : _names[a.targetId] ?? 'Gegenstand fehlt',
              cover: switch ((widget.db.dir, _photos[a.targetId])) {
                _ when a.shuffle => const ShuffleCover(size: 40),
                (final dir?, final path?) => RefThumb(File('${dir.path}/$path'), size: 40),
                _ => null,
              },
              music: _music[a.id],
              dim: !on,
              paused: switch (_paused[a.id]) {
                final pause? when on => (
                  text: [
                    '${_capital(dayWord(pause.atMs, now))} aus',
                    if (pause.again case final again?) 'wieder ${whenRings(again, now)}',
                  ].join(', '),
                  back: _ringing.contains(a.id) ? null : () => _once(() => _turnOn((alarmId: a.id, atMs: pause.atMs))),
                ),
                _ => null,
              },
              moved: switch (_extras[a.id]) {
                final moved? when on && _paused[a.id] == null => ExtraNote(
                  moved,
                  onAdjust: () => _extra((desk) => desk.set(moved.trip!, old: a)),
                  onDrop: () => _extra((desk) => desk.drop(a)),
                ),
                _ => null,
              },
              onTap: () => _openAlarm(a),
              onSwitch: (v) => _switchAlarm(a, v),
            ),
          SettingsGroup(
            'Für alle Wecker',
            rows: [
              SettingsRow(
                sym: Sym.music,
                name: 'Weckmusik',
                status: switch (_songs) {
                  null => null,
                  0 => 'Standardton',
                  1 => '1 Lied',
                  final n => '$n Lieder',
                },
                onTap: _openTones,
              ),
              SwitchListTile(
                contentPadding: const EdgeInsets.only(left: 59, right: 10),
                value: on,
                onChanged: _switch,
                title: Text('Wecker in Kriegich', style: type.titleMedium),
                subtitle: Text(on ? 'An' : 'Aus, keiner klingelt', style: note),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 14, 4, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_alarms.isNotEmpty && quota != null)
                  Text('Notabschaltung: noch ${quota.left} im ${months[quota.month - 1]}', style: note),
                if (rights != null && open.isEmpty) Text('Rechte sind alle da.', style: note),
                if (rights != null)
                  for (final hint in _unsure(rights)) Text(hint, style: note),
                Text('Auf dem Samsung trag Kriegich außerdem unter Akku bei „Nie schlafende Apps“ ein.', style: note),
              ],
            ),
          ),
        ],
      ],
    );
  }

  // nur was noch fehlt, in der Reihenfolge, in der es beim Klingeln zählt
  List<Widget> _missing(BuildContext context, WakeRights r) {
    final type = Theme.of(context).textTheme;
    return [
      if (r.notify == false)
        Missing(
          text:
              'Benachrichtigungen sind aus. Dann siehst du den Wecker nicht und musst zum Ausschalten Kriegich öffnen.',
          onOpen: widget.notifier.openSettings,
        ),
      if (r.full == false)
        Missing(
          text: 'Kriegich darf nicht im Vollbild klingeln. Dann kommt der Wecker nur als kleine Benachrichtigung.',
          onOpen: widget.waker.openFullScreenSettings,
        ),
      if (r.overlay == false)
        Missing(
          text:
              'Kriegich darf nicht über anderen Apps erscheinen. Benutzt du dein Handy gerade, hörst du den Wecker dann '
              'nur und siehst nicht, was du fotografieren sollst.',
          onOpen: widget.waker.openOverlaySettings,
          help:
              'Tipp in der Liste auf Kriegich und schalt es ein. Ist der Schalter grau: in den App-Infos von Kriegich '
              'oben rechts auf die drei Punkte und „Eingeschränkte Einstellungen zulassen“.',
        ),
      if (r.battery == false)
        Missing(
          text: 'Android darf Kriegich zum Akkusparen anhalten. Dann klingelt der Wecker vielleicht nicht.',
          onOpen: widget.notifier.requestBattery,
        ),
      if (r.dnd == false)
        Text('„Nicht stören“ lässt gerade keine Wecker durch. Erlaub dort Wecker als Ausnahme.', style: type.bodyLarge),
      if (r.lockscreen == false)
        Text(
          'Auf dem Sperrbildschirm sind Benachrichtigungen aus. '
          'Dann kommst du an „Geht heute nicht“ erst nach dem Entsperren.',
          style: type.bodyLarge,
        ),
      if (r.camera == false)
        Missing(
          text: 'Kriegich darf die Kamera nicht nutzen. Dann geht der Wecker nur über „Geht heute nicht“ aus.',
          onOpen: widget.waker.openAppSettings,
        ),
    ];
  }

  // ließ sich nicht lesen: kein offener Punkt, nur ein Hinweis
  List<String> _unsure(WakeRights r) => [
    if (r.dnd == null) 'Sieh bei „Nicht stören“ nach, ob Wecker durchkommen.',
    if (r.lockscreen == null)
      'Lass Benachrichtigungen auf dem Sperrbildschirm an, sonst steht „Geht heute nicht“ erst nach dem Entsperren da.',
  ];
}

String _capital(String word) => word[0].toUpperCase() + word.substring(1);

class _NextRing extends StatelessWidget {
  const _NextRing({required this.slot, required this.now, required this.onOff});

  final Ahead slot;
  final DateTime now;
  final VoidCallback onOff;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final day = dayWord(slot.atMs, now);
    final series = slot.lastMs > slot.atMs;
    final span = [ringClock(slot.atMs), if (series) ringClock(slot.lastMs)].join(' bis ');
    return Panel(
      due: true,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MergeSemantics(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Klingelt $day ${series ? 'von' : 'um'}', style: type.titleMedium),
                Text(
                  span,
                  style: type.displaySmall!.copyWith(
                    fontSize: series ? 30 : 44,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                SteadyText(timeLeft(slot.atMs, now), widest: widestLeft, style: type.bodyLarge!),
              ],
            ),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: onOff,
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(60)),
            icon: Icon(Icons.alarm_off_rounded, size: iconSize(context)),
            label: Text(
              'Für $day ausmachen',
              semanticsLabel: 'Wecker ${series ? '' : 'um '}$span für $day ausmachen',
              textAlign: TextAlign.center,
            ),
          ),
        ],
      ),
    );
  }
}

class _AlarmTile extends StatelessWidget {
  const _AlarmTile({
    required this.alarm,
    required this.target,
    required this.cover,
    required this.music,
    required this.dim,
    required this.paused,
    required this.moved,
    required this.onTap,
    required this.onSwitch,
  });

  final AlarmRow alarm;
  final String target;
  final Widget? cover;
  // null: im Wechsel
  final String? music;
  // Schalter „Wecker in Kriegich“ ist aus
  final bool dim;
  // sein nächster Termin ist ausgemacht; back null: er klingelt gerade, da nimmt Kotlin nichts zurück
  final ({String text, VoidCallback? back})? paused;
  final Widget? moved;
  final VoidCallback onTap;
  final ValueChanged<bool> onSwitch;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final span = alarmSpan(alarm);
    final ink = alarm.on && !dim ? p.ink : p.inkSoft;
    return Panel(
      onTap: onTap,
      padding: const EdgeInsets.fromLTRB(16, 10, 10, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  span,
                  semanticsLabel: 'Wecker $span',
                  style: type.displaySmall!.copyWith(
                    fontSize: alarm.count == 1 ? 34 : 26,
                    color: ink,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              Semantics(
                label: 'Wecker $span',
                child: Switch(value: alarm.on, onChanged: onSwitch),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              if (cover case final cover?) ...[
                Opacity(opacity: alarm.on && !dim ? 1 : 0.5, child: cover),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      [
                        daysOf(alarm),
                        if (alarm.count > 1) '${alarm.count}-mal alle ${alarm.gapMin}\u00a0min',
                      ].join(' · '),
                      style: type.titleMedium!.copyWith(color: ink),
                    ),
                    Text(
                      target,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: type.bodySmall!.copyWith(color: p.inkSoft),
                    ),
                    if (music case final music?)
                      Text(
                        'Musik: $music',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: type.bodySmall!.copyWith(color: p.inkSoft),
                      ),
                  ],
                ),
              ),
            ],
          ),
          if (paused case final paused?) ...[
            const SizedBox(height: 10),
            Text(paused.text, style: type.bodyLarge),
            if (paused.back case final back?) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: back,
                icon: Icon(Icons.alarm_on_rounded, size: iconSize(context)),
                label: Text('Doch klingeln', semanticsLabel: 'Wecker $span doch klingeln lassen'),
              ),
            ],
          ],
          if (moved case final moved?) ...[const SizedBox(height: 10), moved],
        ],
      ),
    );
  }
}
