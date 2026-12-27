import 'package:drift/drift.dart';

import '../src/rust/api/bath.dart' show BathLength, BathPart;

@DataClassName('BathStepRow')
class BathSteps extends Table {
  TextColumn get id => text()();
  TextColumn get part => textEnum<BathPart>()();
  TextColumn get name => text()();
  IntColumn get secs => integer()();
  BoolColumn get inLong => boolean()();
  BoolColumn get inShort => boolean()();
  BoolColumn get inTwo => boolean()();
  IntColumn get position => integer()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// nur Runden, bei denen mindestens ein Schritt fertig war
class BathRounds extends Table {
  TextColumn get id => text()();
  TextColumn get day => text()();
  TextColumn get length => textEnum<BathLength>()();
  DateTimeColumn get doneAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}
