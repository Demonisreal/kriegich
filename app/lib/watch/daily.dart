import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:flutter/services.dart';

import '../data/cause.dart';
import '../data/climb.dart';
import '../data/db.dart';
import '../data/key.dart';
import '../data/naps.dart';
import '../data/pulse.dart';
import '../data/walks.dart';
import '../features/today/today.dart' show daysBefore;
import '../src/rust/api/climb.dart';
import '../src/rust/api/pulse.dart';
import '../src/rust/api/tag.dart' show dayAt;
import '../src/rust/api/watch.dart' show watchDue;
import 'watch.dart';

enum DailyKind { pulse, oxygen, workouts, steps }

// was „Puls und Bewegung“ liest und wonach ihr Knopf fragt
const bodyKinds = {DailyKind.pulse, DailyKind.oxygen, DailyKind.workouts};

// denied kommt nicht vor, das sagt je Art das Fehlen in kinds
typedef DailyRights = ({HealthState phone, Set<DailyKind> kinds});

abstract class DailySource {
  Future<DailyRights> allowed();

  // die erlaubten; null, wenn eine spätere Frage diese abgelöst hat
  Future<Set<DailyKind>?> askFor(Set<DailyKind> kinds);

  Future<List<QuarterBeat>> pulse(PulseSpan span);

  Future<List<OxygenReading>> oxygen(PulseSpan span);

  Future<List<WatchMove>> workouts(PulseSpan span);

  Future<int?> pulseIn(PulseSpan span);

  // je Kalendertag, einmal nur von der Uhr und einmal aus allen Quellen
  Future<({List<TallyDay> watch, List<TallyDay> all})> steps(TallySpan span);
}

class DailyConnect implements DailySource {
  const DailyConnect();

  static const _android = MethodChannel('schritt/daily');

  static Set<DailyKind> _kinds(List<Object?> names) => {for (final n in names) DailyKind.values.byName(n! as String)};

  static List<int> _ends(PulseSpan span) => [span.fromMs, span.toMs];

  @override
  Future<DailyRights> allowed() async {
    final stand = (await _android.invokeMapMethod<String, Object?>('allowed'))!;
    return (
      phone: HealthState.values.byName(stand['state']! as String),
      kinds: _kinds(stand['kinds']! as List<Object?>),
    );
  }

  @override
  Future<Set<DailyKind>?> askFor(Set<DailyKind> kinds) async {
    final granted = await _android.invokeListMethod<Object?>('askFor', [for (final k in kinds) k.name]);
    return granted == null ? null : _kinds(granted);
  }

  @override
  Future<List<QuarterBeat>> pulse(PulseSpan span) async {
    final flat = (await _android.invokeMethod<Int64List>('pulse', _ends(span)))!;
    return [for (var i = 0; i < flat.length; i += 2) QuarterBeat(atMs: flat[i], bpm: flat[i + 1])];
  }

  @override
  Future<List<OxygenReading>> oxygen(PulseSpan span) async {
    final readings = (await _android.invokeMapMethod<String, Object?>('oxygen', _ends(span)))!;
    final percents = readings['percent']! as Float64List;
    return [
      for (final (i, at) in (readings['at']! as Int64List).indexed) OxygenReading(atMs: at, percent: percents[i]),
    ];
  }

  @override
  Future<List<WatchMove>> workouts(PulseSpan span) async => [
    for (final session in (await _android.invokeListMethod<List<Object?>>('workouts', _ends(span)))!)
      if (session case [final int from, final int to, final int kind])
        WatchMove(startMs: from, endMs: to, exerciseType: kind),
  ];

  @override
  Future<int?> pulseIn(PulseSpan span) => _android.invokeMethod<int>('pulseIn', _ends(span));

  @override
  Future<({List<TallyDay> watch, List<TallyDay> all})> steps(TallySpan span) async {
    final tallies = (await _android.invokeMapMethod<String, Map<Object?, Object?>>('steps', [span.from, span.to]))!;
    List<TallyDay> days(String of) => [
      for (final MapEntry(:key, :value) in tallies[of]!.entries) TallyDay(day: key! as String, count: value! as int),
    ];
    return (watch: days('watch'), all: days('all'));
  }
}

// liest neben dem Schlaf und nie vor ihm; was hier scheitert, merkt Watch nicht
class Daily extends ChangeNotifier {
  Daily(this.db, this.source, this.watch, {this.now = DateTime.now});

  final AppDb db;
  final DailySource source;
  final Watch watch;
  final DateTime Function() now;

  // null, solange noch nicht nachgesehen wurde
  HealthState? get phone => _phone;
  HealthState? _phone;

  var _allowed = <DailyKind>{};
  final _failed = <DailyKind>{};
  // Health Connect antwortet gar nicht, das gilt für alle Arten
  var _deaf = false;
  final _denials = <DailyKind, int>{};
  final _readAt = <DailyKind, int>{};
  // bis zu diesem Tag stehen die Schritte schon in der Bergtour
  String? _stepsDay;
  String? _stepsZone;
  // Tage davor sind unter einer anderen Zone gelesen, neu eingeteilt zählten Abende doppelt
  String? _stepsFrom;

  // ob Health Connect zuletzt Schritte hatte, ohne gemerkte Wege; null: nicht erlaubt oder noch nicht gelesen
  bool? get stepsFound => allows(DailyKind.steps) ? _stepsFound : null;
  bool? _stepsFound;

  bool get reading => _reading;
  var _reading = false;

  bool allows(DailyKind kind) => _allowed.contains(kind);

  // Android zeigt gar keine Frage mehr, wenn darin ein zweimal abgelehntes Recht steckt
  bool blocked(DailyKind kind) => !allows(kind) && (_denials[kind] ?? 0) >= 2;

  bool failed(Set<DailyKind> kinds) => _deaf || kinds.any(_failed.contains);

  // noch kein Ja und kein Nein
  bool unasked(Set<DailyKind> kinds) => !kinds.any((k) => allows(k) || _denials.containsKey(k));

  bool get held => _free != null;
  Completer<void>? _free;

  set held(bool on) {
    if (on) {
      _free ??= Completer();
    } else {
      _free?.complete();
      _free = null;
    }
  }

  Future<void>? _running;
  Future<void>? _asking;
  late final Future<void> _loaded = _read();

  Future<void> _read() async {
    final raw = await readDaily();
    if (raw == null) return;
    try {
      if (jsonDecode(raw) case final Map<String, Object?> stand) {
        for (final k in DailyKind.values) {
          if (stand[k.name] case {'readAt': final int at}) _readAt[k] = at;
          if (stand[k.name] case {'denials': final int n}) _denials[k] = n;
        }
        if (stand['stepsDay'] case final String day) _stepsDay = day;
        if (stand['stepsZone'] case final String zone) _stepsZone = zone;
        if (stand['stepsFrom'] case final String day) _stepsFrom = day;
      }
    } on FormatException {
      // dann zählt es wie noch nie gelesen
    }
  }

  void _save() => writeDaily(
    jsonEncode({
      for (final k in DailyKind.values) k.name: {'readAt': ?_readAt[k], 'denials': ?_denials[k]},
      'stepsDay': ?_stepsDay,
      'stepsZone': ?_stepsZone,
      'stepsFrom': ?_stepsFrom,
    }),
  ).ignore();

  // soon: nicht drosseln, Mika wartet gerade darauf
  // opened: die Seite geht auf, dann gilt das nur für Arten, von denen noch nie etwas kam
  Future<void> refresh({bool soon = false, bool opened = false}) async {
    // das Schlafprogramm braucht die Nacht; umgekehrt darf der Schlaf nie auf den Puls warten
    await watch.refresh();
    while (_running != null) {
      await _running;
    }
    try {
      await (_running = _refresh(soon, opened));
    } finally {
      _running = null;
    }
  }

  Future<void> _refresh(bool soon, bool opened) async {
    if (held) return;
    final p = await db.prefs();
    await _loaded;
    if (!p.pulseOn && !p.climbOn) return;
    // was ein Aussetzer verhindert hat, wartet nicht noch eine Stunde
    soon |= _deaf;
    if (!await _look()) return notifyListeners();
    final at = now().millisecondsSinceEpoch;
    // beim Einrichten geht es zwischen Samsung Health und hier hin und her
    final never = {
      if (!await db.anyPulse()) DailyKind.pulse,
      if (!await db.anyOxygen()) DailyKind.oxygen,
      if (!await db.anyWorkout()) DailyKind.workouts,
    };
    bool due(DailyKind k) =>
        soon ||
        _failed.contains(k) ||
        opened && never.contains(k) ||
        watchDue(nowMs: at, lastMs: _readAt[k], todayKnown: !never.contains(k));
    final kinds = [
      if (p.pulseOn)
        for (final k in bodyKinds)
          if (allows(k) && due(k)) k,
    ];
    _failed.removeWhere(kinds.contains);
    _reading = kinds.isNotEmpty;
    notifyListeners();
    for (final kind in kinds) {
      try {
        if (!await _take(kind, p, at)) break;
        _readAt[kind] = at;
        _save();
      } catch (e) {
        logCause('${kind.name} nicht gelesen', e);
        _failed.add(kind);
      }
    }
    _reading = false;
    notifyListeners();
  }

  // was es gibt und was erlaubt ist
  Future<bool> _look() async {
    try {
      final (:phone, :kinds) = await source.allowed();
      _phone = phone;
      _allowed = kinds;
      _deaf = false;
    } catch (e) {
      logCause('Health Connect antwortet nicht', e);
      _deaf = true;
      return false;
    }
    if (_allowed.any(_denials.containsKey)) {
      _denials.removeWhere((k, _) => _allowed.contains(k));
      _save();
    }
    // ohne Recht gibt es nichts, das scheitern könnte
    _failed.removeWhere((k) => !_allowed.contains(k));
    return true;
  }

  // false: gesperrt oder abgeschaltet, dann gilt der Tag als noch nicht gelesen
  Future<bool> _take(DailyKind kind, Setting p, int nowMs) {
    final windows = PulseWindows(nowMs: nowMs, timeZone: p.timeZone, dayStartMin: p.dayStartMin, lastMs: _readAt[kind]);
    return switch (kind) {
      DailyKind.pulse => _takePulse(windows, nowMs),
      DailyKind.oxygen => _takeOxygen(windows, p),
      DailyKind.workouts => _takeWorkouts(windows, p, nowMs),
      DailyKind.steps => throw StateError('Schritte holt die Bergtour mit takeSteps'),
    };
  }

  // auch zwischen zwei Stücken kann die Sperre kommen oder der Schalter ausgehen
  Future<bool> _stopped() async => held || !(await db.prefs()).pulseOn;

  Future<bool> _takePulse(PulseWindows windows, int nowMs) async {
    for (final piece in windows.pieces()) {
      if (await _stopped()) return false;
      final quarters = await source.pulse(piece);
      if (await _stopped()) return false;
      final saved = await db.pulseBetween(piece.fromMs, piece.toMs);
      final fresh = await pulseFreshHours(saved: saved, quarters: quarters, nowMs: nowMs);
      if (fresh.isNotEmpty) await db.savePulse(fresh);
    }
    return true;
  }

  Future<bool> _takeOxygen(PulseWindows windows, Setting p) async {
    if (await _stopped()) return false;
    final whole = windows.whole();
    final readings = await source.oxygen(whole);
    if (await _stopped()) return false;
    final (from, to) = (_dayOf(whole.fromMs, p), _dayOf(whole.toMs, p));
    final fresh = await windows.oxygen(
      saved: await db.oxygenBetween(from, to),
      readings: readings,
      nights: pulseNights(await db.sleptBetween(from, to)),
    );
    if (fresh.isNotEmpty) await db.saveOxygen(fresh);
    return true;
  }

  Future<bool> _takeWorkouts(PulseWindows windows, Setting p, int nowMs) async {
    if (await _stopped()) return false;
    final whole = windows.whole();
    final sessions = await source.workouts(whole);
    if (await _stopped()) return false;
    // eins über die Tagesgrenze steht noch am Tag davor
    final since = daysBefore(_dayOf(whole.fromMs, p), 1);
    final changed = await db.saveMoves(
      takeMoves(
        saved: [for (final w in await db.workoutsSince(since)) moveFact(w)],
        sessions: sessions,
        timeZone: p.timeZone,
        dayStartMin: p.dayStartMin,
      ),
    );
    if (!allows(DailyKind.pulse)) return true;
    // der Puls kommt oft Stunden nach dem Training; ältere leere nur beim ersten Lesen am Tag
    final today = _dayOf(nowMs, p);
    final yesterday = daysBefore(today, 1);
    final first = switch (_readAt[DailyKind.workouts]) {
      final last? => _dayOf(last, p) != today,
      null => true,
    };
    final beats = <String, int>{};
    try {
      for (final w in await db.workoutsSince(since)) {
        if (w.deletedAt != null) continue;
        if (!changed.contains(w.id) && w.day.compareTo(yesterday) < 0 && !(first && w.bpm == null)) continue;
        if (await _stopped()) return false;
        final bpm = await source.pulseIn(
          PulseSpan(fromMs: w.startAt.millisecondsSinceEpoch, toMs: w.endAt.millisecondsSinceEpoch),
        );
        if (await _stopped()) return false;
        if (bpm != null && bpm != w.bpm && pulsePossible(bpm: bpm)) beats[w.id] = bpm;
      }
    } finally {
      // einzeln geschrieben lüde „Heute“ nach jedem Training neu
      if (beats.isNotEmpty) await db.saveWorkoutBeats(beats);
    }
    return true;
  }

  static String _dayOf(int atMs, Setting p) => dayAt(atMs: atMs, timeZone: p.timeZone, dayStartMin: p.dayStartMin);

  // die Höhenmeter-Tage seit dem letzten Mal, aus Uhr, Handy und gemerkten Wegen; false, wenn nichts zu holen war
  Future<bool> takeSteps({required String firstPick, required Future<void> Function(List<TallyDay> days) save}) async {
    await _loaded;
    if (held) return false;
    final there = await _look();
    notifyListeners();
    if (!there) return false;
    final p = await db.prefs();
    // Bergtage sind Kalendertage, der App-Tag begänne erst um vier
    final today = dayAt(atMs: now().millisecondsSinceEpoch, timeZone: p.timeZone, dayStartMin: 0);
    final span = climbSpan(today: today, lastRead: _stepsDay, firstPick: climbFirst(firstPick, today))!;
    // der letzte Tag war erst halb gelesen und bleibt offen
    final from = _stepsDay != null && _stepsZone != null && _stepsZone != p.timeZone
        ? climbFirst(_stepsDay!, today)
        : _stepsFrom;
    var counted = <TallyDay>[];
    if (allows(DailyKind.steps)) {
      try {
        final (:watch, :all) = await source.steps(span);
        counted = [
          for (final d in climbLarger(a: watch, b: all))
            if (from == null || d.day.compareTo(from) >= 0) d,
        ];
        _stepsFound = counted.any((d) => d.count > 0);
        _failed.remove(DailyKind.steps);
      } catch (e) {
        logCause('Schritte nicht gelesen', e);
        _failed.add(DailyKind.steps);
        notifyListeners();
        return false;
      }
    }
    if (held) return false;
    final days = await climbDaySteps(
      counted: counted,
      walks: climbWalks(await db.liveWalks(since: DateTime.parse(span.from).subtract(wholeDay))),
      span: span,
    );
    await save(days);
    // ohne Recht bleibt der Stand stehen, sonst fehlten die Tage davor nach dem Erlauben
    if (allows(DailyKind.steps)) {
      _stepsDay = today;
      _stepsZone = p.timeZone;
      _stepsFrom = from;
      _save();
    }
    notifyListeners();
    return true;
  }

  // Schritte haben ihren eigenen Schalter und bleiben hier unberührt
  Future<void> setOn(bool on) async {
    await db.savePrefs(SettingsCompanion(pulseOn: Value(on)));
    unawaited(refresh(soon: true));
  }

  // ein Doppeltipp zählte sonst als zwei Ablehnungen
  Future<void> ask(Set<DailyKind> area) => _asking ??= _ask(area).whenComplete(() => _asking = null);

  Future<void> _ask(Set<DailyKind> area) async {
    await _loaded;
    final open = {
      for (final k in area)
        if (!allows(k) && !blocked(k)) k,
    };
    if (open.isEmpty) return;
    try {
      final granted = await source.askFor(open);
      if (granted == null) return;
      for (final k in open) {
        granted.contains(k) ? _denials.remove(k) : _denials[k] = (_denials[k] ?? 0) + 1;
      }
    } catch (e) {
      logCause('Rechte nicht erfragt', e);
      _failed.addAll(open);
      return notifyListeners();
    }
    _save();
    // Android antwortet, bevor SchrittApp wieder vorn ist und über die Sperre entschieden hat
    await _free?.future;
    await refresh(soon: true);
  }
}
