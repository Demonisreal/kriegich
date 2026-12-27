import 'package:drift/drift.dart';

import '../src/rust/api/flyer.dart' show FlyerPer, FlyerTrust, FlyerWeekday;
import '../src/rust/api/food.dart' show FoodUnit;
import 'db.dart' show Groceries;

// ein eingelesener Prospekt, bleibt auf dem Gerät und nur, bis er vorbei ist
class Flyers extends Table {
  TextColumn get id => text()();
  // leer, solange auf keinem Bild einer stand
  TextColumn get shop => text().nullable()();
  TextColumn get shopKey => text().nullable()();
  TextColumn get fromDay => text().nullable()();
  TextColumn get untilDay => text().nullable()();
  // „Stimmt so“, vorher steht nichts davon an der Liste
  DateTimeColumn get sureAt => dateTime().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('FlyerOfferRow')
class FlyerOffers extends Table {
  TextColumn get id => text()();
  TextColumn get flyerId => text().references(Flyers, #id)();
  TextColumn get raw => text()();
  TextColumn get brand => text().nullable()();
  TextColumn get name => text()();
  TextColumn get also => text().nullable()();
  IntColumn get cents => integer().nullable()();
  IntColumn get cardCents => integer().nullable()();
  IntColumn get forPacks => integer()();
  IntColumn get minPacks => integer()();
  TextColumn get per => textEnum<FlyerPer>()();
  RealColumn get size => real().nullable()();
  TextColumn get unit => textEnum<FoodUnit>().nullable()();
  TextColumn get trust => textEnum<FlyerTrust>()();
  // wie gedruckt, „12-31“ ohne Jahr
  TextColumn get fromDay => text().nullable()();
  TextColumn get untilDay => text().nullable()();
  TextColumn get fromWeekday => textEnum<FlyerWeekday>().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// Mikas Antwort auf „Ist ‚Gouda jung‘ für dich Käse?“, gilt in jedem Laden
class FlyerNames extends Table {
  TextColumn get id => text()();
  // Marke und Name
  TextColumn get nameKey => text()();
  TextColumn get groceryId => text().references(Groceries, #id)();
  BoolColumn get fits => boolean()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<Set<Column>> get uniqueKeys => [
    {nameKey, groceryId},
  ];
}
