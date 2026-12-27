import 'dart:async';

import 'package:flutter/services.dart';
import 'package:schritt/features/today/today.dart' show daysBefore;
import 'package:schritt/src/rust/api/climb.dart';
import 'package:schritt/src/rust/api/pulse.dart';
import 'package:schritt/watch/daily.dart';
import 'package:schritt/watch/watch.dart' show HealthState;

import 'fakes.dart' show berlin;

const _quarter = 15 * 60000;

int ms(DateTime at) => at.millisecondsSinceEpoch;

class FakeDaily implements DailySource {
  var phone = HealthState.ready;
  var rights = {...DailyKind.values};
  // was Mika auf die Frage von Android erlaubt; null: eine spätere Frage hat sie abgelöst
  Set<DailyKind>? grants = {};
  var quarters = <QuarterBeat>[];
  var readings = <OxygenReading>[];
  var sessions = <WatchMove>[];
  // Schnitt je Beginn eines Trainings
  final beats = <int, int>{};
  var watchSteps = <TallyDay>[];
  var allSteps = <TallyDay>[];

  final broken = <DailyKind>{};
  var deaf = false;
  // hält jede Antwort an, solange der Test es will
  Completer<void>? hold;
  Completer<void>? holdAsk;
  void Function()? afterPiece;
  void Function()? afterMean;

  final asked = <Set<DailyKind>>[];
  final read = <(DailyKind, PulseSpan)>[];
  final means = <int>[];
  final stepSpans = <TallySpan>[];

  Future<void> _answer(DailyKind kind, PulseSpan span) async {
    read.add((kind, span));
    await hold?.future;
    if (broken.contains(kind)) throw PlatformException(code: 'unreadable');
  }

  static bool _in(PulseSpan span, int atMs) => atMs >= span.fromMs && atMs < span.toMs;

  @override
  Future<DailyRights> allowed() async {
    if (deaf) throw PlatformException(code: 'unreadable');
    return (phone: phone, kinds: phone == HealthState.ready ? {...rights} : <DailyKind>{});
  }

  @override
  Future<Set<DailyKind>?> askFor(Set<DailyKind> kinds) async {
    asked.add(kinds);
    await holdAsk?.future;
    final yes = grants?.intersection(kinds);
    if (yes != null) rights = {...rights, ...yes};
    return yes;
  }

  @override
  Future<List<QuarterBeat>> pulse(PulseSpan span) async {
    await _answer(DailyKind.pulse, span);
    final found = [
      for (final q in quarters)
        if (_in(span, q.atMs)) q,
    ];
    afterPiece?.call();
    return found;
  }

  @override
  Future<List<OxygenReading>> oxygen(PulseSpan span) async {
    await _answer(DailyKind.oxygen, span);
    return [
      for (final r in readings)
        if (_in(span, r.atMs)) r,
    ];
  }

  @override
  Future<List<WatchMove>> workouts(PulseSpan span) async {
    await _answer(DailyKind.workouts, span);
    return [
      for (final s in sessions)
        if (_in(span, s.startMs)) s,
    ];
  }

  @override
  Future<int?> pulseIn(PulseSpan span) async {
    means.add(span.fromMs);
    afterMean?.call();
    return beats[span.fromMs];
  }

  @override
  Future<({List<TallyDay> watch, List<TallyDay> all})> steps(TallySpan span) async {
    stepSpans.add(span);
    if (broken.contains(DailyKind.steps)) throw PlatformException(code: 'unreadable');
    return (watch: watchSteps, all: allSteps);
  }
}

List<QuarterBeat> hour(String day, int hour, List<int> bpms) => [
  for (final (i, bpm) in bpms.indexed) QuarterBeat(atMs: ms(berlin(day, hour)) + i * _quarter, bpm: bpm),
];

// die Nacht aus watchNight mit etwa 56 und ein Tag, der um 76 pendelt; until ist die letzte Stunde
List<QuarterBeat> wornDay(String day, {int until = 21, int shift = 0}) => [
  for (final (i, bpm) in const [58, 56, 55, 54, 56, 60].indexed) ...hour(day, i, [bpm + shift]),
  for (var h = 7; h <= until; h++)
    ...hour(day, h, [
      const [72, 76, 78, 92, 75][h % 5] + shift,
    ]),
];

List<QuarterBeat> wornDays(String day, int back) => [
  for (var i = back; i > 0; i--) ...wornDay(daysBefore(day, i), shift: i % 4),
];

// 79 ist Gehen
WatchMove move(String day, int hour, int min, int minutes, {int kind = 79}) {
  final from = ms(berlin(day, hour, min));
  return WatchMove(startMs: from, endMs: from + minutes * 60000, exerciseType: kind);
}
