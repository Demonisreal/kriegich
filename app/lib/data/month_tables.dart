import 'package:drift/drift.dart';

// beide bleiben auf dem Handy: kein Export, kein Abgleich
class MonthPhotos extends Table {
  TextColumn get id => text()();
  TextColumn get day => text()();
  // photos/month/<id>.jpg im App-Speicher
  TextColumn get path => text()();
  TextColumn get caption => text().withDefault(const Constant(''))();
  // ohne Verweis, der Ausflug kann nach dem Holen vom Server fehlen
  TextColumn get outingId => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

class MonthSkips extends Table {
  TextColumn get id => text()();
  // JJJJ-MM
  TextColumn get month => text()();
  // <teil>:<id>, oder „seen“ für die Zeile auf Heute
  TextColumn get key => text()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}
