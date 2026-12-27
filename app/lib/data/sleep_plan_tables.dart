import 'package:drift/drift.dart';

// höchstens eines läuft
@TableIndex.sql(
  'CREATE UNIQUE INDEX sleep_programs_live ON sleep_programs ((ended_day IS NULL)) '
  'WHERE ended_day IS NULL AND deleted_at IS NULL',
)
class SleepPrograms extends Table {
  TextColumn get id => text()();
  TextColumn get startDay => text()();
  TextColumn get untilDay => text()();
  TextColumn get endedDay => text().nullable()();
  // Minuten ab 12:00 des Vortags
  IntColumn get upMin => integer()();
  // Zeit im Bett, sinkt über alle Programme nie
  IntColumn get floorMin => integer()();
  // JSON-Liste der Regeln in Mikas Worten
  TextColumn get rules => text().withDefault(const Constant('[]'))();
  // JSON, Grund auf den Tag von „Gelesen“
  TextColumn get quiet => text().withDefault(const Constant('{}'))();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}
