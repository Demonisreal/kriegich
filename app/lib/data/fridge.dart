import 'dart:convert';

import 'package:drift/drift.dart';

import '../features/food/food.dart' show FoodIdeas;
import '../features/meds/med_list.dart' show loadKnownMeds;
import '../features/stash/stash.dart' show isCooked;
import '../src/rust/api/food.dart' show nameKey;
import '../src/rust/api/fridge.dart' show HomeFood, PhotoFood;
import 'db.dart';
import 'money.dart' show Undo;
import 'purchases.dart';
import 'stash.dart';

// alles, was fridgeStart braucht
typedef FridgeInput = ({String day, List<HomeFood> home, List<String> never, List<String> hidden});

// ideas ist DishesResp als JSON, unverändert
typedef FridgeRound = ({List<FridgeThing> things, String? ideas});

const _typed = 'getippt:';
const _photo = 'foto:';

// ein Chip, wie Mika ihn zuletzt gelassen hat; id wie in HomeFood, seen heißt vom Foto, also ist dort der Oberbegriff
class FridgeThing {
  const FridgeThing({
    required this.id,
    required this.name,
    this.groceryId,
    this.here = true,
    this.first = false,
    this.seen = false,
    this.also,
    this.unsure = false,
  });

  FridgeThing.fromJson(Map<String, dynamic> json)
    : id = json['id'] as String,
      name = json['name'] as String,
      groceryId = json['groceryId'] as String?,
      here = json['here'] as bool,
      first = json['first'] as bool,
      seen = json['seen'] as bool,
      also = json['also'] as String?,
      unsure = json['unsure'] as bool? ?? false;

  // von Mika dazugetan, „Zuhause“ kennt es nicht
  FridgeThing.typed(String name)
    : this(
        id: '$_typed${nameKey(name: name)}',
        name: name,
      );

  // Rohes fragt immer nach, ein Foto zeigt keinen Kauftag
  FridgeThing.photo(PhotoFood food, {required bool raw})
    : this(
        id: '$_photo${nameKey(name: food.name)}',
        name: food.name,
        here: food.sure && !raw,
        seen: true,
        also: food.also,
        unsure: !food.sure || raw,
      );

  final String id;
  final String name;
  final String? groceryId;
  final bool here;
  final bool first;
  final bool seen;
  final String? also;
  // steht unter „Noch da?“
  final bool unsure;

  bool get own => id.startsWith(_typed) || seen;

  FridgeThing copyWith({bool? here, bool? first, bool? seen, String? also}) => FridgeThing(
    id: id,
    name: name,
    groceryId: groceryId,
    here: here ?? this.here,
    first: first ?? this.first,
    seen: seen ?? this.seen,
    also: also ?? this.also,
    unsure: unsure,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'groceryId': ?groceryId,
    'here': here,
    'first': first,
    'seen': seen,
    'also': ?also,
    if (unsure) 'unsure': true,
  };
}

List<String> neverFoods(Setting prefs) => (jsonDecode(prefs.foodNever) as List).cast<String>();

// immer dieselbe ID, so bleibt es bei einer Zeile
const _round = 'heute';

extension FridgeDb on AppDb {
  Future<FridgeInput> fridgeInput(FoodIdeas ideas) async {
    final known = await loadKnownMeds();
    return transaction(() async {
      final prefs = await this.prefs();
      final page = await homePage();
      final groceries = {for (final g in await liveGroceries()) g.id: g};
      return (
        day: page.day,
        home: [
          for (final t in page.things)
            HomeFood(
              id: t.grocery.id,
              groceryId: t.grocery.id,
              name: t.grocery.name,
              aisle: ideas.aisleOf(t.grocery),
              household: t.grocery.kind == GroceryKind.household,
              bought: t.bought.firstOrNull?.day,
              frozen: false,
            ),
          if (prefs.stashOn)
            for (final (:item, since: _, bought: _) in await stashed())
              // ein eigenes Gericht ist keine Zutat, roher Lachs mit gleichnamigem Gericht schon
              if (item.kind == StashKind.food &&
                  !isCooked(item) &&
                  (item.dishId == null || isIngredient(item, groceries[item.groceryId], ideas)))
                HomeFood(
                  id: 'vorrat:${item.id}',
                  groceryId: item.groceryId,
                  name: item.name,
                  aisle: switch (groceries[item.groceryId]) {
                    final grocery? => ideas.aisleOf(grocery),
                    null => ideas.aisleNamed(item.name),
                  },
                  household: groceries[item.groceryId]?.kind == GroceryKind.household,
                  // since wäre schon der letzte Kauf
                  bought: item.sinceDay,
                  frozen: item.place == StashPlace.freezer,
                ),
        ],
        never: neverFoods(prefs),
        hidden: [
          for (final med in await select(meds).get()) med.name,
          for (final med in known) ...[med.name, ...med.brands],
        ],
      );
    });
  }

  // null, wenn heute noch nichts angetippt ist
  Future<FridgeRound?> fridgeRound() => transaction(() async {
    await _dropOldRounds(await today());
    final row = await select(fridgeRounds).getSingleOrNull();
    if (row == null) return null;
    return (
      things: [
        for (final thing in (jsonDecode(row.here) as List).cast<Map<String, dynamic>>()) FridgeThing.fromJson(thing),
      ],
      ideas: row.ideas,
    );
  });

  // ohne ideas bleiben die von heute stehen
  Future<void> saveFridgeRound(List<FridgeThing> things, {Value<String?> ideas = const Value.absent()}) =>
      transaction(() async {
        final day = await today();
        await _dropOldRounds(day);
        await into(fridgeRounds).insertOnConflictUpdate(
          FridgeRoundsCompanion.insert(
            id: _round,
            day: day,
            here: jsonEncode(things),
            ideas: ideas,
            updatedAt: DateTime.now(),
          ),
        );
      });

  // ein Mittel vom Bon, auch wenn es nur auf dem Foto stand; die Ideen könnten es auch nennen
  Future<Undo> dropFromRound(Grocery food) => transaction(() async {
    final key = nameKey(name: food.name);
    bool same(FridgeThing t) => t.groceryId == food.id || nameKey(name: t.name) == key;
    final was = await fridgeRound();
    if (was == null || !was.things.any(same)) return () async {};
    await saveFridgeRound([
      for (final t in was.things)
        if (!same(t)) t,
    ], ideas: const Value(null));
    return () => transaction(() async {
      final round = await fridgeRound();
      if (round == null) return;
      await saveFridgeRound([...round.things, ...was.things.where(same)], ideas: Value(round.ideas ?? was.ideas));
    });
  });

  Future<void> _dropOldRounds(String day) => (delete(fridgeRounds)..where((r) => r.day.equals(day).not())).go();
}
