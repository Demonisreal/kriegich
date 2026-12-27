import 'package:drift/drift.dart';

import '../src/rust/api/ideas.dart';

class Ideas extends Table {
  TextColumn get id => text()();
  TextColumn get title => text()();
  TextColumn get kind => textEnum<IdeaKind>()();
  // 1 bis 3
  IntColumn get energy => integer().withDefault(const Constant(2))();
  // 0 kurz, 1 ein bis zwei Stunden, 2 länger
  IntColumn get span => integer().withDefault(const Constant(1))();
  // 0 nichts, 1 wenig, 2 mehr
  IntColumn get cost => integer().withDefault(const Constant(0))();
  BoolColumn get dry => boolean().withDefault(const Constant(false))();
  BoolColumn get company => boolean().withDefault(const Constant(false))();
  BoolColumn get again => boolean().withDefault(const Constant(true))();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('IdeaDone')
class IdeaLog extends Table {
  TextColumn get id => text()();
  TextColumn get ideaId => text().references(Ideas, #id)();
  TextColumn get day => text()();
  // 1 eher nicht, 2 ging so, 3 gern
  IntColumn get liked => integer().nullable()();
  // beantwortet oder übersprungen
  BoolColumn get asked => boolean().withDefault(const Constant(false))();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}
