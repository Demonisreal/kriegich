import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/wishes.dart';
import 'package:schritt/features/tv/tv.dart';
import 'package:schritt/features/tv/tv_connect_screen.dart';
import 'package:schritt/features/tv/tv_screen.dart';
import 'package:schritt/features/tv/wish_screen.dart';
import 'package:schritt/features/tv/wish_sheet.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/tv/seerr.dart';
import 'package:schritt/tv/tv_net.dart';

import 'fakes.dart';
import 'keystore.dart';
import 'pictures.dart';

const _cookie = 'connect.sid=s%3Asitzung-7731';

Map<String, Object?> _film(int id, String title, {String year = '2019', int? status}) => {
  'id': id,
  'mediaType': 'movie',
  'title': title,
  'releaseDate': '$year-03-02',
  if (status != null) 'mediaInfo': {'status': status},
};

Map<String, Object?> _serie(int id, String name, {int? status}) => {
  'id': id,
  'mediaType': 'tv',
  'name': name,
  'firstAirDate': '2020-05-05',
  if (status != null) 'mediaInfo': {'status': status},
};

// Seerr mit erfundenen Titeln, das sich Wünsche merkt
class _Seerr {
  final asked = <http.Request>[];
  final hits = <Map<String, Object?>>[];
  final requests = <Map<String, Object?>>[];
  // Staffel und ihr Stand als MediaStatus
  final seasons = <int, int>{1: 1, 2: 1, 3: 1};
  int? filmStatus;
  // Pfad und Antwort, die statt der üblichen kommt
  final odd = <String, http.Response>{};
  var reachable = true;
  // die Antwort auf den Wunsch geht verloren, angekommen ist er nur mit saves
  var lost = false;
  var saves = true;
  // mit Verwaltungskonto gibt Seerr jeden Wunsch selbst frei
  var status = 1;

  http.Response _json(Object? body, [int status = 200]) => http.Response.bytes(utf8.encode(jsonEncode(body)), status);

  void has(
    int id,
    String kind,
    int tmdbId, {
    int status = 1,
    int media = 2,
    List<int> seasons = const [],
    List<Object?>? loads,
  }) => requests.insert(0, {
    'id': id,
    'type': kind,
    'status': status,
    'is4k': false,
    'media': {'tmdbId': tmdbId, 'status': media, 'status4k': 1, 'downloadStatus': ?loads},
    'seasons': [
      for (final n in seasons) {'seasonNumber': n, 'status': status},
    ],
  });

  http.Client client() => MockClient((request) async {
    if (!reachable) throw http.ClientException('kein Netz', request.url);
    asked.add(request);
    final path = request.url.path.replaceFirst('/api/v1/', '');
    if (odd['${request.method} $path'] case final odd?) return odd;
    switch ((request.method, path)) {
      case ('GET', 'settings/public' || 'auth/me'):
        return _json({'id': 7});
      case ('GET', 'search'):
        return _json({'results': hits});
      case ('GET', 'request'):
        return _json({'results': requests});
      case ('POST', 'request'):
        final body = jsonDecode(request.body) as Map<String, Object?>;
        if (saves) {
          has(
            50 + requests.length,
            body['mediaType']! as String,
            body['mediaId']! as int,
            status: status,
            media: status + 1,
            seasons: [...?(body['seasons'] as List?)?.cast<int>()],
          );
        }
        if (lost) throw http.ClientException('abgerissen', request.url);
        return _json(requests.first, 201);
      case ('GET', final tv) when tv.startsWith('tv/'):
        return _json({
          'id': int.parse(tv.substring(3)),
          'name': 'Serie von anderswo',
          'seasons': [
            for (final n in seasons.keys) {'seasonNumber': n, 'episodeCount': 8},
          ],
          'mediaInfo': {
            'status': 1,
            'seasons': [
              for (final MapEntry(key: n, value: status) in seasons.entries) {'seasonNumber': n, 'status': status},
            ],
          },
        });
      case ('GET', final movie) when movie.startsWith('movie/'):
        return _json({
          'id': int.parse(movie.substring(6)),
          'title': 'Film von anderswo',
          'releaseDate': '1999-01-01',
          if (filmStatus case final status?) 'mediaInfo': {'status': status},
        });
      case ('DELETE', final gone):
        requests.removeWhere((r) => gone == 'request/${r['id']}');
        return http.Response('', 204);
      case ('POST', 'auth/logout'):
        return _json({'status': 'ok'});
      default:
        return http.Response('', 404);
    }
  });

  SeerrClient dial(Uri base) => SeerrClient(base, client: client, pause: const Duration(milliseconds: 10));

  List<Object?> get wished => [
    for (final r in asked)
      if (r.method == 'POST' && r.url.path.endsWith('/request')) jsonDecode(r.body),
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  late _Seerr seerr;
  late Keystore store;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });
  setUp(() async {
    rootBundle.clear();
    store = Keystore()..plugIn();
    seerr = _Seerr();
    db = await bareDb();
    await db.savePrefs(const SettingsCompanion(tvOn: Value(true)));
  });
  tearDown(() async {
    store.unplug();
    await db.close();
  });

  void connected() =>
      store.entries['seerr'] = jsonEncode(SeerrAccess(base: Uri.parse('https://wunsch.example/'), cookie: _cookie));

  Future<T> ask<T>(WidgetTester tester, Future<T> Function() what) async => (await tester.runAsync(what)) as T;

  Future<void> show(
    WidgetTester tester, {
    double scale = 1,
    Brightness look = Brightness.light,
    double tall = 1800,
    double wide = 412,
    Widget? page,
  }) async {
    tester.view.physicalSize = Size(wide, tall);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      RepaintBoundary(
        key: pictureFrame,
        child: MaterialApp(
          key: UniqueKey(),
          debugShowCheckedModeBanner: false,
          theme: buildTheme(look),
          home: page ?? WishScreen(db: db, dial: seerr.dial),
        ),
      ),
    );
    await settled(tester, db);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await settled(tester, db);
  }

  // TapPause misst echte Zeit
  Future<void> wait(WidgetTester tester) => ask(tester, () => Future<void>.delayed(const Duration(milliseconds: 1100)));

  Future<void> resume(WidgetTester tester) async {
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await settled(tester, db);
  }

  Future<void> search(WidgetTester tester, String words) async {
    await tester.enterText(find.byType(TextField), words);
    await tap(tester, find.widgetWithText(FilledButton, 'Suchen'));
  }

  Future<List<WishRow>> rows(WidgetTester tester) => ask(tester, db.wishRows);

  group('ohne Seerr', () {
    testWidgets('nur merken und verbinden, Gemerktes lässt sich löschen und zurückholen', (tester) async {
      await show(tester);
      expect(find.text('Seerr verbinden'), findsOneWidget);
      expect(find.text('Suchen'), findsNothing);
      await tap(tester, find.text('Merken'));
      expect(find.text('Schreib erst einen Titel hinein.'), findsOneWidget);
      await wait(tester);
      await tester.enterText(find.byType(TextField), ' Der leise Leuchtturm ');
      await tap(tester, find.text('Merken'));
      expect(find.text('Gemerkt: Der leise Leuchtturm'), findsOneWidget);
      expect(find.text('Gemerkt'), findsOneWidget);
      expect(find.text('Abschicken'), findsNothing);
      await tap(tester, find.text('Löschen'));
      expect(find.text('Gemerkt'), findsNothing);
      await tap(tester, find.text('Rückgängig'));
      expect(find.text('Gemerkt'), findsOneWidget);
      expect(seerr.asked, isEmpty);
    });

    testWidgets('verbinden mit der Zahl aus Jellyfin', (tester) async {
      await show(tester);
      await tap(tester, find.text('Seerr verbinden'));
      expect(find.text('Adresse von Seerr'), findsOneWidget);
      http.Response reply(Object? body, [Map<String, String> headers = const {}]) =>
          http.Response(jsonEncode(body), 200, headers: headers);
      seerr.odd['POST auth/jellyfin/quickconnect/initiate'] = reply({'code': '482913', 'secret': 'ab12cd34'});
      seerr.odd['GET auth/jellyfin/quickconnect/check'] = reply({'authenticated': false});
      await tester.enterText(find.byType(TextField), 'wunsch.example');
      await tap(tester, find.widgetWithText(FilledButton, 'Verbinden'));
      expect(find.text('482913'), findsOneWidget);
      expect(find.text('Gib diese Zahl in Jellyfin unter Quick Connect ein.'), findsOneWidget);
      seerr.odd['POST auth/jellyfin/quickconnect/authenticate'] = reply(
        {'id': 7},
        {'set-cookie': '$_cookie; Path=/; HttpOnly'},
      );
      seerr.odd['GET auth/jellyfin/quickconnect/check'] = reply({'authenticated': true});
      await settled(tester, db);
      expect(find.byType(SeerrConnectScreen), findsNothing);
      expect(find.text('Suchen'), findsOneWidget);
      expect(jsonDecode(store.entries['seerr']!), {'base': 'https://wunsch.example/', 'cookie': _cookie});
    });

    testWidgets('mitgegebene Adresse: steht im Feld; 403 heißt vor dem Anmelden falsches Netz, danach das Konto', (
      tester,
    ) async {
      const outside = 'Der Server lässt nur dein WLAN zu Hause oder das eingeschaltete VPN durch.';
      await show(
        tester,
        page: SeerrConnectScreen(offered: 'https://wunsch.example', dial: seerr.dial),
      );
      seerr.odd['GET settings/public'] = http.Response('', 403);
      await tap(tester, find.widgetWithText(FilledButton, 'Verbinden'));
      expect(find.text(outside), findsOneWidget);
      expect(seerr.asked.single.url.host, 'wunsch.example');
      seerr.odd
        ..clear()
        ..['POST auth/jellyfin/quickconnect/initiate'] = http.Response('{}', 403)
        ..['POST auth/jellyfin'] = http.Response('{}', 403);
      await tap(tester, find.widgetWithText(FilledButton, 'Verbinden'));
      expect(find.text(seerrFault(TvHitch.quickOff)), findsOneWidget);
      await tester.enterText(find.byType(TextField).at(1), 'Testperson');
      await tap(tester, find.text('Anmelden'));
      expect(find.text('Seerr lässt dieses Konto gerade nicht hinein.'), findsOneWidget);
      expect(find.text(outside), findsNothing);
    });

    testWidgets('Quick Connect geht nicht: Passwort, das nirgends gespeichert wird', (tester) async {
      await show(tester, page: SeerrConnectScreen(dial: seerr.dial));
      seerr.odd['POST auth/jellyfin/quickconnect/initiate'] = http.Response('{}', 500);
      seerr.odd['POST auth/jellyfin'] = http.Response('{}', 401);
      await tester.enterText(find.byType(TextField), 'wunsch.example');
      await tap(tester, find.widgetWithText(FilledButton, 'Verbinden'));
      expect(find.text(seerrFault(TvHitch.quickOff)), findsOneWidget);
      await tester.enterText(find.byType(TextField).at(1), 'Testperson');
      await tester.enterText(find.byType(TextField).at(2), 'pw-geheim');
      await tap(tester, find.text('Anmelden'));
      expect(find.text('Name oder Passwort stimmt nicht.'), findsOneWidget);
      seerr.odd['POST auth/jellyfin'] = http.Response('{}', 200, headers: {'set-cookie': '$_cookie; Path=/'});
      await tap(tester, find.text('Anmelden'));
      expect(store.entries['seerr'], contains('sitzung-7731'));
      expect('${store.entries}', isNot(contains('pw-geheim')));
    });
  });

  group('Suche', () {
    setUp(connected);

    testWidgets('Treffer mit Art, Jahr und Stand, Knopf nur, wo es etwas zu wünschen gibt', (tester) async {
      seerr.hits.addAll([
        _film(1, 'Der leise Leuchtturm'),
        _film(2, 'Hafen', status: 5),
        _film(3, 'Nebel', status: 2),
        _serie(4, 'Die Deichwacht', status: 4),
        _film(5, 'Gesperrt', status: 6),
        {'id': 6, 'mediaType': 'person', 'name': 'Mira Leuchtturm'},
        _film(7, 'Sechster', year: '2001'),
      ]);
      await show(tester);
      await search(tester, 'Leuchtturm');
      expect(find.text('6 Treffer'), findsOneWidget);
      expect(find.text('Film · 2019'), findsNWidgets(4));
      expect(find.text('Serie · 2020'), findsOneWidget);
      expect(find.text('Das ist schon da.'), findsOneWidget);
      expect(find.text('Das steht schon auf der Liste.'), findsOneWidget);
      expect(find.text('Ein Teil ist schon da.'), findsOneWidget);
      expect(find.text('Das steht in Seerr auf der Sperrliste.'), findsOneWidget);
      expect(find.text('Wünschen'), findsOneWidget);
      expect(find.text('Mehr Staffeln'), findsOneWidget);
      expect(find.text('Mira Leuchtturm'), findsNothing);
      await tap(tester, find.text('Alle 6 zeigen'));
      expect(find.text('Sechster'), findsOneWidget);
      expect(find.byType(Image), findsNothing);
      expect(seerr.asked.map((r) => r.url.host).toSet(), {'wunsch.example'});
    });

    testWidgets('mit einem Wort aus dem Filmregal sucht die Seite gleich', (tester) async {
      await show(
        tester,
        page: WishScreen(db: db, dial: seerr.dial, words: 'Nebel'),
      );
      final searches = seerr.asked.where((r) => r.url.path.endsWith('/search'));
      expect(searches.single.url.queryParameters['query'], 'Nebel');
      expect(tester.widget<TextField>(find.byType(TextField).first).controller!.text, 'Nebel');
    });

    testWidgets('nichts gefunden, leeres Feld, kein Ladekreis', (tester) async {
      await show(tester);
      await tap(tester, find.text('Suchen'));
      expect(find.text('Schreib erst einen Titel hinein.'), findsOneWidget);
      await search(tester, 'Gibtsnicht');
      expect(find.text('Dazu finde ich nichts.'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await tap(tester, find.text('Merken'));
      expect((await rows(tester)).single.title, 'Gibtsnicht');
    });

    testWidgets('ein gemerkter Titel sucht mit einem Tipp und wird zum Wunsch', (tester) async {
      await ask(tester, () => db.keepWish('leuchturm'));
      seerr.hits.add(_film(1, 'Der leise Leuchtturm'));
      await show(tester);
      await tap(tester, find.bySemanticsLabel('leuchturm suchen'));
      expect(seerr.asked.last.url.queryParameters['query'], 'leuchturm');
      await tap(tester, find.text('Wünschen'));
      final row = (await rows(tester)).single;
      expect((row.title, row.tmdbId, row.kind, row.sentAt != null), ('Der leise Leuchtturm', 1, 'movie', true));
    });
  });

  group('Wünschen', () {
    setUp(connected);

    testWidgets('ein Film: gewünscht, steht da, „Doch nicht“ nimmt ihn zurück', (tester) async {
      seerr.hits.add(_film(1, 'Hafen'));
      await show(tester);
      await search(tester, 'Hafen');
      await tap(tester, find.text('Wünschen'));
      expect(seerr.wished, [
        {'mediaType': 'movie', 'mediaId': 1},
      ]);
      expect(find.text('Gewünscht: Hafen'), findsOneWidget);
      expect(find.text('Das steht schon auf der Liste.'), findsOneWidget);
      expect(find.text('Angefragt'), findsOneWidget);
      await tap(tester, find.widgetWithText(OutlinedButton, 'Doch nicht'));
      expect(seerr.requests, isEmpty);
      expect(find.text('Doch nicht gewünscht: Hafen'), findsOneWidget);
      expect(find.text('Angefragt'), findsNothing);
      expect(await rows(tester), isEmpty);
    });

    testWidgets('„Doch nicht“ geht auch noch, wenn die Seite schon zu ist', (tester) async {
      seerr.hits.add(_film(1, 'Hafen'));
      await show(
        tester,
        page: TvScreen(db: db, seerr: seerr.dial),
      );
      await tap(tester, find.text('Etwas wünschen'));
      await search(tester, 'Hafen');
      await tap(tester, find.text('Wünschen'));
      await tap(tester, find.byType(BackButton));
      expect(find.byType(WishScreen), findsNothing);
      await tap(tester, find.text('Doch nicht'));
      expect(seerr.requests, isEmpty);
      expect(find.text('Doch nicht gewünscht: Hafen'), findsOneWidget);
      expect(await rows(tester), isEmpty);
    });

    testWidgets('schon freigegeben: kein „Doch nicht“', (tester) async {
      seerr
        ..status = 2
        ..hits.add(_film(1, 'Hafen'));
      await show(tester);
      await search(tester, 'Hafen');
      await tap(tester, find.text('Wünschen'));
      expect(find.text('Wird geholt'), findsOneWidget);
      expect(find.text('Doch nicht'), findsNothing);
    });

    testWidgets('was gerade lädt, steht mit Größe da', (tester) async {
      List<Object?> loads(double size, double left) => [
        {'size': size * 1e9, 'sizeLeft': left * 1e9, 'downloadId': 'a', 'status': 'downloading'},
      ];
      seerr
        ..has(11, 'movie', 1, status: 2, media: 3, loads: loads(11.2, 6.9))
        ..has(12, 'movie', 2, status: 2, media: 3, loads: loads(11.2, 11.2))
        ..has(13, 'movie', 3, status: 2, media: 3, loads: loads(0.4, 0.1))
        ..has(14, 'movie', 4, status: 2, media: 3, loads: const [])
        ..has(15, 'movie', 5, status: 2, media: 3, loads: loads(11.6, 0))
        ..has(16, 'movie', 6, status: 5, media: 5, loads: loads(11.2, 0));
      await show(tester);
      for (final line in [
        'Wird geholt, etwa 4 von 11\u00a0GB geladen',
        'Wird geholt, etwa 11\u00a0GB',
        'Wird geholt, unter 1\u00a0GB',
        'Wird geholt',
        'Wird geholt, etwa 11 von 12\u00a0GB geladen',
      ]) {
        expect(find.text(line), findsOneWidget, reason: line);
      }
      expect(find.textContaining('GB'), findsNWidgets(4));
    });

    testWidgets('inzwischen freigegeben: der Wunsch bleibt stehen', (tester) async {
      seerr
        ..has(11, 'movie', 1)
        ..odd['DELETE request/11'] = http.Response('{}', 401);
      await show(tester);
      await tap(tester, find.text('Doch nicht'));
      expect(find.text('Das lässt sich nicht mehr zurücknehmen.'), findsOneWidget);
      expect(find.text('Film von anderswo'), findsOneWidget);
    });

    testWidgets('eine Serie: Staffel 1 ist vorbelegt, alle oder eine eigene Auswahl', (tester) async {
      seerr.hits.add(_serie(4, 'Die Deichwacht'));
      await show(tester);
      await search(tester, 'Deich');
      await tap(tester, find.text('Wünschen'));
      expect(find.text('Welche Staffeln?'), findsOneWidget);
      await tap(tester, find.text('Alle Staffeln'));
      await tap(tester, find.text('Selbst aussuchen'));
      await tap(tester, find.bySemanticsLabel('Staffel 2'));
      await tap(tester, find.widgetWithText(FilledButton, 'Wünschen'));
      expect(seerr.wished.single, {
        'mediaType': 'tv',
        'mediaId': 4,
        'seasons': [1, 3],
      });
      expect(find.text('Serie · 2020 · Staffel 1 und 3'), findsOneWidget);
      await wait(tester);

      await tap(tester, find.text('Mehr Staffeln'));
      await tap(tester, find.widgetWithText(FilledButton, 'Wünschen'));
      expect(seerr.wished.last, containsPair('seasons', [1]));
    });

    testWidgets('was da ist, steht nicht zur Wahl; ist alles da, bleibt nur „Schließen“', (tester) async {
      seerr
        ..seasons.addAll({1: 5, 2: 2})
        ..hits.add(_serie(4, 'Die Deichwacht', status: 4));
      await show(tester);
      await search(tester, 'Deich');
      await tap(tester, find.text('Mehr Staffeln'));
      expect(find.text('Schon da: Staffel 1'), findsOneWidget);
      expect(find.text('Schon auf der Liste: Staffel 2'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, 'Staffel 3'), findsOneWidget);
      expect(find.text('Alle Staffeln'), findsNothing);
      await tester.tapAt(const Offset(200, 20));
      await settled(tester, db);
      expect(seerr.wished, isEmpty);
      await wait(tester);
      seerr.seasons[3] = 5;
      await tap(tester, find.text('Mehr Staffeln'));
      expect(find.text('Mehr Staffeln gibt es noch nicht.'), findsOneWidget);
      await tap(tester, find.text('Schließen'));
      expect(seerr.wished, isEmpty);
    });

    testWidgets('Grenze erreicht: der Satz, dann merken und später abschicken', (tester) async {
      seerr
        ..hits.add(_serie(4, 'Die Deichwacht'))
        ..odd['POST request'] = http.Response('{"message": "Series Quota exceeded."}', 403);
      await show(tester);
      await search(tester, 'Deich');
      await tap(tester, find.text('Wünschen'));
      await tap(tester, find.text('Alle Staffeln'));
      await tap(tester, find.widgetWithText(FilledButton, 'Wünschen'));
      expect(find.text('Seerr nimmt den Wunsch gerade nicht an.'), findsOneWidget);
      await tap(tester, find.text('Merken'));
      expect((await rows(tester)).single.picked, [1, 2, 3]);
      expect(find.text('Serie · 2020 · Staffel 1 bis 3'), findsOneWidget);
      seerr.odd.clear();
      await wait(tester);
      await tap(tester, find.text('Abschicken'));
      expect(find.text('Welche Staffeln?'), findsNothing);
      expect(seerr.wished.last, containsPair('seasons', [1, 2, 3]));
      expect(find.text('Gemerkt'), findsNothing);
      expect((await rows(tester)).single.sentAt, isNotNull);
    });

    testWidgets('nach einem Fehler fragt „Wünschen“ wieder nach den Staffeln', (tester) async {
      seerr
        ..hits.add(_serie(4, 'Die Deichwacht'))
        ..odd['POST request'] = http.Response('{}', 403);
      await show(tester);
      await search(tester, 'Deich');
      await tap(tester, find.text('Wünschen'));
      await tap(tester, find.text('Alle Staffeln'));
      await tap(tester, find.widgetWithText(FilledButton, 'Wünschen'));
      await wait(tester);
      await tap(tester, find.text('Noch mal versuchen'));
      expect(find.text('Welche Staffeln?'), findsNothing);
      expect(seerr.wished, hasLength(2));
      expect(seerr.wished.last, containsPair('seasons', [1, 2, 3]));

      seerr.odd.clear();
      await wait(tester);
      await search(tester, 'Deich');
      await tap(tester, find.text('Wünschen'));
      expect(find.text('Welche Staffeln?'), findsOneWidget);
      expect(seerr.wished, hasLength(2));
      await tap(tester, find.widgetWithText(FilledButton, 'Wünschen'));
      expect(seerr.wished.last, containsPair('seasons', [1]));
    });

    testWidgets('jemand anderes hat den gemerkten Film schon gewünscht: das sagt die Seite', (tester) async {
      await ask(tester, () => db.keepWish('Hafen', tmdbId: 1, kind: 'movie'));
      seerr.odd['POST request'] = http.Response('{}', 409);
      await show(tester);
      await tap(tester, find.text('Abschicken'));
      expect(find.text('Das steht schon auf der Liste.'), findsOneWidget);
      expect(find.text('Gemerkt'), findsNothing);
      expect(find.text('Hafen'), findsNothing);
    });

    testWidgets('nach einer leeren Suche einen gemerkten Film abschicken: „Dazu finde ich nichts.“ geht weg', (
      tester,
    ) async {
      await ask(tester, () => db.keepWish('Hafen', tmdbId: 1, kind: 'movie'));
      await show(tester);
      await search(tester, 'Xyz');
      expect(find.text('Dazu finde ich nichts.'), findsOneWidget);
      await tap(tester, find.text('Abschicken'));
      expect(find.text('Gewünscht: Hafen'), findsOneWidget);
      expect(find.text('Dazu finde ich nichts.'), findsNothing);
    });

    testWidgets('ein gemerkter Film, der inzwischen da ist, wird nicht mehr gewünscht', (tester) async {
      await ask(tester, () => db.keepWish('Hafen', tmdbId: 1, kind: 'movie'));
      seerr.filmStatus = 5;
      await show(tester);
      await tap(tester, find.text('Abschicken'));
      expect(find.text('Das ist schon da.'), findsOneWidget);
      expect(find.text('Abschicken'), findsNothing);
      expect(find.text('Löschen'), findsOneWidget);
      expect(seerr.wished, isEmpty);
    });

    testWidgets('Antwort verloren, der Wunsch ist angekommen: gewünscht, mit „Doch nicht“', (tester) async {
      seerr
        ..lost = true
        ..hits.add(_film(1, 'Hafen'));
      await show(tester);
      await search(tester, 'Hafen');
      await tap(tester, find.text('Wünschen'));
      expect(find.text('Gewünscht: Hafen'), findsOneWidget);
      expect(find.text(seerrFault(TvHitch.unsure)), findsNothing);
      expect(find.widgetWithText(SnackBarAction, 'Doch nicht'), findsOneWidget);
      expect((await rows(tester)).single.sentAt, isNotNull);
    });

    testWidgets('Antwort verloren und nichts angekommen: der Satz, dann noch mal', (tester) async {
      seerr
        ..lost = true
        ..saves = false
        ..hits.add(_serie(4, 'Die Deichwacht'))
        // eine andere Staffel derselben Serie zählt nicht als angekommen
        ..has(11, 'tv', 4, seasons: [2]);
      await show(tester);
      await search(tester, 'Deich');
      await tap(tester, find.text('Wünschen'));
      await tap(tester, find.widgetWithText(FilledButton, 'Wünschen'));
      // auch in der Zeile unter „Deine Wünsche“, es ist dieselbe Serie
      expect(find.text('Ich weiß nicht, ob der Wunsch angekommen ist.'), findsWidgets);
      expect(find.textContaining('Gewünscht'), findsNothing);
      expect(await rows(tester), isEmpty);
      seerr
        ..lost = false
        ..saves = true;
      await wait(tester);
      await tap(tester, find.text('Noch mal versuchen'));
      expect(find.text('Gewünscht: Die Deichwacht'), findsOneWidget);
    });

    testWidgets('gemerkter Titel, der Wunsch scheitert, „Merken“: steht nur einmal da', (tester) async {
      await ask(tester, () => db.keepWish('hafn'));
      seerr
        ..hits.addAll([_film(1, 'Hafen'), _film(2, 'Hafen im Nebel')])
        ..odd['POST request'] = http.Response('{}', 403);
      await show(tester);
      await tap(tester, find.bySemanticsLabel('hafn suchen'));
      await tap(tester, find.text('Wünschen').first);
      await tap(tester, find.text('Merken'));
      expect([for (final row in await rows(tester)) (row.title, row.tmdbId)], [('Hafen', 1)]);
      // der zweite Treffer hat mit der Notiz nichts mehr zu tun
      seerr.odd.clear();
      await tap(tester, find.bySemanticsLabel('Wünschen: Hafen im Nebel'));
      expect(
        {for (final row in await rows(tester)) (row.title, row.sentAt != null)},
        {('Hafen', false), ('Hafen im Nebel', true)},
      );
    });

    testWidgets('doppelt getippt ist einmal gewünscht, gemerkt und abgeschickt', (tester) async {
      Future<void> twice(Finder f) async {
        await tester.ensureVisible(f);
        await tester.pumpAndSettle();
        final at = tester.getCenter(f);
        await tester.tapAt(at);
        await tester.tapAt(at);
        await settled(tester, db);
      }

      seerr.hits.add(_film(1, 'Hafen'));
      await show(tester);
      await search(tester, 'Hafen');
      await twice(find.text('Wünschen'));
      expect(seerr.wished, hasLength(1));

      await ask(tester, () => db.keepWish('Nebel', tmdbId: 3, kind: 'movie'));
      await show(tester);
      await twice(find.text('Abschicken'));
      expect(seerr.wished, hasLength(2));

      store.entries.clear();
      await show(tester);
      await tester.enterText(find.byType(TextField), 'Marsch');
      await twice(find.text('Merken'));
      expect((await rows(tester)).where((row) => row.title == 'Marsch'), hasLength(1));
    });

    testWidgets('kam der Wunsch schon an, steht er auf der Liste und nicht mehr als gemerkt da', (tester) async {
      await ask(tester, () => db.keepWish('Hafen', tmdbId: 1, kind: 'movie'));
      seerr.odd['POST request'] = http.Response('{}', 409);
      await show(tester);
      seerr.has(11, 'movie', 1);
      await tap(tester, find.text('Abschicken'));
      expect(find.text('Gemerkt'), findsNothing);
      expect(find.text('Angefragt'), findsOneWidget);
    });

    testWidgets('verlassen, während Seerr noch arbeitet: der Wunsch steht trotzdem da', (tester) async {
      seerr.hits.add(_film(1, 'Hafen'));
      await show(tester);
      await search(tester, 'Hafen');
      await tester.tap(find.text('Wünschen'));
      await tester.pumpWidget(const SizedBox());
      await settled(tester, db);
      expect((await rows(tester)).single.sentAt, isNotNull);
      expect(tester.takeException(), isNull);
    });
  });

  group('Deine Wünsche', () {
    setUp(connected);

    testWidgets('jeder mit seinem Stand, was da ist, liegt zugeklappt am Ende', (tester) async {
      await ask(tester, () => db.wishSent('Hafen', year: 2019, tmdbId: 1, kind: 'movie'));
      seerr
        ..has(1, 'movie', 1, status: 2, media: 3)
        ..has(2, 'tv', 2, status: 5, media: 5, seasons: [1])
        ..has(3, 'movie', 3, status: 3, media: 1);
      await show(tester);
      expect(find.text('Hafen'), findsOneWidget);
      expect(find.text('Wird geholt'), findsOneWidget);
      expect(find.text('Film von anderswo'), findsOneWidget);
      expect(find.text('Nicht angenommen'), findsOneWidget);
      expect(find.text('Ist da'), findsNothing);
      // den Titel kennt das Handy schon
      expect(seerr.asked.where((r) => r.url.path.endsWith('/movie/1')), isEmpty);
      await tap(tester, find.text('Schon da'));
      expect(find.text('Serie von anderswo'), findsOneWidget);
      expect(find.text('Ist da'), findsOneWidget);
    });

    testWidgets('noch keine', (tester) async {
      await show(tester);
      expect(find.text('Noch keine.'), findsOneWidget);
    });

    testWidgets('ohne Netz: Abgeschicktes vom Handy, merken geht, danach noch mal', (tester) async {
      await ask(tester, () => db.wishSent('Hafen', tmdbId: 1, kind: 'movie'));
      seerr.reachable = false;
      await show(tester);
      expect(find.text(seerrFault(TvHitch.unreachable)), findsOneWidget);
      expect(find.text('Abgeschickt'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Nebel');
      await tap(tester, find.text('Merken'));
      expect(find.text('Gemerkt'), findsOneWidget);
      await tap(tester, find.widgetWithText(FilledButton, 'Suchen'));
      expect(find.text(seerrFault(TvHitch.unreachable)), findsOneWidget);
      expect(find.text('Merken'), findsOneWidget);
      seerr
        ..reachable = true
        ..hits.add(_film(3, 'Nebel über der Marsch'));
      await tap(tester, find.text('Noch mal versuchen'));
      expect(find.text('Nebel über der Marsch'), findsOneWidget);
    });

    testWidgets('nur die eigenen Wünsche laden nicht: Suche und Treffer bleiben stehen', (tester) async {
      seerr
        ..odd['GET request'] = http.Response('', 500)
        ..hits.add(_film(1, 'Hafen'));
      await show(tester);
      await search(tester, 'Hafen');
      expect(find.text('1 Treffer'), findsOneWidget);
      final fault = find.text(seerrFault(TvHitch.unreachable));
      expect(tester.getTopLeft(fault).dy, greaterThan(tester.getTopLeft(find.text('Deine Wünsche')).dy));
      seerr
        ..odd.clear()
        ..has(11, 'movie', 9);
      await tap(tester, find.text('Noch mal versuchen'));
      expect(fault, findsNothing);
      expect(find.text('Angefragt'), findsOneWidget);
      expect(find.text('1 Treffer'), findsOneWidget);
      expect(seerr.asked.where((r) => r.url.path.endsWith('/search')), hasLength(1));
    });

    testWidgets('abgemeldet bleibt abgemeldet, auch wenn davor noch etwas lud', (tester) async {
      await ask(tester, () => db.keepWish('Nebel'));
      await show(tester);
      final hold = Completer<void>();
      store.hold = hold.future;
      await tap(tester, find.text('Löschen'));
      await tap(tester, find.text('Von Seerr abmelden'));
      await tap(tester, find.text('Abmelden'));
      expect(find.text('Seerr verbinden'), findsOneWidget);
      store.hold = null;
      hold.complete();
      await settled(tester, db);
      expect(find.text('Seerr verbinden'), findsOneWidget);
      expect(find.text('Von Seerr abmelden'), findsNothing);
      expect(find.text('Nebel'), findsNothing);
    });

    testWidgets('403 überall: kein neues Verbinden, der Zugang bleibt, mit VPN geht es von selbst weiter', (
      tester,
    ) async {
      final kept = store.entries['seerr'];
      seerr.odd
        ..['GET auth/me'] = http.Response('', 403)
        ..['GET settings/public'] = http.Response('', 403);
      await show(tester);
      expect(find.text(seerrFault(TvHitch.homeOnly)), findsOneWidget);
      expect(find.text('Neu verbinden'), findsNothing);
      expect(find.text('Merken'), findsOneWidget);
      expect(store.entries['seerr'], kept);
      seerr.odd.clear();
      await resume(tester);
      expect(find.text(seerrFault(TvHitch.homeOnly)), findsNothing);
    });

    testWidgets('abgelaufen: „Neu verbinden“ mit derselben Adresse', (tester) async {
      seerr.odd['GET auth/me'] = http.Response('{}', 403);
      await show(tester);
      expect(find.text('Bitte verbinde Seerr noch einmal.'), findsOneWidget);
      await tap(tester, find.text('Neu verbinden'));
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'https://wunsch.example/');
    });

    testWidgets('Abmelden, mit und ohne Netz', (tester) async {
      await show(tester);
      await tap(tester, find.text('Von Seerr abmelden'));
      await tap(tester, find.text('Verbunden bleiben'));
      expect(store.entries, contains('seerr'));
      seerr.reachable = false;
      await tap(tester, find.text('Von Seerr abmelden'));
      await tap(tester, find.text('Abmelden'));
      expect(store.entries, isEmpty);
      expect(find.text('Abgemeldet. In Seerr gilt die Anmeldung noch, bis sie abläuft.'), findsOneWidget);
      expect(find.text('Seerr verbinden'), findsOneWidget);
    });
  });

  testWidgets('von „Heute Abend läuft“ aus, auch ohne Jellyfin; bei „Aus“ fehlt der Knopf', (tester) async {
    await show(
      tester,
      page: TvScreen(db: db, seerr: seerr.dial),
    );
    await tap(tester, find.text('Etwas wünschen'));
    expect(find.byType(WishScreen), findsOneWidget);
    await ask(tester, () => db.savePrefs(const SettingsCompanion(tvOn: Value(false))));
    await show(
      tester,
      page: TvScreen(db: db, seerr: seerr.dial),
    );
    expect(find.text('Etwas wünschen'), findsNothing);
  });

  test('Staffeln in Worten', () {
    expect(seasonWords([2]), 'Staffel 2');
    expect(seasonWords([1, 2]), 'Staffel 1 und 2');
    expect(seasonWords([1, 2, 3, 4]), 'Staffel 1 bis 4');
    expect(seasonWords([1, 3, 5]), 'Staffel 1, 3 und 5');
  });

  for (final look in Brightness.values) {
    for (final wide in [320.0, 412.0]) {
      for (final scale in [1.0, 2.0]) {
        final name = 'wunsch-${look.name}-${wide.round()}-${(scale * 100).round()}';
        testWidgets('$name: Kontrast, Größe und Namen der Knöpfe', (tester) async {
          final semantics = tester.ensureSemantics();
          Future<void> check(String state) async {
            await takePicture(tester, '$name-$state');
            await expectLater(tester, meetsGuideline(textContrastGuideline));
            await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
            await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
            expect(tester.takeException(), isNull);
          }

          Future<void> open() => show(tester, look: look, scale: scale, wide: wide, tall: scale == 1 ? 1500 : 4200);

          await ask(tester, () => db.keepWish('Das Sommerhaus an der alten Mühlenstraße'));
          await open();
          await check('ohne');
          connected();
          seerr
            ..has(1, 'movie', 1)
            ..has(2, 'tv', 2, status: 2, media: 3, seasons: [1, 2])
            ..hits.addAll([
              _film(7, 'Donaudampfschifffahrtsgesellschaft'),
              _serie(4, 'Die Deichwacht', status: 4),
              _film(8, 'Hafen', status: 5),
            ]);
          await open();
          await check('wuensche');
          await search(tester, 'Hafen');
          await check('treffer');
          expect(find.bySemanticsLabel('Wünschen: Donaudampfschifffahrtsgesellschaft'), findsOneWidget);
          expect(find.bySemanticsLabel('Doch nicht: Film von anderswo'), findsOneWidget);
          await tap(tester, find.text('Mehr Staffeln'));
          await tap(tester, find.text('Selbst aussuchen'));
          await check('staffeln');
          await tester.tapAt(const Offset(100, 10));
          await settled(tester, db);
          seerr.reachable = false;
          await tap(tester, find.text('Wünschen'));
          await check('gescheitert');
          semantics.dispose();
        });
      }
    }
  }
}
