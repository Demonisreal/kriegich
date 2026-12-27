import 'package:drift/drift.dart';

import '../src/rust/api/signs.dart' show SignKind;

// je gemessener Art höchstens ein lebendes Zeichen, eigene dürfen es mehrere sein
@TableIndex.sql("CREATE UNIQUE INDEX signs_live ON signs (kind) WHERE deleted_at IS NULL AND kind != 'own'")
class Signs extends Table {
  // bei own dieselbe ID wie der Eintrag in plan_items
  TextColumn get id => text()();
  TextColumn get kind => textEnum<SignKind>()();
  // nur bei own
  TextColumn get label => text().nullable()();
  // Minuten Schlaf, Stufe 1 bis 5 oder Angst 0 bis 10, sonst leer
  IntColumn get bound => integer().nullable()();
  IntColumn get days => integer()();
  TextColumn get fromDay => text()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// eine Zeile je gefragtem eigenem Zeichen, geschrieben beim Speichern des Abend-Checks
class SignDays extends Table {
  TextColumn get signId => text().references(Signs, #id)();
  TextColumn get day => text()();
  BoolColumn get yes => boolean()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {signId, day};
}

enum SignAnswer { plan, no }

// eine Zeile je Antwort auf den Hinweis, daraus folgt der Abstand bis zum nächsten
class SignNotes extends Table {
  TextColumn get id => text()();
  TextColumn get day => text()();
  // JSON-Liste der Zeichen-IDs
  TextColumn get signIds => text()();
  TextColumn get answer => textEnum<SignAnswer>()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// Historie statt eines Datums in Settings, damit vergangene Tage so bleiben, wie sie gezählt wurden
class SmallViews extends Table {
  TextColumn get id => text()();
  TextColumn get fromDay => text()();
  TextColumn get toDay => text()();
  // „Beenden“: Ansicht sofort weg, der angefangene Tag bleibt geschützt
  DateTimeColumn get endedAt => dateTime().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}
