import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/pulse_tables.dart' show WorkoutKind;
import 'package:schritt/src/rust/api/pulse.dart';
import 'package:schritt/src/rust/frb_generated.dart';

void main() {
  setUpAll(() => RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so')));

  const berlin = 'Europe/Berlin';
  int ms(String local) => DateTime.parse('$local+01:00').millisecondsSinceEpoch;
  final night = PulseNight(day: '2026-12-21', bedAtMs: ms('2026-12-20T23:40'), upAtMs: ms('2026-12-21T06:50'));
  final first = ms('2026-12-20T23:00') ~/ 3600000;
  const beats = [70, 58, 56, 55, 54, 56, 60, 50, 75, 76, 77, 80, 74, 76, 78];

  WornPulse worn({String at = '2026-12-21T14:00', String zone = berlin}) => WornPulse(
    hours: [for (final (i, bpm) in beats.indexed) HourBeat(hour: first + i, bpm: bpm)],
    nights: [night],
    naps: const [],
    nowMs: ms(at),
    timeZone: zone,
    dayStartMin: 240,
  );

  test('Wach etwa 76, nachts etwa 56', () {
    final glance = worn().glance();
    expect((glance.awake, glance.asleep, glance.untilMs), (76, 56, ms('2026-12-21T14:00')));
    expect(glance.arrived, isTrue);
    expect(worn().asleep(day: '2026-12-21'), 56);

    final line = worn().line(day: '2026-12-21');
    expect((line.length, line.first, line.last), (24, 56, null));
    expect(worn(at: '2026-12-22T12:00').period(days: 7).line, hasLength(7));
    expect((pulseScale().low, pulseScale().high, pulsePossible(bpm: 5)), (40, 160, false));
  });

  test('Nur die neue Stunde wird geschrieben', () async {
    final hour = ms('2026-12-21T10:00');
    final fresh = await pulseFreshHours(
      saved: const [],
      quarters: [for (var i = 0; i < 4; i++) QuarterBeat(atMs: hour + i * 900000, bpm: 80)],
      nowMs: ms('2026-12-21T12:00'),
    );
    expect(fresh, [HourBeat(hour: hour ~/ 3600000, bpm: 80)]);
  });

  test('30 Tage in Stücken und Sauerstoff der Nacht', () async {
    final windows = PulseWindows(
      nowMs: ms('2026-12-21T09:00'),
      timeZone: berlin,
      dayStartMin: 240,
      lastMs: ms('2026-12-21T08:00'),
    );
    expect(windows.pieces(), isNotEmpty);
    expect(windows.pieces().first.toMs, windows.whole().toMs);
    final nights = await windows.oxygen(
      saved: const [],
      readings: [
        for (final (i, percent) in [94.0, 96.0, 95.0, 82.0, 95.0].indexed)
          OxygenReading(atMs: ms('2026-12-21T0${i + 1}:10'), percent: percent),
      ],
      nights: [night],
    );
    expect(nights, const [NightPercent(day: '2026-12-21', percent: 95)]);
  });

  test('Derselbe Spaziergang von Uhr und Handy', () {
    final changes = takeMoves(
      saved: const [],
      sessions: [
        WatchMove(startMs: ms('2026-12-22T15:12'), endMs: ms('2026-12-22T15:40'), exerciseType: 79),
        WatchMove(startMs: ms('2026-12-22T15:10'), endMs: ms('2026-12-22T15:45'), exerciseType: 79),
      ],
      timeZone: berlin,
      dayStartMin: 240,
    );
    final walk = changes.write.single;
    expect((walk.id, walk.day, walk.startMs, walk.kind), (null, '2026-12-22', ms('2026-12-22T15:10'), MoveKind.walk));
    expect(changes.gone, isEmpty);
    expect(movesThisWeek(moves: changes.write, today: '2026-12-23'), const WeekMoves(count: 1, minutes: 35));
  });

  test('Arten heißen wie in der Datenbank', () {
    expect([for (final kind in MoveKind.values) kind.name], [for (final kind in WorkoutKind.values) kind.name]);
  });

  test('Fremde Zeitzone ist ein Fehler', () {
    expect(() => worn(zone: 'Mond/Krater'), throwsA(contains('unbekannte Zeitzone')));
  });
}
