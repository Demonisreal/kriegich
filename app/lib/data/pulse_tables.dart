import 'package:drift/drift.dart';

enum WorkoutKind {
  walk,
  hike,
  run,
  bike,
  ergometer,
  swim,
  strength,
  stretch,
  yoga,
  dance,
  row,
  stairs,
  breath,
  interval,
  other,
}

// alle drei bleiben auf dem Handy und haben kein updated_at, sonst gälte jedes Lesen als letzter Eintrag von Mika
@DataClassName('PulseHour')
class PulseHours extends Table {
  // ganze Stunden seit 1970 in Weltzeit
  IntColumn get hour => integer()();
  IntColumn get bpm => integer()();

  @override
  Set<Column> get primaryKey => {hour};
}

// nicht in Sleep, die geht zum Server
@DataClassName('OxygenNight')
class OxygenNights extends Table {
  // wie Sleep.day
  TextColumn get day => text()();
  IntColumn get percent => integer()();

  @override
  Set<Column> get primaryKey => {day};
}

@DataClassName('WorkoutRow')
class Workouts extends Table {
  TextColumn get id => text()();
  // App-Tag des Beginns
  TextColumn get day => text()();
  DateTimeColumn get startAt => dateTime()();
  DateTimeColumn get endAt => dateTime()();
  TextColumn get kind => textEnum<WorkoutKind>()();
  // Schnitt im Training
  IntColumn get bpm => integer().nullable()();
  // nur „Zählt nicht“; geht eins in einem längeren auf, fällt die Zeile ganz weg
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}
