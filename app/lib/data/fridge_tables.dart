import 'package:drift/drift.dart';

// was heute im Kühlschrank steht, höchstens eine Zeile und nur für einen Tag
@DataClassName('FridgeRoundRow')
class FridgeRounds extends Table {
  TextColumn get id => text()();
  TextColumn get day => text()();
  // JSON-Liste, siehe FridgeThing
  TextColumn get here => text()();
  // JSON-Liste der Ideen von Claude
  TextColumn get ideas => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}
