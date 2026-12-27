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
import 'package:schritt/data/film_marks.dart';
import 'package:schritt/features/tv/shelf_screen.dart';
import 'package:schritt/features/tv/shelf_tile.dart';
import 'package:schritt/features/tv/suggest_screen.dart';
import 'package:schritt/features/tv/title_screen.dart';
import 'package:schritt/features/tv/tv.dart';
import 'package:schritt/features/tv/tv_connect_screen.dart';
import 'package:schritt/features/tv/wish_screen.dart';
import 'package:schritt/src/rust/api/suggest.dart' show FilmVerdict;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/tv/jellyfin.dart';
import 'package:schritt/tv/seerr.dart';

import 'fakes.dart';
import 'keystore.dart';
import 'pictures.dart';

// Fotokopf und schwarze Knöpfe haben weiße Schrift, das Foto ist jeden Tag ein anderes
final belowHead = CustomMinimumContrastGuideline(
  finder: find.byWidgetPredicate((w) => w is Text && w.style?.color != Colors.white),
);

// unter dem Schleier ist die Seite dahinter blass
final inSheet = CustomMinimumContrastGuideline(
  finder: find.descendant(of: find.byType(BottomSheet), matching: find.byType(Text)),
);

const _minute = 600000000;
const _long = 'Donaudampfschifffahrtsgesellschaftskapitänsmütze und andere Geschichten aus einem sehr langen Sommer';
const _about =
    'Ein Leuchtturmwärter findet am Strand eine Kiste, die dort nicht hingehört. Niemand im Dorf will etwas '
    'davon wissen. Als im Herbst das erste Schiff ausbleibt, fängt er an, die Listen im Hafenbüro zu lesen, '
    'und stößt auf einen Namen, den er kennt. Seine Schwester glaubt ihm nicht. Der Bürgermeister bittet ihn, '
    'es gut sein zu lassen. Er fährt trotzdem hinaus, mit einem geliehenen Boot und einem Funkgerät, das nur '
    'manchmal geht. Was er draußen findet, erklärt vieles, aber nicht alles. Am Ende steht er wieder am Strand.';

Map<String, Object?> _film(
  String id,
  String name, {
  int year = 2016,
  int minutes = 100,
  List<String> genres = const ['Drama'],
  bool played = false,
  int at = 0,
  String added = '2026-03-01',
  double? rating,
}) => {
  'Id': id,
  'Name': name,
  'Type': 'Movie',
  'ProductionYear': year,
  'Genres': genres,
  'RunTimeTicks': minutes * _minute,
  'DateCreated': '${added}T10:00:00.0000000Z',
  'CommunityRating': ?rating,
  'OfficialRating': 'DE-12',
  'ImageTags': {'Primary': 'bild-$id'},
  'UserData': {'Played': played, 'PlaybackPositionTicks': at * _minute},
  'Overview': _about,
};

Map<String, Object?> _serie(String id, String name, {int unseen = 8, List<String> genres = const ['Krimi']}) => {
  'Id': id,
  'Name': name,
  'Type': 'Series',
  'ProductionYear': 2021,
  'Genres': genres,
  'RunTimeTicks': 44 * _minute,
  'RecursiveItemCount': 8,
  'DateCreated': '2026-02-01T10:00:00.0000000Z',
  'ImageTags': {'Primary': 'bild-$id'},
  'UserData': {'Played': unseen == 0, 'UnplayedItemCount': unseen},
  'Overview': 'Kurz erzählt.',
};

Map<String, Object?> _page(List<Object?> items, [int? total]) => {
  'Items': items,
  'TotalRecordCount': total ?? items.length,
};

http.Response _json(Object? body) => http.Response.bytes(utf8.encode(jsonEncode(body)), 200);

class _Jellyfin {
  final asked = <http.Request>[];
  final answers = <String, FutureOr<http.Response> Function(http.Request)>{};
  var titles = <Map<String, Object?>>[];
  var resume = <Object?>[];
  var next = <Object?>[];
  var reachable = true;
  int? refuses;
  Uint8List? poster;

  // was nicht Plakat ist
  Iterable<http.Request> get questions => asked.where((r) => !r.url.path.contains('Images'));
  Iterable<http.Request> get pages => asked.where((r) => r.url.queryParameters['sortBy'] == 'SortName');

  Future<http.Response> _answer(http.Request request) async {
    final path = request.url.path;
    if (answers[path] case final special?) return special(request);
    return usual(request);
  }

  http.Response usual(http.Request request) {
    final path = request.url.path;
    if (path == '/UserItems/Resume') return _json(_page(resume));
    if (path == '/Shows/NextUp') return _json(_page(next));
    if (path.contains('Images')) return poster == null ? http.Response('', 404) : http.Response.bytes(poster!, 200);
    if (path != '/Items') return http.Response('', 404);
    final query = request.url.queryParameters;
    if (query['ids']?.split(',') case final ids?) {
      return _json(_page([...titles.where((title) => ids.contains(title['Id']))]));
    }
    if (query['includeItemTypes'] == 'Episode') return _json(_page(const []));
    return switch (query['sortBy']) {
      'SortName' => _json(_page([...titles.skip(int.parse(query['startIndex']!)).take(200)], titles.length)),
      'DateCreated' => _json(_page(titles)),
      _ => _json(_page(const [])),
    };
  }

  JellyfinClient dial(Uri base, String deviceId) => JellyfinClient(
    base,
    deviceId,
    client: () => MockClient((request) async {
      if (!reachable) throw http.ClientException('kein Netz', request.url);
      asked.add(request);
      if (refuses case final status?) return http.Response('', status);
      return _answer(request);
    }),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  late _Jellyfin jellyfin;
  late Keystore store;
  late DateTime now;
  late Directory dir;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });
  setUp(() async {
    rootBundle.clear();
    now = DateTime(2026, 12, 25, 20);
    dir = await Directory.systemTemp.createTemp('shelf_screen_test');
    store = Keystore()..plugIn();
    store.entries['tv'] = jsonEncode(
      TvAccess(
        base: Uri.parse('https://film.example/'),
        deviceId: 'geraet-1',
        userId: 'nutzer-1',
        token: 'schluessel-7731',
      ),
    );
    jellyfin = _Jellyfin()
      ..titles = [
        _film('hafen', 'Der stille Hafen', added: '2026-12-20', rating: 7.1),
        _film('gipfel', 'Zwei am Gipfel', year: 1987, minutes: 84, genres: ['Komödie'], played: true, rating: 8.4),
        _film('nebel', 'Nebel über der Marsch', year: 2004, minutes: 131, genres: ['Krimi', 'Drama'], at: 100),
        _film('lang', _long, year: 1968, minutes: 45, genres: ['Dokumentation']),
        _serie('nord', 'Leuchtturm Nord', unseen: 5),
        _serie('uwe', 'Kater Uwe', unseen: 0, genres: ['Animation', 'Komödie']),
      ]
      ..next = [
        {'Id': 'n4', 'Name': 'Sturm', 'SeriesId': 'nord', 'ParentIndexNumber': 1, 'IndexNumber': 4},
      ];
    db = (await bareDb(dir: dir))..day = '2026-12-25';
    await db.savePrefs(const SettingsCompanion(tvOn: Value(true)));
  });
  tearDown(() async {
    store.unplug();
    await db.close();
    await dir.delete(recursive: true);
  });

  // das Lesen von regal.json läuft in einem eigenen Isolate
  Future<void> calm(WidgetTester tester) async {
    await settled(tester, db);
    await settled(tester, db);
  }

  Future<void> show(
    WidgetTester tester, {
    double scale = 1,
    Brightness look = Brightness.light,
    double tall = 1500,
    double wide = 360,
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
          home: ShelfScreen(
            db: db,
            dial: jellyfin.dial,
            seerr: (base) => SeerrClient(base, client: () => MockClient((_) async => http.Response('', 404))),
            now: () => now,
            cache: () async => dir,
          ),
        ),
      ),
    );
    await calm(tester);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await calm(tester);
  }

  // TapPause sperrt nach jedem Tipp alle Knöpfe kurz
  Future<void> pause(WidgetTester tester) =>
      tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 700)));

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

  // in der Reihenfolge auf der Seite
  List<String> shown(WidgetTester tester) => [
    for (final text in tester.widgetList<Text>(find.byType(Text)))
      if (jellyfin.titles.any((title) => title['Name'] == text.data)) text.data!,
  ];

  Future<void> guidelines(WidgetTester tester, String picture, {AccessibilityGuideline? contrast}) async {
    await takePicture(tester, picture);
    await expectLater(tester, meetsGuideline(contrast ?? belowHead));
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    expect(tester.takeException(), isNull);
  }

  group('Regal', () {
    testWidgets('alles da, das Neueste zuerst; der zweite Besuch fragt nicht noch einmal', (tester) async {
      await show(tester);
      expect(find.text('4 Filme und 2 Serien'), findsOneWidget);
      expect(shown(tester), hasLength(6));
      expect(shown(tester).first, 'Der stille Hafen');
      await tester.pumpWidget(const SizedBox());
      jellyfin.asked.clear();
      await show(tester);
      expect(shown(tester), hasLength(6));
      expect(jellyfin.questions, isEmpty);
    });

    testWidgets('nach einer halben Stunde nur das Neue, am nächsten Tag alles', (tester) async {
      await show(tester);
      jellyfin.asked.clear();
      jellyfin.titles.add(_film('neu', 'Frisch gestrichen', added: '2026-12-25'));
      now = now.add(const Duration(minutes: 31));
      await resume(tester);
      expect(jellyfin.pages, isEmpty);
      expect(shown(tester).first, 'Frisch gestrichen');
      jellyfin.titles.removeWhere((title) => title['Id'] == 'gipfel');
      now = DateTime(2026, 12, 26, 8);
      await resume(tester);
      expect(jellyfin.pages, hasLength(1));
      expect(find.text('Zwei am Gipfel'), findsNothing);
    });

    testWidgets('Plakate reagieren nicht auf Tippen, der Titel darunter schon', (tester) async {
      await show(tester);
      final poster = find.byType(Image).at(1);
      final at = tester.getCenter(find.text('Der stille Hafen')) - const Offset(0, 90);
      await tester.tapAt(at);
      await calm(tester);
      expect(find.byType(TitleScreen), findsNothing);
      expect(find.ancestor(of: poster, matching: find.byType(InkWell)), findsNothing);
      await tap(tester, find.text('Der stille Hafen'));
      expect(find.byType(TitleScreen), findsOneWidget);
    });

    testWidgets('TalkBack hört Titel, Art, Jahr und Stand', (tester) async {
      await show(tester);
      for (final label in [
        'Der stille Hafen, Film, 2016, noch nicht gesehen, ansehen',
        'Nebel über der Marsch, Film, 2004, angefangen, ansehen',
        'Kater Uwe, Serie, 2021, gesehen, ansehen',
      ]) {
        expect(
          tester.getSemantics(find.bySemanticsLabel(label)),
          isSemantics(label: label, isButton: true, hasTapAction: true),
        );
      }
    });

    testWidgets('die Chips wählen nach Stand', (tester) async {
      await show(tester);
      for (final (chip, names) in [
        ('Noch nicht gesehen', ['Der stille Hafen', _long]),
        ('Angefangen', ['Nebel über der Marsch', 'Leuchtturm Nord']),
        ('Gesehen', ['Zwei am Gipfel', 'Kater Uwe']),
        ('Neu da', ['Der stille Hafen']),
      ]) {
        await tap(tester, find.text(chip));
        expect(shown(tester), unorderedEquals(names), reason: chip);
      }
    });

    testWidgets('Filter wirken sofort, stehen als Satz da und gehen mit einem Tipp weg', (tester) async {
      await show(tester);
      await tap(tester, find.text('Filter'));
      await tap(tester, find.text('Filme'));
      await tap(tester, find.text('Drama'));
      await tap(tester, find.text('Krimi'));
      await tap(tester, find.text('Beste Bewertung'));
      await tap(tester, find.text('Fertig'));
      expect(find.text('Filme, Drama, Krimi, Beste Bewertung'), findsOneWidget);
      expect(shown(tester), ['Der stille Hafen', 'Nebel über der Marsch']);
      await tap(tester, find.text('Filter leeren'));
      expect(shown(tester), hasLength(6));
      expect(find.text('Filter leeren'), findsNothing);
    });

    testWidgets('fehlt bei Serien die Länge, sagt es die Seite nur beim Längenfilter', (tester) async {
      for (final id in ['nord', 'uwe']) {
        jellyfin.titles.singleWhere((title) => title['Id'] == id).remove('RunTimeTicks');
      }
      final note = find.textContaining('kenne ich die Länge nicht.');
      await show(tester);
      expect(note, findsNothing);
      await tap(tester, find.text('Filter'));
      await tap(tester, find.text('bis 45\u00a0Min'));
      await tap(tester, find.text('Fertig'));
      expect(find.text('Bei 2 Serien kenne ich die Länge nicht.'), findsOneWidget);
      expect(shown(tester), [_long]);
      await tap(tester, find.text('Gesehen'));
      expect(find.text('Bei einer Serie kenne ich die Länge nicht.'), findsOneWidget);
      await tap(tester, find.text('Alles'));
      await tap(tester, find.text('Filter'));
      await tap(tester, find.text('Filme'));
      await tap(tester, find.text('Fertig'));
      expect(note, findsNothing);
      await tap(tester, find.text('Filter leeren'));
      expect(note, findsNothing);
    });

    testWidgets('was zugleich nicht geht, sagt es und hilft heraus', (tester) async {
      await show(tester);
      await tap(tester, find.text('Filter'));
      await tap(tester, find.text('Serien'));
      await tap(tester, find.text('Älter'));
      await tap(tester, find.text('Fertig'));
      expect(find.text('Serien, vor 1980'), findsOneWidget);
      expect(find.text('Dazu ist nichts da.'), findsOneWidget);
      expect(find.text('In Seerr suchen'), findsNothing);
      await tap(tester, find.text('Filter leeren'));
      expect(shown(tester), hasLength(6));
    });

    testWidgets('Suchen filtert beim Tippen und führt sonst zu Seerr', (tester) async {
      await show(tester);
      await tester.enterText(find.byType(TextField), 'marsch');
      await calm(tester);
      expect(shown(tester), ['Nebel über der Marsch']);
      await tester.enterText(find.byType(TextField), 'Arktis');
      await calm(tester);
      expect(find.text('Dazu ist nichts da.'), findsOneWidget);
      expect(find.text('Filter leeren'), findsNothing);
      await tap(tester, find.text('In Seerr suchen'));
      expect(tester.widget<WishScreen>(find.byType(WishScreen)).words, 'Arktis');
    });

    testWidgets('„Passt zu dir“ steht ganz oben, sobald der Bestand vollständig ist', (tester) async {
      final hold = Completer<http.Response>();
      jellyfin.answers['/UserItems/Resume'] = (_) => hold.future;
      await show(tester);
      expect(find.text('Passt zu dir'), findsNothing);
      hold.complete(_json(_page(const [])));
      await calm(tester);
      expect(tester.getTopLeft(find.text('Passt zu dir')).dy, lessThan(tester.getTopLeft(find.byType(TextField)).dy));
      await tap(tester, find.text('Passt zu dir'));
      expect(find.byType(SuggestScreen), findsOneWidget);
      await tester.pageBack();
      await calm(tester);
      expect(find.byType(ShelfScreen), findsOneWidget);
    });

    testWidgets('nichts Neues in 30 Tagen', (tester) async {
      jellyfin.titles.removeAt(0);
      await show(tester);
      await tap(tester, find.text('Neu da'));
      expect(find.text('In den letzten 30 Tagen kam nichts dazu.'), findsOneWidget);
      expect(find.text('Filter leeren'), findsNothing);
    });

    testWidgets('„Neu laden“ holt alles und sagt, dass es lädt', (tester) async {
      await show(tester);
      jellyfin.asked.clear();
      final late = Completer<http.Response>();
      jellyfin.answers['/UserItems/Resume'] = (_) => late.future;
      await tap(tester, find.text('Neu laden'));
      expect(find.text('Lädt …'), findsOneWidget);
      expect(shown(tester), hasLength(6));
      late.complete(_json(_page(const [])));
      await calm(tester);
      expect(jellyfin.pages, hasLength(1));
      expect(find.text('Neu laden'), findsOneWidget);
    });
  });

  group('Zustände', () {
    testWidgets('aus: der Schalter gilt auch für „Heute Abend“', (tester) async {
      await db.savePrefs(const SettingsCompanion(tvOn: Value(false)));
      await show(tester);
      expect(jellyfin.asked, isEmpty);
      await tap(tester, find.byType(Switch));
      expect((await db.prefs()).tvOn, isTrue);
      expect(shown(tester), hasLength(6));
    });

    testWidgets('nicht verbunden', (tester) async {
      store.entries.clear();
      await show(tester);
      expect(find.text('Verbinde dein Jellyfin. Dann zeige ich dir, was alles da ist.'), findsOneWidget);
      await tap(tester, find.text('Jellyfin verbinden'));
      expect(find.byType(TvConnectScreen), findsOneWidget);
    });

    testWidgets('beim ersten Mal steht die erste Seite schon da, nach einem Fehler nichts Halbes', (tester) async {
      jellyfin.titles = [for (var n = 0; n < 450; n++) _film('f$n', 'Film Nummer $n')];
      final late = Completer<http.Response>();
      final waiting = Completer<http.Response>();
      jellyfin.answers['/UserItems/Resume'] = (_) => waiting.future;
      await show(tester);
      expect(find.text('Ich schaue, was alles da ist …'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      jellyfin.answers['/Items'] = (request) => request.url.queryParameters['startIndex'] == '0'
          ? _json(_page([...jellyfin.titles.take(200)], 450))
          : late.future;
      waiting.complete(_json(_page(const [])));
      await calm(tester);
      expect(shown(tester), isNotEmpty);
      expect(find.text('Lädt …'), findsOneWidget);
      expect(find.text('Aus deinem Jellyfin'), findsOneWidget);
      late.complete(http.Response('', 500));
      await calm(tester);
      expect(shown(tester), isEmpty);
      jellyfin.answers.clear();
      await tap(tester, find.text('Noch mal versuchen'));
      expect(find.text('450 Filme'), findsOneWidget);
    });

    testWidgets('ohne Netz steht der alte Stand da', (tester) async {
      await show(tester);
      await tester.pumpWidget(const SizedBox());
      jellyfin.reachable = false;
      now = DateTime(2026, 12, 26, 21, 40);
      await show(tester);
      expect(find.text('Stand von gestern, 20:00. Ich erreiche Jellyfin gerade nicht.'), findsOneWidget);
      expect(shown(tester), hasLength(6));
      jellyfin.reachable = true;
      await tap(tester, find.text('Noch mal versuchen'));
      expect(find.textContaining('Stand von'), findsNothing);
    });

    testWidgets('ohne Netz und ohne alten Stand', (tester) async {
      jellyfin.reachable = false;
      await show(tester);
      expect(find.text('Noch mal versuchen'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
    });

    testWidgets('abgemeldet: der alte Stand bleibt, „Neu verbinden“ steht darüber', (tester) async {
      await show(tester);
      await tester.pumpWidget(const SizedBox());
      jellyfin.refuses = 401;
      now = DateTime(2026, 12, 26, 9);
      await show(tester);
      expect(find.text('Bitte verbinde Jellyfin noch einmal.'), findsOneWidget);
      expect(shown(tester), hasLength(6));
      await tap(tester, find.text('Neu verbinden'));
      expect(find.byType(TvConnectScreen), findsOneWidget);
    });

    testWidgets('403 überall: der alte Stand bleibt, kein neues Verbinden, mit VPN geht es weiter', (tester) async {
      await show(tester);
      final kept = store.entries['tv'];
      await tester.pumpWidget(const SizedBox());
      jellyfin.refuses = 403;
      now = DateTime(2026, 12, 26, 9);
      await show(tester);
      expect(find.text('Stand von gestern, 20:00. Der Server antwortet nur zu Hause oder mit VPN.'), findsOneWidget);
      expect(shown(tester), hasLength(6));
      expect(find.text('Neu verbinden'), findsNothing);
      expect(find.text('Noch mal versuchen'), findsOneWidget);
      expect(store.entries['tv'], kept);
      jellyfin.refuses = null;
      await resume(tester);
      expect(find.textContaining('Stand von gestern'), findsNothing);
    });

    testWidgets('403 überall, noch nie geladen: der Satz mit WLAN und VPN', (tester) async {
      jellyfin.refuses = 403;
      await show(tester);
      expect(find.text(tvFault(TvHitch.homeOnly)), findsOneWidget);
      expect(find.text('Neu verbinden'), findsNothing);
      expect(store.entries, contains('tv'));
    });

    testWidgets('403 nur nach dem Anmelden: wie bisher nicht erreichbar, der Zugang bleibt', (tester) async {
      await show(tester);
      final kept = store.entries['tv'];
      await tester.pumpWidget(const SizedBox());
      jellyfin
        ..answers['/Items'] = ((_) => http.Response('', 403))
        ..answers['/System/Info/Public'] = ((_) => _json({'Id': 'server'}));
      now = DateTime(2026, 12, 26, 9);
      await show(tester);
      expect(find.text('Stand von gestern, 20:00. Ich erreiche Jellyfin gerade nicht.'), findsOneWidget);
      expect(shown(tester), hasLength(6));
      expect(store.entries['tv'], kept);
    });

    testWidgets('neu verbunden: fehlende Plakate kommen von selbst nach', (tester) async {
      final posters = find.descendant(
        of: find.byType(ShelfRow),
        matching: find.byWidgetPredicate((w) => w is RawImage && w.image != null),
      );
      await show(tester);
      expect(posters, findsNothing);
      jellyfin
        ..poster = await tester.runAsync(() => File('assets/heads/07.webp').readAsBytes())
        ..refuses = 401;
      now = now.add(const Duration(minutes: 31));
      await resume(tester);
      jellyfin.refuses = null;
      await tap(tester, find.text('Neu verbinden'));
      store.entries['tv'] = store.entries['tv']!.replaceFirst('schluessel-7731', 'schluessel-neu');
      final keystore = Completer<void>();
      store.hold = keystore.future;
      tester.state<NavigatorState>(find.byType(Navigator)).pop(true);
      // die Seite ist wieder da, ehe der neue Zugang gelesen ist, und fragt noch mit dem alten
      await calm(tester);
      expect(posters, findsNothing);
      keystore.complete();
      await calm(tester);
      // vier zugleich, die letzten zwei danach
      await calm(tester);
      expect(posters, findsNWidgets(6));
    });

    testWidgets('leeres Jellyfin', (tester) async {
      jellyfin.titles = [];
      await show(tester);
      expect(find.text('In Jellyfin ist noch nichts.'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
    });

    testWidgets('verlassen, während es lädt: keine Seite mehr', (tester) async {
      final late = Completer<http.Response>();
      jellyfin.answers['/UserItems/Resume'] = (_) => late.future;
      await show(tester);
      await tester.pumpWidget(const SizedBox());
      jellyfin.asked.clear();
      late.complete(_json(_page(const [])));
      await calm(tester);
      expect(jellyfin.asked, isEmpty);
    });
  });

  group('Einzelseite', () {
    testWidgets('Film: alles auf einen Blick, die Beschreibung klappt auf', (tester) async {
      await show(tester);
      await tap(tester, find.text('Nebel über der Marsch'));
      expect(find.text('Film · 2004 · 2\u00a0Std 11\u00a0Min · FSK\u00a012'), findsOneWidget);
      expect(find.text('Krimi, Drama'), findsOneWidget);
      expect(find.text('Noch 31\u00a0Min'), findsOneWidget);
      expect(tester.widget<Text>(find.text(_about)).maxLines, 6);
      await tap(tester, find.text('Mehr lesen'));
      expect(tester.widget<Text>(find.text(_about)).maxLines, isNull);
      expect(find.text('Weniger zeigen'), findsOneWidget);
    });

    testWidgets('Serie: die nächste Folge startet und läuft', (tester) async {
      jellyfin.answers['/Sessions'] = (_) => _json([
        {
          'Id': 's1',
          'UserId': 'nutzer-1',
          'UserName': 'Testperson',
          'Client': 'Jellyfin for Android TV',
          'DeviceName': 'Wohnzimmer',
          'DeviceId': 'geraet-s1',
          'PlayableMediaTypes': ['Video'],
          'SupportsRemoteControl': true,
        },
      ]);
      jellyfin.answers['/Items'] = (request) =>
          request.url.queryParameters['ids'] == 'n4' ? _json(_page(jellyfin.next)) : jellyfin.usual(request);
      jellyfin.answers['/Sessions/s1/Playing'] = (_) => http.Response('', 204);
      await show(tester);
      await tap(tester, find.text('Leuchtturm Nord'));
      expect(find.text('Serie · 2021 · 44\u00a0Min je Folge'), findsOneWidget);
      expect(find.text('Als Nächstes: Staffel\u00a01, Folge\u00a04'), findsOneWidget);
      expect(find.text('Mehr lesen'), findsNothing);
      await tap(tester, find.text('Auf dem Fernseher starten'));
      final started = jellyfin.asked.singleWhere((r) => r.url.path.endsWith('/Playing'));
      expect(started.url.queryParameters['itemIds'], 'n4');
      expect(find.text('Startet auf: Wohnzimmer'), findsOneWidget);

      await pause(tester);
      await tap(tester, find.text('Das läuft'));
      final row = (await db.runningOn('2026-12-25'))!;
      expect((row.itemId, row.title, row.series), ('n4', 'Sturm', 'Leuchtturm Nord'));
      expect(find.text('Das läuft heute.'), findsOneWidget);
      await pause(tester);
      await tap(tester, find.text('Doch nicht'));
      expect(await db.runningOn('2026-12-25'), isNull);
      expect(find.text('Das läuft'), findsOneWidget);
    });

    testWidgets('die Länge aus einer Folge bleibt auf der Einzelseite stehen', (tester) async {
      jellyfin.titles.singleWhere((title) => title['Id'] == 'nord').remove('RunTimeTicks');
      jellyfin.answers['/Items'] = (request) => request.url.queryParameters['includeItemTypes'] == 'Episode'
          ? _json(
              _page([
                {
                  'Id': 'n2',
                  'SeriesId': 'nord',
                  'ParentIndexNumber': 1,
                  'IndexNumber': 2,
                  'RunTimeTicks': 38 * _minute,
                },
              ]),
            )
          : jellyfin.usual(request);
      await show(tester);
      await tap(tester, find.text('Leuchtturm Nord'));
      expect(find.text('Kurz erzählt.'), findsOneWidget);
      expect(find.text('Serie · 2021 · 38\u00a0Min je Folge'), findsOneWidget);
    });

    testWidgets('zu Ende gesehene Serie: nichts zu starten', (tester) async {
      jellyfin.next = [];
      await show(tester);
      await tap(tester, find.text('Kater Uwe'));
      expect(find.text('Gesehen'), findsOneWidget);
      expect(find.text('Auf dem Fernseher starten'), findsNothing);
      expect(find.text('Das läuft'), findsNothing);
      expect(find.text('In Jellyfin öffnen'), findsOneWidget);
    });

    testWidgets('„Wie war’s?“ nur bei Angefangenem und Gesehenem, nochmal tippen nimmt es zurück', (tester) async {
      Future<List<FilmVerdict>> verdicts() async => [
        for (final one in (await tester.runAsync(db.filmStand))!.judged) one.verdict,
      ];
      bool picked(String word) => tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, word)).selected;
      await show(tester);
      await tap(tester, find.text('Der stille Hafen'));
      expect(find.text('Wie war’s?'), findsNothing);
      await tester.pageBack();
      await calm(tester);

      await tap(tester, find.text('Nebel über der Marsch'));
      expect(find.text('Wie war’s?'), findsOneWidget);
      await tap(tester, find.text('Gern'));
      expect(picked('Gern'), isTrue);
      final mark = (await tester.runAsync(() => db.select(db.filmMarks).get()))!.single;
      expect((mark.title, mark.mark, mark.year, mark.genres), ('Nebel über der Marsch', 3, 2004, '[80,18]'));
      await pause(tester);
      await tap(tester, find.text('Eher nicht'));
      expect(await verdicts(), [FilmVerdict.ratherNot]);
      expect((picked('Gern'), picked('Eher nicht')), (false, true));
      await tester.pageBack();
      await calm(tester);
      await tap(tester, find.text('Nebel über der Marsch'));
      expect(picked('Eher nicht'), isTrue);
      await tap(tester, find.text('Eher nicht'));
      expect(picked('Eher nicht'), isFalse);
      expect(await verdicts(), isEmpty);
    });

    testWidgets('Doppeltipp auf ein Urteil: es bleibt und wird nur einmal geschrieben', (tester) async {
      Future<FilmMarkRow> mark() async => (await tester.runAsync(() => db.select(db.filmMarks).get()))!.single;
      await show(tester);
      await tap(tester, find.text('Nebel über der Marsch'));
      final gern = find.text('Gern');
      await tester.ensureVisible(gern);
      await tester.pumpAndSettle();
      // einmal vor dem Neuladen, einmal danach
      await tester.tap(gern);
      await tester.tap(gern);
      // nicht calm, die Sperre misst echte Zeit
      while (!tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Gern')).selected) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump();
      }
      final first = await mark();
      await tester.tap(gern);
      await calm(tester);
      expect(await mark(), first);
      expect((first.mark, first.deletedAt), (3, null));
    });

    testWidgets('gelöscht: beim Zurückgehen ist der Titel aus dem Regal', (tester) async {
      await show(tester);
      jellyfin.titles.removeAt(0);
      await tap(tester, find.text('Der stille Hafen'));
      expect(find.text('Das ist nicht mehr in Jellyfin.'), findsOneWidget);
      expect(find.text('Auf dem Fernseher starten'), findsNothing);
      await tester.pageBack();
      await calm(tester);
      expect(find.byType(TitleScreen), findsNothing);
      expect(find.text('Der stille Hafen'), findsNothing);
      expect(find.text('3 Filme und 2 Serien'), findsOneWidget);
    });

    testWidgets('fällt das Netz später aus, bleibt die Beschreibung stehen', (tester) async {
      await show(tester);
      await tap(tester, find.text('Der stille Hafen'));
      jellyfin.reachable = false;
      await resume(tester);
      expect(find.text('Noch mal versuchen'), findsOneWidget);
      expect(find.text(_about), findsOneWidget);
    });

    testWidgets('ohne Netz bleibt, was das Regal weiß; abgemeldet geht es zum Verbinden', (tester) async {
      await show(tester);
      jellyfin.reachable = false;
      await tap(tester, find.text('Der stille Hafen'));
      expect(find.textContaining('Film · 2016'), findsOneWidget);
      expect(find.text('Noch mal versuchen'), findsOneWidget);
      jellyfin
        ..reachable = true
        ..refuses = 401;
      await tap(tester, find.text('Noch mal versuchen'));
      await tap(tester, find.text('Neu verbinden'));
      expect(find.byType(TitleScreen), findsNothing);
      expect(find.byType(TvConnectScreen), findsOneWidget);
    });
  });

  for (final look in Brightness.values) {
    for (final scale in [1.0, 2.0]) {
      final name = 'regal-${look.name}-${(scale * 100).round()}';
      testWidgets('$name: Kontrast, Größe und Namen der Knöpfe', (tester) async {
        final posters = [
          for (final n in ['07', '08', '09'])
            (await tester.runAsync(() => File('assets/heads/$n.webp').readAsBytes()))!,
        ];
        var turn = 0;
        for (final title in jellyfin.titles) {
          if (title['Id'] == 'gipfel') continue;
          final bytes = posters[turn++ % 3];
          jellyfin.answers['/Items/${title['Id']}/Images/Primary'] = (_) => http.Response.bytes(bytes, 200);
        }
        final tall = scale == 1 ? 1300.0 : 3600.0;
        await show(tester, look: look, scale: scale, tall: tall);
        await calm(tester);
        await guidelines(tester, '$name-alles');
        await tap(tester, find.text('Filter'));
        await tap(tester, find.text('Serien'));
        await tap(tester, find.text('Älter'));
        await guidelines(tester, '$name-filter', contrast: inSheet);
        await tap(tester, find.text('Fertig'));
        await guidelines(tester, '$name-nichts');
        await tap(tester, find.text('Filter leeren'));
        await tap(tester, find.bySemanticsLabel(RegExp('^$_long, ')));
        await guidelines(tester, '$name-langer-titel');
        await tester.pageBack();
        await calm(tester);
        await tap(tester, find.bySemanticsLabel(RegExp('^Leuchtturm Nord, ')));
        await guidelines(tester, '$name-serie');
        await tester.pumpWidget(const SizedBox());

        jellyfin.reachable = false;
        now = now.add(const Duration(days: 1));
        await show(tester, look: look, scale: scale, tall: tall);
        await guidelines(tester, '$name-ohne-netz');
        await tester.pumpWidget(const SizedBox());
        store.entries.clear();
        await show(tester, look: look, scale: scale, tall: 800);
        await guidelines(tester, '$name-nicht-verbunden');
        await tester.runAsync(() => db.savePrefs(const SettingsCompanion(tvOn: Value(false))));
        await show(tester, look: look, scale: scale, tall: 800);
        await guidelines(tester, '$name-aus');
      });
    }
  }
}
