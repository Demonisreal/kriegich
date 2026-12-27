import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/io_client.dart';
import 'package:schritt/data/key.dart';
import 'package:schritt/tv/jellyfin.dart';
import 'package:schritt/tv/tv_net.dart';
import 'package:schritt/tv/tv_store.dart';

import 'keystore.dart';
import 'tv_server.dart';

Map<String, Object?> film(String id, String name, {List<String> genres = const [], int? ticks, Object? seen}) => {
  'Id': id,
  'Name': name,
  'Type': 'Movie',
  'Genres': genres,
  'RunTimeTicks': ?ticks,
  'UserData': ?seen,
};

Map<String, Object?> page(List<Object?> items, [int? total]) => {
  'Items': items,
  'TotalRecordCount': total ?? items.length,
  'StartIndex': 0,
};

// eine Sitzung mit den Feldern, die Jellyfin 12.4 laut seiner Schnittstelle schickt
Map<String, Object?> tv(String id, String? name, {String app = 'Jellyfin for Android TV', String user = 'nutzer-1'}) =>
    {
      'Id': id,
      'UserId': user,
      'UserName': user == 'nutzer-1' ? 'Testperson' : 'Mitbewohner',
      'Client': app,
      'DeviceName': name,
      'DeviceId': 'geraet-$id',
      'PlayableMediaTypes': ['Video', 'Audio'],
      'SupportsMediaControl': true,
      'SupportsRemoteControl': true,
      'NowPlayingItem': null,
    };

const signedIn = {
  'User': {'Name': 'Testperson', 'Id': 'nutzer-1'},
  'AccessToken': 'schluessel-7731',
  'ServerId': 'server-1',
};

const plainHeader = 'MediaBrowser Client="Kriegich", Device="Handy", DeviceId="geraet-1", Version="1.0.0"';
const signedHeader = '$plainHeader, Token="schluessel-7731"';

Matcher fails(TvHitch hitch) => throwsA(isA<TvError>().having((e) => e.hitch, 'hitch', hitch));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late SecurityContext serverTls;
  late SecurityContext trusting;
  late TvServer server;

  setUpAll(() async {
    HttpOverrides.global = null;
    dir = await Directory.systemTemp.createTemp('jellyfin_test');
    (server: serverTls, client: trusting) = await madeTls(dir);
  });
  tearDownAll(() => dir.delete(recursive: true));

  setUp(() async => server = await TvServer.open(serverTls));
  tearDown(() => server.close());

  Uri base() => tvBase('localhost:${server.port}');
  TvAccess access([Uri? at]) =>
      TvAccess(base: at ?? base(), deviceId: 'geraet-1', userId: 'nutzer-1', token: 'schluessel-7731');
  JellyfinClient client({Uri? at, Duration within = const Duration(seconds: 8), Duration pause = Duration.zero}) =>
      JellyfinClient(
        at ?? base(),
        'geraet-1',
        client: () => IOClient(HttpClient(context: trusting)),
        within: within,
        pause: pause,
      );

  group('Adresse', () {
    test('ohne Schema gilt https, Unterordner und Anschluss bleiben, der Rest fällt weg', () {
      for (final (typed, base) in [
        ('film.example', 'https://film.example/'),
        (' https://film.example ', 'https://film.example/'),
        ('film.example:8920', 'https://film.example:8920/'),
        ('HTTPS://film.example/jellyfin', 'https://film.example/jellyfin/'),
        ('https://film.example/jellyfin/?a=1#b', 'https://film.example/jellyfin/'),
        ('[::1]:8920', 'https://[::1]:8920/'),
      ]) {
        expect('${tvBase(typed)}', base, reason: typed);
      }
    });

    test('http ist nicht verschlüsselt, anderes ist keine Adresse', () {
      for (final typed in ['http://film.example', 'HTTP://film.example:8096/']) {
        expect(() => tvBase(typed), fails(TvHitch.unencrypted), reason: typed);
      }
      for (final typed in ['', 'https://', 'ftp://film.example', 'https://ich:pw@film.example', 'film.example:x']) {
        expect(() => tvBase(typed), fails(TvHitch.unreachable), reason: typed);
      }
    });
  });

  group('Quick Connect', () {
    const quick = QuickCode(code: '482913', secret: 'geheimnis-1');
    final never = Completer<void>().future;

    test('Zahl holen, warten, anmelden', () async {
      var polls = 0;
      server
        ..json('/QuickConnect/Initiate', {'Authenticated': false, 'Code': '482913', 'Secret': 'geheimnis-1'})
        ..json('/Users/AuthenticateWithQuickConnect', signedIn);
      server.answers['/QuickConnect/Connect'] = (request) =>
          request.response.write(jsonEncode({'Authenticated': ++polls == 3}));

      final jellyfin = client();
      final code = await jellyfin.quickStart();
      expect((code.code, code.secret), ('482913', 'geheimnis-1'));
      final got = (await jellyfin.quickWait(code, stop: never))!;
      expect((got.base, got.deviceId, got.userId, got.token), (base(), 'geraet-1', 'nutzer-1', 'schluessel-7731'));
      expect(
        [for (final a in server.asked) '${a.method} ${a.uri}'],
        [
          'POST /QuickConnect/Initiate',
          for (var i = 0; i < 3; i++) 'GET /QuickConnect/Connect?secret=geheimnis-1',
          'POST /Users/AuthenticateWithQuickConnect',
        ],
      );
      expect(server.asked.map((a) => a.auth), everyElement(plainHeader));
      expect(jsonDecode(server.asked.last.body), {'Secret': 'geheimnis-1'});
    });

    test('in Jellyfin ausgeschaltet', () async {
      server.json('/QuickConnect/Initiate', {'title': 'Unauthorized'}, 401);
      await expectLater(client().quickStart(), fails(TvHitch.quickOff));
    });

    test('abgelaufen: beim Nachfragen und beim Anmelden', () async {
      await expectLater(client().quickWait(quick, stop: never), fails(TvHitch.codeExpired));
      server
        ..json('/QuickConnect/Connect', {'Authenticated': true})
        ..json('/Users/AuthenticateWithQuickConnect', '', 400);
      await expectLater(client().quickWait(quick, stop: never), fails(TvHitch.codeExpired));
    });

    test('ausgeschaltet, während die Zahl schon wartet', () async {
      server.json('/QuickConnect/Connect', '"Quick connect is disabled"', 401);
      await expectLater(client().quickWait(quick, stop: never), fails(TvHitch.quickOff));
    });

    test('abbrechen gilt sofort, in der Pause und mitten in der Nachfrage', () async {
      server.json('/QuickConnect/Connect', {'Authenticated': false});
      final stop = Completer<void>();
      final waiting = client(pause: const Duration(minutes: 5)).quickWait(quick, stop: stop.future);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      stop.complete();
      expect(await waiting.timeout(const Duration(seconds: 2)), isNull);

      final arrived = Completer<void>();
      final hold = Completer<void>();
      server.answers['/QuickConnect/Connect'] = (_) {
        arrived.complete();
        return hold.future;
      };
      final again = Completer<void>();
      final hanging = client().quickWait(quick, stop: again.future);
      await arrived.future;
      again.complete();
      expect(await hanging.timeout(const Duration(seconds: 2)), isNull);
      hold.complete();
      expect(server.asked.where((a) => a.method == 'POST'), isEmpty);
    });

    test('abgebrochen, während die Anmeldung läuft: gleich wieder abgemeldet', () async {
      final stop = Completer<void>();
      server
        ..json('/QuickConnect/Connect', {'Authenticated': true})
        ..json('/Sessions/Logout', '', 204);
      server.answers['/Users/AuthenticateWithQuickConnect'] = (request) async {
        stop.complete();
        await Future<void>.delayed(const Duration(milliseconds: 50));
        request.response.write(jsonEncode(signedIn));
      };
      expect(await client().quickWait(quick, stop: stop.future), isNull);
      expect((server.asked.last.uri.path, server.asked.last.auth), ('/Sessions/Logout', signedHeader));
    });

    test('kurz kein Netz: ein Fehler, danach gilt dieselbe Zahl weiter', () async {
      server.json('/QuickConnect/Connect', '', 503);
      await expectLater(client().quickWait(quick, stop: never), fails(TvHitch.unreachable));
      server
        ..json('/QuickConnect/Connect', {'Authenticated': true})
        ..json('/Users/AuthenticateWithQuickConnect', signedIn);
      expect(await client().quickWait(quick, stop: never), isNotNull);
    });
  });

  group('Passwort und Abmelden', () {
    test('mit Passwort', () async {
      server.json('/Users/AuthenticateByName', signedIn);
      final got = await client().login('testperson', 'pw "ä"');
      expect(got.token, 'schluessel-7731');
      expect((server.asked.single.method, server.asked.single.auth), ('POST', plainHeader));
      expect(jsonDecode(server.asked.single.body), {'Username': 'testperson', 'Pw': 'pw "ä"'});
    });

    test('falsches Passwort ist keine abgelaufene Anmeldung', () async {
      server.json('/Users/AuthenticateByName', '', 401);
      await expectLater(client().login('testperson', 'falsch'), fails(TvHitch.wrongLogin));
    });

    test('gesperrtes Konto', () async {
      server
        ..json('/Users/AuthenticateByName', 'Error processing request.', 403)
        ..json('/System/Info/Public', {'Id': 'server'});
      await expectLater(client().login('testperson', 'pw'), fails(TvHitch.locked));
    });

    test('Netz weg, während das Passwort getippt wurde: das liegt nicht am Konto', () async {
      server
        ..json('/Users/AuthenticateByName', '', 403)
        ..json('/System/Info/Public', '', 403);
      await expectLater(client().login('testperson', 'pw'), fails(TvHitch.homeOnly));
      server.json('/System/Info/Public', '', 502);
      await expectLater(client().login('testperson', 'pw'), fails(TvHitch.unreachable));
    });

    test('403 schon vor dem Anmelden: das falsche Netz, danach nicht', () async {
      server.json('/QuickConnect/Initiate', '<html>Forbidden</html>', 403);
      await expectLater(client().quickStart(), fails(TvHitch.homeOnly));
      server.json('/UserItems/Resume', '', 403);
      await expectLater(client().resume(access()), fails(TvHitch.unreachable));
    });

    test('ohne Schlüssel in der Antwort gilt sie nicht', () async {
      server.json('/Users/AuthenticateByName', {...signedIn, 'AccessToken': null});
      await expectLater(client().login('testperson', 'pw'), fails(TvHitch.unreachable));
    });

    test('Abmelden, auch wenn Jellyfin den Schlüssel schon nicht mehr kennt', () async {
      server.json('/Sessions/Logout', '', 204);
      await client().logout(access());
      expect((server.asked.single.method, server.asked.single.auth), ('POST', signedHeader));
      server.json('/Sessions/Logout', '', 401);
      await client().logout(access());
      server.json('/Sessions/Logout', '', 503);
      await expectLater(client().logout(access()), fails(TvHitch.unreachable));
    });
  });

  group('Sammlung', () {
    test('Angefangenes und nächste Folgen', () async {
      server
        ..json(
          '/UserItems/Resume',
          page([
            film(
              'f1',
              'Der leise Leuchtturm',
              genres: ['Drama'],
              ticks: 54000000000,
              seen: {'PlaybackPositionTicks': 12000000000, 'Played': false, 'Key': 'k'},
            )..['ImageTags'] = {'Primary': 'bild-1', 'Logo': 'x'},
          ]),
        )
        ..json(
          '/Shows/NextUp',
          page([
            {
              'Id': 'e4',
              'Name': 'Nebel über Kuhdorf',
              'Type': 'Episode',
              'SeriesId': 's1',
              'SeriesName': 'Die Deichwacht',
              'IndexNumber': 4,
              'RunTimeTicks': 25200000000,
              'ImageTags': {'Primary': 'szene'},
              'SeriesPrimaryImageTag': 'cover-1',
            },
            {'Id': 'e5', 'Name': null, 'RunTimeTicks': null, 'UserData': null, 'Genres': null, 'ImageTags': null},
          ]),
        );
      final [movie] = await client().resume(access());
      expect((movie.id, movie.title), ('f1', 'Der leise Leuchtturm'));
      expect(movie.genres, ['Drama']);
      expect((movie.runtimeTicks, movie.positionTicks, movie.played), (54000000000, 12000000000, false));
      expect((movie.series, movie.poster), (null, (itemId: 'f1', tag: 'bild-1')));

      final [episode, bare] = await client().nextUp(access());
      expect((episode.series, episode.seriesId, episode.episode), ('Die Deichwacht', 's1', 4));
      expect(episode.poster, (itemId: 's1', tag: 'cover-1'));
      expect((bare.title, bare.runtimeTicks, bare.positionTicks, bare.poster), ('', null, 0, null));
      expect(bare.genres, isEmpty);

      final [resume, next] = [for (final a in server.asked) a.uri.queryParameters];
      expect(resume, {
        'userId': 'nutzer-1',
        'includeItemTypes': 'Movie,Episode',
        'fields': 'Genres',
        'enableUserData': 'true',
        'limit': '50',
      });
      expect(next, {'userId': 'nutzer-1', 'enableUserData': 'true', 'limit': '50'});
      expect(server.asked.map((a) => a.auth), everyElement(signedHeader));
    });

    test('Antworten, wie Jellyfin 12.4 sie schickt', () async {
      const folge = {
        'Name': 'Flut',
        'Id': '79d44a693d078bb86232b461ac80a9eb',
        'ChannelId': null,
        'RunTimeTicks': 15200000000,
        'IndexNumber': 2,
        'ParentIndexNumber': 1,
        'Type': 'Episode',
        'UserData': {
          'PlayedPercentage': 39.473684210526315,
          'PlaybackPositionTicks': 6000000000,
          'LastPlayedDate': '2026-12-24T08:58:32.0684204Z',
          'Played': false,
        },
        'SeriesName': 'Die Deichwacht',
        'SeriesId': 'e38167e561c12434e11fe62d72fc9b5b',
        'PrimaryImageAspectRatio': 0.6666666666666666,
        'SeriesPrimaryImageTag': 'dc0cc973d23e7cd72bb0b713c1e46918',
        'ImageTags': <String, String>{},
        'BackdropImageTags': <String>[],
      };
      server
        ..json(
          '/UserItems/Resume',
          page([
            {...folge, 'Genres': <String>[], 'GenreItems': <Object>[]},
          ]),
        )
        // ohne fields fehlen die Genres ganz
        ..json('/Shows/NextUp', page([folge]));
      for (final [it] in [await client().resume(access()), await client().nextUp(access())]) {
        expect((it.title, it.series, it.episode), ('Flut', 'Die Deichwacht', 2));
        expect((it.runtimeTicks, it.positionTicks, it.played), (15200000000, 6000000000, false));
        expect(it.genres, isEmpty);
        expect(it.poster, (itemId: 'e38167e561c12434e11fe62d72fc9b5b', tag: 'dc0cc973d23e7cd72bb0b713c1e46918'));
      }
    });

    test('Genres der Serien; ohne Serien keine Anfrage', () async {
      server.json(
        '/Items',
        page([
          film('s1', 'Die Deichwacht', genres: ['Krimi', 'Drama']),
          film('s2', 'Kater Uwe'),
        ]),
      );
      expect(await client().seriesGenres(access(), {'s1', 's2'}), {
        's1': ['Krimi', 'Drama'],
        's2': <String>[],
      });
      expect(server.asked.single.uri.queryParameters, {'userId': 'nutzer-1', 'ids': 's1,s2', 'fields': 'Genres'});
      expect(await client().seriesGenres(access(), {}), isEmpty);
      expect(server.asked, hasLength(1));
    });

    test('Filme seitenweise bis zum letzten', () async {
      server.answers['/Items'] = (request) {
        final from = int.parse(request.uri.queryParameters['startIndex']!);
        final films = [for (var i = from; i < 5 && i < from + 2; i++) film('f$i', 'Film $i')];
        request.response.write(jsonEncode(page(films, 5)));
      };
      final seen = <String>[];
      int? from = 0;
      while (from != null) {
        final (:movies, :next) = await client().movies(access(), from: from);
        seen.addAll(movies.map((m) => m.id));
        from = next;
      }
      expect(seen, ['f0', 'f1', 'f2', 'f3', 'f4']);
      expect([for (final a in server.asked) a.uri.queryParameters['startIndex']], ['0', '2', '4']);
      expect(server.asked.first.uri.queryParameters, {
        'userId': 'nutzer-1',
        'recursive': 'true',
        'includeItemTypes': 'Movie',
        'fields': 'Genres',
        'enableUserData': 'true',
        'sortBy': 'SortName',
        'startIndex': '0',
        'limit': '200',
      });
    });

    test('leere Sammlung und eine leere Seite trotz höherer Zahl enden', () async {
      server.json('/Items', page([]));
      final (:movies, :next) = await client().movies(access());
      expect(movies, isEmpty);
      expect(next, isNull);
      server.json('/Items', page([], 7));
      expect((await client().movies(access(), from: 5)).next, isNull);
    });

    test('Bild mit Kopfzeile, unter der Adresse mit Unterordner', () async {
      server.answers['/tv/Items/s1/Images/Primary'] = (request) => request.response.add([0xff, 0xd8, 1, 2]);
      final home = tvBase('localhost:${server.port}/tv');
      final bytes = await client(at: home).poster(access(home), (itemId: 's1', tag: 'cover-1'));
      expect(bytes, [0xff, 0xd8, 1, 2]);
      final only = server.asked.single;
      expect(only.uri.queryParameters, {'tag': 'cover-1', 'maxWidth': '320', 'quality': '80', 'format': 'Webp'});
      expect(only.auth, signedHeader);
    });
  });

  group('Fernseher', () {
    Future<List<String>> names() async => [for (final set in await client().tvSets(access())) set.name];

    test('nur Geräte, die Filme zeigen und sich steuern lassen', () async {
      server.json('/Sessions', [
        tv('s1', 'Wohnzimmer'),
        {...tv('s2', 'Handy', app: 'Kriegich'), 'DeviceId': 'geraet-1'},
        tv('s3', 'Mein Handy', app: 'Jellyfin for Android'),
        tv('s4', 'Mein altes Handy', app: 'Jellyfin Android'),
        {...tv('s5', 'Küche'), 'SupportsRemoteControl': false},
        {
          ...tv('s6', 'Lautsprecher'),
          'PlayableMediaTypes': ['Audio'],
        },
        {...tv('s7', 'Ohne Nummer'), 'Id': null},
      ]);
      final [set] = await client().tvSets(access());
      expect((set.session, set.name, set.app, set.owner), ('s1', 'Wohnzimmer', 'Jellyfin for Android TV', null));
      final only = server.asked.single;
      expect((only.method, only.auth), ('GET', signedHeader));
      expect(only.uri.queryParameters, {'controllableByUserId': 'nutzer-1'});
    });

    test('kein Gerät', () async {
      server.json('/Sessions', const <Object>[]);
      expect(await names(), isEmpty);
    });

    test('ein Gerät mit anderem Konto nennt es', () async {
      server.json('/Sessions', [tv('s1', 'Schlafzimmer', user: 'nutzer-2')]);
      expect((await client().tvSets(access())).single.owner, 'Mitbewohner');
    });

    test('ob dort schon etwas läuft', () async {
      server.json('/Sessions', [
        tv('s1', 'Wohnzimmer'),
        {
          ...tv('s2', 'Küche'),
          'NowPlayingItem': {'Id': 'f1', 'Name': 'Hafen'},
        },
      ]);
      expect([for (final set in await client().tvSets(access())) set.busy], [false, true]);
    });

    test('Namen sind einzeilig und höchstens 40 Zeichen lang, ohne Namen steht die App da', () async {
      server.json('/Sessions', [
        tv('s1', ' Wohn\n\tzimmer '),
        tv('s2', '📺' * 200),
        tv('s3', null),
        tv('s4', '  '),
        tv('s5', null, app: ''),
      ]);
      expect(await names(), [
        'Wohn zimmer',
        '📺' * 40,
        'Jellyfin for Android TV',
        'Jellyfin for Android TV',
        'Fernseher',
      ]);
    });

    test('starten, Angefangenes an seiner Stelle', () async {
      server.answers['/Sessions/s%2F1/Playing'] = (request) => request.response.statusCode = 204;
      server.json('/Sessions', [tv('s/1', 'Wohnzimmer')]);
      final [set] = await client().tvSets(access());
      await client().playOn(access(), set, 'f1');
      await client().playOn(access(), set, 'f1', positionTicks: 6000000000);
      final [_, fresh, begun] = server.asked;
      expect((fresh.method, fresh.auth, fresh.body), ('POST', signedHeader, ''));
      expect(fresh.uri.queryParameters, {'playCommand': 'PlayNow', 'itemIds': 'f1'});
      expect(begun.uri.queryParameters, {
        'playCommand': 'PlayNow',
        'itemIds': 'f1',
        'startPositionTicks': '6000000000',
      });
    });

    test('inzwischen aus, abgemeldet, kaputt', () async {
      server.json('/System/Info/Public', {'Id': 'server'});
      server.json('/Sessions', [tv('s1', 'Wohnzimmer')]);
      final [set] = await client().tvSets(access());
      for (final (status, hitch) in [
        (404, TvHitch.noTv),
        (400, TvHitch.refused),
        (403, TvHitch.refused),
        (401, TvHitch.signedOut),
        (500, TvHitch.unreachable),
        (503, TvHitch.unreachable),
      ]) {
        server.json('/Sessions/s1/Playing', '', status);
        await expectLater(client().playOn(access(), set, 'f1'), fails(hitch), reason: '$status');
      }
      server.json('/Sessions', '', 401);
      await expectLater(client().tvSets(access()), fails(TvHitch.signedOut));
      for (final odd in [
        const {'Items': <Object>[]},
        const ['Wohnzimmer'],
        '[{',
      ]) {
        server.json('/Sessions', odd);
        await expectLater(client().tvSets(access()), fails(TvHitch.unreachable), reason: '$odd');
      }
    });

    test('ein einzelner Titel mit seinem Stand, gelöscht ist null', () async {
      server.json(
        '/Items',
        page([
          film('f1', 'Hafen', seen: {'PlaybackPositionTicks': 5, 'Played': false}),
        ]),
      );
      expect((await client().item(access(), 'f1'))!.positionTicks, 5);
      expect(server.asked.single.uri.queryParameters, {'userId': 'nutzer-1', 'ids': 'f1', 'enableUserData': 'true'});
      server.json('/Items', page([]));
      expect(await client().item(access(), 'f1'), isNull);
    });
  });

  group('Netz', () {
    test('abgelaufene Anmeldung', () async {
      server.json('/Items', '', 401);
      await expectLater(client().movies(access()), fails(TvHitch.signedOut));
    });

    test('403 überall: nur zu Hause, die Nachfrage geht einmal und ohne Schlüssel hinaus', () async {
      for (final path in ['/Items', '/Shows/NextUp', '/Sessions/s1/Playing', '/System/Info/Public']) {
        server.json(path, '', 403);
      }
      final jellyfin = client();
      await Future.wait([
        expectLater(jellyfin.movies(access()), fails(TvHitch.homeOnly)),
        expectLater(jellyfin.nextUp(access()), fails(TvHitch.homeOnly)),
      ]);
      final open = server.asked.where((a) => a.uri.path == '/System/Info/Public');
      expect(open.single.auth, isNull);
      await expectLater(
        jellyfin.playOn(access(), const TvSet(session: 's1', name: 'Fernseher', app: 'Jellyfin'), 'f1'),
        fails(TvHitch.homeOnly),
      );
    });

    test('403 nur nach dem Anmelden behält seine Bedeutung', () async {
      server
        ..json('/Items', '', 403)
        ..json('/Sessions/s1/Playing', '', 403)
        ..json('/System/Info/Public', {'Id': 'server'});
      await expectLater(client().movies(access()), fails(TvHitch.unreachable));
      await expectLater(
        client().playOn(access(), const TvSet(session: 's1', name: 'Fernseher', app: 'Jellyfin'), 'f1'),
        fails(TvHitch.refused),
      );
    });

    test('startet gerade, verboten, kaputt, fremd: nicht erreichbar', () async {
      for (final (body, status) in [
        ('Jellyfin-Server lädt. Bitte versuche es gleich noch einmal.', 503),
        ('', 403),
        ('{"Items": [', 200),
        ('<html>Hotel</html>', 200),
        ('[]', 200), //
        ('{}', 200), ('{"Items": [{"Id": 4}], "TotalRecordCount": 1}', 200),
      ]) {
        server.json('/Items', body, status);
        await expectLater(client().movies(access()), fails(TvHitch.unreachable), reason: '$status $body');
      }
    });

    test('keine Antwort in der Zeit, auch wenn nur der Rest fehlt', () async {
      final hold = Completer<void>();
      server.answers['/Items'] = (_) => hold.future;
      server.answers['/Shows/NextUp'] = (request) async {
        request.response.write('{');
        await request.response.flush();
        await hold.future;
      };
      final hasty = client(within: const Duration(milliseconds: 300));
      await expectLater(hasty.movies(access()), fails(TvHitch.unreachable));
      await expectLater(hasty.nextUp(access()), fails(TvHitch.unreachable));
      hold.complete();
    });

    test('4 MB gehen, ein Byte mehr nicht', () async {
      final most = 4 << 20;
      for (final size in [most, most + 1]) {
        server.answers['/Items/f1/Images/Primary'] = (request) => request.response.add(Uint8List(size));
        final asking = client().poster(access(), (itemId: 'f1', tag: 't'));
        size == most ? expect(await asking, hasLength(most)) : await expectLater(asking, fails(TvHitch.unreachable));
      }
    });

    test('Weiterleitungen auf andere Hosts und auf http bekommen nichts zu sehen', () async {
      final other = await TvServer.open(serverTls);
      final plain = await TvServer.open(null);
      addTearDown(other.close);
      addTearDown(plain.close);
      for (final to in ['https://127.0.0.1:${other.port}/', 'http://localhost:${plain.port}/']) {
        for (final status in [301, 302, 307, 308]) {
          for (final path in ['/Items', '/Items/f1/Images/Primary', '/Users/AuthenticateByName']) {
            server.answers[path] = (request) => request.response
              ..statusCode = status
              ..headers.set('location', to);
          }
          await expectLater(client().movies(access()), fails(TvHitch.unreachable));
          await expectLater(client().poster(access(), (itemId: 'f1', tag: 't')), fails(TvHitch.unreachable));
          await expectLater(client().login('testperson', 'pw'), fails(TvHitch.unreachable));
        }
      }
      expect([...other.asked, ...plain.asked], isEmpty);
    });

    test('über http geht nichts hinaus, auch nicht aus einem alten Eintrag', () async {
      final plain = await TvServer.open(null);
      addTearDown(plain.close);
      final at = Uri.parse('http://localhost:${plain.port}/');
      final jellyfin = client(at: at);
      await expectLater(jellyfin.quickStart(), fails(TvHitch.unencrypted));
      await expectLater(jellyfin.login('testperson', 'pw'), fails(TvHitch.unencrypted));
      await expectLater(client().movies(access(at)), fails(TvHitch.unencrypted));
      await expectLater(client().poster(access(at), (itemId: 'f1', tag: 't')), fails(TvHitch.unencrypted));
      expect(plain.asked, isEmpty);
    });

    test('ein fremdes Zertifikat: ohne Schalter dagegen, der Schlüssel bleibt hier', () async {
      final strict = JellyfinClient(base(), 'geraet-1');
      await expectLater(strict.movies(access()), fails(TvHitch.unreachable));
      expect(server.asked, isEmpty);
    });

    test('niemand da', () async {
      final gone = base();
      await server.close();
      await expectLater(client(at: gone).quickStart(), fails(TvHitch.unreachable));
    });

    test('der Schlüssel geht nur an den Server, von dem er kam', () async {
      final other = await TvServer.open(serverTls);
      addTearDown(other.close);
      server.json('/Items', page([]));
      await client(at: tvBase('localhost:${other.port}')).movies(access());
      expect(other.asked, isEmpty);
      expect(server.asked, hasLength(1));
    });
  });

  group('Ablage', () {
    final keystore = Keystore();
    setUp(() {
      keystore.entries.clear();
      keystore.sealed.clear();
      keystore.stuck.clear();
      keystore.plugIn();
    });
    tearDown(keystore.unplug);

    test('alles liegt unter tv und kommt gleich zurück', () async {
      expect(await readTvAccess(), isNull);
      await writeTvAccess(access());
      expect(keystore.entries.keys, ['tv']);
      expect((await readTvAccess())!.toJson(), access().toJson());
    });

    test('Abmelden löscht den Eintrag, das Regal und die Plakate, auch ohne Jellyfin', () async {
      server.json('/Sessions/Logout', '', 204);
      final (jellyfin, mine) = (client(), access());
      await writeTvAccess(mine);
      final (base, cache) = (Directory('${dir.path}/files'), Directory('${dir.path}/cache'));
      for (final above in [base, cache]) {
        await File('${above.path}/tv/regal.json').create(recursive: true);
        await File('${above.path}/sonst.txt').create();
      }
      expect(await leaveTv(jellyfin, mine, base: base, cache: () async => cache), isTrue);
      for (final above in [base, cache]) {
        expect([for (final left in above.listSync()) left.uri.pathSegments.last], ['sonst.txt']);
      }
      expect(keystore.entries, isEmpty);
      await server.close();
      await writeTvAccess(mine);
      expect(await leaveTv(jellyfin, mine, base: null, cache: () async => cache), isFalse);
      expect(keystore.entries, isEmpty);
      expect(server.asked, hasLength(1));
    });

    test('unlesbar ist nicht dasselbe wie nicht verbunden', () async {
      keystore.entries['tv'] = 'x';
      expect(await readTvAccess(), isNull);
      keystore.entries['tv'] = '{"base": "https://film.example/"}';
      expect(await readTvAccess(), isNull);
      keystore.sealed.add('tv');
      await expectLater(readTvAccess(), throwsA(isA<KeyUnreadable>()));
      keystore.stuck.add('tv');
      await expectLater(writeTvAccess(access()), throwsA(isA<KeyUnreadable>()));
    });
  });

  test('weder Adresse noch Schlüssel, Passwort oder Titel im Log', () async {
    final said = <String>[];
    final before = debugPrint;
    debugPrint = (line, {wrapWidth}) => said.add('$line');
    addTearDown(() => debugPrint = before);
    await runZoned(() async {
      server
        ..json('/Items', page([film('f1', 'Der leise Leuchtturm')]))
        ..json('/Users/AuthenticateByName', signedIn)
        ..json('/Sessions', [tv('s1', 'Wohnzimmer')]);
      final jellyfin = client();
      await jellyfin.movies(access());
      final [set] = await jellyfin.tvSets(access());
      final got = await jellyfin.login('testperson', 'pw-geheim');
      debugPrint('$got ${const QuickCode(code: '482913', secret: 'geheimnis-1')} $jellyfin $set');
      server.json('/Items', '{"Der leise Leuchtturm', 200);
      for (final asking in [
        () => jellyfin.movies(access()),
        () => jellyfin.quickStart(),
        () => jellyfin.poster(access(), (itemId: 'f1', tag: 't')),
        () => jellyfin.playOn(access(), set, 'f1'),
      ]) {
        try {
          await asking();
          fail('das sollte scheitern');
        } on TvError catch (e) {
          debugPrint('$e');
        }
      }
    }, zoneSpecification: ZoneSpecification(print: (_, _, _, line) => said.add(line)));
    expect(said, hasLength(5));
    for (final secret in [
      'localhost', 'schluessel', 'pw-geheim', 'testperson', //
      'geheimnis', '482913', 'Leuchtturm', 'Wohnzimmer',
    ]) {
      expect(said.join('\n'), isNot(contains(secret)));
    }
  });
}
