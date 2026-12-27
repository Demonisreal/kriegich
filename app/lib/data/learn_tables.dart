import 'package:drift/drift.dart';

class Topics extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  // höchstens eins zur Zeit
  BoolColumn get active => boolean()();
  // Schlüssel des mitgelieferten Pakets
  TextColumn get starter => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// „Morsel“ heißt schon die Klasse aus Rust
@DataClassName('MorselRow')
class Morsels extends Table {
  TextColumn get id => text()();
  TextColumn get topicId => text().references(Topics, #id)();
  IntColumn get position => integer()();
  TextColumn get title => text()();
  TextColumn get body => text()();
  TextColumn get short => text()();
  // JSON [{title, url}]
  TextColumn get sources => text()();
  TextColumn get readDay => text().nullable()();
  // „Stimmt nicht“
  BoolColumn get flagged => boolean().withDefault(const Constant(false))();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}
