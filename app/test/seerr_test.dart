import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/io_client.dart';
import 'package:schritt/data/key.dart';
import 'package:schritt/tv/seerr.dart';
import 'package:schritt/tv/tv_net.dart';
import 'package:schritt/tv/tv_store.dart';

import 'keystore.dart';
import 'tv_server.dart';

const _api = '/api/v1';
const _sid = 'connect.sid=s%3Asitzung-7731.unterschrift%2Bab';
// so setzt express-session das Cookie
const _setSid = '$_sid; Path=/; Expires=Sun, 24 Jan 2027 10:00:00 GMT; HttpOnly; Secure; SameSite=Lax';

Map<String, Object?> _request(
  int id,
  String kind,
  int tmdbId, {
  int status = 1,
  int media = 2,
  int media4k = 1,
  bool is4k = false,
  Map<int, int> seasons = const {},
}) => {
  'id': id,
  'type': kind,
  'status': status,
  'is4k': is4k,
  'media': {'id': 90 + id, 'tmdbId': tmdbId, 'mediaType': kind, 'status': media, 'status4k': media4k},
  'seasons': [
    for (final MapEntry(key: number, value: status) in seasons.entries) {'seasonNumber': number, 'status': status},
  ],
  'requestedBy': {'id': 7, 'email': 'testperson@film.example'},
};

Matcher _fails(TvHitch hitch) => throwsA(isA<TvError>().having((e) => e.hitch, 'hitch', hitch));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late SecurityContext serverTls;
  late SecurityContext trusting;
  late TvServer server;

  setUpAll(() async {
    HttpOverrides.global = null;
    dir = await Directory.systemTemp.createTemp('seerr_test');
    (server: serverTls, client: trusting) = await madeTls(dir);
  });
  tearDownAll(() => dir.delete(recursive: true));

  setUp(() async {
    server = await TvServer.open(serverTls);
    server
      ..json('$_api/settings/public', {'initialized': true})
      ..json('$_api/auth/me', {'id': 7, 'email': 'testperson@film.example', 'permissions': 32});
  });
  tearDown(() => server.close());

  Uri base() => tvBase('localhost:${server.port}');
  SeerrAccess access([Uri? at]) => SeerrAccess(base: at ?? base(), cookie: _sid);
  SeerrClient client({Uri? at, Duration within = const Duration(seconds: 8), Duration pause = Duration.zero}) =>
      SeerrClient(
        at ?? base(),
        client: () => IOClient(HttpClient(context: trusting)),
        within: within,
        pause: pause,
      );

  void signsIn(String path) => server.answers['$_api/$path'] = (request) => request.response
    ..headers.add('set-cookie', 'andere=1; Path=/')
    ..headers.add('set-cookie', _setSid)
    ..write(jsonEncode({'id': 7}));

  // wie csurf: ohne passendes Paar aus Cookie und Kopfzeile kommt nichts durch
  void guarded() {
    for (final path in ['settings/public', 'auth/me']) {
      server.answers['$_api/$path'] = (request) => request.response
        ..headers.add('set-cookie', '_csrf=geheim-1; Path=/; HttpOnly; Secure; SameSite=Strict')
        ..headers.add('set-cookie', 'XSRF-TOKEN=marke%2F2; Path=/; Secure; SameSite=Strict')
        ..write(jsonEncode({'id': 7}));
    }
  }

  List<String> asked() => [for (final a in server.asked) '${a.method} ${a.uri.path.replaceFirst('$_api/', '')}'];

  group('Quick Connect', () {
    const quick = QuickCode(code: '482913', secret: 'ab12cd34');
    final never = Completer<void>().future;

    test('Zahl holen, warten, anmelden; gemerkt wird nur das Cookie der Sitzung', () async {
      var polls = 0;
      server.json('$_api/auth/jellyfin/quickconnect/initiate', {'code': '482913', 'secret': 'ab12cd34'});
      server.answers['$_api/auth/jellyfin/quickconnect/check'] = (request) =>
          request.response.write(jsonEncode({'authenticated': ++polls == 2}));
      signsIn('auth/jellyfin/quickconnect/authenticate');

      final seerr = client();
      final code = await seerr.quickStart();
      expect((code.code, code.secret), ('482913', 'ab12cd34'));
      final got = (await seerr.quickWait(code, stop: never))!;
      expect((got.base, got.cookie), (base(), _sid));
      expect(asked(), [
        'GET settings/public',
        'POST auth/jellyfin/quickconnect/initiate',
        'GET auth/jellyfin/quickconnect/check',
        'GET auth/jellyfin/quickconnect/check',
        'GET settings/public',
        'POST auth/jellyfin/quickconnect/authenticate',
      ]);
      expect(server.asked[2].uri.queryParameters, {'secret': 'ab12cd34'});
      expect(jsonDecode(server.asked.last.body), {'secret': 'ab12cd34'});
      expect(server.asked.map((a) => a.cookie), everyElement(isNull));
    });

    test('ausgeschaltet oder kein Jellyfin dahinter: mit Passwort', () async {
      for (final status in [500, 403]) {
        server.json('$_api/auth/jellyfin/quickconnect/initiate', {'message': 'nein'}, status);
        await expectLater(client().quickStart(), _fails(TvHitch.quickOff), reason: '$status');
      }
    });

    test('403 schon auf die offene Abfrage: das falsche Netz, kein Passwort geht hinaus', () async {
      server.json('$_api/settings/public', '<html>Forbidden</html>', 403);
      await expectLater(client().quickStart(), _fails(TvHitch.homeOnly));
      await expectLater(client().login('testperson', 'pw'), _fails(TvHitch.homeOnly));
      expect(asked(), everyElement('GET settings/public'));
    });

    test('abgelaufen beim Nachfragen und beim Anmelden, unbekanntes Konto', () async {
      server.json('$_api/auth/jellyfin/quickconnect/check', {'message': 'weg'}, 404);
      await expectLater(client().quickWait(quick, stop: never), _fails(TvHitch.codeExpired));
      server.json('$_api/auth/jellyfin/quickconnect/check', {'authenticated': true});
      for (final (status, hitch) in [
        (400, TvHitch.codeExpired),
        (401, TvHitch.codeExpired),
        (404, TvHitch.codeExpired),
        (403, TvHitch.locked),
        (502, TvHitch.unreachable),
      ]) {
        server.json('$_api/auth/jellyfin/quickconnect/authenticate', {'message': 'nein'}, status);
        await expectLater(client().quickWait(quick, stop: never), _fails(hitch), reason: '$status');
      }
    });

    test('abgebrochen, während die Anmeldung läuft: gleich wieder abgemeldet', () async {
      final stop = Completer<void>();
      server
        ..json('$_api/auth/jellyfin/quickconnect/check', {'authenticated': true})
        ..json('$_api/auth/logout', {'status': 'ok'});
      server.answers['$_api/auth/jellyfin/quickconnect/authenticate'] = (request) async {
        stop.complete();
        await Future<void>.delayed(const Duration(milliseconds: 50));
        request.response
          ..headers.add('set-cookie', _setSid)
          ..write('{}');
      };
      expect(await client().quickWait(quick, stop: stop.future), isNull);
      expect((asked().last, server.asked.last.cookie), ('POST auth/logout', _sid));
    });
  });

  group('Passwort und Abmelden', () {
    test('mit Passwort, unter der Adresse mit Unterordner', () async {
      final home = tvBase('localhost:${server.port}/wunsch');
      server.json('/wunsch$_api/settings/public', {'initialized': true});
      server.answers['/wunsch$_api/auth/jellyfin'] = (request) => request.response
        ..headers.add('set-cookie', _setSid)
        ..write('{}');
      final got = await client(at: home).login('testperson', 'pw "ä"');
      expect((got.base, got.cookie), (home, _sid));
      expect(jsonDecode(server.asked.last.body), {'username': 'testperson', 'password': 'pw "ä"'});
    });

    test('falsch, gesperrt, ohne Cookie in der Antwort', () async {
      for (final (status, hitch) in [
        (401, TvHitch.wrongLogin),
        (403, TvHitch.locked),
        (500, TvHitch.unreachable),
        (200, TvHitch.unreachable),
      ]) {
        server.json('$_api/auth/jellyfin', {'message': 'nein'}, status);
        await expectLater(client().login('testperson', 'pw'), _fails(hitch), reason: '$status');
      }
    });

    test('das Passwort geht nicht hinaus, wenn dort etwas anderes antwortet', () async {
      for (final (body, status) in [('<html>Hotel</html>', 200), ('', 404), ('', 302)]) {
        server.json('$_api/settings/public', body, status);
        await expectLater(client().login('testperson', 'pw'), _fails(TvHitch.unreachable), reason: '$status');
      }
      expect(asked(), everyElement('GET settings/public'));
    });

    test('Abmelden, auch wenn die Sitzung schon abgelaufen ist', () async {
      server.json('$_api/auth/logout', {'status': 'ok'});
      await client().logout(access());
      expect((asked().last, server.asked.last.cookie), ('POST auth/logout', _sid));
      server.json('$_api/auth/me', {'error': 'nein'}, 403);
      await client().logout(access());
      expect(asked().skip(2), ['GET auth/me', 'GET settings/public']);
      server.json('$_api/auth/me', '', 503);
      await expectLater(client().logout(access()), _fails(TvHitch.unreachable));
    });
  });

  group('CSRF-Schutz', () {
    setUp(guarded);

    test('das Paar aus der Antwort davor geht mit, die Sitzung bleibt dabei', () async {
      server.json('$_api/request', _request(1, 'movie', 603), 201);
      await client().wish(access(), WishKind.movie, 603);
      final post = server.asked.last;
      expect(post.cookie, '$_sid; _csrf=geheim-1; XSRF-TOKEN=marke%2F2');
      expect(post.guard, 'marke/2');
      expect(server.asked.first.guard, isNull);
    });

    test('auch beim Anmelden, gemerkt wird es nicht', () async {
      signsIn('auth/jellyfin');
      final got = await client().login('testperson', 'pw');
      expect(server.asked.last.guard, 'marke/2');
      expect(got.cookie, _sid);
    });
  });

  group('Suche', () {
    test('Filme und Serien mit Jahr und Stand, Personen und Filmreihen fallen heraus', () async {
      server.json('$_api/search', {
        'page': 1,
        'results': [
          {'id': 1, 'mediaType': 'movie', 'title': 'Der leise Leuchtturm', 'releaseDate': '2019-03-02'},
          {'id': 2, 'mediaType': 'person', 'name': 'Mira Leuchtturm', 'knownFor': <Object>[]},
          {'id': 3, 'mediaType': 'collection', 'title': 'Leuchtturm-Reihe'},
          {
            'id': 1,
            'mediaType': 'tv',
            'name': 'Die\n Deichwacht',
            'firstAirDate': '',
            'mediaInfo': {'status': 4},
          },
          {'id': 5, 'mediaType': 'tv', 'name': null, 'originalName': 'Lighthouse', 'firstAirDate': null},
          {'id': 6, 'mediaType': 'movie', 'title': ''},
        ],
      });
      final hits = await client().search(access(), 'Leuchtturm');
      expect(
        [for (final h in hits) (h.kind, h.tmdbId, h.title, h.year, h.stand)],
        [
          (WishKind.movie, 1, 'Der leise Leuchtturm', 2019, WishStand.open),
          (WishKind.tv, 1, 'Die Deichwacht', null, WishStand.partly),
          (WishKind.tv, 5, 'Lighthouse', null, WishStand.open),
        ],
      );
      expect(hits.map((h) => h.key).toSet(), hasLength(3));
      final only = server.asked.single;
      expect(only.uri.queryParameters, {'query': 'Leuchtturm', 'page': '1', 'language': 'de'});
      expect((only.cookie, only.guard), (_sid, null));
    });

    test('jeder Stand', () async {
      for (final (status, stand) in [
        (1, WishStand.open),
        (2, WishStand.listed),
        (3, WishStand.listed),
        (4, WishStand.partly),
        (5, WishStand.there),
        (6, WishStand.blocked),
        (7, WishStand.open),
      ]) {
        server.json('$_api/search', {
          'results': [
            {
              'id': 1,
              'mediaType': 'movie',
              'title': 'Hafen',
              'mediaInfo': {'status': status},
            },
          ],
        });
        expect((await client().search(access(), 'Hafen')).single.stand, stand, reason: '$status');
      }
    });

    test('Leer- und Sonderzeichen so, wie die Prüfung in Seerr sie durchlässt', () async {
      server.json('$_api/search', {'results': <Object>[]});
      const words = "Wer's glaubt! (Teil 2) *neu* A+B & C/D? #1 ä";
      await client().search(access(), words);
      final raw = RegExp('query=([^&]*)').firstMatch(server.asked.single.uri.query)!.group(1)!;
      expect(raw, isNot(matches(RegExp(r"[:/?#\[\]@!$&'()*+,;=]"))));
      expect(server.asked.single.uri.queryParameters['query'], words);
    });
  });

  group('Staffeln', () {
    test('offen, gewünscht und da; Extras und leere Staffeln fehlen', () async {
      server.json('$_api/tv/42', {
        'id': 42,
        'name': 'Die Deichwacht',
        'seasons': [
          for (final (number, episodes) in [(0, 4), (1, 8), (2, 8), (3, 8), (4, 8), (5, 8), (6, 0)])
            {'seasonNumber': number, 'episodeCount': episodes},
        ],
        'mediaInfo': {
          'status': 4,
          'seasons': [
            {'seasonNumber': 1, 'status': 5},
            {'seasonNumber': 5, 'status': 7},
          ],
          'requests': [
            _request(1, 'tv', 42, status: 2, seasons: {2: 2}),
            _request(2, 'tv', 42, status: 3, seasons: {3: 3}),
            _request(3, 'tv', 42, status: 2, is4k: true, seasons: {4: 2}),
          ],
        },
      });
      expect(await client().seasons(access(), 42), [
        (number: 1, stand: WishStand.there),
        (number: 2, stand: WishStand.listed),
        (number: 3, stand: WishStand.open),
        (number: 4, stand: WishStand.open),
        (number: 5, stand: WishStand.open),
      ]);
    });

    test('noch nie gewünscht', () async {
      server.json('$_api/tv/42', {
        'id': 42,
        'seasons': [
          {'seasonNumber': 1, 'episodeCount': 6},
        ],
      });
      expect(await client().seasons(access(), 42), [(number: 1, stand: WishStand.open)]);
    });
  });

  group('Wünschen', () {
    test('Film und Serie', () async {
      server.json('$_api/request', _request(11, 'movie', 603), 201);
      final film = await client().wish(access(), WishKind.movie, 603);
      expect((film.id, film.kind, film.tmdbId, film.state), (11, WishKind.movie, 603, WishState.asked));
      expect(asked(), ['GET auth/me', 'POST request']);
      expect(jsonDecode(server.asked.last.body), {'mediaType': 'movie', 'mediaId': 603});

      server.json('$_api/request', _request(12, 'tv', 42, status: 2, media: 3, seasons: {2: 2, 1: 2}), 201);
      final series = await client().wish(access(), WishKind.tv, 42, seasons: [1, 2]);
      expect(series.state, WishState.coming);
      expect(series.seasons, [1, 2]);
      expect(jsonDecode(server.asked.last.body), {
        'mediaType': 'tv',
        'mediaId': 42,
        'seasons': [1, 2],
      });
    });

    test('202 klingt nach Erfolg, heißt aber: nichts mehr offen', () async {
      for (final status in [202, 409]) {
        server.json('$_api/request', {'message': 'No seasons available to request'}, status);
        await expectLater(
          client().wish(access(), WishKind.tv, 42, seasons: [1]),
          _fails(TvHitch.listed),
          reason: '$status',
        );
      }
    });

    test('ohne brauchbare Antwort auf den Wunsch bleibt offen, ob er ankam', () async {
      for (final (body, status) in [('', 502), ('<html>', 504), ('<html>', 201)]) {
        server.json('$_api/request', body, status);
        await expectLater(
          client().wish(access(), WishKind.movie, 603),
          _fails(TvHitch.unsure),
          reason: '$status $body',
        );
      }
      final hold = Completer<void>();
      server.answers['$_api/request'] = (_) => hold.future;
      final hasty = client(within: const Duration(milliseconds: 300));
      await expectLater(hasty.wish(access(), WishKind.movie, 603), _fails(TvHitch.unsure));
      hold.complete();
      // davor ging noch nichts hinaus
      server.json('$_api/auth/me', '', 502);
      await expectLater(client().wish(access(), WishKind.movie, 603), _fails(TvHitch.unreachable));
    });

    test('Grenze erreicht ist etwas anderes als abgemeldet', () async {
      server.json('$_api/request', {'message': 'Movie Quota exceeded.'}, 403);
      await expectLater(client().wish(access(), WishKind.movie, 603), _fails(TvHitch.refused));
      server.json('$_api/auth/me', {'error': 'nein'}, 403);
      server.asked.clear();
      await expectLater(client().wish(access(), WishKind.movie, 603), _fails(TvHitch.signedOut));
      expect(asked(), ['GET auth/me', 'GET settings/public']);
    });

    test('zurücknehmen; schon weg ist auch gut, freigegeben geht nicht mehr', () async {
      server.json('$_api/request/11', '', 204);
      await client().takeBack(access(), 11);
      expect(asked(), ['GET auth/me', 'DELETE request/11']);
      server.json('$_api/request/11', {'message': 'Request not found.'}, 404);
      await client().takeBack(access(), 11);
      server.json('$_api/request/11', {'message': 'nein'}, 401);
      await expectLater(client().takeBack(access(), 11), _fails(TvHitch.refused));
    });

    test('nur die eigenen, mit jedem Stand', () async {
      final kinds = [
        (_request(1, 'movie', 1), WishState.asked),
        (_request(2, 'movie', 2, status: 2, media: 3), WishState.coming),
        (_request(3, 'movie', 3, status: 2, media: 5), WishState.there),
        (_request(4, 'movie', 4, status: 3, media: 1), WishState.declined),
        (_request(5, 'movie', 5, status: 4, media: 3), WishState.failed),
        (_request(6, 'movie', 6, status: 5, media: 5), WishState.there),
        (_request(7, 'movie', 7, status: 5, media: 7), WishState.gone),
        (_request(8, 'movie', 8, status: 2, media: 5, media4k: 3, is4k: true), WishState.coming),
        (_request(9, 'tv', 9, status: 2, media: 4, seasons: {1: 5, 2: 2}), WishState.partly),
        // die andere Staffel gab es schon vorher
        (_request(10, 'tv', 10, status: 2, media: 4, seasons: {2: 2}), WishState.coming),
        (_request(11, 'tv', 11, status: 5, media: 4, seasons: {1: 5}), WishState.there),
      ];
      server.json('$_api/request', {
        'results': [for (final (json, _) in kinds) json],
      });
      expect([for (final w in await client().mine(access())) w.state], [for (final (_, state) in kinds) state]);
      expect(server.asked.last.uri.queryParameters, {'take': '20', 'skip': '0', 'sort': 'added', 'requestedBy': '7'});
    });

    test('was lädt: ein Staffelpaket zählt einmal, andere Staffeln und die andere Auflösung nicht', () async {
      Map<String, Object?> part(int season, String? pack, num size, num left) => {
        'size': size,
        'sizeLeft': left,
        'downloadId': pack,
        'episode': {'seasonNumber': season, 'episodeNumber': 1},
      };
      final series = _request(1, 'tv', 9, status: 2, media: 3, seasons: {2: 2});
      (series['media']! as Map)['downloadStatus'] = [
        part(2, 'paket', 9000, 3000),
        part(2, 'paket', 9000, 3000),
        part(1, 'davor', 5000, 5000),
        part(2, null, 700.5, 0),
        part(2, null, 300, 300),
      ];
      final sharp = _request(2, 'movie', 2, status: 2, media: 3, is4k: true);
      (sharp['media']! as Map)
        ..['downloadStatus'] = [
          {'size': 1, 'sizeLeft': 1, 'downloadId': 'klein'},
        ]
        ..['downloadStatus4k'] = [
          {'size': 80, 'sizeLeft': 20, 'downloadId': 'gross'},
        ];
      final waiting = _request(3, 'movie', 3, status: 2, media: 3);
      (waiting['media']! as Map)['downloadStatus'] = [
        {'size': 0, 'sizeLeft': 0, 'downloadId': 'leer'},
      ];
      server.json('$_api/request', {
        'results': [series, sharp, waiting, _request(4, 'movie', 4)],
      });
      expect(
        [for (final wished in await client().mine(access())) wished.load],
        [(size: 10001, left: 3300), (size: 80, left: 20), null, null],
      );
    });

    test('Titel zu einem Wunsch von anderswo', () async {
      server
        ..json('$_api/movie/603', {'id': 603, 'title': 'Hafen', 'releaseDate': '2001-01-01'})
        ..json('$_api/tv/42', {'id': 42, 'name': 'Die Deichwacht', 'firstAirDate': '2020-05-05'});
      final film = (await client().titleOf(access(), WishKind.movie, 603))!;
      final series = (await client().titleOf(access(), WishKind.tv, 42))!;
      expect((film.title, film.year, film.key), ('Hafen', 2001, 'movie-603'));
      expect((series.title, series.year, series.key), ('Die Deichwacht', 2020, 'tv-42'));
    });
  });

  group('Netz', () {
    test('403 überall: nur zu Hause, die Nachfrage geht einmal und ohne Cookie hinaus', () async {
      for (final path in ['search', 'movie/1', 'auth/me', 'settings/public']) {
        server.json('$_api/$path', '<html>Forbidden</html>', 403);
      }
      final seerr = client();
      await Future.wait([
        expectLater(seerr.search(access(), 'x'), _fails(TvHitch.homeOnly)),
        expectLater(seerr.titleOf(access(), WishKind.movie, 1), _fails(TvHitch.homeOnly)),
      ]);
      final open = server.asked.where((a) => a.uri.path == '$_api/settings/public');
      expect(open.single.cookie, isNull);
      await expectLater(seerr.wish(access(), WishKind.movie, 1), _fails(TvHitch.homeOnly));
      // abgemeldet ist er damit nicht
      await expectLater(seerr.logout(access()), _fails(TvHitch.homeOnly));
      expect(asked().where((line) => line.startsWith('POST')), isEmpty);
    });

    test('403, und die Nachfrage scheitert auch: nicht erreichbar statt abgelaufen', () async {
      server.json('$_api/search', '', 403);
      server.json('$_api/settings/public', '', 502);
      await expectLater(client().search(access(), 'x'), _fails(TvHitch.unreachable));
      final hold = Completer<void>();
      server.answers['$_api/settings/public'] = (_) => hold.future;
      await expectLater(
        client(within: const Duration(milliseconds: 300)).search(access(), 'x'),
        _fails(TvHitch.unreachable),
      );
      hold.complete();
    });

    test('abgelaufen: 403 mit altem Cookie, 401 ohne', () async {
      for (final status in [401, 403]) {
        for (final path in ['search', 'auth/me', 'tv/42']) {
          server.json('$_api/$path', {'error': 'nein'}, status);
        }
        await expectLater(client().search(access(), 'x'), _fails(TvHitch.signedOut));
        await expectLater(client().mine(access()), _fails(TvHitch.signedOut));
        await expectLater(client().seasons(access(), 42), _fails(TvHitch.signedOut));
      }
    });

    test('kaputt, fremd, hängt: nicht erreichbar', () async {
      for (final (body, status) in [
        ('', 500),
        ('', 502),
        ('<html>Hotel</html>', 200),
        ('[]', 200),
        ('{}', 200), //
        ('{"results": [{"id": "x", "mediaType": "movie", "title": "Hafen"}]}', 200),
      ]) {
        server.json('$_api/search', body, status);
        await expectLater(client().search(access(), 'x'), _fails(TvHitch.unreachable), reason: '$status $body');
      }
      final hold = Completer<void>();
      server.answers['$_api/search'] = (_) => hold.future;
      final hasty = client(within: const Duration(milliseconds: 300));
      await expectLater(hasty.search(access(), 'x'), _fails(TvHitch.unreachable));
      hold.complete();
    });

    test('über 4 MB ist Schluss', () async {
      server.answers['$_api/search'] = (request) => request.response.add(Uint8List((4 << 20) + 1));
      await expectLater(client().search(access(), 'x'), _fails(TvHitch.unreachable));
    });

    test('Weiterleitungen und http bekommen weder Cookie noch Passwort', () async {
      final other = await TvServer.open(serverTls);
      final plain = await TvServer.open(null);
      addTearDown(other.close);
      addTearDown(plain.close);
      for (final to in ['https://127.0.0.1:${other.port}/', 'http://localhost:${plain.port}/']) {
        for (final status in [302, 307, 308]) {
          for (final path in ['search', 'request', 'auth/jellyfin']) {
            server.answers['$_api/$path'] = (request) => request.response
              ..statusCode = status
              ..headers.set('location', to);
          }
          await expectLater(client().search(access(), 'x'), _fails(TvHitch.unreachable));
          await expectLater(client().wish(access(), WishKind.movie, 1), _fails(TvHitch.unreachable));
          await expectLater(client().login('testperson', 'pw'), _fails(TvHitch.unreachable));
        }
      }
      final at = Uri.parse('http://localhost:${plain.port}/');
      await expectLater(client(at: at).login('testperson', 'pw'), _fails(TvHitch.unencrypted));
      await expectLater(client().search(access(at), 'x'), _fails(TvHitch.unencrypted));
      expect([...other.asked, ...plain.asked], isEmpty);
    });

    test('ein fremdes Zertifikat: das Cookie bleibt hier', () async {
      await expectLater(SeerrClient(base()).search(access(), 'x'), _fails(TvHitch.unreachable));
      expect(server.asked, isEmpty);
    });

    test('das Cookie geht nur an den Server, von dem es kam', () async {
      final other = await TvServer.open(serverTls);
      addTearDown(other.close);
      server.json('$_api/search', {'results': <Object>[]});
      await client(at: tvBase('localhost:${other.port}')).search(access(), 'x');
      expect(other.asked, isEmpty);
    });
  });

  group('Ablage', () {
    final keystore = Keystore();
    setUp(() {
      keystore.entries.clear();
      keystore.sealed.clear();
      keystore.plugIn();
    });
    tearDown(keystore.unplug);

    test('nur Adresse und Cookie, neben dem Eintrag von Jellyfin', () async {
      keystore.entries['tv'] = 'bleibt';
      expect(await readSeerrAccess(), isNull);
      await writeSeerrAccess(access());
      expect(jsonDecode(keystore.entries['seerr']!), {'base': '${base()}', 'cookie': _sid});
      expect((await readSeerrAccess())!.toJson(), access().toJson());
      server.json('$_api/auth/logout', {'status': 'ok'});
      expect(await leaveSeerr(client(), access()), isTrue);
      expect(keystore.entries, {'tv': 'bleibt'});
      await writeSeerrAccess(access());
      server.json('$_api/auth/logout', '', 500);
      expect(await leaveSeerr(client(), access()), isFalse);
      expect(keystore.entries, {'tv': 'bleibt'});
    });

    test('unlesbar ist nicht dasselbe wie nicht verbunden', () async {
      keystore.entries['seerr'] = '{"base": "https://film.example/"}';
      expect(await readSeerrAccess(), isNull);
      keystore.sealed.add('seerr');
      await expectLater(readSeerrAccess(), throwsA(isA<KeyUnreadable>()));
    });
  });

  test('weder Adresse noch Cookie, Passwort oder Titel im Log', () async {
    final said = <String>[];
    final before = debugPrint;
    debugPrint = (line, {wrapWidth}) => said.add('$line');
    addTearDown(() => debugPrint = before);
    await runZoned(() async {
      signsIn('auth/jellyfin');
      server.json('$_api/request', _request(1, 'movie', 603), 201);
      final got = await client().login('testperson', 'pw-geheim');
      final wished = await client().wish(access(), WishKind.movie, 603);
      debugPrint('$got $wished ${const WishHit(kind: WishKind.tv, tmdbId: 1, title: 'Der leise Leuchtturm')}');
      server.json('$_api/search', '{"Der leise Leuchtturm', 200);
      try {
        await client().search(access(), 'Leuchtturm');
        fail('das sollte scheitern');
      } on TvError catch (e) {
        debugPrint('$e');
      }
    }, zoneSpecification: ZoneSpecification(print: (_, _, _, line) => said.add(line)));
    expect(said, hasLength(2));
    for (final secret in ['localhost', 'sitzung', 'pw-geheim', 'testperson', 'Leuchtturm']) {
      expect(said.join('\n'), isNot(contains(secret)));
    }
  });
}
