import 'package:drift/drift.dart';

import 'db.dart';

// order: bestellt statt gekocht, dann fallen Einkaufen und Kochen weg
enum Treat { nothing, coffee, meal, order }

class Visits extends Table {
  TextColumn get id => text()();
  TextColumn get who => text().withDefault(const Constant(''))();
  DateTimeColumn get at => dateTime()();
  // Gäste, ohne Mika
  IntColumn get people => integer().withDefault(const Constant(1))();
  TextColumn get serve => textEnum<Treat>()();
  TextColumn get dishId => text().nullable().references(Dishes, #id)();
  // nur die Zeile, die der Besuch selbst angelegt hat; null heißt: stand schon da
  TextColumn get planId => text().nullable().references(MealPlan, #id)();
  // für so viele Portionen hat der Besuch die Einkaufsliste gefüllt
  IntColumn get listedFor => integer().nullable()();
  BoolColumn get mustOnly => boolean()();
  DateTimeColumn get canceledAt => dateTime().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

class VisitSteps extends Table {
  TextColumn get id => text()();
  TextColumn get visitId => text().references(Visits, #id)();
  TextColumn get title => text()();
  TextColumn get day => text()();
  IntColumn get minutes => integer()();
  BoolColumn get must => boolean()();
  // steht unter „Wenn noch Luft ist“
  BoolColumn get spare => boolean().withDefault(const Constant(false))();
  // die Haushaltssache mit demselben Namen
  TextColumn get taskId => text().nullable().references(Tasks, #id)();
  DateTimeColumn get doneAt => dateTime().nullable()();
  // doneAt der Erledigung, die dieser Haken geschrieben hat
  DateTimeColumn get taskDoneAt => dateTime().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}
