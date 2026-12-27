import 'package:drift/drift.dart';

import '../src/rust/api/shop.dart' show Aisle;
import 'db.dart' show Groceries;

// derselbe Laden wird am gerechneten Schlüssel erkannt, nicht am getippten Namen
class Shops extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  // JSON-Liste der Gänge, leer heißt Startreihenfolge
  TextColumn get aisles => text().withDefault(const Constant('[]'))();
  // Anfang des letzten Einkaufs
  DateTimeColumn get usedAt => dateTime().nullable()();
  // „Fertig“, null solange er läuft
  DateTimeColumn get leftAt => dateTime().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// von Hand eingetragen, je Packung; was auf Bons steht, liegt in ReceiptLines
class ShelfPrices extends Table {
  TextColumn get id => text()();
  TextColumn get groceryId => text().references(Groceries, #id)();
  TextColumn get shopId => text().references(Shops, #id)();
  IntColumn get cents => integer()();
  TextColumn get day => text()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// jeder Haken „Im Laden“ mit seinem Gang, daraus lernt die App den Weg
class ShopTicks extends Table {
  TextColumn get id => text()();
  TextColumn get shopId => text().references(Shops, #id)();
  // Anfang des Einkaufs, dieselbe Zeit wie Shops.usedAt
  TextColumn get visit => text()();
  TextColumn get aisle => textEnum<Aisle>()();
  DateTimeColumn get at => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}
