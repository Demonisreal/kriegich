import 'dart:math';

import 'package:drift/drift.dart';

import '../features/food/food.dart' show FoodIdeas, loadFoodIdeas;
import '../features/food/kcal.dart' show estimate, recipeFact;
import '../features/food/macros.dart';
import '../features/stash/stash.dart' show isCooked, shelfOf;
import '../src/rust/api/food.dart' show Macros, nameKey;
import '../src/rust/api/fridge.dart' show neverFood, rawMeat;
import '../src/rust/api/shop.dart' show Aisle;
import '../src/rust/api/stash.dart';
import 'cook.dart';
import 'db.dart';
import 'fridge.dart' show neverFoods;
import 'money.dart' show Undo;
import 'never.dart';
import 'purchases.dart';
import 'stash_tables.dart';

export 'stash_tables.dart' show StashKind, StashPlace;

// since ist bei Gekauftem der letzte Kauf
typedef Stashed = ({StashItem item, String since, bool bought});

// left ist null bei Gekauftem, davon weiß niemand die Zahl
typedef Taken = ({int? left, Undo undo});

bool isIngredient(StashItem item, Grocery? grocery, FoodIdeas ideas) {
  final named = ideas.aisleNamed(item.name);
  final aisle = grocery == null ? named : ideas.aisleOf(grocery);
  return named != Aisle.other || rawMeat(name: item.name, aisle: aisle) != null;
}

extension StashDb on AppDb {
  // das Älteste zuerst
  Future<List<Stashed>> stashed() => transaction(() async {
    final rows = await (select(stashItems)..where((s) => s.deletedAt.isNull() & s.left.isBiggerThanValue(0))).get();
    final there = await stillThere({for (final s in rows) ?s.groceryId});
    return [
      for (final s in rows)
        if (s.groceryId == null || there.containsKey(s.groceryId))
          (item: s, since: there[s.groceryId] ?? s.sinceDay, bought: there[s.groceryId] != null),
    ]..sort(
      (a, b) => switch (a.since.compareTo(b.since)) {
        0 => a.item.id.compareTo(b.item.id),
        final n => n,
      },
    );
  });

  // Gekochtes und selbst getippte Gerichte, nie Rohes, Zutaten oder Gemiedenes
  Future<List<Stashed>> heatable(FoodIdeas ideas) => transaction(() async {
    if (!(await prefs()).stashOn) return const [];
    final never = neverFoods(await prefs());
    final groceries = {for (final g in await liveGroceries()) g.id: g};
    final fits = {for (final dish in await dishesToSuggest()) dish.id};
    final avoided = {for (final dish in await liveDishes()) dish.id}.difference(fits);
    return [
      for (final s in await stashed())
        if (s.item.kind == StashKind.food &&
            (isCooked(s.item) || !isIngredient(s.item, groceries[s.item.groceryId], ideas)) &&
            !neverFood(name: s.item.name, never: never) &&
            !avoided.contains(s.item.dishId))
          s,
    ];
  });

  // was sich ohne Kochen essen lässt; in einer Transaktion die Vorlagen mitgeben, sonst hält das Laden sie auf
  Future<Stashed?> readyStash([FoodIdeas? ideas]) async {
    if (!(await prefs()).stashOn) return null;
    final all = await heatable(ideas ?? await loadFoodIdeas());
    final ready = readyFood(
      items: [
        for (final s in all) StashFact(id: s.item.id, shelf: shelfOf(s.item.place), left: s.item.left, since: s.since),
      ],
    );
    return ready == null ? null : all.firstWhere((s) => s.item.id == ready.id);
  }

  // zum Eintragen einer Mahlzeit, nur Gezähltes; leer, wenn der Bereich aus ist
  Future<List<Stashed>> stashedFood() => transaction(() async {
    if (!(await prefs()).stashOn) return const [];
    return [
      for (final s in await stashed())
        if (s.item.kind == StashKind.food && !s.bought) s,
    ];
  });

  Future<StashItem> _stashRow(String id) => (select(stashItems)..where((s) => s.id.equals(id))).getSingle();

  Future<void> _setStash(String id, StashItemsCompanion change) =>
      (update(stashItems)..where((s) => s.id.equals(id))).write(change.copyWith(updatedAt: Value(DateTime.now())));

  Future<void> _countStash(String id, {required int by}) async {
    final row = await _stashRow(id);
    final left = row.left + by;
    if (left < 0) throw StateError('nichts mehr da');
    await _setStash(id, StashItemsCompanion(left: Value(left), deletedAt: Value(left == 0 ? DateTime.now() : null)));
  }

  Future<Undo> putAway(StashItemsCompanion thing) => transaction(() async {
    final (was, there) = thing.id.present ? (await _stashRow(thing.id.value), null) : await _twin(thing);
    if (was != null) {
      await _setStash(
        was.id,
        there == null
            ? thing
            : thing.copyWith(
                groceryId: const Value(null),
                left: Value(there + (thing.left.present ? thing.left.value : 1)),
                sinceDay: thing.sinceDay.present ? thing.sinceDay : Value(await today()),
              ),
      );
      return () => _setStash(was.id, was.toCompanion(false));
    }
    final fresh = newId();
    await into(stashItems).insert(
      thing.copyWith(
        id: Value(fresh),
        sinceDay: thing.sinceDay.present ? thing.sinceDay : Value(await today()),
        updatedAt: Value(DateTime.now()),
      ),
    );
    return () => _setStash(fresh, StashItemsCompanion(deletedAt: Value(DateTime.now())));
  });

  // eine leere gekaufte Zeile wird zur gezählten, sonst stünden nach dem nächsten Kauf beide da
  Future<(StashItem?, int?)> _twin(StashItemsCompanion thing) async {
    final linked = await (select(stashItems)..where((s) => s.groceryId.isNotNull() & s.deletedAt.isNull())).get();
    if (thing.groceryId.present && thing.groceryId.value != null) {
      return (linked.where((s) => s.groceryId == thing.groceryId.value).firstOrNull, null);
    }
    final there = await stillThere({for (final s in linked) s.groceryId!});
    final key = nameKey(name: thing.name.value);
    for (final s in linked) {
      if (s.kind == thing.kind.value && nameKey(name: s.name) == key && there[s.groceryId] == null) {
        return (s, there.containsKey(s.groceryId) ? s.left : 0);
      }
    }
    return (null, null);
  }

  Future<Taken> takeOne(String id) => transaction(() async {
    await _countStash(id, by: -1);
    return (left: (await _stashRow(id)).left, undo: () => transaction(() => _countStash(id, by: 1)));
  });

  // gegessen, mit Eintrag; Gekauftes liegt weiter da, davon weiß niemand die Zahl; day null heißt jetzt
  Future<Taken> eatStashed(
    String id, {
    String? day,
    double share = 1,
    int? liked,
    // eingetippt, sonst rechnet das Rezept
    int? kcal,
    Macros macros = const Macros(),
    // das Gericht, auf dessen Seite es über den Namen steht
    String? dishId,
  }) => transaction(() async {
    final row = await _stashRow(id);
    final counted = row.groceryId == null || (await stillThere({row.groceryId!}))[row.groceryId] == null;
    if (counted && row.left < 1) throw StateError('nichts mehr da');
    final own = row.dishId ?? dishId;
    final linked = own == null ? null : await this.dish(own);
    final dish = linked?.deletedAt == null ? linked : null;
    // mit Topf rechnet der
    final typed = row.potId == null ? kcal : null;
    final recipe = dish != null && row.potId == null && kcalShown(await prefs()) ? await recipeFact(this, dish) : null;
    final fresh = typed == null ? estimate(recipe, share, ShareKind.portion) : null;
    final read = rangesOf(estimateMacros(recipe, share, ShareKind.portion));
    final grams = rangesFrom([for (final (i, own) in gramsOf(macros).indexed) own == null ? read[i] : exactly(own)]);
    final meal = await saveMeal(
      withMacros(
        MealsCompanion(
          day: Value(day ?? await today()),
          at: Value(day == null ? DateTime.now() : null),
          name: Value(row.name),
          dishId: Value(dish?.id),
          potId: Value(row.potId),
          share: Value(share),
          shareKind: const Value(ShareKind.portion),
          kcalMin: Value(typed ?? fresh?.min.round()),
          kcalMax: Value(typed ?? fresh?.max.round()),
          stashId: Value(counted ? id : null),
          liked: Value(liked),
        ),
        grams,
      ),
    );
    return (left: counted ? (await _stashRow(id)).left : null, undo: () => deleteMeal(meal));
  });

  // nach jeder Änderung an einer Mahlzeit, die aus dem Vorrat kam
  Future<void> followStash(String mealId) async {
    final meal = await (select(meals)..where((m) => m.id.equals(mealId))).getSingle();
    if (meal.stashId == null) return;
    final row = await _stashRow(meal.stashId!);
    final same = nameKey(name: meal.name) == nameKey(name: row.name) && (meal.potId ?? row.potId) == row.potId;
    final need = switch (meal.shareKind) {
      _ when meal.deletedAt != null || !same => 0,
      // auch für eine halbe ist eine ganze aufgetaut
      ShareKind.portion => max(1, meal.share?.ceil() ?? 1),
      _ => 1,
    };
    var more = need - meal.stashTook;
    if (row.deletedAt != null && row.left > 0) {
      // inzwischen herausgenommen, dann zählt es zum Topf
      await _setStash(row.id, StashItemsCompanion(frozen: Value(max(0, row.frozen + more))));
    } else {
      more = min(more, row.left);
      if (more != 0) await _countStash(row.id, by: -more);
    }
    await (update(
      meals,
    )..where((m) => m.id.equals(mealId))).write(MealsCompanion(stashTook: Value(meal.stashTook + more)));
  }

  Future<Undo> dropStashed(String id) async {
    await _setStash(id, StashItemsCompanion(deletedAt: Value(DateTime.now())));
    return () => _setStash(id, const StashItemsCompanion(deletedAt: Value(null)));
  }

  // ganze Portionen je Topf, die jetzt ins Gefrierfach könnten, ohne die für die nächsten Esstage
  Future<Map<String, int>> freezable(List<Pot> pots) => transaction(() async {
    if (!(await prefs()).stashOn) return const {};
    final day = await today();
    final gone = await potsGone(pots);
    final free = <String, int>{};
    for (final p in pots) {
      final n = _portionsIn(p, gone);
      if (!freezeHint(cooked: p.day, left: n.toDouble(), planned: 0, today: day)) continue;
      final (:until, :planned) = await freshPlan(p, day);
      if (until != null && until.compareTo(day) < 0) continue;
      if (freezeHint(cooked: p.day, left: n.toDouble(), planned: planned, today: day)) free[p.id] = n - planned;
    }
    return free;
  });

  int _portionsIn(Pot pot, Map<String, double> gone) => (pot.servings * (1 - (gone[pot.id] ?? 0)) + 1e-6).floor();

  // ohne portions alles, was noch drin ist
  Future<Undo> freezePot(Pot pot, {int? portions}) => transaction(() async {
    final there = _portionsIn(pot, await potsGone([pot]));
    final n = portions ?? there;
    if (n < 1 || n > there) throw StateError('nicht so viel im Topf');
    final id = newId();
    await into(stashItems).insert(
      StashItemsCompanion.insert(
        id: id,
        kind: StashKind.food,
        name: pot.name,
        dishId: Value(pot.dishId),
        left: Value(n),
        place: StashPlace.freezer,
        sinceDay: await today(),
        potId: Value(pot.id),
        frozen: Value(n),
        updatedAt: DateTime.now(),
      ),
    );
    return () => _setStash(id, StashItemsCompanion(frozen: const Value(0), deletedAt: Value(DateTime.now())));
  });
}
