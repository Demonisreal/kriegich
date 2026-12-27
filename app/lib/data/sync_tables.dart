import 'package:drift/drift.dart';

// Stand des Abgleichs, genau eine Zeile; steht in keiner Sicherung, keinem Export und keinem Verlauf
class SyncState extends Table {
  IntColumn get id => integer().withDefault(const Constant(1))();
  // none, active, signed_out oder moved
  TextColumn get phase => text().withDefault(const Constant('none'))();
  // Platz des Schlüssels im Keystore
  IntColumn get slot => integer().nullable()();
  TextColumn get email => text().nullable()();
  TextColumn get userId => text().nullable()();
  TextColumn get epoch => text().nullable()();
  // in Unix-Sekunden, 0 heißt sofort
  IntColumn get checkDue => integer().withDefault(const Constant(0))();
  // läuft gerade ein Vollvergleich, und bis zu welcher Nummer ist verglichen
  BoolColumn get checking => boolean().withDefault(const Constant(false))();
  IntColumn get checkCursor => integer().withDefault(const Constant(0))();
  // Unix-Sekunden, ab wann nachgesehen wird, ob ein verlorener Aufruf doch noch ankam
  IntColumn get recheckAt => integer().nullable()();
  // der Stand vom Handy gilt: was nur auf dem Server liegt, soll dort als gelöscht zählen
  BoolColumn get clearing => boolean().withDefault(const Constant(false))();
  // vor einer Übernahme gelesen; ging deren Antwort verloren, erkennt sie die nächste Anmeldung daran
  TextColumn get askedEpoch => text().nullable()();
  IntColumn get askedCursor => integer().nullable()();
  // nur auf dem Server und dort nicht zu öffnen, laut letztem Vollvergleich
  IntColumn get surplus => integer().withDefault(const Constant(0))();
  IntColumn get broken => integer().withDefault(const Constant(0))();
  // beim Holen ohne Defekte liegen geblieben, je Tabelle die IDs als JSON; dort wird nichts überschrieben
  TextColumn get spared => text().nullable()();
  // so viel fehlt laut Vermerk auf dem Server noch, -1 heißt unbekannt; null: der Vermerk muss neu hinaus
  IntColumn get announced => integer().nullable()();
  DateTimeColumn get lastOkAt => dateTime().nullable()();
  TextColumn get lastError => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// was noch zum Server muss; jede Änderung bekommt eine neue Nummer
class Outbox extends Table {
  IntColumn get n => integer().autoIncrement()();
  TextColumn get tbl => text()();
  TextColumn get rowKey => text()();
  BoolColumn get stuck => boolean().withDefault(const Constant(false))();
  // steht nur hier, bis der laufende Vollvergleich die Zeile gesehen hat
  BoolColumn get doubt => boolean().withDefault(const Constant(false))();

  @override
  List<Set<Column>> get uniqueKeys => [
    {tbl, rowKey},
  ];
}
