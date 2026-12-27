import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/src/rust/api/car.dart';
import 'package:schritt/src/rust/api/money.dart';
import 'package:schritt/src/rust/api/receipt.dart' show LineKind;
import 'package:schritt/src/rust/frb_generated.dart';

void main() {
  setUpAll(() => RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so')));

  const fills = [
    CarFill(id: 'a', day: '2026-10-03', km: 41000, ml: 40000, full: true, gapBefore: false, cents: 7196),
    CarFill(id: 'b', day: '2026-10-20', km: 41350, ml: 15000, full: false, gapBefore: false, cents: 2699),
    CarFill(id: 'c', day: '2026-11-08', km: 41700, ml: 34000, full: true, gapBefore: false, cents: 6117),
    CarFill(id: 'd', day: '2026-11-28', km: 42400, ml: 38000, full: true, gapBefore: true, cents: 6836),
    CarFill(id: 'e', day: '2026-12-19', km: 43000, ml: 40200, full: true, gapBefore: false, cents: 6608),
  ];
  final readings = [for (final f in fills) CarKm(day: f.day, km: f.km!)];
  const items = [
    MoneyFact(id: 'versicherung', flow: MoneyFlow.cost, cents: 62000, everyMonths: 12, anchor: '2026-01-01'),
    MoneyFact(id: 'steuer', flow: MoneyFlow.cost, cents: 14800, everyMonths: 12, anchor: '2026-03-15'),
  ];

  test('Verbrauch und Monat', () {
    final usage = carUsage(fills: fills, today: '2026-12-22');
    expect((usage.averageDl, usage.lastDl), (69, 67));
    expect(usage.oddKm, isEmpty);

    final month = carMonth(
      items: items,
      fills: fills,
      jobs: const [
        CarJob(work: CarWork.repair, day: '2026-09-10', cents: 24000),
        CarJob(work: CarWork.inspection, day: '2026-06-02', cents: 15000),
        CarJob(work: CarWork.tires, day: '2025-10-20', cents: 40000),
      ],
      readings: readings,
      today: '2026-12-22',
    );
    expect((month.total, month.about, month.centsPerKm, month.fixed), (18657, 18500, 24, 6400));
    expect(month.parts.map((p) => (p.kind, p.item, p.work, p.cents)), [
      (CarCostKind.fixed, 'versicherung', null, 5167),
      (CarCostKind.fixed, 'steuer', null, 1233),
      (CarCostKind.fuel, null, null, 8799),
      (CarCostKind.job, null, CarWork.repair, 2000),
      (CarCostKind.job, null, CarWork.inspection, 625),
      (CarCostKind.job, null, CarWork.tires, 833),
    ]);
  });

  test('Plakette, Service und Reifen', () {
    final plaque = carInspection(plaque: '2027-03', today: '2026-12-22');
    expect((plaque.last, plaque.over), ('2027-03-31', false));
    expect(carPingDays(lastDays: [plaque.last], silent: const []), ['2027-03-03', '2027-03-21']);
    expect(carNextPlaque(inspected: '2027-02-10'), '2029-02');
    expect(
      carService(
        km: 45000,
        readings: const [
          CarKm(day: '2026-10-03', km: 41000),
          CarKm(day: '2026-12-19', km: 43000),
        ],
        today: '2026-12-22',
      ),
      const CarService(day: '2027-03-06', hint: false),
    );
    expect(carTires(today: '2026-12-22'), isNull);
  });

  test('Beleg und schon gebuchte Zahlung', () {
    const receipt = [FuelLine(raw: 'SUPER E10 34,68 L x 1,799 EUR/L 62,39 A', kind: LineKind.goods, cents: 6239)];
    expect(fuelOn(lines: receipt), const FuelFound(line: 0, cents: 6239, ml: 34680));
    expect(carMlOrPrice(cents: 6239, priceOrMl: 1799), 34680);
    expect(
      sameSpend(cents: 14800, day: '2027-03-13', spends: const [], items: items, taken: const []),
      const SamePayment(
        due: MoneyDue(item: 'steuer', day: '2027-03-15'),
      ),
    );
  });

  test('Kein Monat ist ein Fehler, kein Absturz', () {
    expect(() => carInspection(plaque: '2027-13', today: '2026-12-22'), throwsA(contains('2027-13')));
    expect(() => carUsage(fills: fills, today: '22.12.2026'), throwsA(contains('kein Datum')));
  });
}
