import 'package:drift/drift.dart';

import '../features/food/food.dart' show DishIdeaEntry, FoodIdeas;
import '../features/fridge/fridge.dart' show neverIdeas;
import '../src/rust/api/food.dart' show ingredientLine, nameKey;
import '../src/rust/api/fridge.dart';
import '../src/rust/api/shop.dart' show Aisle;
import 'db.dart';
import 'fridge.dart' show FridgeInput, neverFoods;

// so nennt Rust die Vorlagen
String ideaId(DishIdeaEntry idea) => 'vorlage:${nameKey(name: idea.name)}';

DishText ideaText(DishIdeaEntry idea) =>
    DishText(dishId: ideaId(idea), name: idea.name, ingredients: idea.ingredients, own: false);

// jede Stelle, die etwas vorschlägt, fragt hier; „Alle Gerichte“, Suche und Einkaufsliste nicht
extension NeverDb on AppDb {
  Future<List<DishText>> dishTexts(List<Dish> dishes) async {
    final lines = <String, List<String>>{};
    final typed = select(ingredients)
      ..where((i) => i.deletedAt.isNull())
      ..orderBy([(i) => OrderingTerm.asc(i.position)]);
    for (final line in await typed.get()) {
      (lines[line.dishId] ??= []).add(line.raw);
    }
    return [
      for (final dish in dishes)
        DishText(dishId: dish.id, name: dish.name, ingredients: lines[dish.id] ?? const [], own: true),
    ];
  }

  Future<List<Dish>> dishesToSuggest() => transaction(() async {
    final dishes = await liveDishes();
    if (dishes.isEmpty) return dishes;
    final allowed = {...allowedDishes(dishes: await dishTexts(dishes), never: neverFoods(await prefs()))};
    return [
      for (final dish in dishes)
        if (allowed.contains(dish.id)) dish,
    ];
  });

  // dieselben Vorlagen ohne die gemiedenen
  Future<FoodIdeas> ideasToSuggest(FoodIdeas ideas) async {
    final allowed = {
      ...allowedDishes(dishes: [for (final d in ideas.dishes) ideaText(d)], never: neverFoods(await prefs())),
    };
    return FoodIdeas(
      dishes: [
        for (final d in ideas.dishes)
          if (allowed.contains(ideaId(d))) d,
      ],
      food: await foodsToSuggest(ideas.food),
      household: ideas.household,
      aisles: ideas.aisles,
    );
  }

  Future<List<String>> foodsToSuggest(Iterable<String> names) async {
    final never = neverFoods(await prefs());
    return [
      for (final name in names)
        if (!neverFood(name: name, never: never)) name,
    ];
  }

  // ohne Gemiedenes, Haushalt, Drogerie und Medikamente, jede Sache einmal
  Future<List<String>> eatable(Iterable<String> names, FoodIdeas ideas, FridgeInput input) async {
    final food = {for (final name in await foodsToSuggest(names)) nameKey(name: name): name};
    final groceries = {for (final g in await liveGroceries()) nameKey(name: g.name): g};
    // derselbe Filter wie für „Zuhause“, sonst stünde Spülmittel oder Ibuprofen zum Antippen da
    final kept = fridgeStart(
      home: [
        for (final MapEntry(:key, value: name) in food.entries)
          HomeFood(
            id: key,
            name: name,
            aisle: switch (groceries[key]) {
              final g? => ideas.aisleOf(g),
              null => ideas.aisleNamed(name),
            },
            household: (groceries[key]?.kind ?? ideas.kindOf(name)) == GroceryKind.household,
            frozen: false,
          ),
      ],
      never: const [],
      hidden: input.hidden,
      today: input.day,
    );
    return [for (final s in kept) food[s.id]!];
  }

  // was davon rausgehen darf: nur, was sicher ein Lebensmittel ist
  Future<FoodOnly> foodToSend(Iterable<String> names, FoodIdeas ideas, FridgeInput input) async {
    final groceries = {for (final g in await liveGroceries()) nameKey(name: g.name): g};
    return foodOnly(
      names: [
        for (final name in names)
          if (groceries[nameKey(name: name)] case final g)
            SendName(
              name: name,
              // nur von Hand gesetzt belegt der Gang ein Lebensmittel
              aisle: g?.aisle,
              household: (g?.kind ?? ideas.kindOf(name)) == GroceryKind.household,
              seen: false,
              facts: g?.kcal100 != null,
            ),
      ],
      known: [
        ...ideas.food,
        ...neverIdeas,
        for (final MapEntry(key: aisle, value: names) in ideas.aisles.entries)
          if (aisle != Aisle.household && aisle != Aisle.drugstore) ...names,
        for (final dish in ideas.dishes)
          for (final line in dish.ingredients) ingredientLine(line: line).name,
      ],
      hidden: input.hidden,
    );
  }
}
