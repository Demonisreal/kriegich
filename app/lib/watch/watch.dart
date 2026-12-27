import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:flutter/services.dart';

import '../data/cause.dart';
import '../data/db.dart';
import '../data/key.dart';
import '../data/naps.dart';
import '../src/rust/api/watch.dart';

// outdated heißt bis Android 13 auch: noch nicht installiert
enum HealthState { missing, outdated, denied, ready }

abstract class HealthSource {
  Future<HealthState> state();

  Future<bool> ask();

  Future<List<WatchSession>> sessions(DateTime from, DateTime to);

  Future<void> openSettings();

  Future<void> openStore();
}

class HealthConnect implements HealthSource {
  const HealthConnect();

  static const _android = MethodChannel('schritt/health');

  @override
  Future<HealthState> state() async => HealthState.values.byName((await _android.invokeMethod<String>('state'))!);

  @override
  Future<bool> ask() async => await _android.invokeMethod<bool>('ask') ?? false;

  @override
  Future<List<WatchSession>> sessions(DateTime from, DateTime to) async => [
    for (final s in (await _android.invokeListMethod<Map<Object?, Object?>>('sessions', [
      from.millisecondsSinceEpoch,
      to.millisecondsSinceEpoch,
    ]))!)
      WatchSession(
        startMs: s['start']! as int,
        endMs: s['end']! as int,
        staged: s['staged']! as bool,
        awake: [
          for (final phase in s['awake']! as List<Object?>)
            if (phase case [final int from, final int to]) WatchSpan(fromMs: from, toMs: to),
        ],
      ),
  ];

  @override
  Future<void> openSettings() => _android.invokeMethod('openSettings');

  @override
  Future<void> openStore() => _android.invokeMethod('openStore');
}

// einer für die ganze App wie das Wetter; Werte stehen nur in der Datenbank
class Watch extends ChangeNotifier {
  Watch(this.db, this.source, {this.now = DateTime.now});

  final AppDb db;
  final HealthSource source;
  final DateTime Function() now;

  // null, solange der Schalter aus ist oder noch nicht gefragt wurde
  HealthState? get state => _state;
  HealthState? _state;

  // Recht da, aber das Lesen ging schief
  bool get failed => _failed;
  var _failed = false;

  // Schalter aus, aber auf diesem Handy ginge es
  bool get possible => _possible;
  var _possible = false;

  // Heute bietet die Uhr nur einmal an
  bool get offers => _possible && !_offered;
  var _offered = false;

  // Android zeigt die Frage nach dem zweiten Nein nicht mehr
  bool get blocked => _state == HealthState.denied && _denials >= 2;
  var _denials = 0;

  // die letzte Nacht, für die die Uhr etwas gemeldet hat
  SleepRow? get last => _last;
  SleepRow? _last;

  // unter der Sperre wird nichts übernommen, auch nicht, wenn „Bereiche“ darunter offen liegt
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

  int? _syncedAt;
  Future<void>? _running;
  Future<void>? _asking;
  late final Future<void> _loaded = _read();

  Future<void> _read() async {
    final raw = await readWatch();
    if (raw == null) return;
    try {
      if (jsonDecode(raw) case final Map<String, Object?> stand) {
        if (stand['syncedAt'] case final int at) _syncedAt = at;
        if (stand['denials'] case final int n) _denials = n;
        _offered = stand['offered'] == true;
      }
    } on FormatException {
      // dann zählt es wie noch nie übernommen
    }
  }

  void _save() =>
      writeWatch(jsonEncode({'syncedAt': ?_syncedAt, 'denials': _denials, if (_offered) 'offered': true})).ignore();

  // soon: nicht drosseln, Mika wartet gerade darauf
  Future<void> refresh({bool soon = false}) async {
    // zwei Übernahmen zugleich schrieben dieselbe Nacht doppelt
    while (_running != null) {
      await _running;
    }
    try {
      await (_running = _refresh(soon));
    } finally {
      _running = null;
    }
  }

  Future<void> _refresh(bool soon) async {
    if (held) return;
    final p = await db.prefs();
    await _loaded;
    if (!p.sleepOn || !p.watchOn) {
      _state = null;
      _failed = false;
      _possible = p.sleepOn && await _there();
      return notifyListeners();
    }
    _possible = false;
    try {
      final denied = _state == HealthState.denied;
      _state = await source.state();
      if (_state == HealthState.ready) {
        if (_denials > 0) {
          _denials = 0;
          _save();
        }
        await _take(p, soon || denied);
      }
      _last = await db.lastWatchNight();
      _failed = false;
    } catch (e) {
      logCause('Schlaf nicht gelesen', e);
      _failed = true;
    }
    notifyListeners();
  }

  // fragt nur nach Health Connect und liest nichts
  Future<bool> _there() async {
    try {
      final found = await source.state();
      return found == HealthState.ready || found == HealthState.denied;
    } catch (e) {
      logCause('Health Connect nicht gefunden', e);
      return false;
    }
  }

  Future<void> _take(Setting p, bool soon) async {
    final at = now();
    final nowMs = at.millisecondsSinceEpoch;
    final known = (await db.lastWatchNight())?.day == await db.today();
    if (!soon && !watchDue(nowMs: nowMs, lastMs: _syncedAt, todayKnown: known)) return;
    final window = watchWindow(nowMs: nowMs, timeZone: p.timeZone, dayStartMin: p.dayStartMin);
    // die Sperre kann kommen, während Health Connect antwortet; danach fragt SchrittApp noch mal
    if (held) return;
    final sessions = await source.sessions(DateTime.fromMillisecondsSinceEpoch(window.fromMs), at);
    if (held) return;
    await db.saveWatchSleep(
      watchSleep(
        sessions: sessions,
        timeZone: p.timeZone,
        dayStartMin: p.dayStartMin,
        firstDay: window.firstDay,
        nowMs: nowMs,
      ),
    );
    _syncedAt = nowMs;
    _save();
  }

  Future<void> setOn(bool on) async {
    await offer(answered: true);
    await db.savePrefs(SettingsCompanion(watchOn: Value(on)));
    await refresh(soon: true);
    if (_state == HealthState.denied && !blocked) await ask();
  }

  Future<void> offer({required bool answered}) async {
    await _loaded;
    _offered = answered;
    _save();
    notifyListeners();
  }

  // ein Doppeltipp zählte sonst als zwei Ablehnungen
  Future<void> ask() => _asking ??= _ask().whenComplete(() => _asking = null);

  Future<void> _ask() async {
    try {
      if (await source.ask()) {
        _denials = 0;
      } else {
        _denials++;
      }
    } catch (e) {
      logCause('Recht nicht erfragt', e);
      _failed = true;
      return notifyListeners();
    }
    _save();
    // Android antwortet, bevor SchrittApp wieder vorn ist und über die Sperre entschieden hat
    await _free?.future;
    await refresh(soon: true);
  }
}
