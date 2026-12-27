import 'package:drift/drift.dart';

import 'db.dart';

// was sich die App je Ziel merkt
@DataClassName('WayRow')
class Ways extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  IntColumn get minutes => integer()();
  // JSON-Liste von Namen
  TextColumn get items => text().withDefault(const Constant('[]'))();
  // JSON-Liste wie ["A7"], für die Stauwarnung
  TextColumn get roads => text().withDefault(const Constant('[]'))();
  // JSON aus {name, region, country, lat, lon}
  TextColumn get place => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

class Trips extends Table {
  TextColumn get id => text()();
  // mit appointmentId nur eine Kopie, es gilt der Termin
  TextColumn get title => text()();
  DateTimeColumn get at => dateTime()();
  TextColumn get appointmentId => text().nullable().references(Appointments, #id)();
  TextColumn get wayId => text().nullable().references(Ways, #id)();
  IntColumn get wayMin => integer()();
  IntColumn get readyMin => integer()();
  IntColumn get breakfastMin => integer()();
  IntColumn get bufferMin => integer()();
  // JSON-Liste aus {name, done}
  TextColumn get items => text().withDefault(const Constant('[]'))();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}
