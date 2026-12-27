import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/painting.dart';
import 'package:flutter/services.dart' show Uint8List;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/io_client.dart';
import 'package:schritt/tv/jellyfin.dart';
import 'package:schritt/tv/poster_store.dart';
import 'package:schritt/tv/shelf.dart';
import 'package:schritt/tv/shelf_store.dart';
import 'package:schritt/tv/tv_net.dart';

import 'tv_server.dart';

Map<String, Object?> film(int n, {bool played = false}) => {
  'Id': 'f$n',
  'Name': 'Film Nummer $n',
  'Type': 'Movie',
  'ProductionYear': 1980 + n % 45,
  'Genres': ['Drama'],
  'RunTimeTicks': 60000000000,
  'DateCreated': '2026-03-01T10:00:00.0000000Z',
  'ProviderIds': {'Tmdb': '$n', 'TmdbCollection': '77'},
  'ImageTags': {'Primary': 'bild-$n'},
  'UserData': {'Played': played, 'PlaybackPositionTicks': 0},
};

Map<String, Object?> serie(String id, {int episodes = 10, int? unseen, bool played = false}) => {
  'Id': id,
  'Name': 'Serie $id',
  'Type': 'Series',
  'RecursiveItemCount': episodes,
  'UserData': {'Played': played, 'UnplayedItemCount': ?unseen},
};

Map<String, Object?> page(List<Object?> items, [int? total]) => {
  'Items': items,
  'TotalRecordCount': total ?? items.length,
};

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
    dir = await Directory.systemTemp.createTemp('shelf_test');
    (server: serverTls, client: trusting) = await madeTls(dir);
  });
  tearDownAll(() => dir.delete(recursive: true));

  late Directory own;
  setUp(() async {
    server = await TvServer.open(serverTls);
    own = await dir.createTemp();
  });
  tearDown(() => server.close());

  Uri base() => tvBase('localhost:${server.port}');
  TvAccess access({Uri? at, String user = 'nutzer-1'}) =>
      TvAccess(base: at ?? base(), deviceId: 'geraet-1', userId: user, token: 'schluessel-7731');
  JellyfinClient client({Uri? at, Duration within = const Duration(seconds: 8)}) => JellyfinClient(
    at ?? base(),
    'geraet-1',
    client: () => IOClient(HttpClient(context: trusting)),
    within: within,
  );

  // so viele Titel in Seiten zu 200
  void collection(int count, {List<Object?> resume = const [], void Function(int from)? asked}) {
    server.json('/UserItems/Resume', page(resume));
    server.answers['/Items'] = (request) {
      final from = int.parse(request.uri.queryParameters['startIndex']!);
      asked?.call(from);
      request.response.write(jsonEncode(page([for (var n = from; n < count && n < from + 200; n++) film(n)], count)));
    };
  }

  Future<TvShelf?> load(JellyfinClient jellyfin, {Completer<void>? stop}) =>
      loadShelf(jellyfin, access(), now: now, stop: stop ?? Completer());

  group('Laden', () {
    test('5000 Titel kommen in 25 Seiten über eine stehende Verbindung', () async {
      collection(5000);
      final jellyfin = client()..keepLine();
      final first = <int>[];
      final shelf = (await loadShelf(
        jellyfin,
        access(),
        now: now,
        stop: Completer(),
        first: (titles) => first.add(titles.length),
      ))!;
      expect(shelf.titles, hasLength(5000));
      expect(first, [200]);
      expect(server.asked.where((a) => a.uri.path == '/Items'), hasLength(25));
      expect(server.asked, hasLength(26));
      // die nächste Seite fragt manchmal, ehe die Verbindung wieder frei ist
      expect(server.lines, lessThan(5));
      jellyfin.hangUp();
      final title = shelf.titles[7];
      expect(
        (title.id, title.facts.minutes, title.tmdbId, title.collectionId, title.cover),
        ('f7', 100, 7, 77, 'bild-7'),
      );
      expect(title.facts.added, startsWith('2026-03-01T1'));
    });

    test('die Anfrage nennt nur, was das Regal braucht', () async {
      collection(1);
      await load(client());
      expect(server.asked.last.uri.queryParameters, {
        'userId': 'nutzer-1',
        'recursive': 'true',
        'includeItemTypes': 'Movie,Series',
        'fields': 'Genres,ProviderIds,DateCreated,OriginalTitle,RecursiveItemCount',
        'enableUserData': 'true',
        'enableImageTypes': 'Primary',
        'imageTypeLimit': '1',
        'sortBy': 'SortName',
        'startIndex': '0',
        'limit': '200',
      });
    });

    test('Abbruch auf Seite 12: keine weitere Seite, der alte Stand bleibt ganz', () async {
      final store = ShelfStore(own, () async => own);
      collection(300);
      await store.write((await load(client()))!);
      final stop = Completer<void>();
      collection(5000, asked: (from) => from == 11 * 200 ? stop.complete() : null);
      server.asked.clear();
      await expectLater(load(client(), stop: stop), throwsA(isA<TvError>()));
      expect(server.asked.where((a) => a.uri.path == '/Items'), hasLength(12));
      expect((await store.read(access(), now))!.titles, hasLength(300));
    });

    test('ein Fehler mittendrin gibt kein halbes Regal', () async {
      collection(5000);
      final pages = server.answers['/Items']!;
      server.answers['/Items'] = (request) {
        if (request.uri.queryParameters['startIndex'] == '2200') {
          request.response.statusCode = 500;
          return null;
        }
        return pages(request);
      };
      await expectLater(load(client()), throwsA(isA<TvError>()));
      expect(server.asked.where((a) => a.uri.path == '/Items'), hasLength(12));
    });

    test('rutscht ein Titel auf die nächste Seite, steht er nur einmal da', () async {
      server.json('/UserItems/Resume', page(const []));
      server.answers['/Items'] = (request) => request.response.write(
        jsonEncode(page(request.uri.queryParameters['startIndex'] == '0' ? [film(1), film(2)] : [film(2)], 3)),
      );
      expect([for (final title in (await load(client()))!.titles) title.id], ['f1', 'f2']);
    });

    test('Serien: eine angefangene Folge zählt, fehlende Zahlen werden nicht geraten', () async {
      server
        ..json(
          '/UserItems/Resume',
          page([
            {'Id': 'e4', 'Name': 'Folge', 'Type': 'Episode', 'SeriesId': 's1'},
          ]),
        )
        ..json(
          '/Items',
          page([serie('s1', unseen: 10), serie('s2', unseen: 4), serie('s3', played: true), serie('s4')]),
        );
      final titles = (await load(client()))!.titles;
      expect(
        [for (final title in titles) (title.facts.resumed, title.facts.episodes, title.facts.unseen)],
        [(true, 10, 10), (false, 10, 4), (false, 10, 0), (false, 10, 10)],
      );
    });

    test('abgemeldet und umgeleitet', () async {
      server.json('/UserItems/Resume', '', 401);
      await expectLater(load(client()), fails(TvHitch.signedOut));
      server.answers['/UserItems/Resume'] = (request) => request.response
        ..statusCode = 302
        ..headers.set('location', 'https://localhost:${server.port}/anderswo');
      await expectLater(load(client()), throwsA(isA<TvError>()));
      expect(server.asked.map((a) => a.uri.path), isNot(contains('/anderswo')));
    });

    test('nach dem Zeitlimit ist die Anfrage auch bei gemeinsamer Verbindung wirklich zu', () async {
      // HttpServer merkt das Auflegen erst beim Antworten
      final silent = await SecureServerSocket.bind(InternetAddress.loopbackIPv4, 0, serverTls);
      addTearDown(silent.close);
      final hungUp = Completer<void>();
      silent.listen((line) => line.listen((_) {}, onDone: hungUp.complete, onError: (_) => hungUp.complete()));
      final at = tvBase('localhost:${silent.port}');
      final jellyfin = client(at: at, within: const Duration(milliseconds: 400))..keepLine();
      await expectLater(jellyfin.resume(access(at: at)), fails(TvHitch.unreachable));
      await hungUp.future.timeout(const Duration(seconds: 2));
      jellyfin.hangUp();
    });

    test('kurzes Nachladen: vier Anfragen, Neues dazu, Gesehenes geändert, der Rest bleibt', () async {
      collection(400);
      final old = (await load(client()))!;
      server.asked.clear();
      server.json(
        '/UserItems/Resume',
        page([
          {
            'Id': 'f3',
            'Name': 'Film Nummer 3',
            'Type': 'Movie',
            'UserData': {'PlaybackPositionTicks': 6000000000},
          },
        ]),
      );
      server.answers['/Items'] = (request) {
        final query = request.uri.queryParameters;
        request.response.write(
          jsonEncode(
            page(switch (query['sortBy']) {
              'DateCreated' => [film(900)],
              'DatePlayed' => [
                {'Id': 'f5', 'Name': 'Film Nummer 5', 'Type': 'Movie'},
              ],
              _ => [
                film(5, played: true),
                {
                  ...film(3),
                  'UserData': {'PlaybackPositionTicks': 6000000000},
                },
              ],
            }),
          ),
        );
      };
      final later = now.add(const Duration(hours: 1));
      final fresh = (await freshenShelf(client(), access(), old, now: later, stop: Completer()))!;
      expect(server.asked, hasLength(4));
      expect(server.asked.last.uri.queryParameters['ids'], 'f3,f5');
      expect(fresh.titles, hasLength(401));
      expect((fresh.whole, fresh.asked), (now, later));
      final byId = {for (final title in fresh.titles) title.id: title.facts};
      expect((byId['f5']!.played, byId['f3']!.resumed, byId['f4']!.played), (true, true, false));
    });
  });

  group('Länge der Serien', () {
    Map<String, Object?> folge(String series, int number, int? minutes, {int season = 1}) => {
      'Id': '$series-$season-$number',
      'Name': 'Folge $number',
      'Type': 'Episode',
      'SeriesId': series,
      'ParentIndexNumber': season,
      'IndexNumber': number,
      'RunTimeTicks': ?(minutes == null ? null : minutes * 600000000),
    };

    // beantwortet das Regal; Folgen filtert ein älterer Server nicht nach Nummer
    void serve(List<Object?> titles, List<Map<String, Object?>> episodes, {bool old = false}) {
      server.json('/UserItems/Resume', page(const []));
      server.answers['/Items'] = (request) {
        final query = request.uri.queryParameters;
        final from = int.parse(query['startIndex'] ?? '0');
        final all = query['includeItemTypes'] != 'Episode'
            ? titles
            : [
                for (final episode in episodes)
                  if (old || '${episode['IndexNumber']}' == query['indexNumber']) episode,
              ];
        request.response.write(jsonEncode(page([...all.skip(from).take(200)], all.length)));
      };
    }

    Iterable<Asked> lookups() => server.asked.where((a) => a.uri.queryParameters['includeItemTypes'] == 'Episode');
    Map<String, int?> lengths(TvShelf? shelf) => {for (final title in shelf!.titles) title.id: title.facts.minutes};

    test('aus Folge 2, sonst aus Folge 1; was Jellyfin nennt, gilt', () async {
      serve(
        [
          film(1),
          serie('a'),
          serie('b'),
          serie('c'),
          {...serie('d'), 'RunTimeTicks': 15000000000},
        ],
        [folge('a', 1, 90), folge('a', 2, 44), folge('b', 1, 24), folge('d', 2, 60)],
      );
      expect(lengths(await load(client())), {'f1': 100, 'a': 44, 'b': 24, 'c': null, 'd': 25});
      expect([for (final a in lookups()) a.uri.queryParameters['indexNumber']], ['2', '1']);
      expect(lookups().first.uri.queryParameters['parentIndexNumber'], '1');
    });

    test('fehlt keine Länge, fragt niemand nach Folgen', () async {
      serve([
        film(1),
        {...serie('d'), 'RunTimeTicks': 15000000000},
      ], const []);
      await load(client());
      expect(lookups(), isEmpty);
    });

    test('mehr als eine Seite Serien', () async {
      serve([for (var n = 0; n < 250; n++) serie('s$n')], [for (var n = 0; n < 250; n++) folge('s$n', 2, 30)]);
      expect(lengths(await load(client())).values, everyElement(30));
      expect(lookups(), hasLength(2));
    });

    test('ein Server, der alle Folgen schickt: nie mehr Seiten als Serien, keine falsche Folge', () async {
      serve(
        [serie('a'), serie('b')],
        [
          folge('a', 1, 90),
          folge('a', 2, 44, season: 2),
          folge('b', 3, 50),
          for (var n = 4; n < 900; n++) folge('a', n, 10),
        ],
        old: true,
      );
      expect(lengths(await load(client())), {'a': 90, 'b': null});
      expect(lookups(), hasLength(2));
    });

    test('scheitert die Abfrage, steht das Regal ohne diese Längen da', () async {
      serve([film(1), serie('a')], const []);
      final titles = server.answers['/Items']!;
      server.answers['/Items'] = (request) {
        if (request.uri.queryParameters['includeItemTypes'] != 'Episode') return titles(request);
        request.response.statusCode = 500;
      };
      expect(lengths(await load(client())), {'f1': 100, 'a': null});
      expect(lookups(), hasLength(1));
    });

    test('das kurze Nachladen fragt nur für neue Serien und vergisst keine Länge', () async {
      serve([serie('a'), serie('b')], [folge('a', 2, 44)]);
      final old = (await load(client()))!;
      server.asked.clear();
      Future<TvShelf?> freshen(TvShelf from) =>
          freshenShelf(client(), access(), from, now: now.add(const Duration(hours: 1)), stop: Completer());
      final same = (await freshen(old))!;
      expect(lengths(same), {'a': 44, 'b': null});
      expect(lookups(), isEmpty);
      serve([serie('a'), serie('b'), serie('neu')], [folge('a', 2, 45), folge('b', 2, 20), folge('neu', 2, 30)]);
      expect(lengths(await freshen(same)), {'a': 44, 'b': null, 'neu': 30});
      expect(lookups(), hasLength(1));
    });
  });

  group('Ablage', () {
    late ShelfStore store;
    late TvShelf shelf;
    late Directory cache;
    setUp(() async {
      cache = await dir.createTemp();
      store = ShelfStore(own, () async => cache);
      collection(3);
      shelf = (await load(client()))!;
    });

    test('kommt zurück, wie sie war', () async {
      expect(await store.read(access(), now), isNull);
      await store.write(shelf);
      final kept = (await store.read(access(), now))!;
      expect(jsonEncode(kept), jsonEncode(shelf));
      expect(Directory('${own.path}/tv').listSync(), hasLength(1));
    });

    test('bei einem anderen Konto gehen Regal und Plakate weg', () async {
      await store.write(shelf);
      await File('${cache.path}/tv/plakate/f1-a.webp').create(recursive: true);
      expect(await store.read(access(user: 'nutzer-2'), now), isNull);
      expect([...own.listSync(), ...cache.listSync()], isEmpty);
    });

    test('zu alt oder kaputt heißt noch nie geladen', () async {
      await store.write(shelf);
      expect(await store.read(access(), now.add(const Duration(days: 180))), isNotNull);
      expect(await store.read(access(), now.add(const Duration(days: 181))), isNull);
      for (final broken in ['', '{"base": "ht', '[]', '{"base": 3}']) {
        await File('${own.path}/tv/regal.json').writeAsString(broken);
        expect(await store.read(access(), now), isNull, reason: broken);
      }
    });
  });

  group('Plakate', () {
    PosterAt poster(int n, [String tag = 'a']) => (itemId: 'f$n', tag: tag);
    List<String> files() =>
        [for (final file in Directory('${own.path}/tv/plakate').listSync()) file.uri.pathSegments.last]..sort();

    test('jedes kommt je Fassung nur einmal aus Jellyfin', () async {
      final asked = <PosterAt>[];
      final posters = PosterStore(() async => own, (poster, _) async {
        asked.add(poster);
        return Uint8List(10);
      });
      await posters.load(poster(1));
      await posters.load(poster(1));
      await posters.load(poster(1, 'b/../x'));
      expect(asked, [poster(1), poster(1, 'b/../x')]);
      expect(files(), ['f1-a.webp', 'f1-b%2F..%2Fx.webp']);
      posters.offline = true;
      await posters.load(poster(1));
      await expectLater(posters.load(poster(2)), fails(TvHitch.unreachable));
    });

    test('höchstens vier zugleich, das zuletzt Gefragte zuerst, nach dem Verlassen keins mehr', () async {
      final running = <String, Completer<Uint8List>>{};
      final order = <String>[];
      final posters = PosterStore(() async => own, (poster, stop) {
        order.add(poster.itemId);
        return (running[poster.itemId] = Completer()).future;
      });
      final loads = <Future<Object?>>[];
      for (var n = 0; n < 8; n++) {
        loads.add(posters.load(poster(n)).then<Object?>((bytes) => bytes, onError: (Object e) => e));
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(order, ['f0', 'f1', 'f2', 'f3']);
      running['f1']!.complete(Uint8List(1));
      await loads[1];
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(order.last, 'f7');
      posters.close();
      for (final id in ['f0', 'f2', 'f3', 'f7']) {
        running[id]!.completeError(const TvError(TvHitch.unreachable));
      }
      final ends = await Future.wait(loads);
      expect(order, hasLength(5));
      expect(ends.whereType<TvError>(), hasLength(7));
    });

    test('über 60 MB geht zuerst, was am längsten nicht zu sehen war', () async {
      final posters = PosterStore(() async => own, (_, _) async => Uint8List(100), most: 500);
      for (var n = 0; n < 5; n++) {
        await posters.load(poster(n));
        await File('${own.path}/tv/plakate/f$n-a.webp').setLastAccessed(DateTime(2026, 1, n + 1));
      }
      await posters.load(poster(0));
      await posters.load(poster(5));
      expect(files(), ['f0-a.webp', 'f3-a.webp', 'f4-a.webp', 'f5-a.webp']);
    });

    test('was kein ganzes Bild ist, bleibt nicht liegen und kommt beim nächsten Zeigen neu', () async {
      final whole = File('assets/heads/07.webp').readAsBytesSync();
      final answers = [utf8.encode('<html>Anmelden</html>'), Uint8List.sublistView(whole, 0, whole.length ~/ 3), whole];
      var asked = 0;
      final posters = PosterStore(() async => own, (_, _) async => answers[asked++]);
      Future<Object?> look() {
        final seen = Completer<Object?>();
        ResizeImage(PosterImage(posters, poster(1)), width: 104)
            .resolve(ImageConfiguration.empty)
            .addListener(ImageStreamListener((_, _) => seen.complete(null), onError: (e, _) => seen.complete(e)));
        return seen.future;
      }

      for (var n = 1; n <= 2; n++) {
        expect(await look(), isNotNull);
        await Future<void>.delayed(const Duration(milliseconds: 100));
        // nur der Blick darauf fragt, nicht der Fehler
        expect(asked, n);
        expect(files(), isEmpty);
      }
      expect(await look(), isNull);
      expect(files(), ['f1-a.webp']);
    });

    test('nach 180 Tagen kommt ein Plakat neu', () async {
      final posters = PosterStore(() async => own, (_, _) async => Uint8List(1));
      await posters.load(poster(1));
      await posters.load(poster(2));
      await File('${own.path}/tv/plakate/f1-a.webp').setLastModified(now.subtract(const Duration(days: 181)));
      await File('${own.path}/tv/plakate/f2-a.webp').setLastModified(now.subtract(const Duration(days: 179)));
      await posters.sweep(now);
      expect(files(), ['f2-a.webp']);
    });
  });
}
