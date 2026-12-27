import 'package:drift/drift.dart';

import '../src/rust/api/purchases.dart' show MarkKind;
import '../src/rust/api/receipt.dart' show LineKind;
import 'db.dart' show Groceries, Shopping;

// ein Haken auf der Einkaufsliste oder eine Zeile vom Bon
class Purchases extends Table {
  TextColumn get id => text()();
  TextColumn get groceryId => text().references(Groceries, #id)();
  TextColumn get day => text()();
  IntColumn get packs => integer().withDefault(const Constant(1))();
  TextColumn get shoppingId => text().nullable().references(Shopping, #id)();
  TextColumn get lineId => text().nullable().references(ReceiptLines, #id)();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// am selben Tag gilt die letzte Marke
class GroceryMarks extends Table {
  TextColumn get id => text()();
  TextColumn get groceryId => text().references(Groceries, #id)();
  TextColumn get day => text()();
  TextColumn get kind => textEnum<MarkKind>()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<Set<Column>> get uniqueKeys => [
    {groceryId, day},
  ];
}

class Receipts extends Table {
  TextColumn get id => text()();
  // wie gedruckt, leer, wenn nichts zu lesen war
  TextColumn get shop => text()();
  TextColumn get shopKey => text()();
  // Kalendertag auf dem Bon, der Kauf dazu liegt am App-Tag
  TextColumn get day => text()();
  IntColumn get timeMin => integer().nullable()();
  TextColumn get number => text().nullable()();
  // bei einem Pfandbon negativ
  IntColumn get totalCents => integer()();
  // aufgehobene Fotos
  IntColumn get photos => integer().withDefault(const Constant(0))();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

class ReceiptLines extends Table {
  TextColumn get id => text()();
  TextColumn get receiptId => text().references(Receipts, #id)();
  IntColumn get position => integer()();
  TextColumn get raw => text()();
  TextColumn get kind => textEnum<LineKind>()();
  TextColumn get groceryId => text().nullable().references(Groceries, #id)();
  IntColumn get packs => integer().withDefault(const Constant(1))();
  IntColumn get weightG => integer().nullable()();
  IntColumn get cents => integer()();
  // die Menge ist nicht sicher, daraus wird kein Preis gelernt
  BoolColumn get unclear => boolean().withDefault(const Constant(false))();
  // Mika hat bei „Preise“ „Stimmt nicht“ getippt
  BoolColumn get wrong => boolean().withDefault(const Constant(false))();
  // position der Ware, zu der Pfand oder Rabatt gehört
  IntColumn get forLine => integer().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// was ein Bon-Name in einem Laden heißt
class ReceiptNames extends Table {
  TextColumn get id => text()();
  TextColumn get shopKey => text()();
  TextColumn get rawKey => text()();
  TextColumn get groceryId => text().nullable().references(Groceries, #id)();
  // „Nicht merken“
  BoolColumn get skip => boolean().withDefault(const Constant(false))();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<Set<Column>> get uniqueKeys => [
    {shopKey, rawKey},
  ];
}

// bleibt auf dem Gerät, die Fotos dazu liegen nur dort
class ReceiptDrafts extends Table {
  TextColumn get id => text()();
  DateTimeColumn get createdAt => dateTime()();
  IntColumn get photos => integer().withDefault(const Constant(0))();
  // JSON, je Foto was abgeschnitten und geschwärzt ist
  TextColumn get cuts => text().withDefault(const Constant('[]'))();
  // JSON vom Server, leer, solange nichts gelesen ist
  TextColumn get answer => text().nullable()();
  // JSON {Bon-Name oder #Platz in answer: {id}, {name, household} oder {skip}}, was beim Prüfen schon gewählt ist
  TextColumn get picks => text().withDefault(const Constant('{}'))();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}
