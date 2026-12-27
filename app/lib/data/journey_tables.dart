import 'package:drift/drift.dart';

import '../src/rust/api/weather.dart' show Feel;
import 'trips_tables.dart' show Trips;

// mindestens eine Nacht weg; Namen von Medikamenten stehen hier nirgends
class Journeys extends Table {
  TextColumn get id => text()();
  TextColumn get place => text().withDefault(const Constant(''))();
  TextColumn get startDay => text()();
  TextColumn get endDay => text()();
  IntColumn get leaveMin => integer().nullable()();
  TextColumn get kind => text().withDefault(const Constant(''))();
  TextColumn get feel => textEnum<Feel>().nullable()();
  BoolColumn get rain => boolean().nullable()();
  IntColumn get spareDays => integer().withDefault(const Constant(2))();
  // JSON wie in tick_list.dart, leer heißt noch nicht übernommen
  TextColumn get packing => text().withDefault(const Constant('[]'))();
  TextColumn get leaving => text().withDefault(const Constant('[]'))();
  // JSON, ID des Medikaments zu Mikas eigener Stückzahl
  TextColumn get medPieces => text().withDefault(const Constant('{}'))();
  DateTimeColumn get medsPackedAt => dateTime().nullable()();
  // die Abfahrt in „Losgehen“
  TextColumn get tripId => text().nullable().references(Trips, #id)();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}
