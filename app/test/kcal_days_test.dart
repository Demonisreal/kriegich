import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/kcal_days.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/src/rust/api/food.dart';
import 'package:schritt/src/rust/frb_generated.dart';

import 'fakes.dart';

const today = '2026-12-23';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DatedDb db;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await bareDb()
      ..day = today;
    await db.savePrefs(const SettingsCompanion(foodOn: Value(true), kcalOn: Value(true)));
  });
  tearDown(() => db.close());

  Future<String> eat(String day, String name, {int? min, int? max, Pot? pot}) => db.saveMeal(
    MealsCompanion(
      day: Value(day),
      name: Value(name),
      potId: Value(pot?.id),
      share: Value(pot == null ? null : 1),
      shareKind: Value(pot == null ? null : ShareKind.portion),
      kcalMin: Value(min),
      kcalMax: Value(max),
    ),
  );

  (int, int, int) ends(DaySum sum) => (sum.min, sum.max, sum.unknown);

  test('je Tag dieselbe Rechnung wie kcalDay, auch mit gelöschtem Topf', () async {
    final id = await db.saveDish(
      const DishesCompanion(name: Value('Chili'), effort: Value(Effort.cook), servings: Value(2)),
      '400 g Hackfleisch\n200 g Bohnen',
    );
    await db.pickKcal(LineSpot((await db.dishLines(id)).first.id), kcal100: const Value(230));
    final pot = await db.cook(await db.dish(id), daysBefore(today, 3));
    await eat(daysBefore(today, 3), 'Chili', pot: pot);
    await eat(daysBefore(today, 3), 'Brot', min: 300);
    await eat(daysBefore(today, 1), 'Döner', min: 600, max: 900);
    await eat(daysBefore(today, 2), 'Suppe');
    await eat(today, 'Müsli', min: 400);
    final gone = await eat(today, 'Kuchen', min: 5000);
    await db.deleteMeal(gone);
    await db.deletePot(pot.id);

    final days = await db.kcalDays(daysBefore(today, 6), today);
    expect(days.keys, [
      for (final ago in [3, 2, 1, 0]) daysBefore(today, ago),
    ]);
    for (final MapEntry(key: day, value: counted) in days.entries) {
      final alone = (await db.kcalDay(day))!;
      expect(ends(counted.sum), ends(alone.sum), reason: day);
      expect([for (final m in counted.meals) m.meal.id], [for (final m in alone.meals) m.meal.id], reason: day);
    }
    expect(ends(days[daysBefore(today, 3)]!.sum), (760, 760, 1));
    expect(ends(days[daysBefore(today, 1)]!.sum), (830, 830, 0));
    expect(ends(days[daysBefore(today, 2)]!.sum), (0, 0, 1));
  });

  test('beide Enden gehören dazu, davor und danach nicht', () async {
    for (final ago in [30, 29, 7, 6, 0, -1]) {
      await eat(daysBefore(today, ago), 'Brot', min: 300);
    }
    expect((await db.kcalDays(daysBefore(today, 6), today)).keys, [daysBefore(today, 6), today]);
    expect((await db.kcalDays(daysBefore(today, 29), today)).keys, [
      for (final ago in [29, 7, 6, 0]) daysBefore(today, ago),
    ]);
  });

  test('über dem Ziel sagt nur kcalDay für heute, in der Übersicht nie', () async {
    await db.setKcalGoal(1500);
    await eat(today, 'Buffet', min: 2600);
    await eat(daysBefore(today, 1), 'Buffet', min: 2600);
    expect((await db.kcalDay(today))!.sum.over, 1100);
    for (final day in (await db.kcalDays(daysBefore(today, 6), today)).values) {
      expect((day.sum.over, day.goal), (null, null));
    }
  });

  test('ausgeschaltet kommt nichts zurück', () async {
    await eat(today, 'Brot', min: 300);
    await db.savePrefs(const SettingsCompanion(kcalOn: Value(false)));
    expect(await db.kcalDays(daysBefore(today, 29), today), isEmpty);
  });

  test('30 volle Tage, jeder mit eigenem Topf', () async {
    final id = await db.saveDish(
      const DishesCompanion(name: Value('Chili'), effort: Value(Effort.cook), servings: Value(2)),
      '400 g Hackfleisch',
    );
    await db.pickKcal(LineSpot((await db.dishLines(id)).first.id), kcal100: const Value(230));
    for (var ago = 0; ago < 30; ago++) {
      await eat(daysBefore(today, ago), 'Chili', pot: await db.cook(await db.dish(id), daysBefore(today, ago)));
    }
    final days = await db.kcalDays(daysBefore(today, 29), today);
    expect(days, hasLength(30));
    expect({for (final day in days.values) ends(day.sum)}, {(460, 460, 0)});
  });

  test('die Karte bleibt für immer weg, andere Hinweise nicht, Rückgängig holt sie wieder', () async {
    expect(await db.kcalOfferOpen(), isTrue);
    await db.dismissHint(today, 'food');
    final undo = await db.closeKcalOffer();
    expect(await db.kcalOfferOpen(), isFalse);
    expect(await db.dismissedHints(today), {'food'});
    // räumt alle früheren Tage weg
    await db.dismissHint('2027-06-01', 'food');
    expect(await db.kcalOfferOpen(), isFalse);
    await undo();
    expect(await db.kcalOfferOpen(), isTrue);
    expect(await db.dismissedHints('2027-06-01'), {'food'});
  });
}
