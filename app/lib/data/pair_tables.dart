import 'package:drift/drift.dart';

// waiting: das „Ja“ der anderen Person fehlt noch
enum PairState { waiting, open, ended }

// Schlüssel und Marke liegen im gesicherten Speicher, nie hier
@DataClassName('PairRow')
class Pairs extends Table {
  TextColumn get id => text()();
  TextColumn get label => text()();
  // 1 lädt ein, 2 wurde eingeladen
  IntColumn get place => integer()();
  BoolColumn get sameHome => boolean().withDefault(const Constant(false))();
  // letzte Wahl „Gemeinsam“ über dem Eingabefeld
  BoolColumn get addShared => boolean().withDefault(const Constant(false))();
  // bis hierher geholt, gilt nur für dieses Handy
  IntColumn get cursor => integer().withDefault(const Constant(0))();
  TextColumn get state => textEnum<PairState>()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@TableIndex(name: 'pair_items_local', columns: {#localId})
@DataClassName('PairItemRow')
class PairItems extends Table {
  TextColumn get id => text()();
  TextColumn get pairId => text().references(Pairs, #id)();
  IntColumn get version => integer().withDefault(const Constant(0))();
  // letzter gemeinsamer Stand als JSON, leer heißt drüben gelöscht
  TextColumn get base => text().nullable()();
  // eigener Stand als JSON, leer heißt hier gelöscht
  TextColumn get mine => text().nullable()();
  // aus Shopping oder Tasks, darum ohne Verweis
  TextColumn get localId => text().nullable()();
  // Purchases.id des Kaufs, den der Haken der anderen Person hier angelegt hat
  TextColumn get theirBuy => text().nullable()();
  // sonst zählt ihr Haken als eigener Einkauf
  BoolColumn get theirTick => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}
