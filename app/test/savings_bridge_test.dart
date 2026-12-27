import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/src/rust/api/money.dart';
import 'package:schritt/src/rust/api/savings.dart';
import 'package:schritt/src/rust/frb_generated.dart';

void main() {
  setUpAll(() => RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so')));

  const insurance = MoneyFact(id: 'auto', flow: MoneyFlow.cost, cents: 62000, everyMonths: 12, anchor: '2026-01-01');
  SaveInput input({bool insured = false, MoneyStand? stand}) => SaveInput(
    money: MoneyInput(
      today: '2026-12-22',
      startDay: 31,
      stand: stand,
      items: [
        const MoneyFact(id: 'gehalt', flow: MoneyFlow.income, cents: 180000, everyMonths: 1, anchor: '2026-10-31'),
        const MoneyFact(id: 'miete', flow: MoneyFlow.cost, cents: 52000, everyMonths: 1, anchor: '2026-10-01'),
        const MoneyFact(id: 'strom', flow: MoneyFlow.cost, cents: 7800, everyMonths: 1, anchor: '2026-10-28'),
        const MoneyFact(id: 'handy', flow: MoneyFlow.cost, cents: 1499, everyMonths: 1, anchor: '2026-10-23'),
        if (insured) insurance,
      ],
      spends: const [MoneySpend(id: 'gestern', at: '2026-12-21T12:00:00', cents: 2340)],
    ),
    bought: const [],
    steps: const [],
    daily: 2500,
    keep: 10000,
  );
  const stand = MoneyStand(
    at: '2026-12-20T12:00:00',
    cents: 64000,
    open: [],
    openSpends: [],
    doneSpends: [],
    early: [],
  );
  const wishes = [SaveWish(id: 'w', cents: 15000, pot: 0)];

  test('Ein Wunsch für 150 € mit und ohne Versicherung', () {
    expect(
      saveWhen(
        input: input(stand: stand),
        wishes: wishes,
      ).single.kind,
      SaveWhenKind.now,
    );

    final later = saveWhen(
      input: input(insured: true, stand: stand),
      wishes: wishes,
    ).single;
    expect(later.kind, SaveWhenKind.from);
    expect(later.from, const AboutDay(day: '2027-01-31', part_: MonthPart.end));
    expect(later.because, const MoneyDue(item: 'auto', day: '2027-01-01'));
  });

  test('Heute gekauft fehlen etwa 61 €', () {
    final buy = saveBuyToday(
      input: input(insured: true, stand: stand),
      wishes: wishes,
      wish: 'w',
    );
    final account = buy!.account!;
    expect((account.leftEuros, account.leftAfterEuros, account.lowestEuros), (523, 373, -61));
    expect(account.afterwards.kind, SaveAfterKind.short);
    expect(account.afterwards.day?.day, '2027-01-30');
    expect(account.moved, isEmpty);
  });

  test('Ohne Stand sagt die Art, woran es liegt', () {
    expect(saveWhen(input: input(), wishes: wishes).single.kind, SaveWhenKind.noBalance);
  });

  test('Töpfe und Tageswert', () {
    const steps = [
      SaveStep(id: 'ein', wish: 'w', at: '2026-12-01T12:00:00', cents: 4000, way: SaveWay.account),
      SaveStep(id: 'um', wish: 'w', at: '2026-12-02T12:00:00', cents: -1500, way: SaveWay.transfer, to: 'rad'),
    ];
    expect(savePot(steps: steps, wish: 'w'), 2500);

    MoneyStand counted(String day, int cents) => MoneyStand(
      at: '${day}T12:00:00',
      cents: cents,
      open: const [],
      openSpends: const [],
      doneSpends: const [],
      early: const [],
    );
    expect(
      saveDaily(
        stands: [
          counted('2026-10-02', 500000),
          counted('2026-10-26', 454400),
          counted('2026-11-27', 374400),
          counted('2026-12-20', 307700),
        ],
        items: const [],
        spends: const [],
        bought: const [],
        steps: const [],
        today: '2026-12-22',
      ),
      2500,
    );
  });

  test('Umgelegt ohne Ziel ist ein Fehler', () {
    const lost = SaveStep(id: 'um', wish: 'w', at: '2026-12-02T12:00:00', cents: -1500, way: SaveWay.transfer);
    expect(() => savePot(steps: const [lost], wish: 'w'), throwsA(contains('umgelegt ohne Ziel')));
  });
}
