import 'package:drift/drift.dart';

// ein aufgenommener Weg, kommt nie in Export oder Abgleich; welche Straßen das waren, wird jedes Mal neu gerechnet
class Walks extends Table {
  TextColumn get id => text()();
  TextColumn get day => text()();
  DateTimeColumn get startedAt => dateTime()();
  // beim Speichern eingestellt; mit der heutigen lägen Wege nach einer Reise an anderen Kalendertagen
  TextColumn get zone => text().withDefault(const Constant('Europe/Berlin'))();
  // ausgedünnte Teillinien als JSON, geschrieben und gelesen in Rust
  TextColumn get line => text()();
  // unterwegs abgebrochen oder ein Punkt ließ sich nicht speichern
  BoolColumn get partial => boolean().withDefault(const Constant(false))();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}
