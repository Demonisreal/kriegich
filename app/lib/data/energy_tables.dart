import 'package:drift/drift.dart';

import '../src/rust/api/energy.dart' show MeterKind, MeterPurpose, MeterUnit, ReadingMark;

// eine Abrechnung mit einem Abschlag, bei Stadtwerken für mehrere Zähler
@DataClassName('EnergyDeal')
class EnergyDeals extends Table {
  TextColumn get id => text()();
  // aus MoneyItems, ohne Verweis, sonst leert ihn das Holen vom Server
  TextColumn get itemId => text().nullable()();
  TextColumn get startDay => text().nullable()();
  // letzter Tag, leer heißt ein Jahr
  TextColumn get endDay => text().nullable()();
  // 1 bis 12, in dem Monat wird nichts abgebucht
  IntColumn get freeMonth => integer().nullable()();
  // JSON-Liste aus {from, cents}
  TextColumn get advances => text().withDefault(const Constant('[]'))();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('MeterRow')
class Meters extends Table {
  TextColumn get id => text()();
  TextColumn get title => text()();
  TextColumn get kind => textEnum<MeterKind>()();
  TextColumn get purpose => textEnum<MeterPurpose>()();
  TextColumn get unit => textEnum<MeterUnit>()();
  // zeigt das zweite Zählwerk
  BoolColumn get two => boolean().withDefault(const Constant(false))();
  TextColumn get dealId => text().nullable().references(EnergyDeals, #id)();
  // an dem Tag wurde „Ist gut so“ angetippt
  TextColumn get fineDay => text().nullable()();
  // „Zähler gibt es nicht mehr“
  TextColumn get goneDay => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// high und low in Tausendsteln der Einheit
@DataClassName('MeterReading')
class MeterReadings extends Table {
  TextColumn get id => text()();
  TextColumn get meterId => text().references(Meters, #id)();
  TextColumn get day => text()();
  IntColumn get high => integer()();
  IntColumn get low => integer().nullable()();
  TextColumn get mark => textEnum<ReadingMark>()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// high und low in Tausendstel Cent, base in Cent im Jahr
@DataClassName('MeterRate')
class MeterRates extends Table {
  TextColumn get id => text()();
  TextColumn get meterId => text().references(Meters, #id)();
  TextColumn get fromDay => text()();
  IntColumn get high => integer()();
  IntColumn get low => integer().nullable()();
  IntColumn get base => integer().withDefault(const Constant(0))();
  // Brennwert in Tausendsteln, Zustandszahl in Zehntausendsteln
  IntColumn get heatValue => integer().nullable()();
  IntColumn get state => integer().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}
