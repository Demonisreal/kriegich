import '../src/rust/api/food.dart';
import 'db.dart';

const _offer = 'kcal-offer';
const _forever = '9999-12-31';

extension KcalDays on AppDb {
  // nur Tage mit Mahlzeiten; ohne Ziel, verglichen wird allein heute
  Future<Map<String, KcalDay>> kcalDays(String from, String to) => transaction(() async {
    if (!kcalShown(await prefs())) return const {};
    return {
      for (final MapEntry(key: day, value: counted) in (await countedMeals(from, to)).entries)
        day: (
          meals: counted,
          sum: daySum(meals: [for (final m in counted) m.kcal.range]),
          macros: dayMacros(meals: [for (final m in counted) m.macros]),
          goal: null,
        ),
    };
  });

  // die Karte „Kalorien“ unter „Essen“, solange sie aus sind
  Future<bool> kcalOfferOpen() async =>
      (await (select(hintsDismissed)..where((h) => h.what.equals(_offer))).get()).isEmpty;

  // gilt für immer; nicht über dismissHint, das räumte mit diesem Tag alle anderen weg
  Future<Future<void> Function()> closeKcalOffer() async {
    await into(hintsDismissed).insertOnConflictUpdate(HintsDismissedCompanion.insert(day: _forever, what: _offer));
    return () => undoHint(_forever, _offer);
  }
}
