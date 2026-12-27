import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show MethodChannel, rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/ai_told.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/fridge.dart';
import 'package:schritt/features/fridge/fridge_dish.dart';
import 'package:schritt/features/fridge/fridge_photos.dart';
import 'package:schritt/features/fridge/fridge_screen.dart';
import 'package:schritt/features/shell/camera_screen.dart';
import 'package:schritt/features/shell/cover_screen.dart';
import 'package:schritt/features/shell/suggestions.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/features/wake/lens.dart';
import 'package:schritt/src/rust/api/food.dart' show Effort;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/sync/account.dart';
import 'package:schritt/sync/api.dart';
import 'package:schritt/theme.dart';

import 'ai_server.dart';
import 'fakes.dart';
import 'keystore.dart';
import 'pictures.dart';

const day = '2027-01-12';
const system = MethodChannel('schritt/system');

Map<String, Object?> food(String name, {String? also, bool sure = true}) => {'name': name, 'also': ?also, 'sure': sure};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DatedDb db;
  late Directory dir;
  late Keystore store;
  late AiServer server;
  late List<PhotoLens> lenses;
  late List<Object?> hidden;
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    rootBundle.clear();
    lensCloser.forget();
    dir = Directory.systemTemp.createTempSync('kuehlschrank');
    db = (await bareDb(dir: dir))..day = day;
    await db.savePrefs(const SettingsCompanion(foodOn: Value(true), fridgeOn: Value(true)));
    await db.noteTold(AiTold.fridge);
    store = Keystore()..plugIn();
    store.entries['sync_refresh'] = 'r0';
    server = AiServer()
      ..says({
        'foods': [food('Quark'), food('Gouda', also: 'Käse'), food('Joghurt', sure: false)],
        'other': false,
      });
    lenses = [];
    hidden = [];
    messenger.setMockMethodCallHandler(system, (call) async {
      if (call.method == 'hideInRecents') hidden.add(call.arguments);
      return null;
    });
  });
  tearDown(() async {
    store.unplug();
    messenger.setMockMethodCallHandler(system, null);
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

  Future<void> open(
    WidgetTester tester, {
    Brightness look = Brightness.light,
    double scale = 1,
    Size size = const Size(360, 3200),
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    final account = Account(
      ApiClient(Uri.parse('https://sicherung.example/'), client: () => MockClient(server.call)),
      pauses: const [],
    );
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        debugShowCheckedModeBanner: false,
        theme: buildTheme(look),
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: FridgeScreen(
          db: db,
          live: ValueNotifier<Today?>(null),
          ai: (
            account: account,
            photos: PhotoKit(
              waker: FakeWaker(),
              lens: () {
                lenses.add(PhotoLens());
                return lenses.last;
              },
            ),
          ),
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

  final camera = find.text('Kühlschrank fotografieren');
  final send = find.widgetWithText(FilledButton, 'So abschicken');

  Future<void> shutter(WidgetTester tester) async {
    await until(
      tester,
      () => seen(find.byType(Shutter)) && tester.widget<Shutter>(find.byType(Shutter)).onPressed != null,
      'Kamera',
    );
    await tester.tap(find.byType(Shutter));
    await settled(tester, db);
  }

  // bis „Das geht raus“ mit einem Foto steht
  Future<void> shoot(WidgetTester tester, {int photos = 1}) async {
    await tap(tester, camera.first);
    for (var i = 1; i <= photos; i++) {
      await shutter(tester);
      if (i < 3) await until(tester, () => seen(find.text('$i von 3')), '$i von 3');
    }
    if (photos < 3) await tap(tester, find.text('Fertig'));
    await until(tester, () => seen(send) && tester.widget<FilledButton>(send).onPressed != null, 'zu sehen');
  }

  Future<void> sent(WidgetTester tester) async {
    await tap(tester, send);
    await until(tester, () => !seen(find.byType(FridgePhotosScreen)), 'gelesen');
  }

  List<Uint8List> images() => [for (final one in server.body['images']! as List) base64Decode(one as String)];

  List<String> left() => [
    for (final f in dir.listSync(recursive: true))
      if (f is File) f.path,
  ];

  testWidgets('ohne Anmeldung fehlt der Knopf, Antippen ist schwarz', (tester) async {
    store.entries.clear();
    await open(tester);
    expect(camera, findsNothing);
    expect(find.widgetWithText(FilledButton, 'Selbst antippen'), findsOneWidget);
  });

  testWidgets('vor dem ersten Mal steht, was verschickt wird, ohne „Weiter“ geht nichts auf', (tester) async {
    await tester.runAsync(() => db.delete(db.hintsDismissed).go());
    await open(tester);
    await tap(tester, camera.first);
    expect(find.text('Was verschickt wird'), findsOneWidget);
    expect(find.textContaining('bis zu 30 Tage behalten'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settled(tester, db);
    expect([...lenses, ...hidden], isEmpty);

    // so lange zählt ein zweiter Tipp noch als derselbe
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1100)));
    await tap(tester, camera.first);
    await tap(tester, find.text('Weiter'));
    await until(tester, () => seen(find.byType(Shutter)), 'Kamera');
    expect(find.textContaining('Dreh vorher weg, was niemand sehen soll'), findsOneWidget);
  });

  testWidgets('erst „So abschicken“ fragt, verschickt wird genau das Gezeigte ohne Ort und Zeit', (tester) async {
    await open(tester);
    await shoot(tester, photos: 2);
    expect(find.text('Das geht raus'), findsOneWidget);
    expect(server.asked, isEmpty);
    expect(left(), isEmpty);
    expect(hidden, [true]);
    final shown = [for (final w in tester.widgetList<Image>(find.byType(Image))) (w.image as MemoryImage).bytes];

    await sent(tester);
    expect(server.asked.single.url.path, '/v1/ai/fridge');
    expect(images(), shown);
    for (final jpeg in images()) {
      final raw = latin1.decode(jpeg);
      expect((raw.contains('Exif'), raw.contains(place), raw.contains(taken)), (false, false, false));
    }
    expect(left(), isEmpty);
    expect(hidden, [true, false]);
  });

  testWidgets('nach dem Lesen: Gesehenes vorn, Unsicheres fragt, Gerichte erst nach dem Tipp', (tester) async {
    await tester.runAsync(() async {
      await db.saveDish(const DishesCompanion(name: Value('Käsebrot'), effort: Value(Effort.quick)), '2 Käse\n1 Quark');
      await db.saveFridgeRound([FridgeThing.typed('Butter')]);
    });
    await open(tester);
    await shoot(tester);
    await sent(tester);
    expect(find.text('Das habe ich gesehen'), findsOneWidget);
    expect(find.text('3 Sachen gesehen.'), findsOneWidget);
    expect(find.text('Dazu wohl noch da'), findsOneWidget);
    expect(find.text('Noch da?'), findsOneWidget);
    bool on(String name) => tester.widget<PickChip>(find.widgetWithText(PickChip, name).first).selected;
    expect((on('Quark'), on('Gouda'), on('Joghurt')), (true, true, false));
    expect(find.byType(FridgeDishRow), findsNothing);
    expect(find.widgetWithText(OutlinedButton, 'Kühlschrank fotografieren'), findsOneWidget);

    await tap(tester, find.widgetWithText(FilledButton, 'Was geht damit?'));
    // Gouda heißt im Gericht Käse
    expect([
      for (final row in tester.widgetList<FridgeDishRow>(find.byType(FridgeDishRow))) row.fit.name,
    ], contains('Käsebrot'));
  });

  testWidgets('am nächsten Tag ist vom Foto nichts mehr da, auch der Aufwand ist neu', (tester) async {
    Future<void> bought(String name) async {
      final food = newId();
      await db
          .into(db.groceries)
          .insert(GroceriesCompanion.insert(id: food, name: name, kind: GroceryKind.food, updatedAt: DateTime.now()));
      await db
          .into(db.purchases)
          .insert(PurchasesCompanion.insert(id: newId(), groceryId: food, day: day, updatedAt: DateTime.now()));
    }

    await tester.runAsync(() => bought('Brot'));
    await open(tester);
    await tap(tester, find.widgetWithText(PickChip, '5 Minuten Arbeit'));
    await shoot(tester);
    await sent(tester);
    expect(find.text('Was geht damit?'), findsOneWidget);

    db.day = '2027-01-13';
    await tester.runAsync(() => bought('Butter'));
    await settled(tester, db);
    expect(find.text('3 Sachen gesehen.'), findsNothing);
    expect(find.text('Was geht damit?'), findsNothing);
    expect(find.text('Das ist wohl da'), findsOneWidget);
    expect(tester.widget<PickChip>(find.widgetWithText(PickChip, 'Kochen')).selected, isTrue);
  });

  testWidgets('Rohes vom Foto fragt nach, Gemiedenes und Medikamente fallen still weg', (tester) async {
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(foodNever: Value('["Oliven"]'))));
    server.says({
      'foods': [food('Hackfleisch'), food('Oliven'), food('Ibuprofen'), food(' Quark  '), food('quark')],
      'other': true,
    });
    await open(tester);
    await shoot(tester);
    await sent(tester);
    expect(find.text('2 Sachen gesehen.'), findsOneWidget);
    expect(find.textContaining('Hackfleisch von der Theke gehört am Kauftag'), findsOneWidget);
    expect(tester.widget<PickChip>(find.widgetWithText(PickChip, 'Hackfleisch').first).selected, isFalse);
    expect(find.textContaining('Oliven'), findsNothing);
    expect(find.textContaining('Ibuprofen'), findsNothing);
    expect(find.text('Auf den Fotos war auch anderes. Davon habe ich nichts übernommen.'), findsOneWidget);
  });

  testWidgets('Abgedecktes ist im verschickten Bild schwarz', (tester) async {
    await open(tester);
    await shoot(tester);
    await tap(tester, find.text('Abdecken'));
    await until(tester, () => seen(find.byType(AspectRatio)), 'Foto zum Abdecken');
    final pic = find.descendant(of: find.byType(CoverScreen), matching: find.byType(AspectRatio));
    final box = tester.getRect(pic);
    await tester.dragFrom(box.center - Offset(box.width / 4, -4), Offset(box.width / 2, 0));
    await tester.pump();
    await tap(tester, find.widgetWithText(FilledButton, 'Fertig'));
    await until(tester, () => seen(send) && tester.widget<FilledButton>(send).onPressed != null, 'neu zu sehen');
    await sent(tester);
    final (size, rgba) = (await tester.runAsync(() async {
      final pic = (await (await ui.instantiateImageCodec(images().single)).getNextFrame()).image;
      return (Size(pic.width.toDouble(), pic.height.toDouble()), (await pic.toByteData())!.buffer.asUint8List());
    }))!;
    // der Wisch liegt knapp unter der Mitte, je ein Viertel nach links und rechts
    for (final part in [0.3, 0.5, 0.7]) {
      final at = ((size.height * 0.5 + 6).floor() * size.width.toInt() + (size.width * part).floor()) * 4;
      expect(rgba.sublist(at, at + 3), everyElement(lessThan(40)), reason: '$part');
    }
    final dark = [for (var i = 0; i < rgba.length; i += 4) rgba[i] + rgba[i + 1] + rgba[i + 2] < 60].where((d) => d);
    expect(dark.length / (rgba.length / 4), lessThan(0.4));
  });

  List<Uint8List> shown(WidgetTester tester) => [
    for (final w in tester.widgetList<Image>(find.byType(Image))) (w.image as MemoryImage).bytes,
  ];

  Future<void> coverFirst(WidgetTester tester) async {
    await tap(tester, find.text('Abdecken').first);
    await until(tester, () => seen(find.byType(AspectRatio)), 'Foto zum Abdecken');
    final box = tester.getRect(find.descendant(of: find.byType(CoverScreen), matching: find.byType(AspectRatio)));
    await tester.dragFrom(box.center, Offset(box.width / 4, 0));
    await tester.pump();
    await tap(tester, find.widgetWithText(FilledButton, 'Fertig'));
    await until(tester, () => !seen(find.byType(CoverScreen)) && !seen(find.text('Foto lädt …')), 'neu zu sehen');
  }

  testWidgets('kein Foto bleibt im Bildspeicher, nicht nach Abdecken, Weglassen oder Abschicken', (tester) async {
    bool cached(Uint8List jpeg) => imageCache.containsKey(MemoryImage(jpeg));
    await open(tester);
    await shoot(tester, photos: 3);
    final [first, second, third] = shown(tester);
    expect([first, second, third].every(cached), isTrue);
    await coverFirst(tester);
    final black = shown(tester).first;
    expect((cached(first), cached(black)), (false, true));
    await tap(tester, find.text('Weglassen').at(1));
    expect((cached(second), cached(third)), (false, true));
    await sent(tester);
    expect([first, second, third, black].any(cached), isFalse);
  });

  testWidgets('eins von zwei weggelassen, verschickt wird nur das andere', (tester) async {
    await open(tester);
    await shoot(tester, photos: 2);
    await coverFirst(tester);
    final [black, bare] = shown(tester);
    expect(black, isNot(bare));
    await tap(tester, find.text('Weglassen').first);
    expect(find.text('Foto 2'), findsNothing);
    await sent(tester);
    expect(images(), [bare]);
  });

  testWidgets('der zweite Versuch schickt, was dann noch dasteht', (tester) async {
    server.answer = () => AiServer.reply({'error': 'too_large'}, 413);
    await open(tester);
    await shoot(tester, photos: 2);
    await coverFirst(tester);
    final [black, bare] = shown(tester);
    await tap(tester, send);
    await until(tester, () => seen(find.text('Die Fotos sind zu groß. Lass eins weg.')), 'Satz');
    expect(images(), [black, bare]);
    server.says({
      'foods': [food('Quark')],
      'other': false,
    });
    await tap(tester, find.text('Weglassen').at(1));
    await sent(tester);
    expect(server.asked, hasLength(2));
    expect(images(), [black]);
  });

  testWidgets('„Letztes zurück“ und mit TalkBack neun Chips', (tester) async {
    final semantics = tester.ensureSemantics();
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      accessibleNavigation: true,
    );
    await open(tester);
    await shoot(tester);
    await tap(tester, find.text('Abdecken'));
    await until(tester, () => seen(find.byType(PickChip)), 'Chips');
    expect(find.byType(PickChip), findsNWidgets(9));
    await tap(tester, find.text('Oben links'));
    expect(tester.widget<PickChip>(find.widgetWithText(PickChip, 'Oben links')).selected, isTrue);
    await tap(tester, find.text('Letztes zurück'));
    expect(tester.widget<PickChip>(find.widgetWithText(PickChip, 'Oben links')).selected, isFalse);
    semantics.dispose();
  });

  testWidgets('das letzte Foto weggelassen: zurück, nichts gefragt', (tester) async {
    await open(tester);
    await shoot(tester);
    await tap(tester, find.text('Weglassen'));
    expect(find.byType(FridgePhotosScreen), findsNothing);
    expect(server.asked, isEmpty);
    expect(find.text('Das habe ich gesehen'), findsNothing);
  });

  testWidgets('„Abbrechen“ mitten im Lesen wirft die Fotos weg, die späte Antwort ändert nichts', (tester) async {
    final held = Completer<http.Response>();
    server.answer = () => held.future;
    await open(tester);
    await shoot(tester);
    await tester.tap(send);
    await tester.pump();
    expect(find.text('Ich schaue, was da ist. Das dauert etwa 10 Sekunden.'), findsOneWidget);
    await takePicture(tester, 'kuehlschrank-foto-warten');
    await tap(tester, find.text('Abbrechen'));
    held.complete(
      AiServer.reply({
        'foods': [food('Quark')],
        'other': false,
      }),
    );
    await settled(tester, db);
    expect(find.byType(FridgePhotosScreen), findsNothing);
    expect(find.text('Das habe ich gesehen'), findsNothing);
    expect(left(), isEmpty);
    expect(hidden, [true, false]);
  });

  for (final (name, answer, says, again) in [
    (
      'kein Netz',
      () => throw http.ClientException('weg'),
      'Gerade kein Netz, oder dein Server ist nicht zu erreichen. Antippen geht trotzdem.',
      true,
    ),
    ('zu groß', () => AiServer.reply({'error': 'too_large'}, 413), 'Die Fotos sind zu groß. Lass eins weg.', true),
    (
      'nicht angenommen',
      () => AiServer.reply({'error': 'bad_request'}, 400),
      'Mit diesen Fotos kommt dein Server nicht zurecht. Antippen geht trotzdem.',
      true,
    ),
    (
      'Tagesgrenze',
      () => AiServer.reply({'error': 'ai_limit'}, 429),
      'Für heute sind alle Anfragen an die KI verbraucht. Nach Mitternacht geht es wieder. Antippen geht trotzdem.',
      true,
    ),
    (
      'kein Essen',
      () => AiServer.reply({'error': 'ai_unreadable'}, 422),
      'Auf den Fotos habe ich nichts zu essen erkannt. Antippen geht trotzdem.',
      false,
    ),
    (
      'leere Liste',
      () => AiServer.reply({'foods': <Object>[], 'other': true}),
      'Auf den Fotos habe ich nichts zu essen erkannt. Antippen geht trotzdem.',
      false,
    ),
  ]) {
    testWidgets('$name: Satz steht da, die Fotos bleiben', (tester) async {
      server.answer = answer;
      await open(tester);
      await shoot(tester);
      await tap(tester, send);
      await until(tester, () => seen(find.text(says)), says);
      expect(find.text('Foto 1'), findsOneWidget);
      expect(find.text('Noch mal versuchen'), again ? findsOneWidget : findsNothing);
      expect(send, findsNothing);
    });
  }

  for (final (look, scale) in [(Brightness.light, 1.0), (Brightness.dark, 1.0), (Brightness.light, 2.0)]) {
    testWidgets('Bilder: ${look.name}, $scale', (tester) async {
      final semantics = tester.ensureSemantics();
      final name = '${look.name}-$scale';
      await open(tester, look: look, scale: scale, size: const Size(360, 1000));
      await tap(tester, camera.first);
      await until(tester, () => seen(find.byType(Shutter)), 'Kamera');
      await takePicture(tester, 'kuehlschrank-kamera-$name');
      await shutter(tester);
      await tap(tester, find.text('Fertig'));
      await until(tester, () => seen(send) && tester.widget<FilledButton>(send).onPressed != null, 'zu sehen');
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await takePicture(tester, 'kuehlschrank-geht-raus-$name');
      await tester.scrollUntilVisible(find.text('Abdecken'), 200, scrollable: find.byType(Scrollable).first);
      await tap(tester, find.text('Abdecken'));
      await until(tester, () => seen(find.byType(AspectRatio)), 'Foto zum Abdecken');
      final box = tester.getRect(find.descendant(of: find.byType(CoverScreen), matching: find.byType(AspectRatio)));
      await tester.dragFrom(box.topLeft + const Offset(20, 40), Offset(box.width / 2, 30));
      await tester.pumpAndSettle();
      for (final word in ['Letztes zurück', 'Alles aufdecken']) {
        expect(tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, word)).onPressed, isNotNull);
      }
      await takePicture(tester, 'kuehlschrank-abdecken-$name');
      await tap(tester, find.widgetWithText(FilledButton, 'Fertig'));
      await until(tester, () => seen(send) && tester.widget<FilledButton>(send).onPressed != null, 'neu zu sehen');
      await sent(tester);
      tester.view.physicalSize = const Size(360, 3200);
      await settled(tester, db);
      await takePicture(tester, 'kuehlschrank-gesehen-$name');
      expect(tester.takeException(), isNull);
      semantics.dispose();
    });
  }
}
