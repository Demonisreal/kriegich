import 'package:drift/drift.dart';

// „Das läuft“; die Sammlung selbst steht nur in Jellyfin
@DataClassName('WatchedRow')
class Watched extends Table {
  TextColumn get id => text()();
  TextColumn get day => text()();
  TextColumn get title => text()();
  // Name der Serie, bei Filmen leer
  TextColumn get series => text().nullable()();
  // Kennung in Jellyfin
  TextColumn get itemId => text()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// „Film wünschen“; ohne sentAt nur gemerkt
@DataClassName('WishRow')
class Wishes extends Table {
  TextColumn get id => text()();
  TextColumn get title => text()();
  IntColumn get year => integer().nullable()();
  // leer, wenn ohne Netz nur der Titel gemerkt wurde
  IntColumn get tmdbId => integer().nullable()();
  // movie oder tv
  TextColumn get kind => text().nullable()();
  // JSON-Liste von Staffelnummern
  TextColumn get seasons => text().nullable()();
  DateTimeColumn get sentAt => dateTime().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// „Wie war’s?“ und „Nichts für mich“, je Titel eine lebende Zeile
@DataClassName('FilmMarkRow')
class FilmMarks extends Table {
  TextColumn get id => text()();
  // movie oder tv
  TextColumn get kind => text()();
  IntColumn get tmdbId => integer().nullable()();
  // Kennung in Jellyfin, nur ohne TMDB-Nummer
  TextColumn get itemId => text().nullable()();
  TextColumn get title => text()();
  IntColumn get year => integer().nullable()();
  // JSON-Liste der Nummern aus TMDB
  TextColumn get genres => text().withDefault(const Constant('[]'))();
  // 0 nichts für mich, 1 eher nicht, 2 ging so, 3 gern
  IntColumn get mark => integer()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}
