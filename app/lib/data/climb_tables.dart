import 'package:drift/drift.dart';

// Kalendertag, nicht App-Tag; steps steigt nur
@DataClassName('ClimbDayRow')
class ClimbDays extends Table {
  TextColumn get day => text()();
  IntColumn get steps => integer()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {day};
}

// ab at_m Höhenmetern insgesamt geht es auf diesen Berg
@DataClassName('ClimbPickRow')
class ClimbPicks extends Table {
  IntColumn get seq => integer()();
  // leer ist eine Marke ohne Berg, sie entsteht beim Zusammenführen mit einer Sicherung
  TextColumn get peak => text()();
  IntColumn get atM => integer()();
  // Tag der Wahl; nicht aus updatedAt, eine neu geschriebene Liste trägt den jüngsten Zeitpunkt der alten
  TextColumn get day => text()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {seq};
}

// App-Tag; hands geht von 0 bis 3 und steigt nur
@DataClassName('HutDayRow')
class HutDays extends Table {
  TextColumn get day => text()();
  IntColumn get hands => integer()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {day};
}

@DataClassName('HutPickRow')
class HutPicks extends Table {
  IntColumn get seq => integer()();
  // leer wie bei ClimbPicks.peak
  TextColumn get part => text()();
  IntColumn get atHands => integer()();
  // wie ClimbPicks.day
  TextColumn get day => text()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {seq};
}
