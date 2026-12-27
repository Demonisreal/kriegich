import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/src/rust/api/climb.dart';
import 'package:schritt/src/rust/api/hut.dart';
import 'package:schritt/src/rust/api/weather.dart' show SunTimes;
import 'package:schritt/src/rust/frb_generated.dart';

void main() {
  setUpAll(() => RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so')));

  const days = [TallyDay(day: '2027-01-04', count: 3), TallyDay(day: '2027-01-05', count: 2)];
  const book = GoalBook(days: days, picks: []);

  test('Höchstens drei Handgriffe, Medikamente zählen nicht', () {
    expect(hutHands(areas: const [HutArea.meds], steps: 0), 0);
    expect(hutHands(areas: const [HutArea.tasks, HutArea.cooking, HutArea.bath, HutArea.plants], steps: 0), 3);
    expect(hutHands(areas: const [HutArea.tasks], steps: 1000), 2);
  });

  test('Laterne steht, Bank zur Hälfte', () {
    final hut = hutNow(book: book);
    expect(hut.done, const [GoalDone(goal: 'lantern', on_: '2027-01-04')]);
    expect(hut.building, 'bench');
    expect(hut.begun, const [HutBegun(part_: 'bench', stage: HutStage.half)]);
    expect(hut.next, ['woodpile', 'stove', 'shutters']);
    expect(hutParts().toSet(), containsAll(['lantern', ...hut.next]));
    expect(hutChoose(book: book, part_: 'stove', today: '2027-01-06')?.goal, 'stove');
    expect(hutChoose(book: book, part_: 'lantern', today: '2027-01-06'), isNull);
  });

  test('Jahreszeit und Nacht', () {
    final sun = [
      SunTimes(
        riseS: DateTime.utc(2026, 12, 22, 7, 25).millisecondsSinceEpoch ~/ 1000,
        setS: DateTime.utc(2026, 12, 22, 15, 15).millisecondsSinceEpoch ~/ 1000,
      ),
    ];
    HutLight light(int hour) =>
        hutLight(sun: sun, nowMs: DateTime.utc(2026, 12, 22, hour).millisecondsSinceEpoch, timeZone: 'Europe/Berlin');
    expect(light(12), const HutLight(season: HutSeason.winter, night: false));
    expect(light(18), const HutLight(season: HutSeason.winter, night: true));
  });

  test('Unbekannte Zeitzone ist ein Fehler', () {
    expect(
      () => hutLight(sun: const [], nowMs: 0, timeZone: 'Berlin'),
      throwsA(contains('unbekannte Zeitzone: Berlin')),
    );
  });
}
