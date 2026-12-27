import 'package:drift/drift.dart';

import 'db.dart';

// picked bleibt auch nach dem Abhaken, „Gemacht“ kommt aus dem Haken an taskId
enum MakeoverState { open, picked, gone }

// ein Raum mit Foto; „Rooms“ gehört schon dem Haushalt
@DataClassName('MakeoverRow')
class Makeovers extends Table {
  TextColumn get id => text()();
  // Raumart wie in der Anfrage an den Server, etwa living
  TextColumn get kind => text()();
  // JSON-Liste
  TextColumn get wishes => text().withDefault(const Constant('[]'))();
  TextColumn get ownWish => text().withDefault(const Constant(''))();
  IntColumn get budgetCents => integer()();
  BoolColumn get noDrill => boolean()();
  BoolColumn get noPaint => boolean()();
  // JSON-Liste, was bleiben soll
  TextColumn get keep => text().withDefault(const Constant('[]'))();
  // photos/makeover/<id>.jpg im App-Speicher, schon übermalt
  TextColumn get photo => text().nullable()();
  // nicht übermalt, geht nie hinaus
  TextColumn get afterPhoto => text().nullable()();
  TextColumn get day => text()();
  DateTimeColumn get askedAt => dateTime().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('MakeoverIdeaRow')
class MakeoverIdeas extends Table {
  TextColumn get id => text()();
  // leer bei Ideen ohne Foto
  TextColumn get makeoverId => text().nullable().references(Makeovers, #id)();
  IntColumn get position => integer()();
  TextColumn get title => text()();
  TextColumn get effect => text()();
  // JSON [{text, minutes}]
  TextColumn get steps => text()();
  // JSON-Liste von Namen
  TextColumn get have => text().withDefault(const Constant('[]'))();
  // JSON [{name, euros}]
  TextColumn get buys => text().withDefault(const Constant('[]'))();
  BoolColumn get drill => boolean().withDefault(const Constant(false))();
  BoolColumn get paint => boolean().withDefault(const Constant(false))();
  TextColumn get state => textEnum<MakeoverState>().withDefault(const Constant('open'))();
  TextColumn get taskId => text().nullable().references(Tasks, #id)();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}
