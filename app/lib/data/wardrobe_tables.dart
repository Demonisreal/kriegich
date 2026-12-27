import 'package:drift/drift.dart';

import '../src/rust/api/wardrobe.dart' show Care, ClothAct, ClothPart, Tone;

@DataClassName('ClothRow')
class Clothes extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get part => textEnum<ClothPart>()();
  // 1 dünn bis 3 warm
  IntColumn get warmth => integer().withDefault(const Constant(2))();
  // so viele Tragetage bis zur Wäsche, 0 heißt nie von selbst
  IntColumn get wears => integer().withDefault(const Constant(1))();
  BoolColumn get rain => boolean().withDefault(const Constant(false))();
  // Zuhause=1, Alltag=2, Schick=4, Sport=8
  IntColumn get occasions => integer().withDefault(const Constant(3))();
  BoolColumn get many => boolean().withDefault(const Constant(false))();
  TextColumn get color => text().nullable()();
  TextColumn get tone => textEnum<Tone>().nullable()();
  TextColumn get care => textEnum<Care>().nullable()();
  // 1 sehr entspannt bis 5 sehr schick
  IntColumn get formal => integer().nullable()();
  // nur, was das Foto sagt
  BoolColumn get delicate => boolean().withDefault(const Constant(false))();
  // relativ zum App-Speicher: photos/clothes/<id>.jpg
  TextColumn get photo => text().nullable()();
  TextColumn get labelPhoto => text().nullable()();
  TextColumn get addedDay => text()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// was die KI zusammengestellt hat
@DataClassName('MatchRow')
class ClothMatches extends Table {
  TextColumn get id => text()();
  // JSON-Liste von Clothes.id
  TextColumn get pieces => text()();
  TextColumn get why => text()();
  // 1 bis 10, wie gut die Teile zusammen aussehen
  IntColumn get style => integer().nullable()();
  // „Passt nicht“, bleibt als Gegenbeispiel fürs nächste Mal
  BoolColumn get refused => boolean().withDefault(const Constant(false))();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// was schon mitging, auch wenn es in keiner Kombination vorkam
@DataClassName('AskedCloth')
class ClothesAsked extends Table {
  TextColumn get id => text().references(Clothes, #id)();
  DateTimeColumn get at => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

// ob etwas sauber ist, steht nirgends, das ergibt sich aus diesen Einträgen
@DataClassName('ClothEvent')
class ClothesLog extends Table {
  TextColumn get id => text()();
  TextColumn get clothId => text().references(Clothes, #id)();
  TextColumn get day => text()();
  DateTimeColumn get at => dateTime()();
  TextColumn get what => textEnum<ClothAct>()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}
