import 'dart:convert';
import 'dart:io' show HttpStatus;
import 'dart:typed_data' show Uint8List;

import 'package:http/http.dart' as http;

import '../src/rust/api/suggest.dart' show FilmSample;
import 'tv_net.dart';
import 'tv_title.dart';

export 'tv_net.dart' show QuickCode, TvError, TvHitch;

// Klasse statt Record, dessen toString nennte Adresse und Schlüssel
class TvAccess {
  const TvAccess({required this.base, required this.deviceId, required this.userId, required this.token});

  factory TvAccess.fromJson(Object? json) => switch (json) {
    {
      'base': final String base,
      'device': final String deviceId,
      'user': final String userId,
      'token': final String token,
    } =>
      TvAccess(base: Uri.parse(base), deviceId: deviceId, userId: userId, token: token),
    _ => throw const FormatException('TvAccess'),
  };

  final Uri base;
  // bleibt beim Neuanmelden gleich, sonst stünde Kriegich in Jellyfin mehrmals unter den Geräten
  final String deviceId;
  final String userId;
  final String token;

  Map<String, Object?> toJson() => {'base': '$base', 'device': deviceId, 'user': userId, 'token': token};
}

class TvItem {
  const TvItem({
    required this.id,
    required this.title,
    this.series,
    this.seriesId,
    this.season,
    this.episode,
    this.runtimeTicks,
    this.positionTicks = 0,
    this.played = false,
    this.genres = const [],
    this.poster,
  });

  factory TvItem.fromJson(Map<String, Object?> json) {
    final id = must<String>(json['Id']);
    final seriesId = maybe<String>(json['SeriesId']);
    final seen = maybe<Map<String, Object?>>(json['UserData']) ?? const {};
    final own = maybe<String>(maybe<Map<String, Object?>>(json['ImageTags'])?['Primary']);
    final cover = maybe<String>(json['SeriesPrimaryImageTag']);
    return TvItem(
      id: id,
      title: maybe<String>(json['Name']) ?? '',
      series: maybe<String>(json['SeriesName']),
      seriesId: seriesId,
      season: maybe<int>(json['ParentIndexNumber']),
      episode: maybe<int>(json['IndexNumber']),
      runtimeTicks: maybe<int>(json['RunTimeTicks']),
      positionTicks: maybe<int>(seen['PlaybackPositionTicks']) ?? 0,
      played: maybe<bool>(seen['Played']) ?? false,
      genres: [...?maybe<List<Object?>>(json['Genres'])?.map(must<String>)],
      // das eigene Bild einer Folge ist nur eine Szene daraus
      poster: seriesId != null && cover != null
          ? (itemId: seriesId, tag: cover)
          : own == null
          ? null
          : (itemId: id, tag: own),
    );
  }

  final String id;
  final String title;
  final String? series;
  final String? seriesId;
  final int? season;
  final int? episode;
  // 10 000 000 sind eine Sekunde
  final int? runtimeTicks;
  final int positionTicks;
  final bool played;
  // bei Folgen meist leer, siehe seriesGenres
  final List<String> genres;
  final ({String itemId, String tag})? poster;
}

// die App am Handy meldet sich mit eigener deviceId, ein Fernseher ist sie trotzdem nicht
const _phoneApps = {'Jellyfin for Android', 'Jellyfin Android'};

// ein Gerät, auf dem Jellyfin gerade offen ist
class TvSet {
  const TvSet({required this.session, required this.name, required this.app, this.owner, this.busy = false});

  final String session;
  final String name;
  final String app;
  // null heißt: mit Mikas Konto angemeldet
  final String? owner;
  // dort läuft schon etwas
  final bool busy;
}

const tvPage = 200;
const _started = 50;
const _samples = 40;
const _shelfFields = 'Genres,ProviderIds,DateCreated,OriginalTitle,RecursiveItemCount';

// jeder Aufruf wirft TvError, sonst nichts
class JellyfinClient implements TvSignIn<TvAccess> {
  JellyfinClient(
    this._base,
    this._deviceId, {
    this._client = tvWeb,
    this._within = const Duration(seconds: 8),
    this._pause = const Duration(seconds: 3),
  });

  final Uri _base;
  final String _deviceId;
  final http.Client Function() _client;
  // für die ganze Anfrage, nicht je Schritt
  final Duration _within;
  // zwischen zwei Nachfragen, ob die Zahl schon eingetippt ist
  final Duration _pause;
  OpenLine? _line;
  Future<TvHitch?>? _knocking;

  // für eine Seite mit vielen Bildern, sonst bräuchte jedes einen neuen TLS-Aufbau; gilt bis hangUp
  void keepLine() => _line = OpenLine(_client());

  void hangUp() => _line?.hangUp();

  @override
  Future<QuickCode> quickStart() => _ask(
    'POST',
    'QuickConnect/Initiate',
    (json) => QuickCode(code: must(json['Code']), secret: must(json['Secret'])),
    // hier ist noch niemand angemeldet, 403 heißt: von diesem Netz aus kommt keiner hinein
    means: const {HttpStatus.unauthorized: TvHitch.quickOff, HttpStatus.forbidden: TvHitch.homeOnly},
  );

  @override
  Future<TvAccess?> quickWait(QuickCode quick, {required Future<void> stop}) => waitForCode(
    ready: (halt) => _quickReady(quick, halt),
    signIn: () => _signIn(
      'Users/AuthenticateWithQuickConnect',
      {'Secret': quick.secret},
      const {
        HttpStatus.badRequest: TvHitch.codeExpired,
        HttpStatus.unauthorized: TvHitch.codeExpired,
        HttpStatus.notFound: TvHitch.codeExpired,
      },
    ),
    logout: logout,
    pause: _pause,
    stop: stop,
  );

  Future<bool> _quickReady(QuickCode quick, Future<void> stop) => _ask(
    'GET',
    'QuickConnect/Connect',
    (json) => must(json['Authenticated']),
    query: {'secret': quick.secret},
    means: const {HttpStatus.notFound: TvHitch.codeExpired, HttpStatus.unauthorized: TvHitch.quickOff},
    stop: stop,
  );

  @override
  Future<TvAccess> login(String name, String password) => _signIn(
    'Users/AuthenticateByName',
    {'Username': name, 'Pw': password},
    const {HttpStatus.unauthorized: TvHitch.wrongLogin, HttpStatus.forbidden: TvHitch.locked},
  );

  Future<TvAccess> _signIn(String path, Map<String, Object?> body, Map<int, TvHitch> means) => _ask(
    'POST',
    path,
    (json) => TvAccess(
      base: _base,
      deviceId: _deviceId,
      userId: must(must<Map<String, Object?>>(json['User'])['Id']),
      token: must(json['AccessToken']),
    ),
    body: body,
    means: means,
  );

  @override
  Future<void> logout(TvAccess access) async {
    try {
      await _load('POST', 'Sessions/Logout', access: access);
    } on TvError catch (e) {
      // dann war es schon abgemeldet
      if (e.hitch != TvHitch.signedOut) rethrow;
    }
  }

  Future<List<TvItem>> resume(TvAccess access, {Future<void>? stop}) => _ask(
    'GET',
    'UserItems/Resume',
    _items,
    access: access,
    query: {
      'userId': access.userId,
      'includeItemTypes': 'Movie,Episode',
      'fields': 'Genres',
      'enableUserData': 'true',
      'limit': '$_started',
    },
    stop: stop,
  );

  Future<List<TvItem>> nextUp(TvAccess access, {Future<void>? stop}) => _ask(
    'GET',
    'Shows/NextUp',
    _items,
    access: access,
    query: {'userId': access.userId, 'enableUserData': 'true', 'limit': '$_started'},
    stop: stop,
  );

  Future<Map<String, List<String>>> seriesGenres(TvAccess access, Set<String> seriesIds, {Future<void>? stop}) async {
    // ohne ids käme die ganze Sammlung
    if (seriesIds.isEmpty) return const {};
    final series = await _ask(
      'GET',
      'Items',
      _items,
      access: access,
      query: {'userId': access.userId, 'ids': seriesIds.join(','), 'fields': 'Genres'},
      stop: stop,
    );
    return {for (final s in series) s.id: s.genres};
  }

  // next ist der Anfang der nächsten Seite, null nach der letzten
  Future<({List<TvItem> movies, int? next})> movies(TvAccess access, {int from = 0, Future<void>? stop}) => _ask(
    'GET',
    'Items',
    (json) {
      final movies = _items(json);
      return (movies: movies, next: _next(json, from, movies.length));
    },
    access: access,
    query: {
      'userId': access.userId,
      'recursive': 'true',
      'includeItemTypes': 'Movie',
      'fields': 'Genres',
      'enableUserData': 'true',
      // ohne feste Folge stünde ein Film auf zwei Seiten und ein anderer auf keiner
      'sortBy': 'SortName',
      'startIndex': '$from',
      'limit': '$tvPage',
    },
    stop: stop,
  );

  Future<({List<TvTitle> titles, int? next})> shelf(TvAccess access, {int from = 0, Future<void>? stop}) => _ask(
    'GET',
    'Items',
    (json) {
      final titles = _titles(json);
      return (titles: titles, next: _next(json, from, titles.length));
    },
    access: access,
    query: _shelfQuery(access, {'sortBy': 'SortName', 'startIndex': '$from', 'limit': '$tvPage'}),
    stop: stop,
  );

  // von jeder Serie diese Folge der ersten Staffel; ein älterer Server überliest number und schickt alle Folgen
  Future<({List<TvItem> episodes, int? next})> episodes(
    TvAccess access,
    int number, {
    int from = 0,
    Future<void>? stop,
  }) => _ask(
    'GET',
    'Items',
    (json) {
      final episodes = _items(json);
      return (episodes: episodes, next: _next(json, from, episodes.length));
    },
    access: access,
    query: {
      'userId': access.userId,
      'recursive': 'true',
      'includeItemTypes': 'Episode',
      'parentIndexNumber': '1',
      'indexNumber': '$number',
      'enableUserData': 'false',
      'enableImages': 'false',
      'sortBy': 'SortName',
      'startIndex': '$from',
      'limit': '$tvPage',
    },
    stop: stop,
  );

  Future<List<TvTitle>> newest(TvAccess access, {Future<void>? stop}) => _ask(
    'GET',
    'Items',
    _titles,
    access: access,
    query: _shelfQuery(access, {'sortBy': 'DateCreated', 'sortOrder': 'Descending', 'limit': '$_started'}),
    stop: stop,
  );

  Future<List<TvTitle>> titles(TvAccess access, Set<String> ids, {Future<void>? stop}) async {
    // ohne ids käme die ganze Sammlung
    if (ids.isEmpty) return const [];
    return _ask(
      'GET',
      'Items',
      _titles,
      access: access,
      query: _shelfQuery(access, {'ids': ids.join(',')}),
      stop: stop,
    );
  }

  Map<String, String> _shelfQuery(TvAccess access, Map<String, String> more) => {
    'userId': access.userId,
    'recursive': 'true',
    'includeItemTypes': 'Movie,Series',
    'fields': _shelfFields,
    'enableUserData': 'true',
    'enableImageTypes': 'Primary',
    'imageTypeLimit': '1',
    ...more,
  };

  // Filme und Folgen, das zuletzt Gesehene zuerst
  Future<List<TvItem>> lastSeen(TvAccess access, {Future<void>? stop}) => _ask(
    'GET',
    'Items',
    _items,
    access: access,
    query: {
      'userId': access.userId,
      'recursive': 'true',
      'includeItemTypes': 'Movie,Episode',
      'sortBy': 'DatePlayed',
      'sortOrder': 'Descending',
      'limit': '$_started',
    },
    stop: stop,
  );

  // die neuesten Filme oder Folgen, zum Schätzen der Größe
  Future<List<FilmSample>> sizes(TvAccess access, {required bool series, Future<void>? stop}) => _ask(
    'GET',
    'Items',
    (json) => [
      for (final item in must<List<Object?>>(json['Items']).map(must<Map<String, Object?>>))
        if ((item['RunTimeTicks'], maybe<List<Object?>>(item['MediaSources'])?.firstOrNull)
            case (final int ticks, {'Size': final int bytes}) when ticks > 0 && bytes > 0)
          FilmSample(bytes: bytes, minutes: minutesOf(ticks)),
    ],
    access: access,
    query: {
      'userId': access.userId,
      'recursive': 'true',
      'includeItemTypes': series ? 'Episode' : 'Movie',
      'fields': 'MediaSources',
      'enableUserData': 'false',
      'enableImages': 'false',
      'sortBy': 'DateCreated',
      'sortOrder': 'Descending',
      'limit': '$_samples',
    },
    stop: stop,
  );

  // null heißt: in Jellyfin gelöscht
  Future<({TvTitle title, String about})?> about(TvAccess access, String id, {Future<void>? stop}) => _ask(
    'GET',
    'Items',
    (json) {
      final found = must<List<Object?>>(json['Items']).firstOrNull;
      if (found == null) return null;
      final title = must<Map<String, Object?>>(found);
      return (title: TvTitle.fromJellyfin(title), about: maybe<String>(title['Overview'])?.trim() ?? '');
    },
    access: access,
    query: {'userId': access.userId, 'ids': id, 'fields': '$_shelfFields,Overview', 'enableUserData': 'true'},
    stop: stop,
  );

  // mit seriesId kommt auch bei nie Angefangenem die erste Folge; null nach der letzten
  Future<TvItem?> nextOf(TvAccess access, String seriesId, {Future<void>? stop}) async {
    final next = await _ask(
      'GET',
      'Shows/NextUp',
      _items,
      access: access,
      query: {'userId': access.userId, 'seriesId': seriesId, 'enableUserData': 'true', 'limit': '1'},
      stop: stop,
    );
    return next.firstOrNull;
  }

  // null heißt: in Jellyfin gelöscht
  Future<TvItem?> item(TvAccess access, String id, {Future<void>? stop}) async {
    final found = await _ask(
      'GET',
      'Items',
      _items,
      access: access,
      query: {'userId': access.userId, 'ids': id, 'enableUserData': 'true'},
      stop: stop,
    );
    return found.firstOrNull;
  }

  Future<List<TvSet>> tvSets(TvAccess access, {Future<void>? stop}) async {
    final bytes = await _load(
      'GET',
      'Sessions',
      access: access,
      query: {'controllableByUserId': access.userId},
      stop: stop,
    );
    return readTvJson(bytes, (List<Object?> json) => [for (final session in json) ?_tvSet(access, must(session))]);
  }

  static TvSet? _tvSet(TvAccess access, Map<String, Object?> json) {
    final id = maybe<String>(json['Id']);
    final app = oneLine(json['Client']);
    if (id == null ||
        json['SupportsRemoteControl'] != true ||
        !(maybe<List<Object?>>(json['PlayableMediaTypes']) ?? const []).contains('Video') ||
        json['DeviceId'] == access.deviceId ||
        _phoneApps.contains(app)) {
      return null;
    }
    final name = oneLine(json['DeviceName']);
    return TvSet(
      session: id,
      name: [name, app, 'Fernseher'].firstWhere((word) => word.isNotEmpty),
      app: app,
      owner: json['UserId'] == access.userId ? null : oneLine(json['UserName']),
      busy: json['NowPlayingItem'] != null,
    );
  }

  // ohne positionTicks finge auch ein angefangener Film von vorn an
  Future<void> playOn(TvAccess access, TvSet set, String itemId, {int positionTicks = 0, Future<void>? stop}) => _load(
    'POST',
    'Sessions/${Uri.encodeComponent(set.session)}/Playing',
    access: access,
    query: {'playCommand': 'PlayNow', 'itemIds': itemId, if (positionTicks > 0) 'startPositionTicks': '$positionTicks'},
    means: const {
      HttpStatus.notFound: TvHitch.noTv,
      HttpStatus.badRequest: TvHitch.refused,
      HttpStatus.forbidden: TvHitch.refused,
    },
    stop: stop,
  );

  // Bytes statt Adresse: Image.network folgte Weiterleitungen, auch auf http
  Future<Uint8List> poster(TvAccess access, ({String itemId, String tag}) poster, {Future<void>? stop}) => _load(
    'GET',
    'Items/${Uri.encodeComponent(poster.itemId)}/Images/Primary',
    access: access,
    query: {'tag': poster.tag, 'maxWidth': '320', 'quality': '80', 'format': 'Webp'},
    stop: stop,
  );

  static int? _next(Map<String, Object?> json, int from, int got) =>
      got > 0 && from + got < must<int>(json['TotalRecordCount']) ? from + got : null;

  static List<TvItem> _items(Map<String, Object?> json) => [
    for (final item in must<List<Object?>>(json['Items'])) TvItem.fromJson(must(item)),
  ];

  static List<TvTitle> _titles(Map<String, Object?> json) => [
    for (final title in must<List<Object?>>(json['Items'])) TvTitle.fromJellyfin(must(title)),
  ];

  Future<T> _ask<T>(
    String method,
    String path,
    T Function(Map<String, Object?> json) read, {
    TvAccess? access,
    Map<String, String>? query,
    Map<String, Object?>? body,
    Map<int, TvHitch> means = const {},
    Future<void>? stop,
  }) async {
    return readTvJson(
      await _load(method, path, access: access, query: query, body: body, means: means, stop: stop),
      read,
    );
  }

  Future<Uint8List> _load(
    String method,
    String path, {
    TvAccess? access,
    Map<String, String>? query,
    Map<String, Object?>? body,
    Map<int, TvHitch> means = const {},
    Future<void>? stop,
  }) async {
    // ein Schlüssel geht nur an den Server, von dem er kam
    final base = access?.base ?? _base;
    final url = base.resolveUri(Uri(path: path, queryParameters: query));
    final request = http.Request(method, url);
    request.headers['Authorization'] = _header(access);
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.bodyBytes = utf8.encode(jsonEncode(body));
    }
    final (:status, cookies: _, :bytes) = await sendTv(
      _line == null ? _client : () => _line!,
      request,
      _within,
      stop: stop,
    );
    if (status >= 200 && status < 300) return bytes;
    if (status == HttpStatus.forbidden && means[status] != TvHitch.homeOnly) {
      if (await _netFault(base) case final hitch?) throw TvError(hitch);
    }
    throw TvError(
      means[status] ?? (access != null && status == HttpStatus.unauthorized ? TvHitch.signedOut : TvHitch.unreachable),
    );
  }

  // null heißt: am Netz liegt es nicht; scheitern mehrere zugleich, reicht eine Nachfrage
  Future<TvHitch?> _netFault(Uri base) => _knocking ??= _knock(base).whenComplete(() => _knocking = null);

  Future<TvHitch?> _knock(Uri base) async {
    final request = http.Request('GET', base.resolve('System/Info/Public'));
    try {
      final reply = await sendTv(_line == null ? _client : () => _line!, request, _within);
      return switch (reply.status) {
        HttpStatus.ok => null,
        HttpStatus.forbidden => TvHitch.homeOnly,
        _ => TvHitch.unreachable,
      };
    } on TvError {
      return TvHitch.unreachable;
    }
  }

  String _header(TvAccess? access) => [
    'MediaBrowser Client="Kriegich"',
    'Device="Handy"',
    'DeviceId="${access?.deviceId ?? _deviceId}"',
    'Version="1.0.0"',
    if (access != null) 'Token="${access.token}"',
  ].join(', ');
}
