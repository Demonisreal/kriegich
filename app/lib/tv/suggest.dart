import 'dart:async';
import 'dart:io' show Directory;
import 'dart:math';
import 'dart:typed_data' show Uint32List;

import '../data/cause.dart';
import '../data/db.dart' show WishRow;
import '../data/film_marks.dart' show FilmStand;
import '../src/rust/api/evening.dart' show TvMood;
import '../src/rust/api/suggest.dart';
import 'jellyfin.dart';
import 'seerr.dart';
import 'shelf.dart';
import 'shelf_store.dart';
import 'tv_net.dart';
import 'tv_title.dart';

// alles an Seerr für einen Tag, ohne den freien Platz
const _asks = 28;
const _found = 18;
const _foundForMood = 6;

// ein Vorschlag mit allem, was auf seiner Karte steht
class Find {
  const Find(this.film, {this.minutes, this.episodes, this.poster});

  factory Find.fromJson(Map<String, Object?> json) => Find(
    FilmFound(
      id: _idFrom(json['id']),
      name: must(json['name']),
      genres: Uint32List.fromList([...must<List<Object?>>(json['genres']).map(must<int>)]),
      released: must(json['released']),
      points: must<int>(json['points']),
      origins: [...must<List<Object?>>(json['origins']).map(_idFrom)],
      collection: maybe(json['collection']),
      age: maybe(json['age']),
    ),
    minutes: maybe(json['minutes']),
    episodes: maybe(json['episodes']),
    poster: maybe(json['poster']),
  );

  final FilmFound film;
  // bei Serien die Länge einer Folge
  final int? minutes;
  // in der ersten Staffel
  final int? episodes;
  // Pfad bei TMDB
  final String? poster;

  FilmId get id => film.id;

  WishHit get hit => WishHit(
    kind: id.series ? WishKind.tv : WishKind.movie,
    tmdbId: id.number,
    title: film.name,
    year: int.parse(film.released.substring(0, 4)),
  );

  Map<String, Object?> toJson() => {
    'id': _idJson(id),
    'name': film.name,
    'genres': film.genres,
    'released': film.released,
    'points': film.points,
    'origins': [...film.origins.map(_idJson)],
    'collection': ?film.collection,
    'age': ?film.age,
    'minutes': ?minutes,
    'episodes': ?episodes,
    'poster': ?poster,
  };
}

List<Object> _idJson(FilmId id) => [id.series, id.number];

FilmId _idFrom(Object? json) => switch (json) {
  [final bool series, final int number] => FilmId(series: series, number: number),
  _ => throw const FormatException('FilmId'),
};

// free in Byte, null heißt: nicht bekannt
typedef TvSpace = ({List<FilmSample> samples, int? free});

// whole false heißt: eine Abfrage scheiterte, beim nächsten Mal wird neu gemessen
typedef ServerSpace = ({TvSpace movies, TvSpace series, bool whole});

// was an einem Tag zusammenkam
class FindDay {
  const FindDay({
    required this.base,
    required this.userId,
    required this.day,
    required this.asked,
    required this.finds,
    required this.posters,
    this.moods = const {},
    this.later = const {},
    this.space,
  });

  factory FindDay.fromJson(Map<String, Object?> json) => FindDay(
    base: must(json['base']),
    userId: must(json['user']),
    day: maybe(json['day']),
    asked: DateTime.fromMillisecondsSinceEpoch(must(json['asked'])),
    finds: [for (final find in must<List<Object?>>(json['finds'])) Find.fromJson(must(find))],
    posters: must(json['posters']),
    moods: {...must<List<Object?>>(json['moods']).map(must<String>)},
    later: {...must<List<Object?>>(json['later']).map(_idFrom)},
    space: switch (json['space']) {
      null => null,
      final space => _spaceFrom(must(space)),
    },
  );

  // das Konto in Jellyfin, aus dessen Regal die Vorschläge kommen
  final String base;
  final String userId;
  // null heißt: Seerr antwortete nur halb, das gilt für keinen Tag
  final String? day;
  final DateTime asked;
  final List<Find> finds;
  // ob Seerr Plakate weitergibt
  final bool posters;
  // für diese Launen hat die App heute schon nachgefragt
  final Set<String> moods;
  // „Nicht jetzt“, morgen wieder möglich
  final Set<FilmId> later;
  final ServerSpace? space;

  bool belongsTo(TvShelf shelf) => base == shelf.base && userId == shelf.userId;

  FindDay _with({List<Find>? finds, bool? posters, Set<String>? moods, Set<FilmId>? later, ServerSpace? space}) =>
      FindDay(
        base: base,
        userId: userId,
        day: day,
        asked: asked,
        finds: finds ?? this.finds,
        posters: posters ?? this.posters,
        moods: moods ?? this.moods,
        later: later ?? this.later,
        space: space ?? this.space,
      );

  FindDay adding(TvMood mood, List<Find> more) => _with(finds: [...finds, ...more], moods: {...moods, mood.name});

  FindDay putOff(FilmId id) => _with(later: {...later, id});

  FindDay backAgain(FilmId id) => _with(later: later.difference({id}));

  FindDay measured(ServerSpace space) => _with(space: space);

  FindDay withPosters() => _with(posters: true);

  Map<String, Object?> toJson() => {
    'base': base,
    'user': userId,
    'day': ?day,
    'asked': asked.millisecondsSinceEpoch,
    'finds': finds,
    'posters': posters,
    'moods': [...moods],
    'later': [...later.map(_idJson)],
    if (space case (:final movies, :final series, whole: true))
      'space': {'movies': _spaceJson(movies), 'series': _spaceJson(series)},
  };
}

Map<String, Object?> _spaceJson(TvSpace space) => {
  'samples': [
    for (final FilmSample(:bytes, :minutes) in space.samples) [bytes, minutes],
  ],
  'free': ?space.free,
};

ServerSpace _spaceFrom(Map<String, Object?> json) {
  TvSpace one(Object? space) {
    final kept = must<Map<String, Object?>>(space);
    return (
      samples: [
        for (final sample in must<List<Object?>>(kept['samples']).map(must<List<Object?>>))
          FilmSample(bytes: must<int>(sample.first), minutes: must(sample.last)),
      ],
      free: maybe(kept['free']),
    );
  }

  return (movies: one(json['movies']), series: one(json['series']), whole: true);
}

class FindStore {
  FindStore(this._base);

  final Directory _base;
  Future<void> _writing = Future.value();

  String get _path => '${_base.path}/tv/vorschlaege.json';

  // null heißt: noch nie gefragt, für ein anderes Konto, zu alt oder kaputt
  Future<FindDay?> read(TvShelf shelf, DateTime now) async {
    final day = await readTvFile(_path, FindDay.fromJson);
    return day != null && day.belongsTo(shelf) && now.difference(day.asked) <= tvKept ? day : null;
  }

  // nacheinander, zwei zugleich schrieben in dieselbe Nebendatei
  Future<void> write(FindDay day) => _writing = _writing.then((_) => writeTvFile(_path, day));
}

FilmTaste tasteOf(List<TvTitle> titles, FilmStand stand, List<WishRow> wishes) => FilmTaste(
  own: [
    for (final title in titles)
      FilmOwned(
        title: title.facts,
        tmdb: title.tmdbId,
        collection: title.collectionId,
        favorite: title.favorite,
        watched: title.watched,
      ),
  ],
  judged: stand.judged,
  wished: [for (final row in wishes) FilmWished(id: wishedId(row), name: row.title)],
  never: stand.never,
);

// null heißt: nur ein getippter Titel
FilmId? wishedId(WishRow row) => switch (row) {
  WishRow(:final kind?, :final tmdbId?) => FilmId(series: kind == WishKind.tv.name, number: tmdbId),
  _ => null,
};

// zählt mit, und ein Fehler kostet nur die eine Abfrage
class _Round {
  _Round(this.stop, {this.strict = false});

  final Completer<void> stop;
  // auch eine halbe Antwort ist ein Fehler
  final bool strict;
  var asked = 0;
  var half = false;
  TvError? _fault;

  Future<T?> ask<T>(Future<T> Function(Future<void> stop) what) async {
    asked++;
    try {
      return await what(stop.future);
    } on TvError catch (e) {
      // abgemeldet oder im falschen Netz erklärt auch die übrigen Fehler
      if (_fault?.hitch != TvHitch.signedOut && _fault?.hitch != TvHitch.homeOnly) _fault = e;
      return null;
    }
  }

  // einzelne Lücken zählen nicht, zu einem bei TMDB gelöschten Titel kommt nie eine Antwort
  void check(List<Object?> answers) {
    final lost = answers.where((answer) => answer == null).length;
    if (lost == 0 || lost * 2 < answers.length) return;
    if (strict || lost == answers.length) throw _fault!;
    half = true;
  }
}

// null heißt abgebrochen; wirft TvError ohne Antwort, mit strict auch bei einer halben
Future<FindDay?> findFilms(
  SeerrClient seerr,
  SeerrAccess access,
  FilmTaste taste, {
  required TvShelf shelf,
  required String today,
  required DateTime now,
  required bool strict,
  required Completer<void> stop,
}) async {
  final round = _Round(stop, strict: strict);
  final origins = taste.origins(today: today);
  final posters = round.ask((stop) => seerr.hasPosters(stop: stop));
  final popular = Future.wait([
    for (final series in [false, true])
      round.ask(
        (stop) => seerr.discover(
          access,
          series: series,
          genres: taste.strongest(series: series, today: today),
          stop: stop,
        ),
      ),
  ]);
  final near = await Future.wait([for (final id in origins) round.ask((stop) => seerr.near(access, id, stop: stop))]);
  if (stop.isCompleted) return null;
  final hits = await Future.wait([
    for (final (at, id) in origins.indexed)
      near[at]?.isEmpty ?? false
          ? round.ask((stop) => seerr.near(access, id, similar: true, stop: stop))
          : Future.value(near[at]),
  ]);
  final lists = [
    for (final (at, id) in origins.indexed) (origin: id, hits: hits[at]),
    for (final hits in await popular) (origin: null, hits: hits),
  ];
  final hasPosters = await posters ?? false;
  if (stop.isCompleted) return null;
  round.check([for (final list in lists) list.hits]);
  final finds = await _detailed(
    seerr,
    access,
    taste,
    lists,
    round,
    count: min(_found, _asks - round.asked),
    today: today,
  );
  if (finds == null) return null;
  return FindDay(
    base: shelf.base,
    userId: shelf.userId,
    day: round.half ? null : today,
    asked: now,
    finds: finds,
    posters: hasPosters,
  );
}

// reichen die Vorschläge des Tages für eine Laune nicht
Future<List<Find>?> findForMood(
  SeerrClient seerr,
  SeerrAccess access,
  FilmTaste taste, {
  required TvMood mood,
  required bool series,
  required Set<FilmId> known,
  required String today,
  required Completer<void> stop,
}) async {
  final round = _Round(stop);
  final hits = await round.ask(
    (stop) => seerr.discover(
      access,
      series: series,
      genres: filmMoodGenres(mood: mood),
      stop: stop,
    ),
  );
  if (stop.isCompleted) return null;
  round.check([hits]);
  final fresh = [...hits!.where((hit) => !known.contains(hit.facts.id))];
  return _detailed(seerr, access, taste, [(origin: null, hits: fresh)], round, count: _foundForMood, today: today);
}

Future<List<Find>?> _detailed(
  SeerrClient seerr,
  SeerrAccess access,
  FilmTaste taste,
  List<({FilmId? origin, List<SeerrHit>? hits})> lists,
  _Round round, {
  required int count,
  required String today,
}) async {
  final posters = {
    for (final list in lists)
      for (final hit in list.hits ?? const <SeerrHit>[]) hit.facts.id: hit.poster,
  };
  final short = taste.shortlist(
    lists: [
      for (final (:origin, :hits) in lists)
        if (hits != null) FilmListing(origin: origin, hits: [for (final hit in hits) hit.facts]),
    ],
    count: count,
    today: today,
  );
  final details = await Future.wait([
    for (final film in short) round.ask((stop) => seerr.details(access, film.id, stop: stop)),
  ]);
  if (round.stop.isCompleted) return null;
  round.check(details);
  return [
    for (final (at, film) in short.indexed)
      Find(
        FilmFound(
          id: film.id,
          // „Entdecken“ nennt den Titel in der Sprache des Kontos
          name: details[at]?.title ?? film.name,
          genres: film.genres,
          released: film.released,
          points: film.points,
          origins: film.origins,
          collection: details[at]?.collection,
          age: details[at]?.age,
        ),
        minutes: details[at]?.minutes,
        episodes: details[at]?.episodes,
        poster: posters[film.id],
      ),
  ];
}

// fehlt davon etwas, fehlt auf der Seite nur der Satz dazu
Future<ServerSpace> askSpace(
  JellyfinClient jellyfin,
  TvAccess tv,
  SeerrClient seerr,
  SeerrAccess access, {
  required Completer<void> stop,
}) async {
  var whole = true;
  Future<T?> quiet<T>(Future<T?> asked) async {
    try {
      return await asked;
    } on TvError catch (e) {
      whole = false;
      if (!stop.isCompleted) logCause('Platz auf dem Server nicht geladen', e);
      return null;
    }
  }

  Future<TvSpace> one({required bool series}) async {
    final (samples, free) = await (
      quiet(jellyfin.sizes(tv, series: series, stop: stop.future)),
      quiet(seerr.freeSpace(access, series: series, stop: stop.future)),
    ).wait;
    return (samples: samples ?? const [], free: free);
  }

  final (movies, series) = await (one(series: false), one(series: true)).wait;
  return (movies: movies, series: series, whole: whole);
}
