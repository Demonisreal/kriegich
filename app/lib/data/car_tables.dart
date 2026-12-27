import 'package:drift/drift.dart';

// e5 ist Super, „super“ darf in Dart kein Name sein
enum CarFuel { e5, e10, diesel, lpg }

enum CarEntry { fuel, service, repair, inspection, tires, wash, other }

@DataClassName('CarRow')
class Cars extends Table {
  TextColumn get id => text()();
  TextColumn get title => text().withDefault(const Constant(''))();
  // leer heißt noch nicht eingetragen
  TextColumn get fuel => textEnum<CarFuel>().nullable()();
  // Monat auf der Plakette, JJJJ-MM
  TextColumn get inspection => text().nullable()();
  TextColumn get serviceDay => text().nullable()();
  IntColumn get serviceKm => integer().nullable()();
  // aus heißt Ganzjahresreifen
  BoolColumn get seasonTires => boolean().nullable()();
  BoolColumn get winterOn => boolean().nullable()();
  // JSON, je Art der Tag, bis zu dem Ruhe ist
  TextColumn get quiet => text().withDefault(const Constant('{}'))();
  // JSON-Liste der IDs wie in MoneyItems.cancelTasks
  TextColumn get tasks => text().withDefault(const Constant('[]'))();
  // Tag, an dem es weg war
  TextColumn get goneDay => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// cents zählt nur auf der Seite „Auto“, „Geld“ kennt die Zahlung aus spendId
@DataClassName('CarLogRow')
class CarLog extends Table {
  TextColumn get id => text()();
  TextColumn get carId => text().references(Cars, #id)();
  TextColumn get kind => textEnum<CarEntry>()();
  TextColumn get day => text()();
  IntColumn get km => integer().nullable()();
  IntColumn get ml => integer().nullable()();
  // vollgetankt
  BoolColumn get full => boolean().withDefault(const Constant(false))();
  // „Davor fehlt eine Füllung“
  BoolColumn get gap => boolean().withDefault(const Constant(false))();
  IntColumn get cents => integer().nullable()();
  // „Wie lange hält das etwa?“
  IntColumn get lastsMonths => integer().nullable()();
  TextColumn get what => text().withDefault(const Constant(''))();
  // aus Expenses, Receipts oder MoneyItems, darum ohne Verweis
  TextColumn get spendId => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}
