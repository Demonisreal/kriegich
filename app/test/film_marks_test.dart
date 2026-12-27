import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/film_marks.dart';
import 'package:schritt/src/rust/api/suggest.dart';
import 'package:schritt/src/rust/frb_generated.dart';

import 'fakes.dart';

void main() {
  late AppDb db;
  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async => db = await bareDb());
  tearDown(() => db.close());

  const hafen = FilmId(series: false, number: 900001);

  Future<void> tick() => Future<void>.delayed(const Duration(milliseconds: 2));
  Future<List<(String, int)>> living() async => [
    for (final mark in await db.select(db.filmMarks).get())
      if (mark.deletedAt == null) (mark.title, mark.mark),
  ];

  test('Zahlen in der Tabelle und Urteile in Rust heißen dasselbe', () async {
    for (final (mark, verdict) in [
      (0, FilmVerdict.notForMe),
      (1, FilmVerdict.ratherNot),
      (2, FilmVerdict.soSo),
      (3, FilmVerdict.good),
    ]) {
      await db.markFilm('Hafen', series: false, tmdbId: 1, genres: [18], mark: mark);
      final judged = (await db.filmStand()).judged.single;
      expect((judged.verdict, judged.id), (verdict, const FilmId(series: false, number: 1)));
      expect(judged.genres, [18]);
    }
  });

  test('je Titel eine Zeile, „Rückgängig“ holt das alte Urteil zurück', () async {
    await db.markFilm('Hafen', series: false, tmdbId: 900001, year: 2019, mark: 3);
    final undo = await db.refuseFilm('Der stille Hafen', hafen);
    expect(await living(), [('Der stille Hafen', 0)]);
    await undo();
    final back = (await db.filmMarkOf(series: false, tmdbId: 900001))!;
    expect((back.title, back.mark, back.year), ('Hafen', 3, 2019));

    // dieselbe Nummer als Serie ist etwas anderes
    final other = await db.markFilm('Hafen, die Serie', series: true, tmdbId: 900001, mark: 1);
    expect(await living(), hasLength(2));
    await other();
    expect(await living(), [('Hafen', 3)]);
  });

  test('ohne TMDB-Nummer zählt die Kennung, später dieselbe Zeile mit Nummer', () async {
    await db.markFilm('Urlaub 2019', series: false, itemId: 'x9', genres: [18], mark: 3);
    expect((await db.filmStand()).judged.single.id, isNull);
    await db.markFilm('Urlaub 2019', series: false, tmdbId: 5, itemId: 'x9', mark: 2);
    final only = (await db.select(db.filmMarks).get()).single;
    expect((only.tmdbId, only.itemId, only.mark), (5, null, 2));
    expect(await db.filmMarkOf(series: false, tmdbId: 6, itemId: 'x8'), isNull);
  });

  test('zurücknehmen und „Doch wieder zeigen“ lassen nichts stehen', () async {
    await db.refuseFilm('Der stille Hafen', hafen);
    await tick();
    await db.refuseFilm('Leuchtturm Nord', const FilmId(series: true, number: 21));
    await db.markFilm('Arrival', series: false, tmdbId: 1, mark: 3);
    final left = await db.leftOutFilms();
    expect(
      [for (final mark in left) (mark.title, mark.series)],
      [('Leuchtturm Nord', true), ('Der stille Hafen', false)],
    );
    final undo = await db.dropFilmMark(left.last.id);
    expect(await db.leftOutFilms(), hasLength(1));
    await undo();
    expect(await db.leftOutFilms(), hasLength(2));
  });

  test('stehen nach dem Abgleich zwei Urteile da, gilt das jüngste', () async {
    final at = DateTime(2026, 12, 25, 20);
    for (final (id, mark, day) in [('neu', 0, at), ('alt', 3, at.subtract(const Duration(days: 1)))]) {
      await db
          .into(db.filmMarks)
          .insert(FilmMarksCompanion.insert(id: id, kind: 'movie', title: 'Hafen', mark: mark, updatedAt: day));
      await db.customStatement("UPDATE film_marks SET tmdb_id = 900001 WHERE id = '$id'");
    }
    expect((await db.filmStand()).judged.last.verdict, FilmVerdict.notForMe);
    await db.markFilm('Hafen', series: false, tmdbId: 900001, mark: 2);
    expect(await living(), [('Hafen', 2)]);
  });

  test('Altersfreigabe und „Nie vorschlagen“, leer heißt wieder alles', () async {
    expect((await db.filmStand()).maxAge, isNull);
    await db.setFilmAge(12);
    await db.setFilmNever({10768, 27, 10752});
    var stand = await db.filmStand();
    expect((stand.maxAge, '${stand.never}'), (12, '[27, 10752, 10768]'));
    await db.setFilmAge(null);
    await db.setFilmNever({});
    stand = await db.filmStand();
    expect((stand.maxAge, stand.never.length, (await db.prefs()).filmNever), (null, 0, null));
  });

  test('„Nichts für mich“ übersteht den Neustart', () async {
    final dir = await Directory.systemTemp.createTemp('film_marks_test');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/app.db');
    final key = 'ab' * 32;
    var kept = await AppDb.open(file, key);
    await kept.refuseFilm('Der stille Hafen', hafen, year: 2019, genres: [18]);
    await kept.close();
    kept = await AppDb.open(file, key);
    addTearDown(kept.close);
    final judged = (await kept.filmStand()).judged.single;
    expect((judged.id, judged.verdict), (hafen, FilmVerdict.notForMe));
    expect(judged.genres, [18]);
  });
}
