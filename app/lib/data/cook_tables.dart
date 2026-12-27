import 'package:drift/drift.dart';

enum CookState { planned, cooked, stopped }

@DataClassName('CookDayRow')
class CookDays extends Table {
  TextColumn get id => text()();
  TextColumn get day => text()();
  // für so viele Tage
  IntColumn get days => integer()();
  IntColumn get perDay => integer().withDefault(const Constant(1))();
  // JSON-Liste aus Gericht und Portionen
  TextColumn get picks => text()();
  TextColumn get state => textEnum<CookState>().withDefault(const Constant('planned'))();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// der Ablauf, der gerade läuft; immer mit id 1 schreiben, sonst zählt SQLite hoch
@DataClassName('CookRunRow')
class CookRuns extends Table {
  IntColumn get id => integer().withDefault(const Constant(1))();
  // ohne Verweis, der Kochtag kann nach dem Holen vom Server fehlen
  TextColumn get cookDayId => text()();
  DateTimeColumn get startedAt => dateTime()();
  // JSON-Liste aus Schritt und Zeitpunkt
  TextColumn get done => text().withDefault(const Constant('[]'))();
  // JSON-Liste aus Schritt und Ende, die laufenden Timer
  TextColumn get waits => text().withDefault(const Constant('[]'))();

  @override
  Set<Column> get primaryKey => {id};
}
