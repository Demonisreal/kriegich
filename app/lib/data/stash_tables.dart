import 'package:drift/drift.dart';

import 'db.dart' show Dishes, Groceries, Pots;

enum StashKind { food, thing }

enum StashPlace { freezer, fridge, pantry, bedside, bag, other }

// was für schlechte Tage bereitliegt
class StashItems extends Table {
  TextColumn get id => text()();
  TextColumn get kind => textEnum<StashKind>()();
  TextColumn get name => text()();
  TextColumn get dishId => text().nullable().references(Dishes, #id)();
  // Gekauftes zählt nicht mit, es liegt da, bis es als leer markiert ist
  TextColumn get groceryId => text().nullable().references(Groceries, #id)();
  IntColumn get left => integer().withDefault(const Constant(1))();
  TextColumn get place => textEnum<StashPlace>()();
  // nur bei other
  TextColumn get placeName => text().withDefault(const Constant(''))();
  TextColumn get sinceDay => text()();
  TextColumn get potId => text().nullable().references(Pots, #id)();
  // so viele Portionen kamen aus dem Topf
  IntColumn get frozen => integer().withDefault(const Constant(0))();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}
