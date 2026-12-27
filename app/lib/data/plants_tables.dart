import 'package:drift/drift.dart';

import '../src/rust/api/plants.dart' show PlantAct;

class Plants extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  // Name der Art in assets/plants/de.json
  TextColumn get species => text().nullable()();
  TextColumn get place => text().withDefault(const Constant(''))();
  TextColumn get light => text().withDefault(const Constant(''))();
  // Wasserbedarf „wenig“, „mittel“ oder „viel“, null heißt nicht bekannt
  TextColumn get water => text().nullable()();
  // die Art kam von einem Foto und kann falsch sein; JSON aus PlantGuess, null heißt von Hand
  TextColumn get fromPhoto => text().nullable()();
  IntColumn get summerDays => integer().withDefault(const Constant(7))();
  IntColumn get winterDays => integer().withDefault(const Constant(14))();
  // das neueste, die älteren stehen in plant_log
  TextColumn get photo => text().nullable()();
  TextColumn get addedDay => text()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('PlantEvent')
class PlantLog extends Table {
  TextColumn get id => text()();
  TextColumn get plantId => text().references(Plants, #id)();
  TextColumn get day => text()();
  DateTimeColumn get at => dateTime()();
  TextColumn get what => textEnum<PlantAct>()();
  TextColumn get note => text().withDefault(const Constant(''))();
  TextColumn get photo => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}
