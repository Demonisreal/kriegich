import 'dart:async' show Completer;
import 'dart:convert';
import 'dart:io' show HttpStatus;
import 'dart:typed_data' show Uint32List, Uint8List;

import 'package:http/http.dart' as http;

import '../src/rust/api/suggest.dart' show FilmHit, FilmId;
import 'tv_net.dart';

// Klasse statt Record, dessen toString nennte Adresse und Cookie
class SeerrAccess {
  const SeerrAccess({required this.base, required this.cookie});

  factory SeerrAccess.fromJson(Object? json) => switch (json) {
    {'base': final String base, 'cookie': final String cookie} => SeerrAccess(base: Uri.parse(base), cookie: cookie),
    _ => throw const FormatException('SeerrAccess'),
  };

  final Uri base;
  // „connect.sid=…“, so wie Seerr es gesetzt hat
  final String cookie;

  Map<String, Object?> toJson() => {'base': '$base', 'cookie': cookie};
}

// die Namen stehen so in Wishes.kind und in Seerr
enum WishKind { movie, tv }

enum WishStand { open, listed, partly, there, blocked }

class WishHit {
  const WishHit({
    required this.kind,
    required this.tmdbId,
    required this.title,
    this.year,
    this.stand = WishStand.open,
  });

  final WishKind kind;
  final int tmdbId;
  final String title;
  final int? year;
  final WishStand stand;

  // Filme und Serien zählen bei TMDb getrennt
  String get key => '${kind.name}-$tmdbId';
}

typedef WishSeason = ({int number, WishStand stand});

enum WishState { asked, coming, partly, there, declined, failed, gone }

// was gerade lädt, in Byte
typedef WishLoad = ({int size, int left});

// ein Wunsch, wie er in Seerr steht; den Titel nennt Seerr dabei nicht
class Wished {
  const Wished({
    required this.id,
    required this.kind,
    required this.tmdbId,
    required this.state,
    this.seasons = const [],
    this.load,
  });

  final int id;
  final WishKind kind;
  final int tmdbId;
  final WishState state;
  final List<int> seasons;
  final WishLoad? load;

  String get key => '${kind.name}-$tmdbId';
}

// ein Treffer für „Passt zu dir“, poster ist der Pfad bei TMDB
typedef SeerrHit = ({FilmHit facts, String? poster});

// minutes und episodes gelten bei Serien für eine Folge und die erste Staffel, age ist die deutsche Freigabe
typedef SeerrDetails = ({String? title, int? minutes, int? age, int? collection, int? episodes});

const _minePage = 20;
const _atOnce = 4;

// jeder Aufruf wirft TvError, sonst nichts; Schnittstelle von Seerr 3.5.2
class SeerrClient implements TvSignIn<SeerrAccess> {
  SeerrClient(
    this._base, {
    this._client = tvWeb,
    this._within = const Duration(seconds: 8),
    this._pause = const Duration(seconds: 3),
  });

  final Uri _base;
  final http.Client Function() _client;
  final Duration _within;
  final Duration _pause;
  OpenLine? _line;
  Future<TvHitch?>? _knocking;
  final _waiting = <Completer<void>>[];
  var _busy = 0;

  // wie bei JellyfinClient
  void keepLine() => _line = OpenLine(_client());

  void hangUp() => _line?.hangUp();

  @override
  Future<QuickCode> quickStart() async {
    final reply = await _write(
      'POST',
      'auth/jellyfin/quickconnect/initiate',
      // 500 heißt meist: in Jellyfin ausgeschaltet, 403: dahinter steckt gar kein Jellyfin
      means: const {HttpStatus.internalServerError: TvHitch.quickOff, HttpStatus.forbidden: TvHitch.quickOff},
    );
    return readTvJson(
      reply.bytes,
      (Map<String, Object?> json) => QuickCode(code: must(json['code']), secret: must(json['secret'])),
    );
  }

  @override
  Future<SeerrAccess?> quickWait(QuickCode quick, {required Future<void> stop}) => waitForCode(
    ready: (halt) => _get(
      'auth/jellyfin/quickconnect/check',
      (json) => must(json['authenticated']),
      query: {'secret': quick.secret},
      means: const {HttpStatus.notFound: TvHitch.codeExpired, HttpStatus.unauthorized: TvHitch.quickOff},
      stop: halt,
    ),
    signIn: () => _signIn(
      'auth/jellyfin/quickconnect/authenticate',
      {'secret': quick.secret},
      const {
        HttpStatus.badRequest: TvHitch.codeExpired,
        HttpStatus.unauthorized: TvHitch.codeExpired,
        HttpStatus.notFound: TvHitch.codeExpired,
        HttpStatus.forbidden: TvHitch.locked,
      },
    ),
    logout: logout,
    pause: _pause,
    stop: stop,
  );

  @override
  Future<SeerrAccess> login(String name, String password) => _signIn(
    'auth/jellyfin',
    {'username': name, 'password': password},
    const {HttpStatus.unauthorized: TvHitch.wrongLogin, HttpStatus.forbidden: TvHitch.locked},
  );

  Future<SeerrAccess> _signIn(String path, Map<String, Object?> body, Map<int, TvHitch> means) async {
    final reply = await _write('POST', path, body: body, means: means);
    for (final cookie in reply.cookies) {
      if (_pair(cookie) case final pair? when pair.startsWith('connect.sid=')) {
        return SeerrAccess(base: _base, cookie: pair);
      }
    }
    throw const TvError(TvHitch.unreachable);
  }

  // meldet auch das Gerät ab, unter dem Seerr dieses Konto in Jellyfin führt
  @override
  Future<void> logout(SeerrAccess access) async {
    try {
      await _write('POST', 'auth/logout', access: access);
    } on TvError catch (e) {
      // dann war es schon abgemeldet
      if (e.hitch != TvHitch.signedOut) rethrow;
    }
  }

  Future<List<WishHit>> search(SeerrAccess access, String words, {Future<void>? stop}) => _get(
    'search',
    (json) => [for (final hit in must<List<Object?>>(json['results'])) ?_hit(must(hit))],
    access: access,
    query: {'query': words, 'page': '1', 'language': 'de'},
    stop: stop,
  );

  // Personen und Filmreihen lassen sich nicht wünschen
  static WishHit? _hit(Map<String, Object?> json) {
    final kind = WishKind.values.asNameMap()[json['mediaType']];
    return kind == null ? null : _titled(kind, json);
  }

  static WishHit? _titled(WishKind kind, Map<String, Object?> json) {
    final (name, original, date) = kind == WishKind.movie
        ? ('title', 'originalTitle', 'releaseDate')
        : ('name', 'originalName', 'firstAirDate');
    final title = [
      oneLine(json[name], most: 200),
      oneLine(json[original], most: 200),
    ].firstWhere((t) => t.isNotEmpty, orElse: () => '');
    if (title.isEmpty) return null;
    final day = maybe<String>(json[date]) ?? '';
    return WishHit(
      kind: kind,
      tmdbId: must(json['id']),
      title: title,
      year: day.length < 4 ? null : int.tryParse(day.substring(0, 4)),
      stand: _stand(maybe<Map<String, Object?>>(json['mediaInfo'])?['status']),
    );
  }

  // MediaStatus in Seerr; 1 unbekannt und 7 gelöscht lassen sich wünschen
  static WishStand _stand(Object? status) => switch (status) {
    2 || 3 => WishStand.listed,
    4 => WishStand.partly,
    5 => WishStand.there,
    6 => WishStand.blocked,
    _ => WishStand.open,
  };

  // Titel und Jahr zu einem Wunsch, der nicht von diesem Handy kam
  Future<WishHit?> titleOf(SeerrAccess access, WishKind kind, int tmdbId, {Future<void>? stop}) => _get(
    '${kind.name}/$tmdbId',
    (json) => _titled(kind, json),
    access: access,
    query: const {'language': 'de'},
    stop: stop,
  );

  // ohne Extras und ohne Staffeln, zu denen es noch keine Folge gibt; die ließe Seerr auch weg
  Future<List<WishSeason>> seasons(SeerrAccess access, int tmdbId, {Future<void>? stop}) => _get(
    'tv/$tmdbId',
    (json) {
      final media = maybe<Map<String, Object?>>(json['mediaInfo']) ?? const {};
      final stands = <int, WishStand>{};
      for (final request in _maps(media['requests'])) {
        final over = const {3, 5}.contains(request['status']);
        if (request['is4k'] == true || over) continue;
        for (final season in _maps(request['seasons'])) {
          stands[must(season['seasonNumber'])] = WishStand.listed;
        }
      }
      for (final season in _maps(media['seasons'])) {
        final stand = _stand(season['status']);
        if (stand != WishStand.open) stands[must(season['seasonNumber'])] = stand;
      }
      return [
        for (final season in _maps(json['seasons']))
          if ((season['seasonNumber'], season['episodeCount']) case (final int number, final int episodes)
              when number > 0 && episodes > 0)
            (number: number, stand: stands[number] ?? WishStand.open),
      ];
    },
    access: access,
    query: const {'language': 'de'},
    stop: stop,
  );

  static Iterable<Map<String, Object?>> _maps(Object? list) =>
      (maybe<List<Object?>>(list) ?? const []).map(must<Map<String, Object?>>);

  // similar findet auch zu Titeln etwas, zu denen TMDB nichts empfiehlt
  Future<List<SeerrHit>> near(SeerrAccess access, FilmId id, {bool similar = false, Future<void>? stop}) => _get(
    '${_pathOf(id)}/${similar ? 'similar' : 'recommendations'}',
    (json) => _filmHits(id.series, json),
    access: access,
    query: const {'page': '1', 'language': 'de'},
    stop: stop,
  );

  // language hieße hier Originalsprache und brächte nur deutsche Produktionen
  Future<List<SeerrHit>> discover(
    SeerrAccess access, {
    required bool series,
    required List<int> genres,
    Future<void>? stop,
  }) => _get(
    series ? 'discover/tv' : 'discover/movies',
    (json) => _filmHits(series, json),
    access: access,
    query: {
      'page': '1',
      'sortBy': 'popularity.desc',
      // | heißt eines davon, ein Komma hieße alle
      if (genres.isNotEmpty) 'genre': genres.join('|'),
      'voteCountGte': '100',
      'voteAverageGte': '6',
    },
    stop: stop,
  );

  static String _pathOf(FilmId id) => '${id.series ? 'tv' : 'movie'}/${id.number}';

  static List<SeerrHit> _filmHits(bool series, Map<String, Object?> json) => [
    for (final hit in _maps(must(json['results'])))
      if (_titled(series ? WishKind.tv : WishKind.movie, hit) case final titled?)
        (
          facts: FilmHit(
            id: FilmId(series: series, number: titled.tmdbId),
            name: titled.title,
            genres: Uint32List.fromList([...?maybe<List<Object?>>(hit['genreIds'])?.map(must<int>)]),
            rating: maybe<num>(hit['voteAverage'])?.toDouble() ?? 0,
            votes: maybe(hit['voteCount']) ?? 0,
            released: DateTime.tryParse(maybe(hit[series ? 'firstAirDate' : 'releaseDate']) ?? '')
                ?.toIso8601String()
                .substring(0, 10),
            adult: hit['adult'] == true,
            status: maybe(maybe<Map<String, Object?>>(hit['mediaInfo'])?['status']),
          ),
          poster: _posterPath(hit['posterPath']),
        ),
  ];

  static String? _posterPath(Object? path) => path is String && RegExp(r'^/[\w-]+\.\w+$').hasMatch(path) ? path : null;

  Future<SeerrDetails> details(SeerrAccess access, FilmId id, {Future<void>? stop}) => _get(
    _pathOf(id),
    (json) {
      final seasons = [..._maps(json['seasons'])];
      final minutes = id.series ? maybe<List<Object?>>(json['episodeRunTime'])?.firstOrNull : json['runtime'];
      return (
        title: _titled(id.series ? WishKind.tv : WishKind.movie, json)?.title,
        minutes: minutes is int && minutes > 0 ? minutes : null,
        age: id.series ? _ageOf(json['contentRatings']) : _ageOf(json['releases']),
        collection: maybe(maybe<Map<String, Object?>>(json['collection'])?['id']),
        episodes: maybe(seasons.where((season) => season['seasonNumber'] == 1).firstOrNull?['episodeCount']),
      );
    },
    access: access,
    query: const {'language': 'de'},
    stop: stop,
  );

  // Kino und Heimkino können sich unterscheiden, dann gilt die strengere
  static int? _ageOf(Object? releases) {
    final german = _maps(maybe<Map<String, Object?>>(releases)?['results'])
        .where((country) => country['iso_3166_1'] == 'DE')
        .firstOrNull;
    if (german == null) return null;
    final ages = [
      german['rating'],
      for (final release in _maps(german['release_dates'])) release['certification'],
    ].map((age) => age is String ? int.tryParse(age) : null).nonNulls;
    return ages.isEmpty ? null : ages.reduce((a, b) => a > b ? a : b);
  }

  // ohne „Bild-Caching“ gibt Seerr keine Plakate weiter
  Future<bool> hasPosters({Future<void>? stop}) =>
      _get('settings/public', (json) => json['cacheImages'] == true, stop: stop);

  // nie bei TMDB selbst, der Dienst sähe sonst Mikas Adresse
  Future<Uint8List> poster(SeerrAccess access, String path, {Future<void>? stop}) async {
    final url = access.base.resolve('imageproxy/tmdb/t/p/w342$path');
    final reply = await _queued(http.Request('GET', url)..headers['Cookie'] = access.cookie, stop);
    if (reply.status == HttpStatus.ok) return reply.bytes;
    throw const TvError(TvHitch.unreachable);
  }

  // freier Platz in Byte, wohin Seerr Filme oder Serien legt; Dienste für 4K zählen nicht
  Future<int?> freeSpace(SeerrAccess access, {required bool series, Future<void>? stop}) async {
    final service = series ? 'service/sonarr' : 'service/radarr';
    final listed = await _bytes(service, access: access, stop: stop);
    final servers = readTvJson(
      listed,
      (List<Object?> json) => [
        for (final server in _maps(json))
          if (server['is4k'] != true) server,
      ],
    );
    final server = servers.where((s) => s['isDefault'] == true).firstOrNull ?? servers.firstOrNull;
    if (server == null) return null;
    return _get(
      '$service/${server['id']}',
      (json) {
        final folders = [..._maps(json['rootFolders'])];
        final used = folders.where((f) => f['path'] == server['activeDirectory']).firstOrNull ?? folders.firstOrNull;
        return maybe<int>(used?['freeSpace']);
      },
      access: access,
      stop: stop,
    );
  }

  Future<Wished> wish(SeerrAccess access, WishKind kind, int tmdbId, {List<int> seasons = const []}) async {
    final reply = await _write(
      'POST',
      'request',
      access: access,
      body: {'mediaType': kind.name, 'mediaId': tmdbId, if (kind == WishKind.tv) 'seasons': seasons},
      means: const {HttpStatus.conflict: TvHitch.listed},
      lost: TvHitch.unsure,
    );
    // klingt nach Erfolg, heißt aber: keine dieser Staffeln ist noch offen
    if (reply.status == HttpStatus.accepted) throw const TvError(TvHitch.listed);
    try {
      final Wished wished = readTvJson(reply.bytes, _wished);
      return wished;
    } on TvError {
      throw const TvError(TvHitch.unsure);
    }
  }

  // Seerr nimmt nur eigene Wünsche zurück, die noch niemand freigegeben hat
  Future<void> takeBack(SeerrAccess access, int id) async {
    try {
      await _write('DELETE', 'request/$id', access: access, means: const {HttpStatus.notFound: TvHitch.gone});
    } on TvError catch (e) {
      if (e.hitch != TvHitch.gone) rethrow;
    }
  }

  // die letzten Wünsche; mit Verwaltungskonto kämen ohne requestedBy auch die der anderen
  Future<List<Wished>> mine(SeerrAccess access, {Future<void>? stop}) async {
    final me = await _get('auth/me', (json) => must<int>(json['id']), access: access, stop: stop);
    return _get(
      'request',
      (json) => [for (final request in _maps(json['results'])) _wished(request)],
      access: access,
      query: {'take': '$_minePage', 'skip': '0', 'sort': 'added', 'requestedBy': '$me'},
      stop: stop,
    );
  }

  static Wished _wished(Map<String, Object?> json) {
    final media = must<Map<String, Object?>>(json['media']);
    final seasons = [..._maps(json['seasons'])];
    final numbers = [for (final season in seasons) must<int>(season['seasonNumber'])]..sort();
    final big = json['is4k'] == true;
    return Wished(
      id: must(json['id']),
      kind: WishKind.values.asNameMap()[json['type']] ?? (throw const FormatException('type')),
      tmdbId: must(media['tmdbId']),
      seasons: numbers,
      load: _load(media[big ? 'downloadStatus4k' : 'downloadStatus'], numbers),
      state: switch ((json['status'], media[big ? 'status4k' : 'status'])) {
        (1, _) => WishState.asked,
        (3, _) => WishState.declined,
        (4, _) => WishState.failed,
        (5, 7) => WishState.gone,
        (5, _) || (_, 5) => WishState.there,
        _ => seasons.any((season) => season['status'] == 5) ? WishState.partly : WishState.coming,
      },
    );
  }

  // ein Staffelpaket steht einmal je Folge da, jedes Mal mit der Größe vom ganzen Paket
  static WishLoad? _load(Object? downloads, List<int> seasons) {
    final packs = <Object, ({num size, num left})>{};
    for (final part in _maps(downloads)) {
      final season = maybe<Map<String, Object?>>(part['episode'])?['seasonNumber'];
      if (seasons.isNotEmpty && season != null && !seasons.contains(season)) continue;
      packs[part['downloadId'] ?? part] = (size: maybe(part['size']) ?? 0, left: maybe(part['sizeLeft']) ?? 0);
    }
    final size = packs.values.fold<num>(0, (sum, pack) => sum + pack.size);
    if (size <= 0) return null;
    return (size: size.round(), left: packs.values.fold<num>(0, (sum, pack) => sum + pack.left).round());
  }

  Future<T> _get<T>(
    String path,
    T Function(Map<String, Object?> json) read, {
    SeerrAccess? access,
    Map<String, String>? query,
    Map<int, TvHitch> means = const {},
    Future<void>? stop,
  }) async => readTvJson(await _bytes(path, access: access, query: query, means: means, stop: stop), read);

  Future<Uint8List> _bytes(
    String path, {
    SeerrAccess? access,
    Map<String, String>? query,
    Map<int, TvHitch> means = const {},
    Future<void>? stop,
  }) async {
    final reply = await _send('GET', path, access: access, query: query, stop: stop);
    if (reply.status == HttpStatus.ok) return reply.bytes;
    throw TvError(means[reply.status] ?? await _refusal(access, reply.status) ?? TvHitch.unreachable);
  }

  // eine abgelaufene Sitzung beantwortet Seerr mit 403, ein fehlendes Cookie mit 401
  static bool _denied(int status) => status == HttpStatus.unauthorized || status == HttpStatus.forbidden;

  Future<TvHitch?> _refusal(SeerrAccess? access, int status) async {
    if (access == null || !_denied(status)) return null;
    if (status == HttpStatus.forbidden) {
      if (await _netFault(access.base) case final hitch?) return hitch;
    }
    return TvHitch.signedOut;
  }

  // wie bei JellyfinClient
  Future<TvHitch?> _netFault(Uri base) => _knocking ??= _knock(base).whenComplete(() => _knocking = null);

  Future<TvHitch?> _knock(Uri base) async {
    try {
      final reply = await _queued(http.Request('GET', base.resolve('api/v1/settings/public')), null);
      return switch (reply.status) {
        HttpStatus.ok => null,
        HttpStatus.forbidden => TvHitch.homeOnly,
        _ => TvHitch.unreachable,
      };
    } on TvError {
      return TvHitch.unreachable;
    }
  }

  // fragt erst nach: 403 hieße beim Schreiben sonst abgelaufen, verboten oder ohne CSRF-Schutz
  Future<TvReply> _write(
    String method,
    String path, {
    SeerrAccess? access,
    Map<String, Object?>? body,
    Map<int, TvHitch> means = const {},
    // wenn offen bleibt, ob Seerr es noch getan hat
    TvHitch lost = TvHitch.unreachable,
  }) async {
    final before = access == null ? 'settings/public' : 'auth/me';
    final first = await _send('GET', before, access: access);
    if (first.status != HttpStatus.ok) {
      // den offenen Stand gibt Seerr jedem, 403 kommt dort vom Server davor
      final closed = first.status == HttpStatus.forbidden ? TvHitch.homeOnly : TvHitch.unreachable;
      throw TvError(await _refusal(access, first.status) ?? closed);
    }
    // ein Passwort geht nur an etwas, das wie Seerr antwortet
    readTvJson(first.bytes, (Map<String, Object?> json) => json);
    final guard = [
      for (final cookie in first.cookies)
        if (_pair(cookie) case final pair? when pair.startsWith('_csrf=') || pair.startsWith('XSRF-TOKEN=')) pair,
    ];
    final TvReply reply;
    try {
      reply = await _send(method, path, access: access, body: body, guard: guard);
    } on TvError {
      throw TvError(lost);
    }
    if (reply.status >= 200 && reply.status < 300) return reply;
    throw TvError(
      means[reply.status] ??
          (access != null && _denied(reply.status)
              ? TvHitch.refused
              : reply.status >= 500
              ? lost
              : TvHitch.unreachable),
    );
  }

  // Name und Wert ohne Path, Expires und den Rest; leer heißt gelöscht
  static String? _pair(String cookie) {
    final pair = cookie.split(';').first.trim();
    return pair.endsWith('=') ? null : pair;
  }

  Future<TvReply> _send(
    String method,
    String path, {
    SeerrAccess? access,
    Map<String, String>? query,
    Map<String, Object?>? body,
    List<String> guard = const [],
    Future<void>? stop,
  }) {
    final words = query?.entries.map((q) => '${q.key}=${_escape(q.value)}').join('&');
    // ein Cookie geht nur an den Server, von dem es kam
    final url = (access?.base ?? _base).resolveUri(Uri(path: 'api/v1/$path', query: words));
    final request = http.Request(method, url);
    final cookies = [?access?.cookie, ...guard];
    if (cookies.isNotEmpty) request.headers['Cookie'] = cookies.join('; ');
    for (final pair in guard) {
      if (pair.startsWith('XSRF-TOKEN=')) request.headers['X-XSRF-TOKEN'] = _token(pair);
    }
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.bodyBytes = utf8.encode(jsonEncode(body));
    }
    return _queued(request, stop);
  }

  // die Zeitgrenze gilt erst ab dem Abschicken, nicht schon beim Warten
  Future<TvReply> _queued(http.Request request, Future<void>? stop) async {
    var stopped = false;
    stop?.whenComplete(() => stopped = true).ignore();
    if (_busy < _atOnce) {
      _busy++;
    } else {
      final turn = Completer<void>();
      _waiting.add(turn);
      await turn.future;
    }
    try {
      if (stopped) throw const TvError(TvHitch.unreachable);
      return await sendTv(_line == null ? _client : () => _line!, request, _within, stop: stop);
    } finally {
      _waiting.isEmpty ? _busy-- : _waiting.removeAt(0).complete();
    }
  }

  static String _token(String pair) {
    try {
      return Uri.decodeComponent(pair.substring('XSRF-TOKEN='.length));
    } on ArgumentError {
      throw const TvError(TvHitch.unreachable);
    }
  }

  // Seerr lehnt + als Leerzeichen und rohe !'()* mit 400 ab
  static String _escape(String text) =>
      Uri.encodeComponent(text)
          .replaceAllMapped(RegExp("[!'()*]"), (m) => '%${m[0]!.codeUnitAt(0).toRadixString(16).toUpperCase()}');
}
