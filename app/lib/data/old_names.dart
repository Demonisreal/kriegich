import '../src/rust/api/food.dart';
import 'db.dart';

// aus „2 Dosen Tomaten“ blieb früher „Dosen Tomaten“, mit einer Zahl davor liest Rust es wie getippt
IngredientLine? _packed(String name) {
  final line = ingredientLine(line: '1 $name');
  return line.unit == FoodUnit.pack || line.unit == FoodUnit.piece ? line : null;
}

// Preis, Vorrat und Bon hängen am alten Lebensmittel; open: was offen auf der Liste steht
Grocery? foodNamed(List<Grocery> foods, String name, FoodUnit? unit, {required Set<String> open}) {
  final key = nameKey(name: name);
  final same = foods.where((g) => nameKey(name: g.name) == key).lastOrNull;
  if (same != null) return same;
  final old = foods.where((g) {
    final line = _packed(g.name);
    // „3 Gurken“ sind nicht das „Glas Gurken“, bei Dosen sagt es schon der Name
    return line != null && nameKey(name: line.name) == key && (line.unit == unit || name.contains('aus der Dose'));
  });
  return old.where((g) => open.contains(g.id)).firstOrNull ?? old.firstOrNull;
}

// „Dosen Tomaten, 2 Stück“ sind 2 Packungen, „Dose Tomaten“ ohne Menge ist eine
ShopRow asPacks(ShopItem row, String food) {
  final (amount, unit) = switch (row.unit) {
    FoodUnit.piece when _packed(food)?.unit == FoodUnit.pack => (row.amount, FoodUnit.pack),
    null when ingredientLine(line: food).unit == FoodUnit.pack => (1.0, FoodUnit.pack),
    final unit => (row.amount, unit),
  };
  return ShopRow(id: row.id, groceryId: row.groceryId, amount: amount, unit: unit, done: row.doneAt != null);
}
