import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/io_client.dart';
import 'package:schritt/features/tv/tv.dart';
import 'package:schritt/src/rust/api/evening.dart';
import 'package:schritt/src/rust/api/shelf.dart' show ShelfWhat;
import 'package:schritt/src/rust/api/suggest.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/tv/jellyfin.dart';
import 'package:schritt/tv/seerr.dart';
import 'package:schritt/tv/shelf.dart';
import 'package:schritt/tv/suggest.dart';
import 'package:schritt/tv/tv_net.dart';
import 'package:schritt/tv/tv_title.dart';

import 'tv_server.dart';

const _api = '/api/v1';
const _today = '2026-12-25';
const _nobody = (judged: <FilmJudged>[], never: <int>[], maxAge: null);

Map<String, Object?> hit(int id, {bool series = false, String day = '2021-09-15', int? status, Object? genres}) => {
  'id': id,
  series ? 'name' : 'title': 'Treffer $id',
  series ? 'firstAirDate' : 'releaseDate': day,
  'genreIds': genres ?? [18],
  'voteAverage': 7.8,
  'voteCount': 4000,
  'posterPath': '/bild$id.jpg',
  if (status != null) 'mediaInfo': {'status': status},
};

Map<String, Object?> results(Iterable<Object?> hits) => {
  'page': 1,
  'results': [...hits],
};

TvTitle own(int n) => TvTitle.fromJellyfin({
  'Id': 'f$n',
  'Name': 'Eigener $n',
  'Type': 'Movie',
  'ProductionYear': 2000 + n,
  'Genres': ['Drama'],
  'ProviderIds': {'Tmdb': '$n'},
  'UserData': {'Played': true, 'IsFavorite': n == 1, 'LastPlayedDate': '2026-12-0${n}T20:00:00.0000000Z'},
});

Matcher fails(TvHitch hitch) => throwsA(isA<TvError>().having((e) => e.hitch, 'hitch', hitch));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late SecurityContext serverTls;
  late SecurityContext trusting;
  late TvServer server;
  final now = DateTime(2026, 12, 25, 20);

  setUpAll(() async {
    HttpOverrides.global = null;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    dir = await Directory.systemTemp.createTemp('suggest_test');
    (server: serverTls, client: trusting) = await madeTls(dir);
  });
  tearDownAll(() => dir.delete(recursive: true));

  // was gerade gleichzeitig offen ist und wie viel es höchstens war
  late int busy;
  late int most;

  void slow(String path, Object? body, [int status = 200]) => server.answers['$_api/$path'] = (request) async {
    busy++;
    most = busy > most ? busy : most;
    await Future<void>.delayed(const Duration(milliseconds: 15));
    busy--;
    request.response
      ..statusCode = status
      ..write(jsonEncode(body));
  };

  setUp(() async {
    busy = most = 0;
    server = await TvServer.open(serverTls);
    slow('settings/public', {'cacheImages': true});
    // jeder eigene Film hat zehn eigene Empfehlungen
    for (var n = 1; n <= 9; n++) {
      slow('movie/$n/recommendations', results([for (var k = 0; k < 10; k++) hit(n * 100 + k)]));
      for (var k = 0; k < 10; k++) {
        slow('movie/${n * 100 + k}', {'id': n * 100 + k, 'title': 'Film ${n * 100 + k}', 'runtime': 116});
      }
    }
    slow('discover/movies', results([hit(9001)]));
    slow('discover/tv', results([hit(9002, series: true)]));
    slow('movie/9001', {'id': 9001, 'title': 'Film 9001'});
    slow('tv/9002', {'id': 9002, 'name': 'Serie 9002'});
  });
  tearDown(() => server.close());

  Uri base() => tvBase('localhost:${server.port}');
  SeerrAccess access() => SeerrAccess(base: base(), cookie: 'connect.sid=sitzung-7731');
  SeerrClient client({Duration within = const Duration(seconds: 8)}) => SeerrClient(
    base(),
    client: () => IOClient(HttpClient(context: trusting)),
    within: within,
  );

  TvShelf shelf([int count = 9]) => TvShelf(
    base: 'https://film.example/',
    userId: 'nutzer-1',
    whole: now,
    asked: now,
    titles: [for (var n = 1; n <= count; n++) own(n)],
  );

  FilmTaste taste([int count = 9]) => tasteOf(shelf(count).titles, _nobody, const []);

  Future<FindDay?> find({SeerrClient? seerr, Completer<void>? stop, int count = 9, bool strict = true}) => findFilms(
    seerr ?? client(),
    access(),
    taste(count),
    shelf: shelf(count),
    today: _today,
    now: now,
    strict: strict,
    stop: stop ?? Completer(),
  );

  List<String> asked(String end) => [
    for (final a in server.asked)
      if (a.uri.path.endsWith(end)) a.uri.path.replaceFirst('$_api/', ''),
  ];

  group('Einsammeln', () {
    test('höchstens 28 Abfragen, nie mehr als vier zugleich, alle bei Seerr und mit Sitzung', () async {
      final seerr = client()..keepLine();
      final day = (await find(seerr: seerr))!;
      seerr.hangUp();
      expect(server.asked, hasLength(28));
      expect(most, 4);
      expect(server.lines, lessThanOrEqualTo(4));
      expect(asked('/recommendations'), hasLength(8));
      expect(asked('/similar'), isEmpty);
      expect(day.finds, hasLength(17));
      expect(day.posters, isTrue);
      expect(day.finds.first.minutes, 116);
      // der Titel aus den Einzelheiten ist der deutsche
      expect(day.finds.first.film.name, startsWith('Film '));
      expect(day.finds.first.poster, '/bild${day.finds.first.id.number}.jpg');
      expect(
        {
          for (final a in server.asked)
            if (!a.uri.path.endsWith('public')) a.cookie,
        },
        {'connect.sid=sitzung-7731'},
      );
    });

    test('Entdecken ohne language, mit den liebsten Genres', () async {
      await find();
      final discover = server.asked.where((a) => a.uri.path.contains('discover'));
      expect(discover, hasLength(2));
      for (final a in discover) {
        expect(a.uri.queryParameters, isNot(contains('language')));
      }
      // beide Anfragen laufen zugleich, die Reihenfolge ist offen
      expect(discover.firstWhere((a) => a.uri.path.endsWith('movies')).uri.queryParameters, {
        'page': '1',
        'sortBy': 'popularity.desc',
        'genre': '18',
        'voteCountGte': '100',
        'voteAverageGte': '6',
      });
    });

    test('empfiehlt Seerr zu einem Titel nichts, fragt die App nach ähnlichen und bleibt bei 28', () async {
      for (var n = 1; n <= 9; n++) {
        slow('movie/$n/recommendations', results(const []));
        slow('movie/$n/similar', results([for (var k = 0; k < 10; k++) hit(n * 100 + k)]));
      }
      final day = (await find())!;
      expect(asked('/similar'), hasLength(8));
      expect(server.asked, hasLength(28));
      expect(day.finds, hasLength(9));
    });

    test('ein Fehler kostet nur diese eine Abfrage', () async {
      final whole = (await find())!;
      final lost = whole.finds.first.id.number;
      slow('movie/$lost', {'message': 'kaputt'}, 500);
      slow('discover/tv', 'kein JSON-Objekt');
      slow('settings/public', '', 503);
      final day = (await find())!;
      expect(day.finds, hasLength(17));
      final bare = day.finds.firstWhere((find) => find.id.number == lost);
      expect((bare.film.name, bare.minutes, bare.film.age), ('Treffer $lost', null, null));
      expect(day.posters, isFalse);
    });

    test('kommt gar nichts, bleibt es ein Fehler, auch wenn der offene Stand antwortet', () async {
      server.answers.removeWhere((path, _) => !path.endsWith('public'));
      await expectLater(find(), fails(TvHitch.unreachable));
      for (final path in [for (var n = 1; n <= 9; n++) 'movie/$n/recommendations', 'discover/movies', 'discover/tv']) {
        slow(path, {'error': 'nein'}, 403);
      }
      await expectLater(find(), fails(TvHitch.signedOut));
    });

    test('fehlt die Hälfte der Listen, ist es ein Fehler oder gilt für keinen Tag', () async {
      await find();
      for (final path in asked('/recommendations').take(4)) {
        slow(path, {'message': 'kaputt'}, 500);
      }
      // vier von zehn sind noch ein ganzer Stand
      expect((await find())!.day, _today);
      slow('discover/tv', {'message': 'kaputt'}, 500);
      await expectLater(find(), fails(TvHitch.unreachable));
      final half = (await find(strict: false))!;
      expect(half.day, isNull);
      expect(half.finds, isNotEmpty);
    });

    test('reißt die Verbindung bei den Einzelheiten ab, gilt der Stand auch nicht', () async {
      var details = 0;
      for (final MapEntry(key: path, value: answer) in {...server.answers}.entries) {
        if (!RegExp(r'(movie|tv)/\d+$').hasMatch(path)) continue;
        server.answers[path] = (request) {
          if (++details <= 5) return answer(request);
          request.response.statusCode = 503;
        };
      }
      await expectLater(find(), fails(TvHitch.unreachable));
      details = 0;
      expect((await find(strict: false))!.day, isNull);
    });

    test('fehlen alle Einzelheiten, ist die Verbindung unterwegs abgerissen', () async {
      server.answers.removeWhere((path, _) => RegExp(r'(movie|tv)/\d+$').hasMatch(path));
      await expectLater(find(), fails(TvHitch.unreachable));
    });

    test('Abbruch: null und danach keine Abfrage mehr', () async {
      final stop = Completer<void>();
      final seerr = client()..keepLine();
      final before = server.answers['$_api/movie/1/recommendations']!;
      for (var n = 1; n <= 9; n++) {
        server.answers['$_api/movie/$n/recommendations'] = (request) {
          if (!stop.isCompleted) stop.complete();
          return before(request);
        };
      }
      expect(await find(seerr: seerr, stop: stop), isNull);
      // was beim Abbruch schon unterwegs war, kommt am Server noch an
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final then = server.asked.length;
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(server.asked, hasLength(then));
      expect(then, lessThan(9));
      seerr.hangUp();
    });

    test('eine Laune kostet höchstens sieben Abfragen und bringt nichts doppelt', () async {
      slow(
        'discover/movies',
        results([
          for (var n = 0; n < 12; n++) hit(9100 + n, genres: [35]),
        ]),
      );
      for (var n = 0; n < 12; n++) {
        slow('movie/${9100 + n}', {'id': 9100 + n, 'title': 'Lustig $n'});
      }
      final more = (await findForMood(
        client(),
        access(),
        taste(),
        mood: TvMood.funny,
        series: false,
        known: {const FilmId(series: false, number: 9100)},
        today: _today,
        stop: Completer(),
      ))!;
      expect(server.asked, hasLength(7));
      expect(more, hasLength(6));
      expect(more.map((find) => find.id.number), isNot(contains(9100)));
      expect(server.asked.first.uri.queryParameters['genre']!.split('|'), contains('35'));
    });

    test(
      'zwei Titel für eine Laune, einer scheitert dauerhaft: beide bleiben, scheitern alle, ist es ein Fehler',
      () async {
        Future<List<Find>?> funny() => findForMood(
          client(),
          access(),
          taste(),
          mood: TvMood.funny,
          series: false,
          known: const {},
          today: _today,
          stop: Completer(),
        );
        slow(
          'discover/movies',
          results([
            for (final n in [9201, 9202]) hit(n, genres: [35]),
          ]),
        );
        slow('movie/9201', {'id': 9201, 'title': 'Lustig'});
        slow('movie/9202', {'message': 'kaputt'}, 500);
        expect({for (final find in (await funny())!) find.film.name}, {'Lustig', 'Treffer 9202'});
        slow('movie/9201', {'message': 'kaputt'}, 500);
        await expectLater(funny(), fails(TvHitch.unreachable));
      },
    );
  });

  group('Seerr', () {
    const film = FilmId(series: false, number: 7);
    const serie = FilmId(series: true, number: 7);

    test('Einzelheiten zu Film und Serie, die strengere deutsche Freigabe zählt', () async {
      server.json('$_api/movie/7', {
        'id': 7,
        'title': 'Der stille Hafen',
        'runtime': 155,
        'collection': {'id': 77, 'name': 'Hafen'},
        'releases': {
          'results': [
            {
              'iso_3166_1': 'US',
              'release_dates': [
                {'certification': 'R'},
              ],
            },
            {
              'iso_3166_1': 'DE',
              'release_dates': [
                {'certification': ''},
                {'certification': '12'},
                {'certification': '16'},
              ],
            },
          ],
        },
      });
      expect(await client().details(access(), film), (
        title: 'Der stille Hafen',
        minutes: 155,
        age: 16,
        collection: 77,
        episodes: null,
      ));
      server.json('$_api/tv/7', {
        'id': 7,
        'name': 'Leuchtturm Nord',
        'episodeRunTime': [50, 48],
        'contentRatings': {
          'results': [
            {'iso_3166_1': 'DE', 'rating': '12'},
          ],
        },
        'seasons': [
          {'seasonNumber': 0, 'episodeCount': 3},
          {'seasonNumber': 1, 'episodeCount': 8},
        ],
      });
      expect(await client().details(access(), serie), (
        title: 'Leuchtturm Nord',
        minutes: 50,
        age: 12,
        collection: null,
        episodes: 8,
      ));
      server.json('$_api/tv/7', {'id': 7, 'name': 'Leuchtturm Nord', 'episodeRunTime': <int>[]});
      expect((await client().details(access(), serie)).minutes, isNull);
    });

    test('Treffer ohne Datum oder mit fremdem Plakatpfad bleiben heil', () async {
      server.json(
        '$_api/movie/7/recommendations',
        results([
          {...hit(1, day: ''), 'posterPath': 'https://anderswo.example/x.jpg'},
          {...hit(2, status: 5), 'posterPath': '/../../api/v1/auth/me'},
          {'id': 3, 'title': 'Nur ein Name'},
        ]),
      );
      final hits = await client().near(access(), film);
      expect(hits.map((h) => h.poster), [null, null, null]);
      expect(hits.map((h) => h.facts.released), [null, '2021-09-15', null]);
      expect(hits[1].facts.status, 5);
    });

    test('Plakate kommen über Seerr, nie von TMDB', () async {
      server.answers['/imageproxy/tmdb/t/p/w342/bild7.jpg'] = (request) => request.response.add([1, 2, 3]);
      expect(await client().poster(access(), '/bild7.jpg'), [1, 2, 3]);
      await expectLater(client().poster(access(), '/fehlt.jpg'), fails(TvHitch.unreachable));
    });

    test('freier Platz: der übliche Dienst, sein Ordner, ohne 4K', () async {
      Map<String, Object?> radarr(int id, {bool is4k = false, bool usual = false}) => {
        'id': id,
        'is4k': is4k,
        'isDefault': usual,
        'activeDirectory': '/filme',
      };
      server
        ..json('$_api/service/radarr', [radarr(0, is4k: true, usual: true), radarr(1), radarr(2, usual: true)])
        ..json('$_api/service/radarr/2', {
          'rootFolders': [
            {'id': 1, 'path': '/alt', 'freeSpace': 5},
            {'id': 2, 'path': '/filme', 'freeSpace': 410000000000},
          ],
        })
        ..json('$_api/service/sonarr', <Object?>[]);
      expect(await client().freeSpace(access(), series: false), 410000000000);
      expect(await client().freeSpace(access(), series: true), isNull);
      server.json('$_api/service/radarr', [radarr(0, is4k: true)]);
      expect(await client().freeSpace(access(), series: false), isNull);
    });
  });

  group('Platz', () {
    TvAccess tv() => TvAccess(base: base(), deviceId: 'geraet-1', userId: 'nutzer-1', token: 'schluessel-7731');
    JellyfinClient jellyfin() =>
        JellyfinClient(base(), 'geraet-1', client: () => IOClient(HttpClient(context: trusting)));

    test('Proben aus Jellyfin, Titel ohne Größe zählen nicht', () async {
      server.json('/Items', {
        'Items': [
          {
            'Id': 'a',
            'RunTimeTicks': 60000000000,
            'MediaSources': [
              {'Size': 7000000000},
              {'Size': 1},
            ],
          },
          {'Id': 'b', 'RunTimeTicks': 60000000000, 'MediaSources': <Object?>[]},
          {
            'Id': 'c',
            'MediaSources': [
              {'Size': 5},
            ],
          },
        ],
      });
      final samples = await jellyfin().sizes(tv(), series: true);
      expect(samples, [const FilmSample(bytes: 7000000000, minutes: 100)]);
      final query = server.asked.single.uri.queryParameters;
      expect((query['includeItemTypes'], query['limit'], query['fields']), ('Episode', '40', 'MediaSources'));
    });

    test('ohne Radarr, mit Fehler 500 und ohne Jellyfin fehlt nur dieser Teil', () async {
      server
        ..json('$_api/service/radarr', {'message': 'weg'}, 500)
        ..json('$_api/service/sonarr', [
          {'id': 3, 'is4k': false, 'isDefault': true, 'activeDirectory': '/serien'},
        ])
        ..json('$_api/service/sonarr/3', {
          'rootFolders': [
            {'path': '/serien', 'freeSpace': 120000000000},
          ],
        })
        ..json('/Items', '', 500);
      final space = await askSpace(jellyfin(), tv(), client(), access(), stop: Completer());
      expect((space.movies.free, space.series.free), (null, 120000000000));
      expect(space.movies.samples, isEmpty);
      expect(space.whole, isFalse);
    });
  });

  group('Merken für den Tag', () {
    late Directory own;
    setUp(() async => own = await dir.createTemp());

    Future<FindDay> day() async =>
        (await find())!.adding(TvMood.funny, const []).putOff(const FilmId(series: true, number: 9002)).measured((
          movies: (samples: const [FilmSample(bytes: 7000000000, minutes: 100)], free: 410000000000),
          series: (samples: const [], free: null),
          whole: true,
        ));

    test('kommt genauso wieder', () async {
      final kept = await day();
      await FindStore(own).write(kept);
      final back = (await FindStore(own).read(shelf(), now))!;
      expect(jsonEncode(back), jsonEncode(kept));
      expect((back.day, back.asked, back.moods.single, back.later.single.number), (_today, now, 'funny', 9002));
      final first = back.finds.first;
      expect(first.id, kept.finds.first.id);
      expect(first.film.origins, kept.finds.first.film.origins);
    });

    test('kaputt, von einem anderen Konto oder zu alt gilt als leer', () async {
      final store = FindStore(own);
      expect(await store.read(shelf(), now), isNull);
      await store.write(await day());
      final other = TvShelf(
        base: 'https://film.example/',
        userId: 'nutzer-2',
        whole: now,
        asked: now,
        titles: const [],
      );
      expect(await store.read(other, now), isNull);
      expect(await store.read(shelf(), now.add(const Duration(days: 181))), isNull);
      expect(await store.read(shelf(), now.add(const Duration(days: 180))), isNotNull);
      File('${own.path}/tv/vorschlaege.json').writeAsStringSync('{"base": "https://film.exam');
      expect(await store.read(shelf(), now), isNull);
    });

    test('zwei Schreibzugriffe zugleich, der letzte gilt', () async {
      final store = FindStore(own);
      final first = await day();
      await Future.wait([store.write(first), store.write(first.backAgain(const FilmId(series: true, number: 9002)))]);
      expect((await store.read(shelf(), now))!.later, isEmpty);
    });
  });

  test('Favorit und zuletzt gesehen kommen aus Jellyfin und aus regal.json gleich an', () {
    final title = own(1);
    expect(title.favorite, isTrue);
    expect(title.watched, startsWith('2026-12-0'));
    final kept = TvTitle.fromJson(jsonDecode(jsonEncode(title)) as Map<String, Object?>);
    expect((kept.favorite, kept.watched), (title.favorite, title.watched));
    final pick = tasteOf([title], _nobody, const [])
        .choose(
          found: [
            Find(
              FilmFound(
                id: const FilmId(series: false, number: 50),
                name: 'Dune',
                genres: filmMoodGenres(mood: TvMood.tense),
                released: '2021-09-15',
                points: 50,
                origins: const [FilmId(series: false, number: 1)],
              ),
            ).film,
          ],
          ask: const FilmAsk(mood: TvMood.any, what: ShelfWhat.any),
          today: _today,
        )
        .single;
    expect(reasonWord(pick), 'Weil du „Eigener 1“ gern mochtest.');
  });
}
