import 'package:drift/drift.dart';

import 'gifts_tables.dart';

enum GoalState { open, bought, gifted }

// account ändert das Konto, other nicht, purchase ist der Anteil aus dem Topf an der Zahlung in SaveGoals.spendId
enum PotWay { account, other, purchase, transfer }

@DataClassName('SaveGoalRow')
class SaveGoals extends Table {
  TextColumn get id => text()();
  TextColumn get title => text()();
  IntColumn get cents => integer()();
  // Tag, von dem der Preis ist
  TextColumn get priceDay => text()();
  TextColumn get note => text().withDefault(const Constant(''))();
  TextColumn get link => text().nullable()();
  // photos/savings/<id>.jpg im App-Speicher
  TextColumn get photo => text().nullable()();
  IntColumn get position => integer()();
  TextColumn get giftId => text().nullable().references(Gifts, #id)();
  // Ende der Bedenkzeit
  TextColumn get askDay => text().nullable()();
  TextColumn get state => textEnum<GoalState>().withDefault(const Constant('open'))();
  TextColumn get doneDay => text().nullable()();
  IntColumn get paidCents => integer().nullable()();
  // aus Expenses oder Receipts, darum ohne Verweis
  TextColumn get spendId => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('SaveStepRow')
class SaveSteps extends Table {
  TextColumn get id => text()();
  TextColumn get goalId => text().references(SaveGoals, #id)();
  DateTimeColumn get at => dateTime()();
  // Kalendertag wie in Expenses
  TextColumn get day => text()();
  // Rausnehmen und Kauf sind negativ
  IntColumn get cents => integer()();
  TextColumn get way => textEnum<PotWay>()();
  // nur bei transfer; ohne Verweis, sonst leert ihn das Holen vom Server und das Geld ist weg
  TextColumn get toGoalId => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}
