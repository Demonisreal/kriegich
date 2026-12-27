import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/src/rust/api/climb.dart';
import 'package:schritt/src/rust/frb_generated.dart';

void main() {
  setUpAll(() => RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so')));

  final peaks = [
    Peak(id: 'brocken', heights: Uint32List.fromList([617, 1141])),
    Peak(id: 'jenner', heights: Uint32List.fromList([603, 1736, 1874])),
    Peak(id: 'watzmann', heights: Uint32List.fromList([670, 1930, 2713])),
  ];
  GoalBook watzmann() => GoalBook(
    days: [for (var day = 4; day <= 8; day++) TallyDay(day: '2027-01-0$day', count: 2000)],
    picks: const [GoalPick(goal: 'watzmann', at: 0, on_: '2027-01-04')],
  );

  test('Schritte werden Höhenmeter', () {
    expect([climbMeters(steps: 1000), climbMeters(steps: 4000)], [40, 120]);
  });

  test('Wechsel zum Jenner lässt den Watzmann stehen', () {
    final pick = climbChoose(peaks: peaks, book: watzmann(), peak: 'jenner', today: '2027-01-09');
    expect(pick, const GoalPick(goal: 'jenner', at: 400, on_: '2027-01-09'));

    final climb = climbNow(
      peaks: peaks,
      book: GoalBook(
        days: [
          ...watzmann().days,
          for (final day in ['2027-01-09', '2027-01-10', '2027-01-11']) TallyDay(day: day, count: 3000),
        ],
        picks: [...watzmann().picks, pick!],
      ),
    );
    expect(climb.now, const ClimbNow(peak: 'jenner', height: 903, top: false, waits: false));
    expect(climb.begun, const [PeakHeight(peak: 'jenner', height: 903), PeakHeight(peak: 'watzmann', height: 1070)]);
    expect(climb.summits, isEmpty);
  });

  test('Schritte aus einem Weg', () async {
    final days = await climbDaySteps(
      counted: const [],
      walks: [
        ClimbWalk(
          startedMs: DateTime.utc(2027, 1, 12, 13).millisecondsSinceEpoch,
          timeZone: 'Europe/Berlin',
          line: '[[[51.0,9.5],[51.01259,9.5]]]',
        ),
      ],
      span: const TallySpan(from: '2027-01-01', to: '2027-01-31'),
    );
    expect(days, const [TallyDay(day: '2027-01-12', count: 2000)]);
    expect(
      climbLarger(
        a: const [TallyDay(day: '2027-01-04', count: 900)],
        b: const [TallyDay(day: '2027-01-04', count: 1200)],
      ),
      const [TallyDay(day: '2027-01-04', count: 1200)],
    );
  });

  test('ein Weg mit unbekannter Zone ist ein Fehler', () async {
    await expectLater(
      climbDaySteps(
        counted: const [],
        walks: const [ClimbWalk(startedMs: 0, timeZone: 'Mond/Krater', line: '[]')],
        span: const TallySpan(from: '2027-01-01', to: '2027-01-31'),
      ),
      throwsA(isA<String>()),
    );
  });

  test('Berg ohne steigende Höhen ist ein Fehler, kein Absturz', () {
    final flat = Peak(id: 'platt', heights: Uint32List.fromList([600, 600]));
    expect(() => climbStops(peak: flat, height: 600), throwsA(contains('Höhen steigen nicht')));
    expect(
      () => climbNow(
        peaks: [Peak(id: 'leer', heights: Uint32List(0))],
        book: watzmann(),
      ),
      throwsA(contains('Höhen steigen nicht')),
    );
  });
}
