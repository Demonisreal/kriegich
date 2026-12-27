import 'package:drift/drift.dart';

import 'db.dart';

// welche Haushaltssache an welchem Tag dran sein soll; ob sie erledigt ist, sagen die Completions
class WeekItems extends Table {
  TextColumn get id => text()();
  TextColumn get day => text()();
  TextColumn get taskId => text().references(Tasks, #id)();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<Set<Column>> get uniqueKeys => [
    {day, taskId},
  ];
}
