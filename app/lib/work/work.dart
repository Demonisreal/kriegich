import 'dart:async';

import 'package:flutter/services.dart';

typedef RoundChoice = ({int leadMin, int minutes, int gapMin});

// endAt fehlt bis zum Vorher-Foto
typedef LiveRound = ({
  String id,
  DateTime startAt,
  int minutes,
  int gapMin,
  DateTime dueAt,
  DateTime? endAt,
  bool ringing,
  int shots,
});

// Fotos relativ zum App-Speicher; eine volle Runde kommt auch mit einem oder ohne an
typedef DoneRound = ({String id, DateTime endedAt, int minutes, bool full, String? first, String? latest});

typedef RoundState = ({LiveRound? live, DoneRound? done, RoundChoice? chosen});

// alarm: ein Wecker oder seine Reihe läuft; muted: Kriegich darf nichts melden; timer: sagt PhotoRuns, nie Kotlin
enum RoundStart { ok, alarm, busy, muted, failed, timer }

abstract class Rounds {
  Future<RoundStart> start(String id, RoundChoice chosen);

  // stellt den Alarm nach und beendet, was zu lange überfällig ist
  Future<RoundState> state();

  Future<bool> open(String id);

  Future<bool> stop(String id);

  // löscht das Ergebnis samt Fotos
  Future<void> ack(String id);

  Stream<void> get changes;
}

class PluginRounds implements Rounds {
  PluginRounds() {
    _work.setMethodCallHandler((call) async => _changed.add(null));
  }

  static const _work = MethodChannel('schritt/work');
  final _changed = StreamController<void>.broadcast();

  @override
  Stream<void> get changes => _changed.stream;

  @override
  Future<RoundStart> start(String id, RoundChoice chosen) async => RoundStart.values.byName(
    (await _work.invokeMethod<String>('start', {
      'id': id,
      'leadMin': chosen.leadMin,
      'minutes': chosen.minutes,
      'gapMin': chosen.gapMin,
    }))!,
  );

  @override
  Future<RoundState> state() async {
    final now = (await _work.invokeMapMethod<String, Map<Object?, Object?>?>('state'))!;
    return (
      live: switch (now['live']) {
        null => null,
        final r => (
          id: r['id'] as String,
          startAt: _at(r['startAt'])!,
          minutes: r['minutes'] as int,
          gapMin: r['gapMin'] as int,
          dueAt: _at(r['dueAt'])!,
          endAt: _at(r['endAt']),
          ringing: r['ringing'] as bool,
          shots: r['shots'] as int,
        ),
      },
      done: switch (now['done']) {
        null => null,
        final r => (
          id: r['id'] as String,
          endedAt: _at(r['endedAt'])!,
          minutes: r['minutes'] as int,
          full: r['full'] as bool,
          first: r['first'] as String?,
          latest: r['latest'] as String?,
        ),
      },
      chosen: switch (now['chosen']) {
        null => null,
        final c => (leadMin: c['leadMin'] as int, minutes: c['minutes'] as int, gapMin: c['gapMin'] as int),
      },
    );
  }

  static DateTime? _at(Object? ms) => ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms as int);

  @override
  Future<bool> open(String id) async => await _work.invokeMethod<bool>('open', id) ?? false;

  @override
  Future<bool> stop(String id) async => await _work.invokeMethod<bool>('stop', id) ?? false;

  @override
  Future<void> ack(String id) => _work.invokeMethod('ack', id);
}
