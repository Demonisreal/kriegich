import 'package:drift/drift.dart';

import 'db.dart';

// gilt nur, solange kind zu proof_type des Abschlusses passt
@DataClassName('ProofRow')
class Proofs extends Table {
  TextColumn get taskId => text().references(Tasks, #id)();
  TextColumn get localDay => text()();
  TextColumn get kind => textEnum<Proof>()();
  TextColumn get note => text().nullable()();
  // relativ zum Ordner der App, null nach dem Löschen des Fotos
  TextColumn get photo => text().nullable()();
  IntColumn get minutes => integer().nullable()();
  TextColumn get placeId => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {taskId, localDay};
}

@DataClassName('PlaceRow')
class Places extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  RealColumn get lat => real()();
  RealColumn get lon => real()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// höchstens eine Zeile: der Timer, der gerade läuft
class FocusRuns extends Table {
  IntColumn get id => integer().withDefault(const Constant(1))();
  // ohne Verweis, die Aufgabe kann nach dem Holen vom Server fehlen; leer bei der Runde aus „Haushalt“
  TextColumn get taskId => text().nullable()();
  TextColumn get stepId => text().nullable()();
  TextColumn get stepPeriod => text().nullable()();
  TextColumn get localDay => text()();
  DateTimeColumn get startedAt => dateTime()();
  DateTimeColumn get endsAt => dateTime()();
  IntColumn get minutes => integer()();
  DateTimeColumn get startAt => dateTime().nullable()();
  // Abstand der Fotos, leer beim stillen Timer
  IntColumn get gapMin => integer().nullable()();
  // Kennung der Runde in Kotlin
  TextColumn get runId => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}
