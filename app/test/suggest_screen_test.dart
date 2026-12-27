import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/film_marks.dart';
import 'package:schritt/data/signs.dart';
import 'package:schritt/data/wishes.dart';
import 'package:schritt/features/tv/suggest_screen.dart';
import 'package:schritt/features/tv/tv.dart';
import 'package:schritt/features/tv/tv_connect_screen.dart';
import 'package:schritt/features/tv/wish_screen.dart';
import 'package:schritt/src/rust/api/suggest.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/tv/jellyfin.dart';
import 'package:schritt/tv/seerr.dart';
import 'package:schritt/tv/shelf.dart';
import 'package:schritt/tv/tv_title.dart';

import 'fakes.dart';
import 'keystore.dart';
import 'pictures.dart';

// unter dem Schleier ist die Seite dahinter blass
final inSheet = CustomMinimumContrastGuideline(
  finder: find.descendant(of: find.byType(BottomSheet), matching: find.byType(Text)),
);

const _long = 'Donaudampfschifffahrtsgesellschaftskapitänsmütze und andere Geschichten aus einem sehr langen Sommer';
const _names = {
  11: 'Der stille Hafen',
  12: 'Zwei am Gipfel',
  13: 'Nebel über der Marsch',
  14: 'Kater Uwe',
  15: 'Das letzte Boot',
  16: 'Frisch gestrichen',
};

http.Response _json(Object? body, [int status = 200]) => http.Response.bytes(utf8.encode(jsonEncode(body)), status);

// Seerr mit erfundenen Titeln: 11 bis 16 sind Filme, 21 ist eine Serie
class _Seerr {
  final asked = <http.Request>[];
  final requests = <Map<String, Object?>>[];
  final names = {..._names};
  var reachable = true;
  // für alles, was eine Anmeldung braucht
  int? refuses;
  // für alles
  var fenced = false;
  // auf alles andere kommt Fehler 500
  Set<String>? only;
  var free = 410000000000;
  Uint8List? poster;
  var pictures = true;
  Completer<void>? hold;
  // Genre 35 nur bei diesen
  var funny = {12, 14, 16};
  var popular = <int>[];

  Iterable<String> get paths => asked.map((r) => r.url.path.replaceFirst('/api/v1/', ''));
  Iterable<String> get questions => paths.where((path) => !path.contains('imageproxy'));

  Map<String, Object?> _film(int id) => {
    'id': id,
    'title': names[id] ?? 'Film $id',
    'releaseDate': '20${10 + id % 10}-09-15',
    'genreIds': [funny.contains(id) ? 35 : 18],
    'voteAverage': 7.8,
    'voteCount': 4000,
    'posterPath': '/bild$id.jpg',
  };

  Map<String, Object?> get _serie => {
    'id': 21,
    'name': 'Leuchtturm Nord',
    'firstAirDate': '2022-03-04',
    'genreIds': [18],
    'voteAverage': 7.0,
    'voteCount': 900,
  };

  http.Client client() => MockClient((request) async {
    if (!reachable) throw http.ClientException('kein Netz', request.url);
    asked.add(request);
    await hold?.future;
    final path = request.url.path.replaceFirst('/api/v1/', '');
    if (fenced) return http.Response('', 403);
    if (refuses case final status? when path != 'settings/public') return _json({'error': 'nein'}, status);
    if (only case final only? when !only.contains(path)) return _json({'message': 'kaputt'}, 500);
    if (path.contains('imageproxy')) {
      return poster == null ? http.Response('', 404) : http.Response.bytes(poster!, 200);
    }
    switch ((request.method, path)) {
      case ('GET', 'settings/public'):
        return _json({'cacheImages': pictures});
      case ('GET', 'auth/me'):
        return _json({'id': 7});
      // je Ausgangspunkt zwei, mehr zeigt die Regel davon nicht
      case ('GET', 'movie/1/recommendations'):
        return _json({
          'results': [_film(11), _film(12)],
        });
      case ('GET', 'movie/2/recommendations'):
        return _json({
          'results': [_film(13), _film(14)],
        });
      case ('GET', 'movie/3/recommendations'):
        return _json({
          'results': [_film(15), _film(16)],
        });
      case ('GET', final near) when near.endsWith('/recommendations') || near.endsWith('/similar'):
        return _json({'results': <Object?>[]});
      case ('GET', 'discover/tv'):
        return _json({
          'results': [_serie],
        });
      case ('GET', 'discover/movies'):
        return _json({
          'results': [...popular.map(_film)],
        });
      case ('GET', 'tv/21'):
        return _json({
          ..._serie,
          'episodeRunTime': [50],
          'seasons': [
            {'seasonNumber': 1, 'episodeCount': 8},
            {'seasonNumber': 2, 'episodeCount': 8},
          ],
        });
      case ('GET', final movie) when movie.startsWith('movie/'):
        return _json({
          ..._film(int.parse(movie.substring(6))),
          'runtime': 155,
          'releases': {
            'results': [
              {
                'iso_3166_1': 'DE',
                'release_dates': [
                  {'certification': '12'},
                ],
              },
            ],
          },
        });
      case ('GET', 'service/radarr' || 'service/sonarr'):
        return _json([
          {'id': 1, 'is4k': false, 'isDefault': true, 'activeDirectory': '/a'},
        ]);
      case ('GET', 'service/radarr/1' || 'service/sonarr/1'):
        return _json({
          'rootFolders': [
            {'path': '/a', 'freeSpace': free},
          ],
        });
      case ('GET', 'request'):
        return _json({'results': requests});
      case ('POST', 'request'):
        final body = jsonDecode(request.body) as Map<String, Object?>;
        requests.insert(0, {
          'id': 50 + requests.length,
          'type': body['mediaType'],
          'status': 1,
          'is4k': false,
          'media': {'tmdbId': body['mediaId'], 'status': 2, 'status4k': 1},
          'seasons': [
            for (final n in [...?(body['seasons'] as List?)]) {'seasonNumber': n, 'status': 1},
          ],
        });
        return _json(requests.first, 201);
      case ('DELETE', final gone):
        requests.removeWhere((r) => gone == 'request/${r['id']}');
        return http.Response('', 204);
      default:
        return http.Response('', 404);
    }
  });

  SeerrClient dial(Uri base) => SeerrClient(base, client: client);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DatedDb db;
  late _Seerr seerr;
  late Keystore store;
  late DateTime now;
  late Directory dir;
  // Jellyfin, von dem die Proben für die Größe kommen
  late int filmStatus;
  late int sized;
  Completer<void>? filmHold;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });
  setUp(() async {
    rootBundle.clear();
    now = DateTime(2026, 12, 25, 20);
    dir = await Directory.systemTemp.createTemp('suggest_screen_test');
    store = Keystore()..plugIn();
    store.entries['seerr'] = jsonEncode(
      SeerrAccess(base: Uri.parse('https://wunsch.example/'), cookie: 'connect.sid=sitzung-7731'),
    );
    seerr = _Seerr();
    filmStatus = 200;
    sized = 0;
    filmHold = null;
    db = (await bareDb(dir: dir))..day = '2026-12-25';
  });
  tearDown(() async {
    store.unplug();
    await db.close();
    await dir.delete(recursive: true);
  });

  TvShelf shelf(int count) => TvShelf(
    base: 'https://film.example/',
    userId: 'nutzer-1',
    whole: now,
    asked: now,
    titles: [
      for (var n = 1; n <= count; n++)
        TvTitle.fromJellyfin({
          'Id': 'f$n',
          'Name': n == 1 ? 'Arrival' : 'Eigener $n',
          'Type': 'Movie',
          'ProductionYear': 2010 + n,
          'Genres': ['Drama'],
          'ProviderIds': {'Tmdb': '$n'},
          'UserData': {'Played': true},
        }),
    ],
  );

  final jellyfin = JellyfinClient(
    Uri.parse('https://film.example/'),
    'geraet-1',
    client: () => MockClient((_) async {
      sized++;
      await filmHold?.future;
      return _json({
        'Items': [
          for (var n = 0; n < 5; n++)
            {
              'RunTimeTicks': 60000000000,
              'MediaSources': [
                {'Size': 7000000000},
              ],
            },
        ],
      }, filmStatus);
    }),
  );

  void nextDay() {
    now = DateTime(2026, 12, 26, 8);
    db.day = '2026-12-26';
  }

  Future<void> calm(WidgetTester tester) async {
    for (var i = 0; i < 3; i++) {
      await settled(tester, db);
    }
  }

  Future<void> show(
    WidgetTester tester, {
    double scale = 1,
    Brightness look = Brightness.light,
    double tall = 1500,
    double wide = 360,
    int own = 3,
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
          home: SuggestScreen(
            db: db,
            shelf: shelf(own),
            access: TvAccess(
              base: Uri.parse('https://film.example/'),
              deviceId: 'geraet-1',
              userId: 'nutzer-1',
              token: 'schluessel-7731',
            ),
            jellyfin: jellyfin,
            dial: seerr.dial,
            now: () => now,
            cache: () async => dir,
          ),
        ),
      ),
    );
    await calm(tester);
  }

  // TapPause sperrt nach jedem Tipp alle Knöpfe kurz, nach dem eigenen länger
  Future<void> pause(WidgetTester tester) =>
      tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1100)));

  Future<void> tap(WidgetTester tester, Finder f) async {
    await pause(tester);
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await calm(tester);
  }

  Finder of(String word, String title) => find.bySemanticsLabel('$word: $title');

  // in der Reihenfolge auf der Seite
  List<String> shown(WidgetTester tester) => [
    for (final text in tester.widgetList<Text>(find.byType(Text)))
      if (seerr.names.containsValue(text.data) || text.data == 'Leuchtturm Nord') text.data!,
  ];

  Future<List<WishRow>> rows(WidgetTester tester) async => (await tester.runAsync(db.wishRows))!;

  Future<List<int?>> leftOut(WidgetTester tester) async => [
    for (final mark in (await tester.runAsync(db.leftOutFilms))!) mark.tmdbId,
  ];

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
    await calm(tester);
  }

  group('Karten', () {
    testWidgets('drei mit Zeile, Grund und Größe, unten Platz und TMDB', (tester) async {
      await show(tester);
      expect(shown(tester), hasLength(3));
      expect(shown(tester).first, 'Der stille Hafen');
      expect(find.text('Film · 2011 · 2\u00a0Std 35\u00a0Min · FSK\u00a012'), findsOneWidget);
      expect(find.text('Weil du „Arrival“ gesehen hast.'), findsWidgets);
      expect(find.text('Braucht etwa 11\u00a0GB.'), findsWidgets);
      expect(find.text('Auf dem Server sind noch etwa 410\u00a0GB frei.'), findsOneWidget);
      expect(find.textContaining('This application uses TMDB', findRichText: true), findsOneWidget);
    });

    testWidgets('der zweite Besuch am selben Tag fragt nichts, am nächsten Tag schon', (tester) async {
      await show(tester);
      final before = shown(tester);
      await tester.pumpWidget(const SizedBox());
      seerr.asked.clear();
      await show(tester);
      expect(shown(tester), before);
      expect(seerr.questions, isEmpty);
      expect(find.text('Braucht etwa 11\u00a0GB.'), findsWidgets);
      nextDay();
      await resume(tester);
      expect(seerr.questions, contains('discover/tv'));
    });

    testWidgets('nach Mitternacht gilt noch derselbe Tag, neu gefragt wird erst nach der Tagesgrenze', (tester) async {
      now = DateTime(2026, 12, 25, 23, 40);
      await show(tester);
      seerr.asked.clear();
      now = DateTime(2026, 12, 26, 0, 10);
      await resume(tester);
      expect(seerr.questions, isEmpty);
      now = DateTime(2026, 12, 26, 4, 10);
      db.day = '2026-12-26';
      await resume(tester);
      expect(seerr.questions, contains('discover/tv'));
    });

    testWidgets('wer geht, bevor der Platz da ist, sieht ihn beim nächsten Besuch', (tester) async {
      filmHold = Completer();
      await show(tester);
      expect(shown(tester), hasLength(3));
      expect(find.textContaining('Braucht'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      filmHold!.complete();
      filmHold = null;
      seerr.asked.clear();
      await show(tester);
      expect(find.text('Braucht etwa 11\u00a0GB.'), findsWidgets);
      expect(find.text('Auf dem Server sind noch etwa 410\u00a0GB frei.'), findsOneWidget);
      expect(seerr.questions, everyElement(startsWith('service/')));
    });

    testWidgets('ein Fehler beim Platz zählt nicht als gemessen, was da ist, steht trotzdem da', (tester) async {
      filmStatus = 500;
      await show(tester);
      expect(find.textContaining('Braucht'), findsNothing);
      expect(find.text('Auf dem Server sind noch etwa 410\u00a0GB frei.'), findsOneWidget);
      // das Speichern der Karte darf den halben Stand nicht festhalten
      await tap(tester, of('Nicht jetzt', shown(tester).first));
      await tester.pumpWidget(const SizedBox());
      filmStatus = 200;
      await show(tester);
      expect(find.text('Braucht etwa 11\u00a0GB.'), findsWidgets);
      final once = sized;
      await tester.pumpWidget(const SizedBox());
      await show(tester);
      expect(sized, once);
    });

    testWidgets('ist so viel nicht mehr frei, steht das da', (tester) async {
      seerr.free = 5000000000;
      await show(tester);
      expect(find.text('Braucht etwa 11\u00a0GB. So viel ist nicht mehr frei.'), findsWidgets);
    });

    testWidgets('„Andere“ blättert und beginnt wieder vorn', (tester) async {
      await show(tester);
      final first = shown(tester);
      await tap(tester, find.text('Andere'));
      expect(shown(tester).toSet().intersection(first.toSet()), isEmpty);
      // sieben Titel sind drei Runden
      await tap(tester, find.text('Andere'));
      await tap(tester, find.text('Andere'));
      expect(shown(tester), first);
    });

    testWidgets('nach „Andere“ steht die erste neue Karte oben', (tester) async {
      await show(tester, tall: 700);
      await tap(tester, find.text('Andere'));
      expect(tester.getTopLeft(find.text(shown(tester).first)).dy, inInclusiveRange(0, 200));
    });

    testWidgets('in der kleineren Ansicht nur eine Karte', (tester) async {
      await tester.runAsync(() => db.startSmallView('2026-12-25', 3));
      await show(tester);
      expect(shown(tester), hasLength(1));
      await tap(tester, find.text('Andere'));
      expect(shown(tester), hasLength(1));
    });

    testWidgets('Plakate reagieren nicht auf Tippen und kommen über Seerr', (tester) async {
      await show(tester);
      expect(seerr.asked.where((r) => r.url.path.startsWith('/imageproxy/tmdb/t/p/w342/')), isNotEmpty);
      expect(seerr.asked.map((r) => r.url.host).toSet(), {'wunsch.example'});
      await tester.tapAt(tester.getCenter(find.byType(ClipRRect).first));
      await calm(tester);
      expect(find.byType(SuggestScreen), findsOneWidget);
      expect(await rows(tester), isEmpty);
    });

    testWidgets('gibt Seerr keine Plakate weiter, steht der Weg da, nach dem Einschalten kommen sie am selben Tag', (
      tester,
    ) async {
      seerr.pictures = false;
      await show(tester);
      expect(find.textContaining('„Bild-Caching“'), findsOneWidget);
      expect(seerr.paths.where((path) => path.contains('imageproxy')), isEmpty);
      seerr.pictures = true;
      await show(tester);
      expect(find.textContaining('„Bild-Caching“'), findsNothing);
      expect(seerr.paths.where((path) => path.contains('imageproxy')), isNotEmpty);
    });
  });

  group('Wünschen', () {
    testWidgets('die Karte bleibt an ihrem Platz und sagt, dass der Titel auf der Liste steht', (tester) async {
      await show(tester);
      final before = shown(tester);
      // die Serie fragt erst nach Staffeln
      final second = before[1];
      expect(second, isNot('Leuchtturm Nord'));
      await tap(tester, of('Wünschen', second));
      expect(find.text('Gewünscht: $second'), findsOneWidget);
      expect(find.text('Steht auf der Liste.'), findsOneWidget);
      expect(shown(tester), before);
      expect(of('Wünschen', second), findsNothing);
      expect((await rows(tester)).single.title, second);
      // auch wenn am nächsten Tag neue Vorschläge kommen, solange die Seite offen ist
      nextDay();
      await resume(tester);
      expect(shown(tester)[1], second);
      expect(find.text('Steht auf der Liste.'), findsOneWidget);
      // beim nächsten Öffnen nicht mehr
      await tester.pumpWidget(const SizedBox());
      await show(tester);
      expect(shown(tester), isNot(contains(second)));
    });

    testWidgets('„Doch nicht“ nimmt es zurück', (tester) async {
      await show(tester);
      final first = shown(tester).first;
      await tap(tester, of('Wünschen', first));
      await tap(tester, find.text('Doch nicht'));
      expect(find.text('Steht auf der Liste.'), findsNothing);
      expect(of('Wünschen', first), findsOneWidget);
      expect(seerr.requests, isEmpty);
      expect(await rows(tester), isEmpty);
    });

    testWidgets('bei Serien mit Staffelwahl', (tester) async {
      await show(tester);
      await tap(tester, find.text('Serie'));
      expect(shown(tester), ['Leuchtturm Nord']);
      expect(find.textContaining('Staffel\u00a01 braucht etwa 28\u00a0GB.'), findsOneWidget);
      await tap(tester, of('Wünschen', 'Leuchtturm Nord'));
      expect(find.text('Welche Staffeln?'), findsOneWidget);
      await tap(tester, find.text('Alle Staffeln'));
      await tap(tester, find.widgetWithText(FilledButton, 'Wünschen'));
      expect((await rows(tester)).single.picked, [1, 2]);
      expect(find.text('Steht auf der Liste.'), findsOneWidget);
    });

    testWidgets('Seerr fällt dabei aus: noch mal versuchen oder merken', (tester) async {
      await show(tester);
      final first = shown(tester).first;
      seerr.reachable = false;
      await tap(tester, of('Wünschen', first));
      expect(find.text('Ich erreiche Seerr gerade nicht. Bist du im richtigen Netz?'), findsOneWidget);
      await tap(tester, of('Merken', first));
      expect(find.text('Gemerkt.'), findsOneWidget);
      expect((await rows(tester)).single.sentAt, isNull);
      await tap(tester, find.text('Rückgängig'));
      expect(find.text('Gemerkt.'), findsNothing);
      expect(of('Wünschen', first), findsOneWidget);
    });
  });

  group('Weglassen', () {
    testWidgets('„Nichts für mich“: Karte weg, die nächste rückt nach, „Rückgängig“ holt sie an ihren Platz', (
      tester,
    ) async {
      await show(tester);
      final before = shown(tester);
      await tap(tester, of('Nichts für mich', before.first));
      expect(find.text('Kommt nicht wieder: ${before.first}'), findsOneWidget);
      expect(shown(tester), hasLength(3));
      expect(shown(tester).take(2), before.skip(1));
      expect(await leftOut(tester), [11]);
      await tap(tester, find.text('Rückgängig'));
      expect(shown(tester), before);
      expect(await leftOut(tester), isEmpty);
    });

    testWidgets('ein Doppeltipp trifft nicht die nachgerückte Karte', (tester) async {
      await show(tester);
      await pause(tester);
      final at = tester.getCenter(of('Nichts für mich', shown(tester).first));
      await tester.tapAt(at);
      await tester.pump();
      await tester.tapAt(at);
      await calm(tester);
      expect(await leftOut(tester), hasLength(1));
    });

    testWidgets('lässt es sich nicht speichern, bleibt die Karte', (tester) async {
      await tester.runAsync(
        () => db.customStatement(
          "CREATE TRIGGER voll BEFORE INSERT ON film_marks BEGIN SELECT RAISE(ABORT, 'voll'); END",
        ),
      );
      await show(tester);
      final before = shown(tester);
      await tap(tester, of('Nichts für mich', before.first));
      expect(find.text(notSaved), findsOneWidget);
      expect(shown(tester), before);
    });

    testWidgets('„Nicht jetzt“ gilt für heute, auch nach dem Schließen', (tester) async {
      await show(tester);
      final first = shown(tester).first;
      await tap(tester, of('Nicht jetzt', first));
      expect(find.text('Heute nicht mehr: $first'), findsOneWidget);
      expect(shown(tester), isNot(contains(first)));
      expect(await leftOut(tester), isEmpty);
      await tester.pumpWidget(const SizedBox());
      await show(tester);
      expect(shown(tester), isNot(contains(first)));
      await tester.pumpWidget(const SizedBox());
      nextDay();
      await show(tester);
      expect(shown(tester), contains(first));
    });

    testWidgets('„Rückgängig“ nach einem anderen Chip stellt nichts Unpassendes hin', (tester) async {
      await show(tester);
      final first = shown(tester).first;
      await tap(tester, of('Nicht jetzt', first));
      await tap(tester, find.text('Serie'));
      await tap(tester, find.text('Rückgängig'));
      expect(shown(tester), ['Leuchtturm Nord']);
      await tap(tester, find.text('Film'));
      expect(shown(tester), contains(first));
    });
  });

  group('Laune', () {
    testWidgets('reichen die Vorschläge, fragt der Chip nichts nach', (tester) async {
      await show(tester);
      seerr.asked.clear();
      await tap(tester, find.text('Zum Lachen'));
      expect(shown(tester), unorderedEquals(['Zwei am Gipfel', 'Kater Uwe', 'Frisch gestrichen']));
      expect(seerr.questions, isEmpty);
    });

    testWidgets('reichen sie nicht, einmal am Tag', (tester) async {
      seerr
        ..funny = {12, 31, 32}
        ..names.addAll({31: 'Heiter bis wolkig', 32: 'Tante Käthe zieht um'});
      await show(tester);
      seerr
        ..asked.clear()
        ..popular = [31, 32];
      await tap(tester, find.text('Zum Lachen'));
      expect(shown(tester), containsAll(['Zwei am Gipfel', 'Heiter bis wolkig', 'Tante Käthe zieht um']));
      expect(seerr.questions, ['discover/movies', 'movie/31', 'movie/32']);
      seerr.asked.clear();
      await tap(tester, find.text('Spannend'));
      expect(find.text('Dazu finde ich gerade nichts.'), findsOneWidget);
      expect(seerr.questions, ['discover/movies']);
      seerr.asked.clear();
      await tap(tester, find.text('Egal wonach'));
      await tap(tester, find.text('Spannend'));
      expect(seerr.questions, isEmpty);
    });
  });

  group('Zustände', () {
    testWidgets('zu wenig Titel: „Etwas wünschen“', (tester) async {
      await show(tester, own: 2);
      expect(find.text('Dafür ist noch zu wenig da. Such dir etwas aus.'), findsOneWidget);
      expect(seerr.asked, isEmpty);
      await tap(tester, find.text('Etwas wünschen'));
      expect(find.byType(WishScreen), findsOneWidget);
    });

    testWidgets('ohne Seerr: verbinden', (tester) async {
      store.entries.clear();
      await show(tester);
      expect(find.text('Für neue Titel brauche ich Seerr.'), findsOneWidget);
      await tap(tester, find.text('Seerr verbinden'));
      expect(find.byType(SeerrConnectScreen), findsOneWidget);
    });

    testWidgets('beim Laden ein Satz, alte Vorschläge bleiben stehen', (tester) async {
      seerr.hold = Completer();
      await show(tester);
      expect(find.text('Ich schaue, was zu dir passt …'), findsOneWidget);
      seerr.hold!.complete();
      await calm(tester);
      expect(find.text('Ich schaue, was zu dir passt …'), findsNothing);
      expect(shown(tester), hasLength(3));
      seerr.hold = Completer();
      nextDay();
      await resume(tester);
      expect(find.text('Ich schaue, was zu dir passt …'), findsOneWidget);
      expect(shown(tester), hasLength(3));
      seerr.hold!.complete();
      await calm(tester);
    });

    testWidgets('während neue kommen, lassen sich die alten weglassen', (tester) async {
      await show(tester);
      final [no, later, ...] = shown(tester);
      seerr.hold = Completer();
      nextDay();
      await resume(tester);
      await tap(tester, of('Nichts für mich', no));
      await tap(tester, of('Nicht jetzt', later));
      seerr.hold!.complete();
      await calm(tester);
      expect(find.text('Ich schaue, was zu dir passt …'), findsNothing);
      expect(shown(tester), hasLength(3));
      for (var round = 0; round < 3; round++) {
        expect(shown(tester), isNot(anyOf(contains(no), contains(later))));
        if (find.text('Andere').evaluate().isNotEmpty) await tap(tester, find.text('Andere'));
      }
    });

    testWidgets('Seerr ist weit weg: alte Vorschläge, merken statt wünschen, später noch mal', (tester) async {
      await show(tester);
      final first = shown(tester).first;
      await tester.pumpWidget(const SizedBox());
      seerr.reachable = false;
      nextDay();
      await show(tester);
      expect(find.text('Ich erreiche Seerr gerade nicht. Bist du im richtigen Netz?'), findsOneWidget);
      expect(find.text('Wünschen'), findsNothing);
      await tap(tester, of('Merken', first));
      expect(find.text('Gemerkt.'), findsOneWidget);
      seerr.reachable = true;
      await tap(tester, find.text('Noch mal versuchen'));
      expect(find.text('Wünschen'), findsWidgets);
      expect(find.text('Gemerkt.'), findsOneWidget);
    });

    testWidgets('antwortet Seerr nur halb, bleiben die alten Vorschläge, der Fehler steht da', (tester) async {
      await show(tester);
      final before = shown(tester);
      nextDay();
      seerr.only = {'settings/public', 'discover/tv', 'tv/21'};
      await resume(tester);
      expect(shown(tester), before);
      expect(find.text('Ich erreiche Seerr gerade nicht. Bist du im richtigen Netz?'), findsOneWidget);
      seerr
        ..only = null
        ..asked.clear();
      await tap(tester, find.text('Noch mal versuchen'));
      expect(seerr.questions, contains('discover/movies'));
      expect(find.text('Noch mal versuchen'), findsNothing);
      expect(shown(tester), hasLength(3));
    });

    testWidgets('ohne alten Stand steht da, was kam, und gilt nicht für den Tag', (tester) async {
      seerr.only = {'settings/public', 'discover/tv', 'tv/21'};
      await show(tester);
      expect(shown(tester), ['Leuchtturm Nord']);
      expect(find.text('Noch mal versuchen'), findsOneWidget);
      // ein Chip fragt nicht jedes Mal alles neu
      seerr.asked.clear();
      await tap(tester, find.text('Zum Lachen'));
      await tap(
        tester,
        find.text('Egal wonach').evaluate().isEmpty ? find.text('Egal').first : find.text('Egal wonach'),
      );
      expect(seerr.questions, isEmpty);
      await tap(tester, of('Nicht jetzt', 'Leuchtturm Nord'));
      await tester.pumpWidget(const SizedBox());
      seerr.only = null;
      await show(tester);
      expect(find.text('Noch mal versuchen'), findsNothing);
      expect(shown(tester), hasLength(3));
      await tap(tester, find.text('Serie'));
      expect(shown(tester), isEmpty);
    });

    testWidgets('zwei Tipps auf „Noch mal versuchen“ laden nur einmal', (tester) async {
      seerr.reachable = false;
      await show(tester);
      seerr.reachable = true;
      await pause(tester);
      final at = tester.getCenter(find.text('Noch mal versuchen'));
      await tester.tapAt(at);
      await tester.tapAt(at);
      await calm(tester);
      expect(seerr.questions.where((path) => path == 'discover/tv'), hasLength(1));
      expect(shown(tester), hasLength(3));
    });

    testWidgets('scheitert nur die Laune, verschwindet der Fehler mit dem nächsten Chip', (tester) async {
      await show(tester);
      seerr.reachable = false;
      await tap(tester, find.text('Spannend'));
      expect(find.text('Ich erreiche Seerr gerade nicht. Bist du im richtigen Netz?'), findsOneWidget);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Egal').first);
      expect(find.text('Ich erreiche Seerr gerade nicht. Bist du im richtigen Netz?'), findsNothing);
      expect(find.text('Wünschen'), findsNWidgets(3));
    });

    testWidgets('403 überall: alte Vorschläge, kein neues Verbinden, der Zugang bleibt', (tester) async {
      await show(tester);
      final before = shown(tester);
      final kept = store.entries['seerr'];
      seerr.fenced = true;
      nextDay();
      await resume(tester);
      expect(find.text(seerrFault(TvHitch.homeOnly)), findsOneWidget);
      expect(shown(tester), before);
      expect(find.text('Neu verbinden'), findsNothing);
      expect(find.text('Noch mal versuchen'), findsOneWidget);
      expect(store.entries['seerr'], kept);
      seerr.fenced = false;
      await resume(tester);
      expect(find.text(seerrFault(TvHitch.homeOnly)), findsNothing);
    });

    testWidgets('Sitzung abgelaufen: neu verbinden', (tester) async {
      seerr.refuses = 403;
      await show(tester);
      expect(find.text('Bitte verbinde Seerr noch einmal.'), findsOneWidget);
      await tap(tester, find.text('Neu verbinden'));
      expect(find.byType(SeerrConnectScreen), findsOneWidget);
    });

    testWidgets('eine Altersfreigabe lässt weg, was darüber oder unbekannt ist', (tester) async {
      await tester.runAsync(() => db.setFilmAge(6));
      await show(tester);
      expect(find.text('Dazu finde ich gerade nichts.'), findsOneWidget);
      expect(find.text('Egal wonach'), findsNothing);
    });
  });

  group('Was ich vorschlage', () {
    Future<void> open(WidgetTester tester) => tap(tester, find.text('Was ich vorschlage'));
    Finder chip(String word) => find.widgetWithText(ChoiceChip, word);
    bool picked(WidgetTester tester, String word) => tester.widget<ChoiceChip>(chip(word)).selected;

    testWidgets('Altersfreigabe gilt gleich nach dem Schließen und bleibt', (tester) async {
      await show(tester);
      await open(tester);
      expect(picked(tester, 'Alles'), isTrue);
      expect(find.text('Titel ohne bekannte Freigabe lasse ich dann auch weg.'), findsNothing);
      await tap(tester, chip('bis 12'));
      expect(find.text('Titel ohne bekannte Freigabe lasse ich dann auch weg.'), findsOneWidget);
      await tap(tester, find.text('Fertig'));
      // die Serie hat keine Freigabe
      await tap(tester, find.text('Serie'));
      expect(find.text('Dazu finde ich gerade nichts.'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await show(tester);
      await open(tester);
      expect(picked(tester, 'bis 12'), isTrue);
    });

    testWidgets('„Nie vorschlagen“: Krieg meint Filme und Serien, der Rest hinter „Mehr Genres“', (tester) async {
      await show(tester, tall: 2400);
      expect(shown(tester), contains('Der stille Hafen'));
      await open(tester);
      await tap(tester, chip('Krieg'));
      expect((await tester.runAsync(db.filmStand))!.never, [10752, 10768]);
      expect(chip('Drama'), findsNothing);
      await tap(tester, find.text('Mehr Genres'));
      expect(chip('Kriegsfilm'), findsNothing);
      await tap(tester, chip('Drama'));
      await tap(tester, chip('Krieg'));
      expect((await tester.runAsync(db.filmStand))!.never, [18]);
      await tap(tester, find.text('Fertig'));
      expect(shown(tester), unorderedEquals(['Zwei am Gipfel', 'Kater Uwe', 'Frisch gestrichen']));
      await open(tester);
      expect(picked(tester, 'Drama'), isTrue);
    });

    testWidgets('„Weggelassen“: doch wieder zeigen, und zurück', (tester) async {
      await show(tester);
      final first = shown(tester).first;
      await open(tester);
      expect(find.text('Weggelassen'), findsNothing);
      await tap(tester, find.text('Fertig'));
      await tap(tester, of('Nichts für mich', first));
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      await open(tester);
      expect(find.text('Film · 2011'), findsOneWidget);
      await tap(tester, of('Doch wieder zeigen', first));
      expect(find.text('Darf wieder vorkommen.'), findsOneWidget);
      expect(await leftOut(tester), isEmpty);
      await tap(tester, of('Weglassen', first));
      expect(await leftOut(tester), [11]);
      await tap(tester, of('Doch wieder zeigen', first));
      await tap(tester, find.text('Fertig'));
      expect(shown(tester), contains(first));
    });

    testWidgets('viele Weggelassene erst auf „Alle zeigen“', (tester) async {
      await tester.runAsync(() async {
        for (var n = 1; n <= 8; n++) {
          await db.refuseFilm('Weg $n', FilmId(series: false, number: 700 + n));
        }
      });
      await show(tester);
      await open(tester);
      expect(find.textContaining(RegExp(r'^Weg \d$')), findsNWidgets(5));
      await tap(tester, find.text('Alle 8 zeigen'));
      expect(find.textContaining(RegExp(r'^Weg \d$')), findsNWidgets(8));
    });

    testWidgets('lässt es sich nicht speichern, springt der Chip zurück und es steht da', (tester) async {
      await show(tester);
      await open(tester);
      await tester.runAsync(
        () =>
            db.customStatement("CREATE TRIGGER voll BEFORE UPDATE ON settings BEGIN SELECT RAISE(ABORT, 'voll'); END"),
      );
      await tap(tester, chip('bis 16'));
      expect((picked(tester, 'Alles'), picked(tester, 'bis 16')), (true, false));
      expect(find.text(notSaved), findsOneWidget);
    });

    testWidgets('nichts geändert: die Karten bleiben, wo sie sind', (tester) async {
      await show(tester);
      await tap(tester, find.text('Andere'));
      final second = shown(tester);
      await open(tester);
      await tap(tester, find.text('Fertig'));
      expect(shown(tester), second);
    });
  });

  testWidgets('das Logo von TMDB steht über dem Satz, kleiner als der Seitentitel', (tester) async {
    await show(tester);
    await tester.runAsync(() => rootBundle.load('assets/tmdb/logo.png'));
    final logo = find.bySemanticsLabel('TMDB');
    expect(tester.getSize(logo).height, 16);
    expect(tester.getBottomLeft(logo).dy, lessThan(tester.getTopLeft(find.textContaining('This application')).dy));
  });

  for (final look in Brightness.values) {
    for (final scale in [1.0, 2.0]) {
      final name = 'passt-${look.name}-${(scale * 100).round()}';
      testWidgets('$name: Kontrast, Größe und Namen der Knöpfe', (tester) async {
        Future<void> guidelines(String state) async {
          await takePicture(tester, '$name-$state');
          await expectLater(tester, meetsGuideline(textContrastGuideline));
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          expect(tester.takeException(), isNull);
        }

        final tall = scale == 1 ? 1500.0 : 3600.0;
        seerr
          ..names[12] = _long
          ..poster = (await tester.runAsync(() => File('assets/heads/07.webp').readAsBytes()));
        await show(tester, look: look, scale: scale, tall: tall);
        await guidelines('karten');
        await tester.runAsync(() async {
          await db.setFilmAge(16);
          await db.refuseFilm(_long, const FilmId(series: false, number: 700), year: 2014);
          await db.refuseFilm('Leuchtturm Süd', const FilmId(series: true, number: 701));
        });
        await tap(tester, find.text('Was ich vorschlage'));
        await tap(tester, of('Doch wieder zeigen', 'Leuchtturm Süd'));
        await takePicture(tester, '$name-blatt');
        await expectLater(tester, meetsGuideline(inSheet));
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        expect(tester.takeException(), isNull);
        await tap(tester, find.text('Fertig'));
        await tap(tester, of('Wünschen', 'Der stille Hafen'));
        await tester.pump(const Duration(seconds: 6));
        await tester.pumpAndSettle();
        await guidelines('gewuenscht');
        seerr.reachable = false;
        await tap(tester, of('Wünschen', shown(tester)[1]));
        await guidelines('gescheitert');
        await tap(tester, find.text('Spannend'));
        await guidelines('nichts');
        await tester.pumpWidget(const SizedBox());
        nextDay();
        await show(tester, look: look, scale: scale, tall: tall);
        await guidelines('ohne-netz');
        await tester.pumpWidget(const SizedBox());
        store.entries.clear();
        await show(tester, look: look, scale: scale, tall: 800);
        await guidelines('nicht-verbunden');
      });
    }
  }
}
