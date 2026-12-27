import 'package:drift/drift.dart';

import 'ideas_tables.dart';
import 'trips_tables.dart';

enum OutingSize { big, small }

enum OutingFood { take, there, home }

enum SpotMark { saved, hidden }

@DataClassName('OutingRow')
class Outings extends Table {
  TextColumn get id => text()();
  TextColumn get day => text()();
  // Q-Nummer aus der Zieldatei, leer bei einem eigenen Ziel
  TextColumn get spot => text().nullable()();
  TextColumn get title => text()();
  // Art aus der Zieldatei
  TextColumn get kind => text().nullable()();
  // für „Ausweis“ und Feiertage
  TextColumn get country => text().withDefault(const Constant('DE'))();
  BoolColumn get indoors => boolean().withDefault(const Constant(false))();
  // das Ziel, nie Mikas Standort
  RealColumn get lat => real().nullable()();
  RealColumn get lon => real().nullable()();
  TextColumn get size => textEnum<OutingSize>().withDefault(const Constant('big'))();
  // ohne Essen und Rundweg
  IntColumn get stayMin => integer()();
  RealColumn get loopKm => real().nullable()();
  TextColumn get food => textEnum<OutingFood>().withDefault(const Constant('take'))();
  // leer heißt „steht nicht da“
  IntColumn get entryCents => integer().nullable()();
  // Mika hat die Fahrminuten gesetzt, sie selbst stehen in Trips.wayMin
  BoolColumn get driveOwn => boolean().withDefault(const Constant(false))();
  // Ziel der kleinen Fassung
  TextColumn get smallSpot => text().nullable()();
  TextColumn get tripId => text().nullable().references(Trips, #id)();
  TextColumn get ideaLogId => text().nullable().references(IdeaLog, #id)();
  // wie CarLog.spendId ohne Verweis
  TextColumn get spendId => text().nullable()();
  // der Anteil des Ausflugs, die Zahlung kann ein ganzer Bon sein
  IntColumn get paidCents => integer().nullable()();
  // der Satz auf der Seite danach
  TextColumn get words => text().withDefault(const Constant(''))();
  DateTimeColumn get canceledAt => dateTime().nullable()();
  DateTimeColumn get wentAt => dateTime().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// je Ziel, was Mika getippt hat und seit wann es vorgeschlagen wird
@DataClassName('OutingMarkRow')
class OutingMarks extends Table {
  TextColumn get spot => text()();
  // leer heißt nur gezeigt
  TextColumn get mark => textEnum<SpotMark>().nullable()();
  TextColumn get title => text()();
  // erster Tag des Zeigens, beim Planen wieder leer
  TextColumn get shownOn => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {spot};
}
