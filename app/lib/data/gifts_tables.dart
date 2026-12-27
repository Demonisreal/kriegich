import 'package:drift/drift.dart';

import '../src/rust/api/gifts.dart';

@DataClassName('GiftPerson')
class GiftPeople extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  IntColumn get birthMonth => integer().nullable()();
  IntColumn get birthDay => integer().nullable()();
  IntColumn get birthYear => integer().nullable()();
  BoolColumn get christmas => boolean().withDefault(const Constant(false))();
  IntColumn get budgetCents => integer().nullable()();
  // „Nein danke“ gilt bis zu diesem Tag
  TextColumn get quietUntil => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

class Gifts extends Table {
  TextColumn get id => text()();
  // leer heißt eigener Wunsch
  TextColumn get personId => text().nullable().references(GiftPeople, #id)();
  TextColumn get what => text()();
  TextColumn get note => text().withDefault(const Constant(''))();
  IntColumn get cents => integer().nullable()();
  TextColumn get state => textEnum<GiftState>().withDefault(const Constant('idea'))();
  TextColumn get occasion => textEnum<GiftDay>().nullable()();
  // schon ab „Besorgt“; Tag des Anlasses, bei other der Tag des Tippens
  TextColumn get feastDay => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}
