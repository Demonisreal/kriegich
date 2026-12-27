import 'package:drift/drift.dart';

import '../src/rust/api/money.dart';
import 'car_tables.dart';

// Tage sind hier Kalendertage, nicht App-Tage: eine Buchung am 1. gehört zum 1., auch um 01:00
class MoneyItems extends Table {
  TextColumn get id => text()();
  TextColumn get title => text()();
  TextColumn get flow => textEnum<MoneyFlow>()();
  IntColumn get cents => integer()();
  // 1, 3, 6 oder 12
  IntColumn get everyMonths => integer().withDefault(const Constant(1))();
  // ein bekannter Buchungstag, von ihm aus wird weitergezählt
  TextColumn get anchorDay => text()();
  // letzter Tag, an dem noch gebucht wird
  TextColumn get endDay => text().nullable()();
  // ohne termEnd ist es kein Vertrag mit Frist
  TextColumn get termEnd => text().nullable()();
  // leer heißt: noch nicht nachgesehen
  IntColumn get noticeCount => integer().nullable()();
  TextColumn get noticeUnit => textEnum<NoticeUnit>().nullable()();
  // 0 heißt: danach monatlich kündbar
  IntColumn get renewMonths => integer().nullable()();
  // „Nein danke“ oder „Als Aufgabe anlegen“ zur Frist mit diesem letzten Tag
  TextColumn get keepUntil => text().nullable()();
  // JSON-Liste der IDs aus planCancel, jede Runde kommt eine dazu; „Dein Monat“ lässt sie weg
  TextColumn get cancelTasks => text().withDefault(const Constant('[]'))();
  // Versicherung oder Steuer zu diesem Auto
  TextColumn get carId => text().nullable().references(Cars, #id)();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

class Balances extends Table {
  TextColumn get id => text()();
  DateTimeColumn get at => dateTime()();
  TextColumn get day => text()();
  IntColumn get cents => integer()();
  // JSON-Liste aus {item, day} oder {spend}: fällig oder bezahlt, aber noch nicht gebucht; {spend, done} ist gebucht
  TextColumn get openDues => text().withDefault(const Constant('[]'))();
  // JSON-Liste aus {item, day}: erst später fällig, aber schon da
  TextColumn get earlyDues => text().withDefault(const Constant('[]'))();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// nur, was Mika von Hand einträgt; Bons stehen in Receipts und werden nicht kopiert
class Expenses extends Table {
  TextColumn get id => text()();
  DateTimeColumn get at => dateTime()();
  TextColumn get day => text()();
  IntColumn get cents => integer()();
  TextColumn get what => text().withDefault(const Constant(''))();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}
