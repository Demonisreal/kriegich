import 'package:drift/drift.dart';

import '../src/rust/api/cabinet.dart' show CabinetKind;

enum CabinetPlace { bath, kitchen, bedroom, hall, fridge, bag, other }

// nicht im Export, nicht im Abgleich; auch Gelöschtes bleibt gesperrt, siehe hiddenCabinet
@DataClassName('CabinetRow')
class CabinetItems extends Table {
  // muss vorn stehen, _putJoined nimmt die erste Spalte als Schlüssel
  TextColumn get id => text()();
  TextColumn get kind => textEnum<CabinetKind>()();
  TextColumn get name => text()();
  TextColumn get place => textEnum<CabinetPlace>().nullable()();
  // nur bei other, dann nie leer
  TextColumn get placeName => text().withDefault(const Constant(''))();
  // Monat auf der Packung, JJJJ-MM
  TextColumn get expires => text().nullable()();
  // nur bei Verband und Geräten
  BoolColumn get missing => boolean().withDefault(const Constant(false))();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}
