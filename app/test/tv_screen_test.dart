import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/evening.dart';
import 'package:schritt/features/shell/suggestions.dart' show MarkedChip;
import 'package:schritt/features/tv/tv.dart';
import 'package:schritt/features/tv/tv_connect_screen.dart';
import 'package:schritt/features/tv/tv_screen.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/tv/jellyfin.dart';

import 'fakes.dart';
import 'keystore.dart';
import 'pictures.dart';

// der Titel steht auf dem Foto des Tages, das jeden Tag ein anderes ist
final belowHead = CustomMinimumContrastGuideline(
  finder: find.byWidgetPredicate((w) => w is Text && w.style?.color != Colors.white),
);

const _minute = 600000000;

Map<String, Object?> _film(String id, String name, int minutes, List<String> genres, {bool played = false}) => {
  'Id': id,
  'Name': name,
  'Genres': genres,
  'RunTimeTicks': minutes * _minute,
  'ImageTags': {'Primary': 'bild-$id'},
  'UserData': {'Played': played},
};

Map<String, Object?> _folge(String id, String series, int number, int minutes, {int seen = 0}) => {
  'Id': id,
  'Name': 'Folge $id',
  'SeriesName': series,
  'SeriesId': 'serie-$series',
  'IndexNumber': number,
  'RunTimeTicks': minutes * _minute,
  'UserData': {'PlaybackPositionTicks': seen * _minute},
};

Map<String, Object?> _tv(String id, String name, {String user = 'nutzer-1'}) => {
  'Id': id,
  'UserId': user,
  'UserName': user == 'nutzer-1' ? 'Testperson' : 'Mitbewohner',
  'Client': 'Jellyfin for Android TV',
  'DeviceName': name,
  'DeviceId': 'geraet-$id',
  'PlayableMediaTypes': ['Video', 'Audio'],
  'SupportsRemoteControl': true,
};

Map<String, Object?> _page(List<Object?> items) => {'Items': items, 'TotalRecordCount': items.length};

// Jellyfin mit erfundenen Titeln; ein Pfad ohne Antwort ist 404
class _Jellyfin {
  final answers = <String, FutureOr<http.Response> Function(http.Request)>{};
  final asked = <http.Request>[];
  var reachable = true;

  void says(String path, Object? body, [int status = 200]) =>
      answers[path] = (_) => http.Response.bytes(utf8.encode(jsonEncode(body)), status);

  void collection({List<Object?> resume = const [], List<Object?> nextUp = const [], List<Object?> movies = const []}) {
    says('/UserItems/Resume', _page(resume));
    says('/Shows/NextUp', _page(nextUp));
    answers['/Items'] = (request) => http.Response.bytes(
      utf8.encode(
        jsonEncode(
          _page(
            request.url.queryParameters.containsKey('ids')
                ? [
                    {
                      'Id': 'serie-Leuchtturm Nord',
                      'Name': 'Leuchtturm Nord',
                      'Genres': ['Drama'],
                    },
                    {
                      'Id': 'serie-Kater Uwe',
                      'Name': 'Kater Uwe',
                      'Genres': ['Komödie'],
                    },
                  ]
                : movies,
          ),
        ),
      ),
      200,
    );
  }

  http.Client client() => MockClient((request) async {
    if (!reachable) throw http.ClientException('kein Netz', request.url);
    asked.add(request);
    return await answers[request.url.path]?.call(request) ?? http.Response('', 404);
  });

  JellyfinClient dial(Uri base, String deviceId) =>
      JellyfinClient(base, deviceId, client: client, pause: const Duration(milliseconds: 10));
}

// antwortet nie, merkt sich aber, was abgebrochen wurde
class _Silent extends http.BaseClient {
  _Silent(this.cut, {this.rest});

  final List<String> cut;
  // beantwortet alles außer dem Start auf dem Fernseher
  final http.Client? rest;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (rest case final rest? when !request.url.path.endsWith('/Playing')) return rest.send(request);
    await (request as http.Abortable).abortTrigger;
    cut.add(request.url.path);
    throw http.RequestAbortedException(request.url);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  late _Jellyfin jellyfin;
  late Keystore store;
  late DateTime now;
  late Directory cache;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });
  setUp(() async {
    rootBundle.clear();
    now = DateTime(2026, 12, 20, 20);
    cache = await Directory.systemTemp.createTemp('tv_screen_test');
    store = Keystore()..plugIn();
    jellyfin = _Jellyfin()
      ..collection(
        resume: [_folge('e4', 'Leuchtturm Nord', 4, 42, seen: 11)],
        nextUp: [_folge('u1', 'Kater Uwe', 1, 24)],
        movies: [
          _film('hafen', 'Der stille Hafen', 48, ['Drama']),
          _film('gipfel', 'Zwei am Gipfel', 38, ['Komödie']),
          _film('nebel', 'Nebel über der Marsch', 112, ['Krimi']),
          _film('sommer', 'Ein Sommer in Altona', 45, ['Komödie'], played: true),
        ],
      );
    db = await bareDb();
    await db.savePrefs(const SettingsCompanion(tvOn: Value(true)));
  });
  tearDown(() async {
    store.unplug();
    await db.close();
    await cache.delete(recursive: true);
  });

  void connected() => store.entries['tv'] = jsonEncode(
    TvAccess(
      base: Uri.parse('https://film.example/'),
      deviceId: 'geraet-1',
      userId: 'nutzer-1',
      token: 'schluessel-7731',
    ),
  );

  Future<T> ask<T>(WidgetTester tester, Future<T> Function() what) async => (await tester.runAsync(what)) as T;

  Future<void> show(
    WidgetTester tester, {
    double scale = 1,
    Brightness look = Brightness.light,
    double tall = 1500,
    double wide = 360,
    bool settle = true,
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
          home: page ?? TvScreen(db: db, dial: jellyfin.dial, now: () => now, cache: () async => cache),
        ),
      ),
    );
    if (settle) await settled(tester, db);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await settled(tester, db);
  }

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

  Finder card(String title) => find.ancestor(of: find.text(title), matching: find.byWidgetPredicate((w) => w is Row));
  List<String> titles(WidgetTester tester) => [
    for (final t in ['Leuchtturm Nord', 'Kater Uwe', 'Der stille Hafen', 'Zwei am Gipfel', 'Nebel über der Marsch'])
      if (card(t).evaluate().isNotEmpty) t,
  ];

  group('Vorschläge', () {
    setUp(connected);

    testWidgets('45 Minuten und Egal sind vorbelegt, höchstens drei, „Andere“ blättert', (tester) async {
      await show(tester);
      expect(titles(tester), ['Leuchtturm Nord', 'Kater Uwe', 'Der stille Hafen']);
      expect(find.text('Folge 4 · noch 31\u00a0Min'), findsOneWidget);
      expect(find.text('Folge 1 · 24\u00a0Min'), findsOneWidget);
      expect(find.text('48\u00a0Min'), findsOneWidget);
      await tap(tester, find.text('Andere'));
      expect(titles(tester), ['Zwei am Gipfel']);
      await tap(tester, find.text('Andere'));
      expect(titles(tester), hasLength(3));
    });

    testWidgets('Zeit und Laune wirken sofort, ohne Jellyfin noch einmal zu fragen', (tester) async {
      await show(tester);
      final before = jellyfin.asked.where((r) => !r.url.path.contains('Images')).length;
      await tap(tester, find.text('Zum Lachen'));
      expect(titles(tester), ['Kater Uwe', 'Zwei am Gipfel']);
      expect(find.text('Andere'), findsNothing);
      await tap(tester, find.text('Egal'));
      await tap(tester, find.text('2\u00a0Std oder mehr'));
      await tap(tester, find.text('Spannend'));
      expect(titles(tester), ['Nebel über der Marsch']);
      expect(jellyfin.asked.where((r) => !r.url.path.contains('Images')).length, before);
    });

    testWidgets('passt nichts, helfen „Mehr Zeit“ und „Egal wonach“', (tester) async {
      await show(tester);
      await tap(tester, find.text('Spannend'));
      expect(find.text('Für diese Zeit passt gerade nichts.'), findsOneWidget);
      await tap(tester, find.text('Mehr Zeit'));
      expect(find.text('Für diese Zeit passt gerade nichts.'), findsOneWidget);
      await tap(tester, find.text('Mehr Zeit'));
      expect(titles(tester), ['Nebel über der Marsch']);
      await tap(tester, find.text('20\u00a0Min'));
      await tap(tester, find.text('Egal wonach'));
      expect(titles(tester), ['Kater Uwe']);
    });

    testWidgets('ohne Obergrenze liegt es an der Laune, nicht an der Zeit', (tester) async {
      jellyfin.collection(
        movies: [
          _film('hafen', 'Der stille Hafen', 48, ['Drama']),
        ],
      );
      await show(tester);
      await tap(tester, find.text('2\u00a0Std oder mehr'));
      await tap(tester, find.text('Leicht'));
      expect(find.text('Dazu finde ich gerade nichts.'), findsOneWidget);
      expect(find.text('Mehr Zeit'), findsNothing);
    });

    testWidgets('leere Sammlung', (tester) async {
      jellyfin.collection();
      await show(tester);
      expect(find.text('In Jellyfin ist noch nichts, was ich vorschlagen kann.'), findsOneWidget);
    });

    testWidgets('solange Jellyfin nicht geantwortet hat, steht es da, ohne Ladekreis', (tester) async {
      final late = Completer<http.Response>();
      jellyfin.answers['/UserItems/Resume'] = (_) => late.future;
      await show(tester);
      expect(find.text('Ich schaue nach …'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      late.complete(http.Response(jsonEncode(_page(const [])), 200));
      await settled(tester, db);
      expect(find.text('Ich schaue nach …'), findsNothing);
      expect(find.text('Kater Uwe'), findsOneWidget);
    });

    testWidgets('mehr als eine Seite Filme', (tester) async {
      jellyfin.collection();
      jellyfin.answers['/Items'] = (request) {
        final second = request.url.queryParameters['startIndex'] == '1';
        return http.Response(
          jsonEncode({
            'Items': [_film(second ? 'gipfel' : 'hafen', second ? 'Zwei am Gipfel' : 'Der stille Hafen', 45, const [])],
            'TotalRecordCount': 2,
          }),
          200,
        );
      };
      await show(tester);
      expect(titles(tester), ['Der stille Hafen', 'Zwei am Gipfel']);
    });

    for (final (name, leave) in [
      ('verlassen', (WidgetTester tester) => tester.pumpWidget(const SizedBox())),
      (
        'abgemeldet',
        (WidgetTester tester) async {
          await tap(tester, find.text('Von Jellyfin abmelden'));
          await tap(tester, find.text('Abmelden'));
        },
      ),
    ]) {
      testWidgets('$name, während die Filme kommen: keine Seite mehr', (tester) async {
        final late = Completer<http.Response>();
        jellyfin.answers['/Items'] = (_) => late.future;
        await show(tester);
        await leave(tester);
        jellyfin.asked.clear();
        late.complete(
          http.Response(
            jsonEncode({
              'Items': [_film('hafen', 'Der stille Hafen', 45, const [])],
              'TotalRecordCount': 2,
            }),
            200,
          ),
        );
        await settled(tester, db);
        expect(jellyfin.asked.where((r) => r.url.path == '/Items'), isEmpty);
      });
    }

    testWidgets('verlassen bricht auch die laufende Anfrage ab', (tester) async {
      final cut = <String>[];
      await show(
        tester,
        page: TvScreen(
          db: db,
          dial: (base, id) => JellyfinClient(base, id, client: () => _Silent(cut)),
        ),
      );
      expect(cut, isEmpty);
      await tester.pumpWidget(const SizedBox());
      await settled(tester, db);
      expect(cut, ['/UserItems/Resume']);
    });

    testWidgets('Bilder kommen einzeln nach und gehen mit Schlüssel, ein kaputtes stört nicht', (tester) async {
      final png = await ask(tester, () => File('assets/heads/01.webp').readAsBytes());
      jellyfin.answers['/Items/hafen/Images/Primary'] = (_) => http.Response.bytes(png, 200);
      await show(tester);
      expect(find.byType(Image).evaluate().where((e) => (e.widget as Image).image is ResizeImage), hasLength(1));
      final image = jellyfin.asked.firstWhere((r) => r.url.path.contains('Images'));
      expect(image.headers['Authorization'], contains('Token="schluessel-7731"'));
      expect(titles(tester), hasLength(3));
    });
  });

  group('Das läuft', () {
    setUp(connected);

    testWidgets('merkt den Abend, der Platz des Knopfs öffnet erst nach einer Pause', (tester) async {
      final opened = <String>[];
      const channel = MethodChannel('schritt/system');
      var installed = true;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        opened.add(call.method);
        return installed;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
      await show(tester);
      final mark = find.descendant(of: card('Leuchtturm Nord'), matching: find.text('Das läuft'));
      final at = tester.getCenter(mark);
      await tester.tapAt(at);
      await settled(tester, db);
      final row = (await ask(tester, () => db.select(db.watched).get())).single;
      expect((row.title, row.series, row.itemId, row.deletedAt), ('Folge e4', 'Leuchtturm Nord', 'e4', null));
      expect(row.day, await ask(tester, db.today));
      expect(find.text('Läuft: Leuchtturm Nord'), findsOneWidget);

      await tester.tapAt(at);
      await settled(tester, db);
      expect(opened, isEmpty);
      await ask(tester, () => Future<void>.delayed(const Duration(milliseconds: 700)));
      await tap(tester, find.text('In Jellyfin öffnen'));
      expect(opened, ['openJellyfin']);
      installed = false;
      await ask(tester, () => Future<void>.delayed(const Duration(milliseconds: 1100)));
      await tap(tester, find.text('In Jellyfin öffnen'));
      expect(find.text('Ich finde Jellyfin auf diesem Handy nicht.'), findsOneWidget);
    });

    testWidgets('Rückgängig und „Doch nicht“ nehmen es zurück', (tester) async {
      await show(tester);
      await tap(tester, find.text('Das läuft').first);
      await tap(tester, find.text('Rückgängig'));
      expect(find.text('In Jellyfin öffnen'), findsNothing);
      await ask(tester, () => Future<void>.delayed(const Duration(milliseconds: 1100)));
      await tap(tester, find.text('Das läuft').first);
      await ask(tester, () => Future<void>.delayed(const Duration(milliseconds: 700)));
      await tap(tester, find.text('Doch nicht'));
      expect(find.text('Läuft doch nicht: Leuchtturm Nord'), findsOneWidget);
      expect(await ask(tester, () async => db.runningOn(await db.today())), isNull);
      await tap(tester, find.text('Rückgängig'));
      expect(find.text('In Jellyfin öffnen'), findsOneWidget);
    });

    testWidgets('was heute läuft, steht auch bei anderer Laune, ohne Netz und ohne Verbindung da', (tester) async {
      await ask(
        tester,
        () async => db.addWatched(await db.today(), itemId: 'e4', title: 'Folge 4', series: 'Leuchtturm Nord'),
      );
      await show(tester);
      expect(find.text('In Jellyfin öffnen'), findsOneWidget);
      await tap(tester, find.text('Zum Lachen'));
      expect(find.text('In Jellyfin öffnen'), findsOneWidget);
      jellyfin.reachable = false;
      await show(tester);
      expect(find.text('In Jellyfin öffnen'), findsOneWidget);
      expect(find.text(tvFault(TvHitch.unreachable)), findsOneWidget);
      store.entries.clear();
      await show(tester);
      expect(find.text('In Jellyfin öffnen'), findsOneWidget);
      expect(find.text('Jellyfin verbinden'), findsOneWidget);
    });

    testWidgets('gestern zählt nicht', (tester) async {
      await ask(tester, () => db.addWatched('2026-01-01', itemId: 'e4', title: 'Folge 4'));
      await show(tester);
      expect(find.text('In Jellyfin öffnen'), findsNothing);
    });
  });

  group('Auf dem Fernseher', () {
    const button = 'Auf dem Fernseher starten';
    const waiting = 'Ich schaue nach …';
    const none = 'Ich finde keinen Fernseher. Öffne dort Jellyfin.';
    final started = find.textContaining('Startet auf');

    setUp(() async {
      connected();
      await db.addWatched(await db.today(), itemId: 'e4', title: 'Folge 4', series: 'Leuchtturm Nord');
      final collection = jellyfin.answers['/Items']!;
      jellyfin.answers['/Items'] = (request) => request.url.queryParameters['ids'] == 'e4'
          ? http.Response(jsonEncode(_page([_folge('e4', 'Leuchtturm Nord', 4, 42, seen: 17)])), 200)
          : collection(request);
      for (final id in ['s1', 's2']) {
        jellyfin.says('/Sessions/$id/Playing', '', 204);
      }
    });

    List<Uri> plays() => [
      for (final r in jellyfin.asked)
        if (r.url.path.endsWith('/Playing')) r.url,
    ];
    Future<void> pause(WidgetTester tester) =>
        ask(tester, () => Future<void>.delayed(const Duration(milliseconds: 1100)));

    testWidgets('ein Gerät: ein Tipp startet, da wo es zuletzt stand', (tester) async {
      jellyfin.says('/Sessions', [_tv('s1', 'Wohnzimmer')]);
      await show(tester);
      jellyfin.asked.clear();
      await tap(tester, find.text(button));
      expect(plays().single.path, '/Sessions/s1/Playing');
      expect(plays().single.queryParameters, {
        'playCommand': 'PlayNow',
        'itemIds': 'e4',
        'startPositionTicks': '${17 * _minute}',
      });
      expect(find.text('Startet auf: Wohnzimmer'), findsOneWidget);
      expect(find.text(waiting), findsNothing);
      expect(find.text('In Jellyfin öffnen'), findsOneWidget);
    });

    testWidgets('fertig Gesehenes fängt von vorn an', (tester) async {
      jellyfin.says('/Sessions', [_tv('s1', 'Wohnzimmer')]);
      await show(tester);
      jellyfin.says(
        '/Items',
        _page([
          {
            ..._folge('e4', 'Leuchtturm Nord', 4, 42),
            'UserData': {'PlaybackPositionTicks': 0, 'Played': true},
          },
        ]),
      );
      await tap(tester, find.text(button));
      expect(plays().single.queryParameters, {'playCommand': 'PlayNow', 'itemIds': 'e4'});
    });

    testWidgets('kein Gerät: der Satz in der Karte, danach geht es noch mal', (tester) async {
      jellyfin.says('/Sessions', const <Object>[]);
      await show(tester);
      await tap(tester, find.text(button));
      expect(find.text(none), findsOneWidget);
      expect(plays(), isEmpty);
      jellyfin.says('/Sessions', [_tv('s1', 'Wohnzimmer')]);
      await pause(tester);
      await tap(tester, find.text(button));
      expect(find.text(none), findsNothing);
      expect(plays(), hasLength(1));
    });

    testWidgets('das eigene Handy und Geräte ohne Fernsteuerung zählen nicht', (tester) async {
      jellyfin.says('/Sessions', [
        {..._tv('s1', 'Handy'), 'DeviceId': 'geraet-1'},
        {..._tv('s2', 'Küche'), 'SupportsRemoteControl': false},
      ]);
      await show(tester);
      await tap(tester, find.text(button));
      expect(find.text(none), findsOneWidget);
      expect(plays(), isEmpty);
    });

    testWidgets('zwei Geräte: erst wählen, wegwischen startet nichts', (tester) async {
      jellyfin.says('/Sessions', [_tv('s1', 'Wohnzimmer'), _tv('s2', 'Schlafzimmer')]);
      await show(tester);
      await tap(tester, find.text(button));
      expect(find.text('Wo soll es laufen?'), findsOneWidget);
      expect(plays(), isEmpty);
      await tester.tapAt(const Offset(20, 20));
      await settled(tester, db);
      expect(find.text('Wo soll es laufen?'), findsNothing);
      expect(find.text(waiting), findsNothing);
      expect(plays(), isEmpty);
      await pause(tester);
      await tap(tester, find.text(button));
      await tap(tester, find.text('Schlafzimmer'));
      expect(plays().single.path, '/Sessions/s2/Playing');
      expect(find.text('Startet auf: Schlafzimmer'), findsOneWidget);
    });

    testWidgets('ein Gerät mit fremdem Konto startet nicht ungefragt', (tester) async {
      jellyfin.says('/Sessions', [_tv('s1', 'Kinderzimmer', user: 'nutzer-2')]);
      await show(tester);
      await tap(tester, find.text(button));
      expect(plays(), isEmpty);
      expect(find.text('Jellyfin for Android TV · Konto Mitbewohner'), findsOneWidget);
      await tap(tester, find.text('Kinderzimmer'));
      expect(plays(), hasLength(1));
    });

    testWidgets('läuft auf dem einzigen Gerät schon etwas, fragt das Blatt, ohne den Titel zu nennen', (tester) async {
      jellyfin.says('/Sessions', [
        {
          ..._tv('s1', 'Wohnzimmer'),
          'NowPlayingItem': {'Id': 'nebel', 'Name': 'Fremder Film'},
        },
      ]);
      await show(tester);
      await tap(tester, find.text(button));
      expect(plays(), isEmpty);
      expect(find.textContaining('Dort läuft gerade etwas'), findsOneWidget);
      expect(find.textContaining('Fremder Film'), findsNothing);
      await tap(tester, find.text('Wohnzimmer'));
      expect(plays(), hasLength(1));
    });

    testWidgets('von zwei Geräten steht es nur bei dem, auf dem etwas läuft', (tester) async {
      jellyfin.says('/Sessions', [
        _tv('s1', 'Wohnzimmer'),
        {
          ..._tv('s2', 'Schlafzimmer'),
          'NowPlayingItem': {'Id': 'nebel', 'Name': 'Fremder Film'},
        },
      ]);
      await show(tester);
      await tap(tester, find.text(button));
      Finder busy(String name) => find.descendant(
        of: find.widgetWithText(ListTile, name),
        matching: find.textContaining('Dort läuft gerade etwas'),
      );
      expect(busy('Wohnzimmer'), findsNothing);
      expect(busy('Schlafzimmer'), findsOneWidget);
    });

    testWidgets('Jellyfin lehnt den Start ab: es liegt nicht am Netz', (tester) async {
      jellyfin.says('/Sessions', [_tv('s1', 'Wohnzimmer')]);
      jellyfin.says('/System/Info/Public', {'Id': 'server'});
      jellyfin.says('/Sessions/s1/Playing', '', 403);
      await show(tester);
      await tap(tester, find.text(button));
      expect(find.text('Dort lässt sich das nicht starten.'), findsOneWidget);
      expect(started, findsNothing);
    });

    testWidgets('Start scheitert: kein Netz, Fernseher weg, Titel weg', (tester) async {
      jellyfin.says('/Sessions', [_tv('s1', 'Wohnzimmer')]);
      await show(tester);
      jellyfin.reachable = false;
      await tap(tester, find.text(button));
      expect(find.text(tvFault(TvHitch.unreachable)), findsOneWidget);
      expect(titles(tester), hasLength(3));
      jellyfin.reachable = true;
      jellyfin.says('/Sessions/s1/Playing', '', 404);
      await pause(tester);
      await tap(tester, find.text(button));
      expect(find.text(none), findsOneWidget);
      jellyfin.says('/Items', _page(const []));
      await pause(tester);
      await tap(tester, find.text(button));
      expect(find.text('Das ist nicht mehr in Jellyfin.'), findsOneWidget);
      expect(started, findsNothing);
    });

    testWidgets('abgemeldet: „Neu verbinden“ statt des Knopfs', (tester) async {
      await show(tester);
      jellyfin.says('/Sessions', '', 401);
      await tap(tester, find.text(button));
      expect(find.text('Bitte verbinde Jellyfin noch einmal.'), findsOneWidget);
      expect(find.text('Neu verbinden'), findsOneWidget);
      expect(find.text(button), findsNothing);
      expect(find.text('In Jellyfin öffnen'), findsOneWidget);
    });

    testWidgets('doppelt getippt startet einmal, auch wenn Jellyfin lange braucht', (tester) async {
      final late = Completer<http.Response>();
      jellyfin.answers['/Sessions'] = (_) => late.future;
      await show(tester);
      final at = tester.getCenter(find.text(button));
      await tester.tapAt(at);
      await tester.tapAt(at);
      await settled(tester, db);
      expect(find.text(waiting), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await pause(tester);
      await tester.tapAt(at);
      await settled(tester, db);
      late.complete(http.Response(jsonEncode([_tv('s1', 'Wohnzimmer')]), 200));
      await settled(tester, db);
      expect(jellyfin.asked.where((r) => r.url.path == '/Sessions'), hasLength(1));
      expect(plays(), hasLength(1));
    });

    for (final (name, leave) in [
      ('Seite geschlossen', (WidgetTester tester) => tester.pumpWidget(const SizedBox())),
      ('„Doch nicht“', (WidgetTester tester) => tap(tester, find.text('Doch nicht'))),
      (
        'abgemeldet',
        (WidgetTester tester) async {
          await tap(tester, find.text('Von Jellyfin abmelden'));
          await tap(tester, find.text('Abmelden'));
        },
      ),
    ]) {
      testWidgets('$name während der Anfrage: nichts startet mehr', (tester) async {
        final late = Completer<http.Response>();
        jellyfin.answers['/Sessions'] = (_) => late.future;
        await show(tester);
        await tap(tester, find.text(button));
        await pause(tester);
        await leave(tester);
        late.complete(http.Response(jsonEncode([_tv('s1', 'Wohnzimmer')]), 200));
        await settled(tester, db);
        expect(plays(), isEmpty);
        expect(started, findsNothing);
        expect(find.text(waiting), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }

    // die Antwort ist schneller als Datenbank und Neuladen
    for (final (name, word) in [
      ('„Doch nicht“', 'Doch nicht'),
      ('ein anderer Titel', 'Das läuft'),
      ('„Rückgängig“', 'Rückgängig'),
    ]) {
      testWidgets('$name, und gleich danach kommt der Titel an: nichts startet', (tester) async {
        jellyfin.says('/Sessions', [_tv('s1', 'Wohnzimmer')]);
        if (word == 'Rückgängig') {
          await ask(tester, () async => db.dropWatched((await db.runningOn(await db.today()))!.id));
        }
        await show(tester);
        if (word == 'Rückgängig') {
          await tap(tester, find.text('Das läuft').first);
          await pause(tester);
        }
        final late = Completer<http.Response>();
        jellyfin.answers['/Items'] = (_) => late.future;
        await tap(tester, find.text(button));
        expect(find.text(waiting), findsOneWidget);
        await pause(tester);
        await tester.ensureVisible(find.text(word).first);
        await tester.pumpAndSettle();
        await tester.tap(find.text(word).first);
        late.complete(http.Response(jsonEncode(_page([_folge('e4', 'Leuchtturm Nord', 4, 42)])), 200));
        await settled(tester, db);
        expect(plays(), isEmpty);
        expect(started, findsNothing);
      });
    }

    testWidgets('„Doch nicht“, während der Start unterwegs ist, bricht ihn ab', (tester) async {
      final cut = <String>[];
      jellyfin.says('/Sessions', [_tv('s1', 'Wohnzimmer')]);
      await show(
        tester,
        page: TvScreen(
          db: db,
          dial: (base, id) => JellyfinClient(base, id, client: () => _Silent(cut, rest: jellyfin.client())),
        ),
      );
      await tap(tester, find.text(button));
      expect(find.text(waiting), findsOneWidget);
      expect(cut, isEmpty);
      await pause(tester);
      await tap(tester, find.text('Doch nicht'));
      expect(cut, ['/Sessions/s1/Playing']);
      expect(started, findsNothing);
      expect(find.text(tvFault(TvHitch.unreachable)), findsNothing);
    });

    testWidgets('ist der Titel weg, startet auch ein offenes Blatt nichts mehr', (tester) async {
      jellyfin.says('/Sessions', [_tv('s1', 'Wohnzimmer'), _tv('s2', 'Schlafzimmer')]);
      await show(tester);
      await tap(tester, find.text(button));
      await ask(tester, () async => db.dropWatched((await db.runningOn(await db.today()))!.id));
      await settled(tester, db);
      await tap(tester, find.text('Schlafzimmer'));
      expect(find.text('Wo soll es laufen?'), findsNothing);
      expect(plays(), isEmpty);
      expect(started, findsNothing);
    });

    testWidgets('ohne Verbindung gibt es den Knopf nicht', (tester) async {
      store.entries.clear();
      await show(tester);
      expect(find.text('In Jellyfin öffnen'), findsOneWidget);
      expect(find.text(button), findsNothing);
    });

    testWidgets('weder Gerät noch Titel oder Adresse im Log', (tester) async {
      final log = <String>[];
      final printed = debugPrint;
      debugPrint = (text, {wrapWidth}) => log.add(text ?? '');
      jellyfin.says('/Sessions', [_tv('s1', 'Wohnzimmer')]);
      jellyfin.says('/Sessions/s1/Playing', '', 500);
      await show(tester);
      await tap(tester, find.text(button));
      debugPrint = printed;
      expect(find.text(tvFault(TvHitch.unreachable)), findsOneWidget);
      for (final secret in ['film.example', 'schluessel', 'Leuchtturm', 'geraet', 'Wohnzimmer']) {
        expect(log.where((l) => l.contains(secret)), isEmpty, reason: secret);
      }
    });

    for (final (look, scale, wide) in [
      for (final look in Brightness.values) ...[(look, 1.0, 360.0), (look, 2.0, 320.0)],
    ]) {
      final name = 'fernseher-${look.name}-${(scale * 100).round()}';
      testWidgets('$name bei ${wide.round()} dp: nichts läuft über, alles hat einen Namen', (tester) async {
        final semantics = tester.ensureSemantics();
        // die Seite hinter dem Blatt ist abgedunkelt und zählt nicht
        final inSheet = CustomMinimumContrastGuideline(
          finder: find.descendant(of: find.byType(BottomSheet), matching: find.byType(Text)),
        );
        Future<void> check(String state, AccessibilityGuideline contrast) async {
          await takePicture(tester, '$name-$state');
          await expectLater(tester, meetsGuideline(contrast));
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          expect(tester.takeException(), isNull);
        }

        jellyfin.says('/Sessions', const <Object>[]);
        await show(tester, look: look, scale: scale, wide: wide, tall: scale == 1 ? 1500 : 3000);
        expect(
          tester.getSemantics(find.text(button)),
          isSemantics(label: '$button: Leuchtturm Nord', isButton: true, isEnabled: true, hasTapAction: true),
        );
        await tap(tester, find.text(button));
        expect(tester.getSemantics(find.text(none)), isSemantics(label: none, isLiveRegion: true));
        await check('keiner', belowHead);

        jellyfin.says('/Sessions', [
          _tv('s1', 'Wohnzimmer'),
          {
            ..._tv('s2', 'Donaudampfschifffahrtsgesellschaftskapitänsfernseher', user: 'nutzer-2'),
            'NowPlayingItem': {'Id': 'nebel', 'Name': 'Fremder Film'},
          },
        ]);
        await pause(tester);
        await tap(tester, find.text(button));
        await check('auswahl', inSheet);
        expect(
          tester.getSemantics(find.text('Wohnzimmer')),
          isSemantics(label: 'Wohnzimmer\nJellyfin for Android TV', isButton: true, hasTapAction: true),
        );
        semantics.dispose();
      });
    }
  });

  group('Fehler', () {
    setUp(connected);

    testWidgets('nicht erreichbar: der Satz, „Noch mal versuchen“ und beim Zurückkommen von selbst', (tester) async {
      jellyfin.reachable = false;
      await show(tester);
      expect(find.text('Ich erreiche Jellyfin gerade nicht. Bist du im richtigen Netz?'), findsOneWidget);
      await tap(tester, find.text('Noch mal versuchen'));
      expect(find.text('Ich erreiche Jellyfin gerade nicht. Bist du im richtigen Netz?'), findsOneWidget);
      jellyfin.reachable = true;
      await resume(tester);
      expect(titles(tester), hasLength(3));
    });

    testWidgets('zurück aus Jellyfin bleibt die Liste, erst nach einer halben Stunde fragt sie neu', (tester) async {
      await show(tester);
      jellyfin.asked.clear();
      await resume(tester);
      expect(jellyfin.asked.where((r) => r.url.path == '/Shows/NextUp'), isEmpty);
      now = now.add(const Duration(minutes: 31));
      await resume(tester);
      expect(jellyfin.asked.where((r) => r.url.path == '/Shows/NextUp'), hasLength(1));
    });

    testWidgets('403 überall: kein neues Verbinden, der Zugang bleibt, mit VPN geht es von selbst weiter', (
      tester,
    ) async {
      final kept = store.entries['tv'];
      final usual = {...jellyfin.answers};
      for (final path in ['/UserItems/Resume', '/Shows/NextUp', '/Items', '/System/Info/Public']) {
        jellyfin.says(path, '', 403);
      }
      await show(tester);
      expect(find.text(tvFault(TvHitch.homeOnly)), findsOneWidget);
      expect(find.text('Neu verbinden'), findsNothing);
      expect(store.entries['tv'], kept);
      jellyfin.answers
        ..clear()
        ..addAll(usual);
      await resume(tester);
      expect(find.text(tvFault(TvHitch.homeOnly)), findsNothing);
      expect(titles(tester), hasLength(3));
    });

    testWidgets('abgelaufen: neu verbinden mit derselben Adresse und demselben Gerät', (tester) async {
      jellyfin.says('/UserItems/Resume', '', 401);
      await show(tester);
      expect(find.text('Bitte verbinde Jellyfin noch einmal.'), findsOneWidget);
      await tap(tester, find.text('Neu verbinden'));
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'https://film.example/');
      jellyfin.says('/QuickConnect/Initiate', {'Code': '482913', 'Secret': 'geheim'});
      jellyfin.says('/QuickConnect/Connect', {'Authenticated': false});
      await tap(tester, find.text('Verbinden'));
      expect(jellyfin.asked.last.headers['Authorization'], contains('DeviceId="geraet-1"'));
    });

    testWidgets('Speicher des Handys will nicht: Laden gescheitert, danach geht es', (tester) async {
      store.sealed.add('tv');
      await show(tester);
      expect(find.textContaining('Das ließ sich gerade nicht laden.'), findsOneWidget);
      store.sealed.clear();
      await tap(tester, find.text('Noch mal versuchen'));
      expect(titles(tester), hasLength(3));
    });

    testWidgets('weder Adresse noch Name, Schlüssel oder Titel im Log', (tester) async {
      final log = <String>[];
      final printed = debugPrint;
      debugPrint = (text, {wrapWidth}) => log.add(text ?? '');
      jellyfin.reachable = false;
      await show(tester);
      jellyfin.reachable = true;
      jellyfin.says('/Sessions/Logout', '', 500);
      await tap(tester, find.text('Noch mal versuchen'));
      await ask(
        tester,
        () => db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON watched BEGIN SELECT RAISE(ABORT, 'voll'); END"),
      );
      await tap(tester, find.text('Das läuft').first);
      debugPrint = printed;
      expect(find.text(notSaved), findsOneWidget);
      expect(log, isNotEmpty);
      for (final secret in ['film.example', 'nutzer-1', 'schluessel', 'Leuchtturm', 'geraet-1']) {
        expect(log.where((l) => l.contains(secret)), isEmpty, reason: secret);
      }
    });
  });

  testWidgets('aus: nur der Schalter, danach fragt die Seite Jellyfin', (tester) async {
    connected();
    await ask(tester, () => db.savePrefs(const SettingsCompanion(tvOn: Value(false))));
    await show(tester);
    expect(jellyfin.asked, isEmpty);
    expect(find.text('Wie viel Zeit?'), findsNothing);
    await tap(tester, find.byType(Switch));
    expect(titles(tester), hasLength(3));
  });

  testWidgets('Abmelden mit Netz', (tester) async {
    connected();
    jellyfin.says('/Sessions/Logout', '');
    await show(tester);
    await tap(tester, find.text('Von Jellyfin abmelden'));
    await tap(tester, find.text('Abmelden'));
    expect(jellyfin.asked.last.url.path, '/Sessions/Logout');
    expect(find.text('Abgemeldet.'), findsOneWidget);
  });

  testWidgets('Abmelden gescheitert: verbunden wie vorher, die Vorschläge kommen wieder', (tester) async {
    connected();
    await show(tester);
    store.stuck.add('tv');
    await tap(tester, find.text('Von Jellyfin abmelden'));
    await tap(tester, find.text('Abmelden'));
    expect(find.text(notSaved), findsOneWidget);
    expect(find.text('Ich schaue nach …'), findsNothing);
    expect(titles(tester), hasLength(3));
  });

  testWidgets('Abmelden: auch ohne Netz ist der Zugang vom Handy weg', (tester) async {
    connected();
    await show(tester);
    jellyfin.reachable = false;
    await tap(tester, find.text('Von Jellyfin abmelden'));
    await tap(tester, find.text('Verbunden bleiben'));
    expect(store.entries, contains('tv'));
    await tap(tester, find.text('Von Jellyfin abmelden'));
    await tap(tester, find.text('Abmelden'));
    expect(store.entries, isNot(contains('tv')));
    expect(find.text('Abgemeldet. In Jellyfin steht das Handy noch unter den Geräten.'), findsOneWidget);
    expect(find.text('Jellyfin verbinden'), findsOneWidget);
  });

  test('A, B, wieder A: eine Zeile je Titel, Rückgängig stellt B wieder nach vorn', () async {
    const day = '2026-12-20';
    Future<void> tick() => Future<void>.delayed(const Duration(milliseconds: 2));
    Future<String?> running() async => (await db.runningOn(day))?.itemId;
    await db.addWatched(day, itemId: 'a', title: 'A');
    await tick();
    await db.addWatched(day, itemId: 'b', title: 'B');
    await tick();
    final before = await db.select(db.watched).get();
    final undo = await db.addWatched(day, itemId: 'a', title: 'A');
    expect(await db.select(db.watched).get(), hasLength(2));
    expect(await running(), 'a');
    await undo();
    expect(await db.select(db.watched).get(), before);
    expect(await running(), 'b');

    await db.addWatched(day, itemId: 'a', title: 'A');
    await db.dropWatched((await db.runningOn(day))!.id);
    expect(await running(), 'b');
    // gelöscht oder an einem anderen Tag zählt nicht als dieselbe Zeile
    await db.addWatched(day, itemId: 'a', title: 'A');
    await db.addWatched('2026-12-21', itemId: 'a', title: 'A');
    expect(await db.select(db.watched).get(), hasLength(4));
  });

  test('Stand der Kachel, ohne Jellyfin zu fragen', () async {
    expect(await tvStatus(db), 'Nicht verbunden');
    connected();
    expect(await tvStatus(db), 'Was läuft');
    await db.savePrefs(const SettingsCompanion(tvOn: Value(false)));
    expect(await tvStatus(db), 'Aus');
    expect(jellyfin.asked, isEmpty);
  });

  group('Verbinden', () {
    const signedIn = {
      'User': {'Id': 'nutzer-1'},
      'AccessToken': 'schluessel-7731',
    };

    Future<void> open(WidgetTester tester, {String address = 'film.example'}) async {
      await show(tester);
      await tap(tester, find.text('Jellyfin verbinden'));
      await tester.enterText(find.byType(TextField), address);
      await tap(tester, find.widgetWithText(FilledButton, 'Verbinden'));
    }

    void quick({bool ready = false}) {
      jellyfin.says('/QuickConnect/Initiate', {'Code': '482913', 'Secret': 'geheim'});
      jellyfin.says('/QuickConnect/Connect', {'Authenticated': ready});
      jellyfin.says('/Users/AuthenticateWithQuickConnect', signedIn);
    }

    testWidgets('mit der Zahl: groß da, für TalkBack einzeln, danach kommen die Vorschläge', (tester) async {
      quick();
      await open(tester);
      expect(find.text('482913'), findsOneWidget);
      expect(find.bySemanticsLabel('4 8 2 9 1 3'), findsOneWidget);
      expect(find.text('Gib diese Zahl in Jellyfin unter Quick Connect ein.'), findsOneWidget);
      quick(ready: true);
      await settled(tester, db);
      expect(find.byType(TvConnectScreen), findsNothing);
      expect(titles(tester), hasLength(3));
      expect(jsonDecode(store.entries['tv']!), containsPair('base', 'https://film.example/'));
    });

    testWidgets('http: der Satz, und nichts geht hinaus', (tester) async {
      await open(tester, address: 'http://film.example');
      expect(find.text('Diese Adresse ist nicht verschlüsselt. Damit verbinde ich mich nicht.'), findsOneWidget);
      expect(jellyfin.asked, isEmpty);
    });

    group('mitgegebene Adresse', () {
      const offered = 'https://filme.example';
      final chip = find.widgetWithText(MarkedChip, offered);
      final connect = find.widgetWithText(FilledButton, 'Verbinden');
      final outside = find.text('Der Server lässt nur dein WLAN zu Hause oder das eingeschaltete VPN durch.');

      Future<void> visit(WidgetTester tester, {TvAccess? old, String offered = offered}) => show(
        tester,
        page: TvConnectScreen(old: old, offered: offered, dial: jellyfin.dial),
      );

      testWidgets('steht im Feld, „Verbinden“ genügt', (tester) async {
        quick();
        await visit(tester);
        expect(find.widgetWithText(TextField, offered), findsOneWidget);
        expect(chip, findsNothing);
        await tap(tester, connect);
        expect(find.text('482913'), findsOneWidget);
        expect(jellyfin.asked.map((r) => r.url.host).toSet(), {'filme.example'});
      });

      testWidgets('nach einer eigenen Eingabe holt ein Tipp sie zurück, die alte Zahl gilt nicht mehr', (tester) async {
        quick();
        await visit(tester);
        await tester.enterText(find.byType(TextField), 'kino.example');
        await tap(tester, connect);
        expect(find.text('482913'), findsOneWidget);
        await tap(tester, chip);
        expect(tester.takeAnnouncements().map((a) => a.message), ['Adresse eingesetzt.']);
        expect(find.widgetWithText(TextField, offered), findsOneWidget);
        expect(chip, findsNothing);
        expect(find.text('482913'), findsNothing);
        jellyfin.asked.clear();
        await settled(tester, db);
        expect(jellyfin.asked, isEmpty);
      });

      testWidgets('ohne sie ist das Feld leer und nichts zum Antippen da', (tester) async {
        await visit(tester, offered: '');
        expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, isEmpty);
        await tester.enterText(find.byType(TextField), 'kino.example');
        await tester.pump();
        expect(find.byType(MarkedChip), findsNothing);
      });

      testWidgets('schon verbunden: im Feld bleibt die bisherige, die andere steht darunter', (tester) async {
        await visit(
          tester,
          old: TvAccess(base: Uri.parse('https://kino.example/'), deviceId: 'd', userId: 'u', token: 't'),
        );
        expect(find.widgetWithText(TextField, 'https://kino.example/'), findsOneWidget);
        expect(chip, findsOneWidget);
        await visit(
          tester,
          old: TvAccess(base: Uri.parse('$offered/'), deviceId: 'd', userId: 'u', token: 't'),
        );
        expect(chip, findsNothing);
      });

      testWidgets('http bleibt abgelehnt, der Satz zeigt auf die Adresse unter dem Feld', (tester) async {
        await visit(tester);
        await tester.enterText(find.byType(TextField), 'http://filme.example');
        await tap(tester, connect);
        expect(
          find.text('Diese Adresse ist nicht verschlüsselt. Damit verbinde ich mich nicht. Nimm die unter dem Feld.'),
          findsOneWidget,
        );
        expect(jellyfin.asked, isEmpty);
        await tap(tester, chip);
        expect(find.textContaining('nicht verschlüsselt'), findsNothing);
      });

      testWidgets('403 vor dem Anmelden: nur zu Hause oder mit VPN; beim Anmelden liegt es am Konto', (tester) async {
        jellyfin.says('/QuickConnect/Initiate', '', 403);
        await visit(tester);
        await tap(tester, connect);
        expect(outside, findsOneWidget);
        jellyfin
          ..says('/QuickConnect/Initiate', '', 401)
          ..says('/System/Info/Public', {'Id': 'server'})
          ..says('/Users/AuthenticateByName', '', 403);
        await tap(tester, connect);
        await tester.enterText(find.byType(TextField).at(1), 'Testperson');
        await tap(tester, find.text('Anmelden'));
        expect(outside, findsNothing);
        expect(find.text('Jellyfin lässt dieses Konto gerade nicht hinein.'), findsOneWidget);
        // inzwischen ist das VPN aus
        jellyfin.says('/System/Info/Public', '', 403);
        await tap(tester, find.text('Anmelden'));
        expect(outside, findsOneWidget);
        expect(find.textContaining('Konto'), findsNothing);
      });
    });

    testWidgets('ohne Adresse sagt die Seite, was fehlt', (tester) async {
      await open(tester, address: ' ');
      expect(find.text('Trag die Adresse von Jellyfin ein.'), findsOneWidget);
    });

    testWidgets('nicht erreichbar, danach noch mal', (tester) async {
      quick();
      jellyfin.reachable = false;
      await open(tester);
      expect(find.text(tvFault(TvHitch.unreachable)), findsOneWidget);
      jellyfin.reachable = true;
      await tap(tester, find.widgetWithText(FilledButton, 'Verbinden'));
      expect(find.text('482913'), findsOneWidget);
    });

    testWidgets('bricht das Netz beim Warten ab, gilt dieselbe Zahl weiter, auch von selbst', (tester) async {
      quick();
      await open(tester);
      jellyfin.reachable = false;
      await settled(tester, db);
      expect(find.text(tvFault(TvHitch.unreachable)), findsOneWidget);
      expect(find.text('482913'), findsOneWidget);
      jellyfin.reachable = true;
      quick(ready: true);
      await resume(tester);
      expect(find.byType(TvConnectScreen), findsNothing);
      expect(jellyfin.asked.where((r) => r.url.path == '/QuickConnect/Initiate'), hasLength(1));
    });

    testWidgets('Zahl abgelaufen: „Neue holen“', (tester) async {
      quick();
      jellyfin.says('/QuickConnect/Connect', '', 404);
      await open(tester);
      expect(find.text('Die Zahl ist abgelaufen.'), findsOneWidget);
      expect(find.text('482913'), findsNothing);
      quick();
      await tap(tester, find.text('Neue holen'));
      expect(find.text('482913'), findsOneWidget);
    });

    testWidgets('Quick Connect aus: gleich mit Passwort, falsches Passwort lässt den Namen stehen', (tester) async {
      jellyfin.says('/QuickConnect/Initiate', '', 401);
      jellyfin.says('/Users/AuthenticateByName', '', 401);
      await open(tester);
      expect(find.text('Quick Connect ist in Jellyfin ausgeschaltet. Mit Passwort geht es auch.'), findsOneWidget);
      expect(find.text('Lieber mit der Zahl'), findsNothing);
      await tap(tester, find.text('Anmelden'));
      expect(find.text('Trag deinen Namen in Jellyfin ein.'), findsOneWidget);
      await tester.enterText(find.byType(TextField).at(1), 'Testperson');
      await tester.enterText(find.byType(TextField).at(2), 'falsch');
      await tap(tester, find.text('Anmelden'));
      expect(find.text('Name oder Passwort stimmt nicht.'), findsOneWidget);
      expect(find.text('Testperson'), findsOneWidget);
      jellyfin.says('/Users/AuthenticateByName', signedIn);
      await tap(tester, find.text('Anmelden'));
      expect(titles(tester), hasLength(3));
      expect('${store.entries}', isNot(contains('falsch')));
    });

    testWidgets('Quick Connect beim Warten ausgeschaltet: weiter mit Passwort', (tester) async {
      quick();
      await open(tester);
      expect(find.text('482913'), findsOneWidget);
      jellyfin.says('/QuickConnect/Connect', 'Quick connect is disabled', 401);
      await settled(tester, db);
      expect(find.text('Quick Connect ist in Jellyfin ausgeschaltet. Mit Passwort geht es auch.'), findsOneWidget);
      expect(find.text('482913'), findsNothing);
      expect(find.text('Lieber mit der Zahl'), findsNothing);
      jellyfin.says('/System/Info/Public', {'Id': 'server'});
      jellyfin.says('/Users/AuthenticateByName', '', 403);
      await tester.enterText(find.byType(TextField).at(1), 'Testperson');
      await tap(tester, find.text('Anmelden'));
      expect(find.text('Jellyfin lässt dieses Konto gerade nicht hinein.'), findsOneWidget);
    });

    testWidgets('zum Passwort und zurück: dieselbe Zahl gilt weiter', (tester) async {
      quick();
      await open(tester);
      await tap(tester, find.text('Lieber mit Passwort'));
      expect(find.text('482913'), findsNothing);
      await tap(tester, find.text('Lieber mit der Zahl'));
      expect(find.text('482913'), findsOneWidget);
      expect(jellyfin.asked.where((r) => r.url.path == '/QuickConnect/Initiate'), hasLength(1));
    });

    testWidgets('andere Adresse getippt: die alte Zahl ist weg, niemand fragt mehr nach', (tester) async {
      quick();
      await open(tester);
      await tester.enterText(find.byType(TextField), 'kino.example');
      await settled(tester, db);
      expect(find.text('482913'), findsNothing);
      jellyfin.asked.clear();
      await settled(tester, db);
      expect(jellyfin.asked, isEmpty);
    });

    testWidgets('lässt sich der Zugang nicht speichern, meldet sich Kriegich in Jellyfin wieder ab', (tester) async {
      quick(ready: true);
      jellyfin.says('/Sessions/Logout', '');
      store.stuck.add('tv');
      await open(tester);
      expect(find.textContaining('Dein Handy konnte die Anmeldung nicht speichern.'), findsOneWidget);
      expect(jellyfin.asked.last.url.path, '/Sessions/Logout');
    });

    testWidgets('wer zurückgeht, ist nirgends angemeldet und niemand fragt mehr nach', (tester) async {
      quick();
      await open(tester);
      await tap(tester, find.byType(BackButton));
      quick(ready: true);
      jellyfin.asked.clear();
      await settled(tester, db);
      expect(jellyfin.asked, isEmpty);
      expect(store.entries, isEmpty);
    });
  });

  for (final look in Brightness.values) {
    for (final scale in [1.0, 2.0]) {
      final name = 'abend-${look.name}-${(scale * 100).round()}';
      testWidgets('$name: Kontrast, Größe und Namen der Knöpfe', (tester) async {
        final semantics = tester.ensureSemantics();
        Future<void> check(String state) async {
          await takePicture(tester, '$name-$state');
          await expectLater(tester, meetsGuideline(belowHead));
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          expect(tester.takeException(), isNull);
        }

        final tall = scale == 1 ? 1200.0 : 2600.0;
        await show(tester, look: look, scale: scale, tall: tall);
        await check('ohne');
        connected();
        final poster = await ask(tester, () => File('assets/heads/07.webp').readAsBytes());
        jellyfin.answers['/Items/hafen/Images/Primary'] = (_) => http.Response.bytes(poster, 200);
        await ask(
          tester,
          () async => db.addWatched(await db.today(), itemId: 'e4', title: 'Folge 4', series: 'Leuchtturm Nord'),
        );
        await show(tester, look: look, scale: scale, tall: tall);
        await check('vorschlaege');
        await tap(tester, find.text('Spannend'));
        await check('nichts');
        jellyfin.reachable = false;
        await show(tester, look: look, scale: scale, tall: tall);
        await check('netz');

        jellyfin.reachable = true;
        store.entries.clear();
        jellyfin.says('/QuickConnect/Initiate', {'Code': '482913', 'Secret': 'geheim'});
        jellyfin.says('/QuickConnect/Connect', {'Authenticated': false});
        await show(
          tester,
          look: look,
          scale: scale,
          tall: tall,
          page: TvConnectScreen(dial: jellyfin.dial),
        );
        await tester.enterText(find.byType(TextField), 'film.example');
        await tap(tester, find.widgetWithText(FilledButton, 'Verbinden'));
        await check('zahl');
        await tap(tester, find.text('Lieber mit Passwort'));
        await check('passwort');
        await show(
          tester,
          look: look,
          scale: scale,
          tall: tall,
          page: TvConnectScreen(offered: 'https://filmsammlung.wohnzimmer.example', dial: jellyfin.dial),
        );
        await tester.enterText(find.byType(TextField), 'http://film.example');
        await tap(tester, find.widgetWithText(FilledButton, 'Verbinden'));
        await check('adresse');
        semantics.dispose();
      });
    }
  }
}
