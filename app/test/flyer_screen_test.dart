import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show MethodChannel, PlatformException, rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/ai_told.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/flyer_photos.dart';
import 'package:schritt/data/flyers.dart';
import 'package:schritt/data/photo_files.dart' show sweepPhotos;
import 'package:schritt/features/month/photo_pick.dart' show photoChannel;
import 'package:schritt/features/food/shopping_screen.dart';
import 'package:schritt/features/prices/flyer_screen.dart';
import 'package:schritt/features/prices/offers.dart' show flyerHint;
import 'package:schritt/features/prices/prices_screen.dart';
import 'package:schritt/features/purchases/shot_editor.dart';
import 'package:schritt/features/shell/camera_screen.dart' show PhotoKit;
import 'package:schritt/features/shell/suggestions.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/sync/account.dart';
import 'package:schritt/sync/api.dart' show ApiClient;
import 'package:schritt/theme.dart';

import 'ai_server.dart';
import 'fakes.dart';
import 'keystore.dart';
import 'pictures.dart';

const system = MethodChannel('schritt/system');
// Samstag, mittags
final noon = DateTime.utc(2026, 12, 26, 11);

Uint8List drawn(String name) => File('test/assets/flyer/$name.jpg').readAsBytesSync();

Map<String, Object?> page(int image, {bool readable = true, String? shop, (int, int)? from, (int, int)? until}) => {
  'image': image,
  'readable': readable,
  'shop': ?shop,
  'from': ?from == null ? null : {'day': from.$1, 'month': from.$2},
  'until': ?until == null ? null : {'day': until.$1, 'month': until.$2},
};

Map<String, Object?> offer(int image, String name, int cents, {bool sure = true}) => {
  'image': image,
  'raw': '$name aus dem Prospekt',
  'name': name,
  'cents': cents,
  'starts_at': false,
  'for_packs': 1,
  'min_packs': 1,
  'per': 'pack',
  'sure': sure,
};

Map<String, Object?> seenOf(List<Map<String, Object?>> pages, List<Map<String, Object?>> offers) => {
  'pages': pages,
  'offers': offers,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DatedDb db;
  late Directory dir;
  late Keystore store;
  late AiServer server;
  late List<Object?> hidden;
  // je Bild sein Inhalt, null lässt sich nicht öffnen; die Liste null heißt abgebrochen
  late List<Uint8List?>? gallery;
  late DateTime clock;
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final sheet = drawn('seite'), long = drawn('lang'), endless = drawn('zu-lang');

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    rootBundle.clear();
    dir = Directory.systemTemp.createTempSync('prospekt');
    db = (await bareDb(dir: dir))..day = '2026-12-26';
    await db.savePrefs(const SettingsCompanion(foodOn: Value(true), pricesOn: Value(true)));
    await db.noteTold(AiTold.flyer);
    store = Keystore()..plugIn();
    store.entries['sync_refresh'] = 'r0';
    server = AiServer();
    hidden = [];
    gallery = [sheet];
    clock = noon;
    messenger
      ..setMockMethodCallHandler(system, (call) async {
        if (call.method == 'hideInRecents') hidden.add(call.arguments);
        return null;
      })
      ..setMockMethodCallHandler(photoChannel, (call) async {
        final given = call.arguments as Map<Object?, Object?>;
        expect((call.method, given['side']), ('pickMany', 6900));
        final paths = (given['paths']! as List).cast<String>();
        for (final (i, jpeg) in (gallery ?? const <Uint8List?>[]).indexed) {
          if (jpeg != null) {
            File(paths[i])
              ..createSync(recursive: true)
              ..writeAsBytesSync(jpeg);
          }
        }
        return gallery == null ? null : [for (final jpeg in gallery!) jpeg != null];
      });
  });
  tearDown(() async {
    store.unplug();
    messenger
      ..setMockMethodCallHandler(system, null)
      ..setMockMethodCallHandler(photoChannel, null);
    await db.close();
    dir.deleteSync(recursive: true);
  });

  bool seen(Finder f) => f.evaluate().isNotEmpty;

  Future<void> until(WidgetTester tester, bool Function() there, String why) async {
    for (var i = 0; i < 60 && !there(); i++) {
      await settled(tester, db);
    }
    expect(there(), isTrue, reason: why);
  }

  Account account() => Account(
    ApiClient(Uri.parse('https://sicherung.example/'), client: () => MockClient(server.call)),
    pauses: const [],
  );

  Future<void> open(
    WidgetTester tester, {
    Brightness look = Brightness.light,
    double scale = 1,
    Size size = const Size(360, 6500),
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        debugShowCheckedModeBanner: false,
        theme: buildTheme(look),
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: PricesScreen(
          db: db,
          ai: (account: account(), photos: PhotoKit(waker: FakeWaker(), lens: PhotoLens.new)),
          now: () => clock,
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

  // sonst stünde der feste Knopf weit unter allem anderen
  Future<void> phone(WidgetTester tester, String name, double height) async {
    if (pictures == null) return;
    final was = tester.view.physicalSize;
    tester.view.physicalSize = Size(360, height);
    await tester.pumpAndSettle();
    await takePicture(tester, name);
    tester.view.physicalSize = was;
    await tester.pumpAndSettle();
  }

  final start = find.text('Prospekt einlesen');
  final send = find.widgetWithText(FilledButton, 'So abschicken');
  final again = find.text('Noch mal versuchen');
  final right = find.widgetWithText(FilledButton, 'Stimmt so');
  final none = find.text('Auf den Bildern habe ich keine Angebote gefunden.');

  bool ready(WidgetTester tester) => !seen(find.text('Bild lädt …'));

  // bis „Das geht raus“ mit allen Bildern steht
  Future<void> choose(WidgetTester tester, List<Uint8List?> images) async {
    gallery = images;
    await tap(tester, start);
    await until(tester, () => seen(find.text('Das geht raus')) && ready(tester), 'zu sehen');
  }

  List<File> left() => [
    for (final f in dir.listSync(recursive: true))
      if (f is File) f,
  ];

  List<Uint8List> shown(WidgetTester tester) => [
    for (final w in tester.widgetList<Image>(find.byType(Image)))
      if (w.image case MemoryImage(:final bytes)) bytes,
  ];

  List<(int, int)> asked(int at) => [
    for (final shot in (jsonDecode(server.asked[at].body) as Map)['images'] as List)
      ((shot as Map)['image'] as int, shot['part'] as int),
  ];

  List<Uint8List> bytes(int at) => [
    for (final shot in (jsonDecode(server.asked[at].body) as Map)['images'] as List)
      base64Decode((shot as Map)['jpeg'] as String),
  ];

  // eine Antwort je Anfrage, die letzte bleibt
  void says(List<FutureOr<http.Response> Function()> turns) => server.answer = () {
    final turn = turns[server.asked.length <= turns.length ? server.asked.length - 1 : turns.length - 1];
    return turn();
  };

  final edeka = page(1, shop: 'EDEKA', from: (28, 12), until: (2, 1));
  http.Response good() => AiServer.reply(seenOf([edeka], [offer(1, 'Butter', 149), offer(1, 'Gouda', 129)]));
  http.Response more([int image = 4]) => AiServer.reply(seenOf([page(image)], [offer(image, 'Kaffee', 479)]));
  http.Response nothing([int image = 1]) => AiServer.reply(seenOf([page(image)], []));
  http.Response busy() => AiServer.reply({'error': 'ai_busy'}, 503);

  Future<void> listed(WidgetTester tester, String name) =>
      tester.runAsync(() => db.putOnList([(name: name, amount: null, unit: null, kind: GroceryKind.food, line: null)]));

  Future<List<(String, String)>> offers(WidgetTester tester) async => (await tester.runAsync(
    () async => [for (final o in await db.select(db.flyerOffers).get()) (o.name, o.flyerId)],
  ))!;

  Future<List<Flyer>> flyers(WidgetTester tester) async => (await tester.runAsync(() => db.select(db.flyers).get()))!;

  Future<void> checking(WidgetTester tester) => until(tester, () => seen(right), 'Stimmt das?');

  testWidgets('nur angemeldet und mit Preisen gibt es den Einstieg', (tester) async {
    store.entries.clear();
    await open(tester);
    expect(start, findsNothing);
    store.entries['sync_refresh'] = 'r0';
    await open(tester);
    expect(start, findsOneWidget);
    expect(find.text(flyerHint), findsOneWidget);
    await phone(tester, 'preise-angebote-leer', 1000);
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(pricesOn: Value(false))));
    await open(tester);
    expect(start, findsNothing);
  });

  testWidgets('beim ersten Mal steht davor, was verschickt wird', (tester) async {
    await tester.runAsync(() => db.delete(db.hintsDismissed).go());
    await open(tester);
    await tap(tester, start);
    expect(find.text('Was verschickt wird'), findsOneWidget);
    expect(find.textContaining('Deine Einkaufsliste geht nicht mit'), findsOneWidget);
    await phone(tester, 'hinweis', 800);
    await tester.binding.handlePopRoute();
    await settled(tester, db);
    expect([hidden, left()], [isEmpty, isEmpty]);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1100)));
    await tap(tester, start);
    await tap(tester, find.text('Weiter'));
    await until(tester, () => seen(send) && ready(tester), 'Bilder');
    expect(server.asked, isEmpty);
  });

  testWidgets('nichts ausgewählt oder Auswahl gescheitert: nichts bleibt', (tester) async {
    gallery = null;
    await open(tester);
    await tap(tester, start);
    expect(find.byType(FlyerScreen), findsNothing);
    messenger.setMockMethodCallHandler(photoChannel, (_) async => throw PlatformException(code: 'notSaved'));
    await tap(tester, start);
    expect(find.text('Die Bilder ließen sich nicht holen. Versuch es noch mal.'), findsOneWidget);
    expect(find.byType(FlyerScreen), findsNothing);
    expect(
      [left(), hidden],
      [
        isEmpty,
        [true, false, true, false],
      ],
    );
  });

  testWidgets('erst „So abschicken“ fragt, und raus geht genau das Gezeigte', (tester) async {
    says([good]);
    await open(tester);
    await choose(tester, [sheet, long]);
    expect(server.asked, isEmpty);
    expect(hidden, [true]);
    final there = shown(tester);
    expect(there, hasLength(3));
    expect(find.text('Stück 2 von 2'), findsOneWidget);
    expect(
      find.text('Schau, ob oben eine Nachricht zu sehen ist. Was du hier siehst, geht an Claude.'),
      findsOneWidget,
    );
    // unter dem letzten Bild, nicht fest am Rand
    expect(tester.getTopLeft(send).dy, greaterThan(tester.getBottomLeft(find.byType(Image).last).dy));
    await takePicture(tester, 'das-geht-raus');

    await tap(tester, send);
    await checking(tester);
    expect(server.asked.single.url.path, '/v1/ai/flyer');
    expect(asked(0), [(1, 1), (2, 1), (2, 2)]);
    expect(bytes(0), there);
    expect(jsonDecode(server.asked.single.body), {'images': hasLength(3)});
    expect(left(), isEmpty);
  });

  testWidgets('Statusleiste fällt weg, wenn das Bild so breit und hoch wie der Bildschirm ist', (tester) async {
    Future<double> height() async {
      final pic = await tester.runAsync(
        () async => (await ui.instantiateImageCodec(shown(tester).first)).getNextFrame(),
      );
      return pic!.image.height.toDouble();
    }

    await open(tester, size: const Size(720, 1560));
    tester.view.viewPadding = const FakeViewPadding(top: 56, bottom: 30);
    await choose(tester, [sheet]);
    // angebrochene Zeilen fallen ganz weg
    expect(await height(), closeTo(1560 - 56 - 30, 1));
    await tester.binding.handlePopRoute();
    await settled(tester, db);

    await open(tester, size: const Size(720, 1600));
    tester.view.viewPadding = const FakeViewPadding(top: 56, bottom: 30);
    await choose(tester, [sheet]);
    expect(await height(), 1560);
  });

  testWidgets('„Stimmt das?“ nennt Laden und Zeitraum, „Stimmt so“ schließt und merkt', (tester) async {
    says([good]);
    await listed(tester, 'Butter');
    await open(tester);
    await choose(tester, [sheet]);
    await tap(tester, send);
    await checking(tester);
    expect(tester.widget<PickChip>(find.widgetWithText(PickChip, 'Edeka')).selected, isTrue);
    expect(find.text('Gilt von Montag, 28.\u00a0Dezember, bis Samstag, 2.\u00a0Januar.'), findsOneWidget);
    expect((await flyers(tester)).single.sureAt, isNull);
    await phone(tester, 'stimmt-das', 1000);

    await tap(tester, right);
    await until(tester, () => !seen(find.byType(FlyerScreen)), 'zu');
    expect(find.text('Gemerkt: Edeka bis 2.\u00a0Januar. 1 Sache von deiner Liste ist dabei.'), findsOneWidget);
    final kept = (await flyers(tester)).single;
    expect((kept.shop, kept.fromDay, kept.untilDay, kept.sureAt != null), ('Edeka', '2026-12-28', '2027-01-02', true));
    expect(find.text('Ein Prospekt wartet noch.'), findsNothing);
    expect(
      [left(), hidden],
      [
        isEmpty,
        [true, false],
      ],
    );
  });

  testWidgets('nichts von der Liste dabei: ein Satz, keine Zahl', (tester) async {
    says([good]);
    await listed(tester, 'Zahnpasta');
    await open(tester);
    await choose(tester, [sheet]);
    await tap(tester, send);
    await checking(tester);
    await tap(tester, right);
    await until(tester, () => !seen(find.byType(FlyerScreen)), 'zu');
    // in der Leiste und auf der Karte
    expect(find.text('Von deiner Liste ist hier nichts dabei.'), findsNWidgets(2));
    expect(find.textContaining('Gemerkt'), findsNothing);
  });

  testWidgets('was nur vielleicht passt, wird danach gefragt, überspringen geht', (tester) async {
    says([
      () => AiServer.reply(
        seenOf(
          [edeka],
          [
            {...offer(1, 'Gouda', 129), 'also': 'Käse'},
            offer(1, 'Butter', 149, sure: false),
          ],
        ),
      ),
    ]);
    await listed(tester, 'Käse');
    await listed(tester, 'Butter');
    await open(tester);
    await choose(tester, [sheet]);
    await tap(tester, send);
    await checking(tester);
    await tap(tester, right);
    final ask = find.text('Ist „Gouda aus dem Prospekt“ für dich Käse?');
    await until(tester, () => seen(ask), 'Frage');
    expect(find.textContaining('Butter steht im Prospekt von Edeka. Den Preis'), findsOneWidget);
    expect(find.textContaining('€'), findsNothing);
    expect(left(), isEmpty);
    await phone(tester, 'fragen', 700);
    await tap(tester, find.text('Passt'));
    await until(tester, () => !seen(ask), 'beantwortet');
    expect(find.textContaining('2 Sachen von deiner Liste sind dabei.'), findsOneWidget);
    await tap(tester, find.widgetWithText(FilledButton, 'Fertig'));
    await until(tester, () => !seen(find.byType(FlyerScreen)), 'zu');
    expect((await flyers(tester)).single.sureAt, isNotNull);
  });

  testWidgets('auch an der Einkaufsliste, nur angemeldet und mit Preisen', (tester) async {
    Future<void> list() async {
      await open(tester);
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          theme: buildTheme(Brightness.light),
          home: ShoppingScreen(
            db: db,
            ai: (account: account(), photos: PhotoKit(waker: FakeWaker(), lens: PhotoLens.new)),
          ),
        ),
      );
      await settled(tester, db);
    }

    await list();
    expect(start, findsOneWidget);
    await tap(tester, start);
    await until(tester, () => seen(send), 'Bilder');
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(pricesOn: Value(false))));
    await list();
    expect(start, findsNothing);
    store.entries.clear();
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(pricesOn: Value(true))));
    await list();
    expect(start, findsNothing);
  });

  testWidgets('Laden steht nirgends: ohne Vorwahl, erst mit Laden geht es weiter', (tester) async {
    says([
      () => AiServer.reply(seenOf([page(1, until: (2, 1))], [offer(1, 'Butter', 149)])),
    ]);
    await open(tester);
    await choose(tester, [sheet]);
    await tap(tester, send);
    await checking(tester);
    expect(tester.widgetList<PickChip>(find.byType(PickChip)).any((c) => c.selected), isFalse);
    await tap(tester, right);
    expect(find.text('Tipp den Laden an oder schreib ihn auf.'), findsOneWidget);
    expect((await flyers(tester)).single.sureAt, isNull);
    await tap(tester, find.widgetWithText(PickChip, 'Rewe'));
    await tap(tester, right);
    await until(tester, () => !seen(find.byType(FlyerScreen)), 'zu');
    expect((await flyers(tester)).single.shop, 'Rewe');
  });

  testWidgets('fehlt der letzte Tag, fragt die Karte ohne Vorwahl', (tester) async {
    says([
      () => AiServer.reply(seenOf([page(1, shop: 'Edeka', from: (28, 12))], [offer(1, 'Butter', 149)])),
    ]);
    await open(tester);
    await choose(tester, [sheet]);
    await tap(tester, send);
    await checking(tester);
    expect(find.text('Bis wann gilt das?'), findsOneWidget);
    for (final word in ['bis Samstag', 'bis nächsten Samstag', 'Anderer Tag']) {
      expect(tester.widget<PickChip>(find.widgetWithText(PickChip, word)).selected, isFalse, reason: word);
    }
    expect(find.textContaining('Gilt'), findsNothing);
    await phone(tester, 'bis-wann', 1000);
    await tap(tester, right);
    expect(find.text('Tipp an, bis wann der Prospekt gilt.'), findsOneWidget);
    // am Samstag davor ist nicht heute gemeint, sondern der Samstag im Prospekt
    await tap(tester, find.text('bis Samstag'));
    expect(find.text('Gilt von Montag, 28.\u00a0Dezember, bis Samstag, 2.\u00a0Januar.'), findsOneWidget);
    await tap(tester, right);
    await until(tester, () => !seen(find.byType(FlyerScreen)), 'zu');
    expect((await flyers(tester)).single.untilDay, '2027-01-02');
  });

  testWidgets('kein Angebot erkannt: nichts gespeichert, der Ordner ist leer', (tester) async {
    says([nothing]);
    await open(tester);
    await choose(tester, [sheet]);
    await tap(tester, send);
    await until(tester, () => seen(none), 'Satz');
    expect(right, findsNothing);
    expect([await flyers(tester), await offers(tester), left()], [isEmpty, isEmpty, isEmpty]);
    await phone(tester, 'keine-angebote', 500);
    await tap(tester, find.text('Andere Bilder nehmen'));
    await until(tester, () => seen(send) && ready(tester), 'neue Bilder');
    expect(left(), hasLength(1));
  });

  testWidgets('zwei Läden: nichts gespeichert, kein weiterer Teil geht raus, die Bilder bleiben', (tester) async {
    says([
      good,
      () => AiServer.reply(seenOf([page(4, shop: 'Rewe')], [offer(4, 'Kaffee', 479)])),
    ]);
    await open(tester);
    await choose(tester, [for (var i = 0; i < 7; i++) sheet]);
    await tap(tester, send);
    await until(tester, () => seen(find.text('Das sind zwei Prospekte. Nimm sie nacheinander.')), 'zwei');
    expect(server.asked, hasLength(2));
    expect([await flyers(tester), await offers(tester)], [isEmpty, isEmpty]);
    expect(left(), hasLength(7));
    expect(find.text('Weglassen'), findsNWidgets(7));
    await takePicture(tester, 'zwei-prospekte');

    // weggelassen und noch mal: gezählt wird neu, die Nummern bleiben
    for (var i = 0; i < 4; i++) {
      await tap(tester, find.text('Weglassen').last);
    }
    says([good]);
    await tap(tester, send);
    await checking(tester);
    expect(asked(2), [(1, 1), (2, 1), (3, 1)]);
  });

  testWidgets('zwei Zeiträume auf den Seiten sind auch zwei Prospekte', (tester) async {
    says([
      () => AiServer.reply(seenOf([edeka, page(2, until: (9, 1))], [offer(1, 'Butter', 149)])),
    ]);
    await open(tester);
    await choose(tester, [sheet, sheet]);
    await tap(tester, send);
    await until(tester, () => seen(find.text('Das sind zwei Prospekte. Nimm sie nacheinander.')), 'zwei');
    expect(await flyers(tester), isEmpty);
  });

  testWidgets('ein Bild lässt sich nicht öffnen, eins kann Claude nicht lesen, der Rest zählt', (tester) async {
    says([
      () => AiServer.reply(seenOf([edeka, page(2, readable: false)], [offer(1, 'Butter', 149)])),
    ]);
    await open(tester);
    await choose(tester, [sheet, sheet, null]);
    expect(find.text('Bild 3 lässt sich nicht öffnen.'), findsOneWidget);
    await takePicture(tester, 'nicht-zu-oeffnen');
    await tap(tester, send);
    await checking(tester);
    expect(asked(0), [(1, 1), (2, 1)]);
    expect(find.text('Bild 2 konnte ich nicht lesen.'), findsOneWidget);
    expect(await offers(tester), hasLength(1));
  });

  testWidgets('zu langes Bild geht nicht raus, gekürzt schon', (tester) async {
    await open(tester);
    await choose(tester, [endless]);
    expect(find.text('Dieses Bild ist zu lang. Mach einen kürzeren Ausschnitt daraus.'), findsOneWidget);
    expect(send, findsNothing);
    await tap(tester, find.text('Kürzen'));
    await until(tester, () => seen(find.text('Oben')), 'Griffe');
    await tester.drag(find.text('Oben'), const Offset(0, 600));
    await settled(tester, db);
    await tap(tester, find.text('Fertig'));
    await until(tester, () => seen(send) && ready(tester), 'kürzer');
    expect(shown(tester), hasLength(1));
  });

  testWidgets('mehr als vier Anfragen gehen nicht, erst weglassen', (tester) async {
    await open(tester, size: const Size(360, 14000));
    // zwei Stücke je Bild, davon passt je Anfrage nur eins
    await choose(tester, [for (var i = 0; i < 5; i++) long]);
    expect(find.text('Das sind zu viele auf einmal. Lass ein Bild weg.'), findsOneWidget);
    expect(tester.widget<FilledButton>(send).onPressed, isNull);
    await tap(tester, find.text('Weglassen').last);
    expect(find.text('Das sind zu viele auf einmal. Lass ein Bild weg.'), findsNothing);
    expect(tester.widget<FilledButton>(send).onPressed, isNotNull);
    expect(find.text('Bild 5 weggelassen.'), findsOneWidget);
    await tap(tester, find.text('Rückgängig'));
    expect(find.text('Bild 5'), findsOneWidget);
  });

  testWidgets('Abgedecktes geht schwarz raus, ohne „Passt“', (tester) async {
    says([good]);
    await open(tester);
    await choose(tester, [sheet]);
    final [bare] = shown(tester);
    await tap(tester, find.text('Abdecken'));
    await until(tester, () => seen(find.text('Groß ansehen')), 'Bild');
    expect(find.text('Passt'), findsNothing);
    expect(find.text('Foto löschen'), findsNothing);
    final pic = tester.getRect(find.descendant(of: find.byType(ShotEditor), matching: find.byType(Image)));
    await tester.dragFrom(pic.center - const Offset(80, 0), const Offset(160, 0));
    await tester.pump();
    await phone(tester, 'abdecken', 1200);
    await tap(tester, find.text('Groß ansehen'));
    await until(tester, () => shown(tester).isNotEmpty, 'groß');
    expect(find.widgetWithText(AppBar, 'Bild 1'), findsOneWidget);
    final [large] = shown(tester);
    await tester.binding.handlePopRoute();
    await settled(tester, db);
    await tap(tester, find.text('Fertig'));
    await until(tester, () => seen(send) && ready(tester), 'neu geschnitten');
    final [black] = shown(tester);
    expect(black, isNot(bare));
    expect(black, large);
    await tap(tester, send);
    await checking(tester);
    expect(bytes(0), [black]);
  });

  testWidgets('Teil 2 scheitert: Gelesenes bleibt, noch mal schickt nur diesen Teil', (tester) async {
    says([good, busy, more]);
    await open(tester);
    await choose(tester, [for (var i = 0; i < 4; i++) sheet]);
    await tap(tester, send);
    await checking(tester);
    expect(find.text('Teil 2 hat nicht geklappt.'), findsOneWidget);
    expect(find.textContaining('Gerade ist zu viel los.'), findsOneWidget);
    expect(find.text('Ohne Teil 2 weiter'), findsOneWidget);
    expect((await offers(tester)).length, 2);
    expect(left(), hasLength(4));
    await phone(tester, 'teil-gescheitert', 1200);

    await tap(tester, again);
    await until(tester, () => !seen(again), 'gelesen');
    expect(asked(2), asked(1));
    expect(asked(2), [(4, 1)]);
    expect({for (final (_, id) in await offers(tester)) id}, hasLength(1));
    expect((await offers(tester)).length, 3);
    expect(left(), isEmpty);
    expect(right, findsOneWidget);
  });

  testWidgets('„Ohne Teil 2 weiter“ leert den Ordner, das Gelesene zählt', (tester) async {
    says([good, busy]);
    await open(tester);
    await choose(tester, [for (var i = 0; i < 4; i++) sheet]);
    await tap(tester, send);
    await checking(tester);
    await tap(tester, find.text('Ohne Teil 2 weiter'));
    expect(server.asked, hasLength(2));
    expect(left(), isEmpty);
    expect(again, findsNothing);
    await tap(tester, right);
    await until(tester, () => !seen(find.byType(FlyerScreen)), 'zu');
    expect((await flyers(tester)).single.sureAt, isNotNull);
  });

  testWidgets('„Stimmt so“ vor Teil 2: die Seite bleibt, später Gelesenes kommt dazu', (tester) async {
    says([good, busy, more]);
    await open(tester);
    await choose(tester, [for (var i = 0; i < 4; i++) sheet]);
    await tap(tester, send);
    await checking(tester);
    await tap(tester, right);
    expect(find.byType(FlyerScreen), findsOneWidget);
    expect(right, findsNothing);
    expect(again, findsOneWidget);
    expect((await flyers(tester)).single.sureAt, isNotNull);
    await tap(tester, again);
    await until(tester, () => !seen(find.byType(FlyerScreen)), 'zu');
    expect((await flyers(tester)).single.sureAt, isNotNull);
    expect((await offers(tester)).length, 3);
    expect(left(), isEmpty);
  });

  testWidgets('„Abbrechen“ nach Teil 1: nichts geht mehr raus, „Teil 2 fehlt noch.“', (tester) async {
    final first = Completer<http.Response>(), held = Completer<http.Response>();
    says([() => first.future, () => held.future]);
    await open(tester);
    await choose(tester, [for (var i = 0; i < 7; i++) sheet]);
    await tester.ensureVisible(send);
    await tester.pumpAndSettle();
    await tester.tap(send);
    await tester.pump();
    expect(find.text('Ich lese die Angebote. Teil 1 von 3.'), findsOneWidget);
    await takePicture(tester, 'warten');
    first.complete(good());
    await until(tester, () => seen(find.text('Ich lese die Angebote. Teil 2 von 3.')), 'Teil 2');
    await tap(tester, find.text('Abbrechen'));
    await checking(tester);
    expect(find.text('Teil 2 und 3 fehlen noch.'), findsOneWidget);
    held.complete(more());
    await settled(tester, db);
    expect(server.asked, hasLength(2));
    expect((await offers(tester)).length, 2);
    expect(left(), hasLength(7));
  });

  testWidgets('„Abbrechen“ vor dem ersten gelesenen Teil führt zurück, die späte Antwort ändert nichts', (
    tester,
  ) async {
    final held = Completer<http.Response>();
    says([() => held.future]);
    await open(tester);
    await choose(tester, [sheet]);
    await tester.ensureVisible(send);
    await tester.pumpAndSettle();
    await tester.tap(send);
    await tester.pump();
    expect(find.text('Ich lese die Angebote.'), findsOneWidget);
    await tap(tester, find.text('Abbrechen'));
    expect(send, findsOneWidget);
    held.complete(good());
    await settled(tester, db);
    expect([await flyers(tester), left().length], [isEmpty, 1]);
  });

  testWidgets('kein Netz, Grenze, abgemeldet, zu viel: ein Satz, und die Bilder bleiben', (tester) async {
    await open(tester);
    await choose(tester, [sheet]);
    for (final (answer, words) in [
      (() => throw const SocketException('weg'), 'Gerade kein Netz'),
      (() => AiServer.reply({'error': 'ai_limit'}, 429), 'Für heute sind alle Anfragen'),
      (() => AiServer.reply({'error': 'receipt_too_long'}, 422), 'Da steht zu viel auf einmal.'),
      (() => AiServer.reply({'error': 'not_found'}, 404), 'Das geht gerade nicht.'),
    ]) {
      server.answer = answer;
      await tap(tester, seen(send) ? send : again);
      await until(tester, () => seen(find.textContaining(words)), words);
      if (!words.startsWith('Da steht')) expect(find.textContaining('Deine Liste geht trotzdem.'), findsOneWidget);
      expect(left(), hasLength(1));
      expect(await flyers(tester), isEmpty);
    }
    await takePicture(tester, 'geht-nicht');
    server.refused = () => AiServer.reply({'error': 'session_revoked'}, 401);
    server.answer = () => AiServer.reply({'error': 'unauthorized'}, 401);
    await tap(tester, again);
    await until(tester, () => seen(find.textContaining('Dein Server möchte eine neue Anmeldung.')), 'abgemeldet');
    expect(left(), hasLength(1));
  });

  testWidgets('Zeitraum vorbei: bleibt bis zur Antwort, dann erst weg', (tester) async {
    says([
      () =>
          AiServer.reply(seenOf([page(1, shop: 'Edeka', from: (14, 12), until: (19, 12))], [offer(1, 'Butter', 149)])),
    ]);
    await open(tester);
    await choose(tester, [sheet]);
    await tap(tester, send);
    final over = find.text('Dieser Prospekt galt bis 19.\u00a0Dezember.');
    await until(tester, () => seen(over), 'vorbei');
    expect(right, findsNothing);
    expect(find.text('Datum ändern'), findsOneWidget);
    expect(await flyers(tester), hasLength(1));
    await phone(tester, 'vorbei', 1000);
    await tap(tester, find.text('Datum ändern'));
    expect(find.textContaining('Bis Samstag'), findsOneWidget);
    await tap(tester, find.text('Weg damit'));
    await until(tester, () => !seen(find.byType(FlyerScreen)), 'zu');
    expect(find.text('Prospekt gelöscht.'), findsOneWidget);
    expect([await flyers(tester), await offers(tester)], [isEmpty, isEmpty]);
    await tap(tester, find.text('Rückgängig'));
    await until(tester, () => seen(find.text('Ein Prospekt wartet noch.')), 'wieder da');
  });

  testWidgets('App vor „Stimmt so“ beendet: er wartet auf „Preise“ und wird nicht noch einmal gelesen', (tester) async {
    says([good]);
    await open(tester);
    await choose(tester, [sheet]);
    await tap(tester, send);
    await checking(tester);
    // ohne Verabschiedung, wie nach dem Wischen aus „Zuletzt verwendet“
    await open(tester);
    expect(find.text('Ein Prospekt wartet noch.'), findsOneWidget);
    await phone(tester, 'preise-wartet', 1000);
    await tap(tester, find.text('Ansehen'));
    await checking(tester);
    expect(tester.widget<PickChip>(find.widgetWithText(PickChip, 'Edeka')).selected, isTrue);
    expect(find.text('Gilt von Montag, 28.\u00a0Dezember, bis Samstag, 2.\u00a0Januar.'), findsOneWidget);
    await tap(tester, right);
    await until(tester, () => !seen(find.byType(FlyerScreen)), 'zu');
    expect(server.asked, hasLength(1));
    expect((await flyers(tester)).single.sureAt, isNotNull);
    expect(find.text('Ein Prospekt wartet noch.'), findsNothing);
  });

  testWidgets('Teil 2 hat zu viele Angebote: noch mal hülfe nicht, es geht nur ohne ihn weiter', (tester) async {
    says([
      good,
      () => AiServer.reply({'error': 'receipt_too_long'}, 422),
    ]);
    await open(tester);
    await choose(tester, [for (var i = 0; i < 4; i++) sheet]);
    await tap(tester, send);
    await checking(tester);
    expect(find.text('Da steht zu viel auf einmal.'), findsOneWidget);
    expect(again, findsNothing);
    await tap(tester, find.text('Ohne Teil 2 weiter'));
    await until(tester, () => !seen(find.textContaining('Teil 2')), 'ohne Teil 2');
    expect(server.asked, hasLength(2));
    expect((await offers(tester)).length, 2);
  });

  testWidgets('zwischendurch gelöscht: „Stimmt so“ behauptet nicht, er sei gemerkt', (tester) async {
    says([good]);
    await open(tester);
    await choose(tester, [sheet]);
    await tap(tester, send);
    await checking(tester);
    await tester.runAsync(() async => db.dropFlyer((await db.waitingFlyers()).single.flyer.id));
    await tap(tester, right);
    await until(tester, () => !seen(find.byType(FlyerScreen)), 'zu');
    expect(find.text('Der Prospekt ist nicht mehr da.'), findsOneWidget);
    expect(find.textContaining('Gemerkt'), findsNothing);
  });

  testWidgets('ein wartender lässt sich auf „Preise“ löschen', (tester) async {
    says([good]);
    await open(tester);
    await choose(tester, [sheet]);
    await tap(tester, send);
    await checking(tester);
    await tester.binding.handlePopRoute();
    await until(tester, () => seen(find.text('Ein Prospekt wartet noch.')), 'wartet');
    await tap(tester, find.text('Prospekt löschen'));
    expect(find.text('Ein Prospekt wartet noch.'), findsNothing);
    expect([await flyers(tester), await offers(tester)], [isEmpty, isEmpty]);
  });

  testWidgets('Schließen mitten im Lesen leert den Ordner und fragt nicht weiter', (tester) async {
    final held = Completer<http.Response>();
    says([() => held.future]);
    await open(tester);
    await choose(tester, [for (var i = 0; i < 4; i++) sheet]);
    await tester.ensureVisible(send);
    await tester.pumpAndSettle();
    await tester.tap(send);
    await tester.pump();
    await tester.binding.handlePopRoute();
    await until(tester, () => !seen(find.byType(FlyerScreen)), 'zu');
    held.complete(good());
    await settled(tester, db);
    expect([left(), server.asked.length, await flyers(tester)], [isEmpty, 1, isEmpty]);
    expect(hidden, [true, false]);
  });

  testWidgets('nach einem Absturz räumt der nächste Start auf, gerade Gewähltes bleibt', (tester) async {
    final old = File('${dir.path}/$flyerFolder/alt.jpg'), fresh = File('${dir.path}/$flyerFolder/neu.jpg');
    for (final file in [old, fresh]) {
      file
        ..createSync(recursive: true)
        ..writeAsBytesSync(sheet);
    }
    final launch = DateTime.now().subtract(const Duration(minutes: 1));
    old.setLastModifiedSync(launch.subtract(const Duration(seconds: 5)));
    await tester.runAsync(() => sweepPhotos(db, launch));
    expect((old.existsSync(), fresh.existsSync()), (false, true));
  });

  testWidgets('mit App-Sperre bleibt die Vorschau danach versteckt', (tester) async {
    store.entries['lock_on'] = 'true';
    await open(tester);
    await choose(tester, [sheet]);
    await tester.binding.handlePopRoute();
    await until(tester, () => !seen(find.byType(FlyerScreen)), 'zu');
    expect(hidden, [true, true]);
  });

  testWidgets('kein Bild bleibt im Bildspeicher', (tester) async {
    await open(tester);
    await choose(tester, [sheet, long]);
    final there = shown(tester);
    bool cached(Uint8List jpeg) => imageCache.containsKey(MemoryImage(jpeg));
    expect(there.every(cached), isTrue);
    await tester.binding.handlePopRoute();
    await until(tester, () => !seen(find.byType(FlyerScreen)), 'zu');
    expect(there.any(cached), isFalse);
  });

  testWidgets('TalkBack nennt Bild und Knopf', (tester) async {
    final semantics = tester.ensureSemantics();
    await open(tester);
    await choose(tester, [sheet, long]);
    expect(find.bySemanticsLabel('Bild 1 von 2, Prospekt'), findsOneWidget);
    expect(find.bySemanticsLabel('Bild 2 von 2, Prospekt, Stück 2 von 2'), findsOneWidget);
    expect(find.bySemanticsLabel('Bild 2 abdecken'), findsOneWidget);
    expect(find.bySemanticsLabel('Bild 2 weglassen'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('dunkel und bei 200 Prozent läuft nichts über', (tester) async {
    await listed(tester, 'Käse');
    for (final (look, scale, name) in [(Brightness.dark, 1.0, 'dunkel'), (Brightness.light, 2.0, 'gross')]) {
      server.asked.clear();
      says([good, busy]);
      await open(tester, look: look, scale: scale, size: const Size(360, 5200));
      await phone(tester, 'preise-$name', scale > 1 ? 2400 : 1200);
      await choose(tester, [sheet, long, null]);
      await takePicture(tester, 'das-geht-raus-$name');
      await tap(tester, find.text('Abdecken').first);
      await until(tester, () => seen(find.text('Groß ansehen')), 'Bild');
      await phone(tester, 'abdecken-$name', scale > 1 ? 2400 : 1200);
      await tap(tester, find.text('Fertig'));
      await tester.binding.handlePopRoute();
      await settled(tester, db);
      await choose(tester, [for (var i = 0; i < 4; i++) sheet]);
      await tap(tester, send);
      await checking(tester);
      await phone(tester, 'stimmt-das-$name', scale > 1 ? 2400 : 1200);
      await tester.binding.handlePopRoute();
      await settled(tester, db);
      await tap(tester, find.text('Prospekt löschen'));
      final held = Completer<http.Response>();
      says([() => held.future]);
      await choose(tester, [sheet]);
      await tester.tap(send);
      await tester.pump();
      await takePicture(tester, 'warten-$name');
      held.complete(
        AiServer.reply(
          seenOf(
            [edeka],
            [
              {...offer(1, 'Gouda', 129), 'also': 'Käse'},
            ],
          ),
        ),
      );
      await checking(tester);
      await tap(tester, right);
      await until(tester, () => seen(find.text('Passt nicht')), 'Frage');
      await phone(tester, 'fragen-$name', 1200);
      await tap(tester, find.widgetWithText(FilledButton, 'Fertig'));
      final read = (await flyers(tester)).single;
      await tester.runAsync(() => db.dropFlyer(read.id));
      expect(tester.takeException(), isNull);
    }
  });
}
