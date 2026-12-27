import 'dart:convert';
import 'dart:typed_data' show Uint32List;

import 'package:drift/drift.dart';

import '../src/rust/api/suggest.dart' show FilmId, FilmJudged, FilmVerdict;
import 'db.dart';
import 'money.dart' show Undo;

// was Mika zu Titeln gesagt hat, maxAge null heißt: alles
typedef FilmStand = ({List<FilmJudged> judged, List<int> never, int? maxAge});

const _notForMe = 0;

extension FilmVotes on AppDb {
  Future<FilmStand> filmStand() async {
    final prefs = await this.prefs();
    return (
      judged: [
        // das jüngste Urteil zuletzt, in Rust gilt bei zweien das letzte
        for (final mark in (await _marks()).reversed)
          FilmJudged(
            id: mark.tmdbId == null ? null : FilmId(series: mark.series, number: mark.tmdbId!),
            verdict: FilmVerdict.values[mark.mark],
            genres: Uint32List.fromList(_numbers(mark.genres)),
          ),
      ],
      never: switch (prefs.filmNever) {
        null => const <int>[],
        final json => _numbers(json),
      },
      maxAge: prefs.filmAge,
    );
  }

  Future<List<FilmMarkRow>> leftOutFilms() async => [
    for (final mark in await _marks())
      if (mark.mark == _notForMe) mark,
  ];

  Future<FilmMarkRow?> filmMarkOf({required bool series, int? tmdbId, String? itemId}) async =>
      (await _marks()).where((mark) => mark._isOf(series, tmdbId, itemId)).firstOrNull;

  Future<Undo> refuseFilm(String title, FilmId id, {int? year, List<int> genres = const []}) =>
      markFilm(title, series: id.series, tmdbId: id.number, year: year, genres: genres, mark: _notForMe);

  // mark wie in likedLabels; itemId findet den Titel wieder, falls er seine TMDB-Nummer erst später bekommt
  Future<Undo> markFilm(
    String title, {
    required bool series,
    int? tmdbId,
    String? itemId,
    int? year,
    List<int> genres = const [],
    required int mark,
  }) => transaction(() async {
    final before = [
      for (final old in await _marks())
        if (old._isOf(series, tmdbId, itemId)) old,
    ];
    final id = before.firstOrNull?.id ?? newId();
    await _setGone([for (final old in before.skip(1)) old.id], true);
    await into(filmMarks).insertOnConflictUpdate(
      FilmMarksCompanion.insert(
        id: id,
        kind: series ? 'tv' : 'movie',
        tmdbId: Value(tmdbId),
        itemId: Value(tmdbId == null ? itemId : null),
        title: title,
        year: Value(year),
        genres: Value(jsonEncode(genres)),
        mark: mark,
        updatedAt: DateTime.now(),
      ),
    );
    if (before.isEmpty) return () => _setGone([id], true);
    // toCompanion(false) wie bei keepWish, sonst blieben neue Felder stehen
    return () => batch(
      (b) => b.insertAllOnConflictUpdate(filmMarks, [
        for (final old in before) old.copyWith(updatedAt: DateTime.now()).toCompanion(false),
      ]),
    );
  });

  Future<Undo> dropFilmMark(String id) async {
    await _setGone([id], true);
    return () => _setGone([id], false);
  }

  Future<void> setFilmAge(int? age) => savePrefs(SettingsCompanion(filmAge: Value(age)));

  Future<void> setFilmNever(Set<int> genres) =>
      savePrefs(SettingsCompanion(filmNever: Value(genres.isEmpty ? null : jsonEncode([...genres]..sort()))));

  // die neuesten zuerst
  Future<List<FilmMarkRow>> _marks() =>
      (select(filmMarks)
            ..where((m) => m.deletedAt.isNull())
            ..orderBy([(m) => OrderingTerm.desc(m.updatedAt), (m) => OrderingTerm.desc(m.rowId)]))
          .get();

  Future<void> _setGone(List<String> ids, bool gone) {
    final now = DateTime.now();
    return (update(filmMarks)..where((m) => m.id.isIn(ids))).write(
      FilmMarksCompanion(deletedAt: Value(gone ? now : null), updatedAt: Value(now)),
    );
  }
}

List<int> _numbers(String json) => [for (final number in jsonDecode(json) as List) number as int];

extension FilmMarkKind on FilmMarkRow {
  bool get series => kind == 'tv';

  bool _isOf(bool series, int? tmdbId, String? itemId) =>
      this.series == series && ((tmdbId != null && this.tmdbId == tmdbId) || (itemId != null && this.itemId == itemId));
}
