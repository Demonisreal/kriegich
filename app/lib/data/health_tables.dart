import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:sqlite3/sqlite3.dart' show Database;

import '../src/rust/api/health.dart' show LabSign;

// nicht im Export, nicht im Abgleich, nur in der verschlüsselten Sicherung
const healthTables = {'checkups', 'lab_reports', 'lab_values', 'shots', 'findings'};

const dentist = 'dentist';

// je Tabelle, was Mika selbst eingetragen hat, der Zahnarzt ab Werk zählt ohne Datum nicht
const ownHealth = {
  'checkups': "SELECT * FROM checkups WHERE last_day IS NOT NULL OR next_day IS NOT NULL OR preset IS NOT '$dentist'",
  'lab_reports': 'SELECT * FROM lab_reports',
  'lab_values': 'SELECT * FROM lab_values',
  'shots': 'SELECT * FROM shots',
  'findings': 'SELECT * FROM findings',
};

// eine ältere Fassung kennt die Akte noch nicht
bool hasTable(Database raw, String name) =>
    raw.select("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?", [name]).isNotEmpty;

// jede eigene Zeile als Text, zum Vergleichen; wirft bei Unendlich einen Error
Set<String> healthMarks(Database raw) => {
  for (final MapEntry(key: table, value: own) in ownHealth.entries)
    if (hasTable(raw, table))
      for (final row in raw.select(own))
        // nach Namen, eine umgestellte Tabelle hat ihre Spalten in anderer Reihenfolge
        '$table ${jsonEncode([
          for (final column in row.keys.toList()..sort()) [column, row[column]],
        ])}',
};

class Checkups extends Table {
  TextColumn get id => text()();
  TextColumn get title => text()();
  // Schlüssel der Vorlage aus checkupKinds
  TextColumn get preset => text().nullable()();
  TextColumn get lastDay => text().nullable()();
  IntColumn get months => integer().nullable()();
  // geht vor lastDay und months
  TextColumn get nextDay => text().nullable()();
  TextColumn get quietUntil => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

class LabReports extends Table {
  TextColumn get id => text()();
  TextColumn get day => text()();
  TextColumn get lab => text().withDefault(const Constant(''))();
  TextColumn get note => text().withDefault(const Constant(''))();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

class LabValues extends Table {
  TextColumn get id => text()();
  TextColumn get reportId => text().references(LabReports, #id)();
  IntColumn get position => integer()();
  TextColumn get name => text()();
  // so, wie Mika es eingetippt hat
  TextColumn get raw => text()();
  // null heißt Text, etwa „negativ“
  RealColumn get value => real().nullable()();
  TextColumn get sign => textEnum<LabSign>().nullable()();
  TextColumn get unit => text().withDefault(const Constant(''))();
  // vom Befund abgeschrieben, nichts rechnet damit
  TextColumn get refLow => text().withDefault(const Constant(''))();
  TextColumn get refHigh => text().withDefault(const Constant(''))();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

// die nächste Auffrischung steht in checkups
class Shots extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get day => text()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

class Findings extends Table {
  TextColumn get id => text()();
  TextColumn get day => text()();
  TextColumn get title => text()();
  TextColumn get place => text().withDefault(const Constant(''))();
  TextColumn get note => text().withDefault(const Constant(''))();
  // JSON-Liste von Pfaden unter photos/health
  TextColumn get photos => text().withDefault(const Constant('[]'))();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}
