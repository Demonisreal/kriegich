import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/src/rust/api/batch.dart';
import 'package:schritt/src/rust/api/food.dart' show CookStep;
import 'package:schritt/src/rust/api/week.dart' show Load;
import 'package:schritt/src/rust/frb_generated.dart';

void main() {
  setUpAll(() => RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so')));

  StepTime step(int hands, int wait, List<int> needs, {bool plate = true, bool rice = false, int? heat}) => StepTime(
    handsMin: hands,
    waitMin: wait,
    place: heat != null
        ? CookPlace.oven
        : plate
        ? CookPlace.plate
        : CookPlace.none,
    heat: heat,
    needs: Uint8List.fromList(needs),
    aheadMin: 0,
    rice: rice,
    guessed: false,
    missing: false,
  );
  final chili = BatchDish(
    steps: [
      step(5, 0, [], plate: false),
      step(8, 0, [0]),
      step(3, 0, [1]),
      step(4, 0, [2]),
      step(1, 30, [3]),
      step(3, 15, [3], rice: true),
      step(2, 0, [4, 5], plate: false),
    ],
    rice: false,
  );
  final soup = BatchDish(
    steps: [
      step(12, 0, [], plate: false),
      step(4, 0, [0]),
      step(2, 6, [1]),
      step(1, 15, [2]),
      step(2, 25, [3]),
      step(2, 0, [4], plate: false),
    ],
    rice: false,
  );
  final roast = BatchDish(
    steps: [
      step(1, 10, [], heat: 200),
      step(12, 0, [], plate: false),
      step(3, 0, [1], plate: false),
      step(1, 20, [0, 2], heat: 200),
      step(1, 20, [3], heat: 200),
      step(1, 0, [4], plate: false),
    ],
    rice: false,
  );

  test('Chili und Linsensuppe verzahnt', () async {
    final planned = await batchPlan(dishes: [chili, soup]);
    final plan = planned.plan!;
    expect((plan.totalMin, plan.handsMin, plan.apart), (86, 59, false));
    expect(planned.gaps, isEmpty);

    final first = plan.steps.first;
    expect((first.act, first.dish, first.step, first.handsMin), (BatchAct.cook, 1, 0, 12));
    expect(plan.steps[4].act, BatchAct.break_);
    expect(plan.steps[9].plateOff, PlateOff.atBell);
    expect((plan.steps.last.act, plan.steps.last.dish, plan.steps.last.step), (BatchAct.fill, 0, null));
  });

  test('Unterwegs fehlt, was schon abgefüllt ist', () async {
    final underway = BatchUnderway(
      done: [for (var i = 0; i < 6; i++) CookedStep(dish: 1, step: i, leftMin: 0)],
      filled: Uint32List.fromList([1]),
      stretchMin: 0,
      quietMin: 0,
    );
    final plan = (await batchPlan(dishes: [chili, soup], underway: underway)).plan!;
    expect(plan.steps.map((s) => s.dish), isNot(contains(1)));
  });

  test('Bei mittlerer Kraft Chili und Linsensuppe', () async {
    final fit = await batchFit(dishes: [chili, soup, roast], load: Load.some);
    expect(fit.dishes, [0, 1]);
    expect(batchOvenClash(dishes: [chili, roast]), isFalse);
  });

  test('Schritt ohne lesbare Zeit kommt als Lücke zurück', () async {
    final times = stepTimes(
      steps: const [
        CookStep(number: 1, text: 'Zwiebeln schneiden.'),
        CookStep(number: 2, text: '10 kochen.'),
      ],
      known: [
        KnownStep(
          key: stepKey(step: 'Zwiebeln schneiden.'),
          time: step(7, 0, [], plate: false),
        ),
      ],
    );
    expect(times.map((t) => t.missing), [false, true]);
    expect((times.first.handsMin, times.first.guessed), (7, false));

    final planned = await batchPlan(
      dishes: [
        chili,
        BatchDish(steps: times, rice: false),
      ],
    );
    expect(planned.plan, isNull);
    expect(planned.gaps, const [NoTime(dish: 1, step: 1)]);
  });

  test('Portionen auf die Tage', () {
    final share = batchShare(
      cooked: const [
        CookedDish(portions: 4, keep: KeepFor(fridgeDays: 1, freezerWeeks: 4)),
        CookedDish(portions: 4, keep: KeepFor(fridgeDays: 2, freezerWeeks: 12)),
      ],
      days: 4,
      perDay: 1,
    );
    expect(share.servings.map((s) => (s.day, s.dish, s.frozen)), [
      (0, 0, false),
      (1, 1, false),
      (2, 1, false),
      (3, 0, true),
    ]);
    expect(share.splits.map((s) => s.freeze), [3, 2]);
    expect(
      keepFor(
        kinds: keepKinds(name: 'Chili mit Reis', ingredients: const ['Reis']),
      ).fridgeDays,
      1,
    );
  });

  test('Ofen ohne Grad ist ein Fehler', () {
    final cold = StepTime(
      handsMin: 1,
      waitMin: 20,
      place: CookPlace.oven,
      needs: Uint8List(0),
      aheadMin: 0,
      rice: false,
      guessed: false,
      missing: false,
    );
    expect(
      batchPlan(
        dishes: [
          BatchDish(steps: [cold], rice: false),
        ],
      ),
      throwsA(contains('Ofen ohne Grad')),
    );
  });
}
