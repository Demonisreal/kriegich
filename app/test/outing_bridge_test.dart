import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/features/outing/outing.dart' show loopLengths;
import 'package:schritt/src/rust/api/money.dart';
import 'package:schritt/src/rust/api/outing.dart';
import 'package:schritt/src/rust/api/trip.dart';
import 'package:schritt/src/rust/frb_generated.dart';

void main() {
  setUpAll(() => RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so')));

  const berlin = 'Europe/Berlin';
  int ms(String local) => DateTime.parse('$local+01:00').millisecondsSinceEpoch;
  Future<OutingSpots> spots() async =>
      (await OutingSpots.read(file: File('../crates/domain/fixtures/outing/ziele.txt').readAsBytesSync()))!;
  OutingAsk ask({OutingSky? sky, int energy = 3, bool inRain = false, String zone = berlin}) => OutingAsk(
    lat: 51.3,
    lon: 9.5,
    day: '2026-12-26',
    nowMs: ms('2026-12-25T18:00'),
    timeZone: zone,
    beforeDrive: 45,
    energy: energy,
    cost: 2,
    wish: SpotWish.any,
    sky: sky,
    sunsetMs: ms('2026-12-26T16:19'),
    inRain: inRain,
  );

  test('Zieldatei lesen und nachschlagen', () async {
    final file = await spots();
    expect((file.asOf(), file.skipped()), ('2026-12-20', 0));

    final sababurg = file.spot(id: 'Q4')!;
    expect((sababurg.kind, sababurg.entry, sababurg.hours), (SpotKind.zoo, SpotEntry.paid, SpotHours.week));
    expect((sababurg.country, sababurg.indoors, sababurg.loops.single.km), ('DE', false, 4.5));
    expect(file.spot(id: 'Q99'), isNull);

    final open = file.openOn(id: 'Q4', day: '2026-12-26')!.single;
    expect((open.from, open.to), (540, 960));
    expect(file.openOn(id: 'Q5', day: '2026-12-21'), isEmpty);
    expect(file.openOn(id: 'Q7', day: '2026-12-26'), isNull);
  });

  test('gleich lange Runden stehen nur einmal zur Wahl', () {
    const loops = [
      SpotLoop(name: 'Kaskaden', km: 4.1),
      SpotLoop(name: 'Löwenburg', km: 3.8),
      SpotLoop(name: 'Park', km: 7),
    ];
    expect(loopLengths(loops), {'4\u00a0km': 4.1, '7\u00a0km': 7});
  });

  test('Unpassende Zieldatei kommt als null', () async {
    expect(await OutingSpots.read(file: utf8.encode('keine Ziele')), isNull);
    expect(await OutingSpots.read(file: const [0xff, 0xfe, 0x00]), isNull);
  });

  test('Vorschläge, Notizen und die kleine Fassung', () async {
    final file = await spots();
    final found = await file.find(notes: const [], ask: ask());
    expect(found.rainOnly, isFalse);
    expect(found.picks, isNotEmpty);

    final gone = found.picks.first.spot.id;
    final without = await file.find(
      notes: [SpotNote(spot: gone, saved: false, hidden: true)],
      ask: ask(),
    );
    expect(without.picks.map((p) => p.spot.id), isNot(contains(gone)));

    final small = await file.small(
      notes: const [],
      ask: ask(sky: const OutingSky(max: 11, rain: false), energy: 1),
    );
    expect((small?.spot.id, small?.arriveMs, small?.stay), ('Q2', ms('2026-12-26T14:00'), 60));
  });

  test('Tag am Hanstein', () {
    final plan = outingPlan(
      ask: OutingPlanAsk(
        trip: TripFact(id: 'a', atMs: ms('2026-12-26T11:00'), way: 50, ready: 45, breakfast: 20, buffer: 10),
        stay: 90,
        meal: OutingMeal.take,
        indoors: false,
        sunsetMs: ms('2026-12-26T16:19'),
      ),
      timeZone: berlin,
    );
    expect((plan.backMs, plan.homeMs), (ms('2026-12-26T13:15'), ms('2026-12-26T14:05')));
    expect(plan.steps.leaveMs, ms('2026-12-26T10:00'));
    expect((plan.loopKm, plan.loopDark, plan.cut), (null, false, false));
  });

  test('Bester Tag, Kosten und Packliste', () {
    const dry = OutingSky(max: 11, rain: false);
    expect(
      outingBestDay(
        days: const [
          OutingDay(day: '2026-12-25', sky: dry),
          OutingDay(day: '2026-12-26', sky: dry),
          OutingDay(day: '2026-12-27', sky: OutingSky(max: 10, rain: true)),
        ],
        events: const [],
        nowMs: ms('2026-12-25T18:00'),
        timeZone: berlin,
      ),
      '2026-12-26',
    );
    final cents = outingDriveCents(km: 31);
    expect(outingTotalCents(driveCents: cents, meal: OutingMeal.take, entryCents: 500), cents + 500);
    expect(outingPack(kind: SpotKind.castle, withLoop: true, meal: OutingMeal.take, abroad: false), isNotEmpty);
    const empty = MoneyInput(today: '2026-12-22', startDay: 1, items: [], spends: []);
    expect(outingEurosAfter(money: empty, day: '2026-12-26', cents: 1000), isNull);
  });

  test('Land, Feiertag und falsche Zone', () async {
    expect(countryName(code: 'CH'), 'Schweiz');
    expect(maybeHoliday(country: 'DE', day: '2026-12-26'), isTrue);
    expect(() => countryName(code: 'XX'), throwsA(contains('unbekanntes Land: XX')));
    final file = await spots();
    await expectLater(
      file.find(
        notes: const [],
        ask: ask(zone: 'Mond'),
      ),
      throwsA(contains('unbekannte Zeitzone')),
    );
  });
}
