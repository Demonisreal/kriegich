import '../src/rust/api/shelf.dart' show ShelfTitle;
import 'tv_net.dart';

const _minute = 600000000;

// angefangene Minuten zählen ganz
int minutesOf(int ticks) => (ticks / _minute).ceil();

// ein Film oder eine Serie im Filmregal
class TvTitle {
  const TvTitle(
    this.facts, {
    this.age,
    this.runtimeTicks,
    this.positionTicks = 0,
    this.tmdbId,
    this.collectionId,
    this.cover,
    this.favorite = false,
    this.watched,
  });

  factory TvTitle.fromJellyfin(Map<String, Object?> json) {
    final seen = maybe<Map<String, Object?>>(json['UserData']) ?? const {};
    final ids = maybe<Map<String, Object?>>(json['ProviderIds']) ?? const {};
    final ticks = maybe<int>(json['RunTimeTicks']) ?? 0;
    final position = maybe<int>(seen['PlaybackPositionTicks']) ?? 0;
    final played = maybe<bool>(seen['Played']) ?? false;
    final episodes = maybe<int>(json['RecursiveItemCount']) ?? 0;
    final series = json['Type'] == 'Series';
    return TvTitle(
      ShelfTitle(
        id: must(json['Id']),
        series: series,
        name: maybe<String>(json['Name']) ?? '',
        original: maybe(json['OriginalTitle']),
        year: maybe(json['ProductionYear']),
        genres: [...?maybe<List<Object?>>(json['Genres'])?.map(must<String>)],
        minutes: ticks > 0 ? minutesOf(ticks) : null,
        rating: maybe<num>(json['CommunityRating'])?.toDouble(),
        added: DateTime.tryParse(maybe(json['DateCreated']) ?? '')?.toLocal().toIso8601String(),
        played: played,
        episodes: series ? episodes : 0,
        unseen: series ? maybe<int>(seen['UnplayedItemCount']) ?? (played ? 0 : episodes) : 0,
        // ob eine Folge angefangen ist, steht nur unter „Angefangenes“
        resumed: !series && position > 0,
      ),
      age: maybe(json['OfficialRating']),
      runtimeTicks: ticks > 0 ? ticks : null,
      positionTicks: position,
      tmdbId: int.tryParse(maybe(ids['Tmdb']) ?? ''),
      collectionId: int.tryParse(maybe(ids['TmdbCollection']) ?? ''),
      cover: maybe(maybe<Map<String, Object?>>(json['ImageTags'])?['Primary']),
      favorite: maybe(seen['IsFavorite']) ?? false,
      watched: DateTime.tryParse(maybe(seen['LastPlayedDate']) ?? '')?.toLocal().toIso8601String(),
    );
  }

  // aus regal.json
  factory TvTitle.fromJson(Map<String, Object?> json) => TvTitle(
    ShelfTitle(
      id: must(json['id']),
      series: must(json['series']),
      name: must(json['name']),
      original: maybe(json['original']),
      year: maybe(json['year']),
      genres: [...must<List<Object?>>(json['genres']).map(must<String>)],
      minutes: maybe(json['minutes']),
      rating: maybe<num>(json['rating'])?.toDouble(),
      added: maybe(json['added']),
      played: must(json['played']),
      episodes: must(json['episodes']),
      unseen: must(json['unseen']),
      resumed: must(json['resumed']),
    ),
    age: maybe(json['age']),
    runtimeTicks: maybe(json['ticks']),
    positionTicks: must(json['position']),
    tmdbId: maybe(json['tmdb']),
    collectionId: maybe(json['collection']),
    cover: maybe(json['cover']),
    favorite: maybe(json['favorite']) ?? false,
    watched: maybe(json['watched']),
  );

  final ShelfTitle facts;
  // Altersfreigabe, wie sie in Jellyfin steht
  final String? age;
  // 10 000 000 sind eine Sekunde
  final int? runtimeTicks;
  final int positionTicks;
  final int? tmdbId;
  // die Filmreihe bei TMDB
  final int? collectionId;
  // ändert sich mit dem Plakat
  final String? cover;
  final bool favorite;
  // zuletzt gesehen, Ortszeit; Serien nennt Jellyfin meist ohne
  final String? watched;

  String get id => facts.id;

  TvTitle begun(bool resumed) => _with(resumed: resumed);

  // bei Serien die Länge einer Folge
  TvTitle lasting(int minutes) => _with(minutes: minutes);

  TvTitle _with({bool? resumed, int? minutes}) => TvTitle(
    ShelfTitle(
      id: facts.id,
      series: facts.series,
      name: facts.name,
      original: facts.original,
      year: facts.year,
      genres: facts.genres,
      minutes: minutes ?? facts.minutes,
      rating: facts.rating,
      added: facts.added,
      played: facts.played,
      episodes: facts.episodes,
      unseen: facts.unseen,
      resumed: resumed ?? facts.resumed,
    ),
    age: age,
    runtimeTicks: runtimeTicks,
    positionTicks: positionTicks,
    tmdbId: tmdbId,
    collectionId: collectionId,
    cover: cover,
    favorite: favorite,
    watched: watched,
  );

  Map<String, Object?> toJson() => {
    'id': facts.id,
    'series': facts.series,
    'name': facts.name,
    'original': ?facts.original,
    'year': ?facts.year,
    'genres': facts.genres,
    'minutes': ?facts.minutes,
    'rating': ?facts.rating,
    'added': ?facts.added,
    'played': facts.played,
    'episodes': facts.episodes,
    'unseen': facts.unseen,
    'resumed': facts.resumed,
    'age': ?age,
    'ticks': ?runtimeTicks,
    'position': positionTicks,
    'tmdb': ?tmdbId,
    'collection': ?collectionId,
    'cover': ?cover,
    if (favorite) 'favorite': true,
    'watched': ?watched,
  };
}
