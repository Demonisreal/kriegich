import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show TableUpdate, Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/photo_files.dart';
import 'package:schritt/data/wardrobe.dart';
import 'package:schritt/features/shell/camera_screen.dart';
import 'package:schritt/features/wake/lens.dart';
import 'package:schritt/features/wardrobe/cloth_editor.dart';
import 'package:schritt/features/wardrobe/combine_screen.dart';
import 'package:schritt/features/wardrobe/cut_outs.dart';
import 'package:schritt/features/wardrobe/wardrobe.dart';
import 'package:schritt/features/wardrobe/wardrobe_screen.dart';
import 'package:schritt/src/rust/api/wardrobe.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/sync/account.dart';
import 'package:schritt/sync/api.dart' show ApiClient;
import 'package:schritt/theme.dart';

import 'ai_server.dart';
import 'fakes.dart';
import 'keystore.dart';
import 'pictures.dart';

const looking = 'Kriegich schaut sich das Foto an …';
const combining = 'Kriegich stellt Outfits zusammen. Das kann zwei Minuten dauern, bleib solange auf dieser Seite …';
const byHand = 'Von Hand geht es trotzdem.';
const judging = 'Claude schaut sich das Outfit an. Das kann zwei Minuten dauern, bleib solange hier …';
const anyway = 'Die Outfits oben gibt es auch so.';
const pulli = {'name': 'Grüner Wollpullover', 'part': 'layer', 'warmth': 3, 'color': 'Grün'};

final bigText = CustomMinimumContrastGuideline(
  finder: find.byElementPredicate((e) {
    final w = e.widget;
    if (w is! Text || (w.style?.fontSize ?? 16) <= 13 || w.style?.color == Colors.white) return false;
    // unter einem Blatt, oder in der rollenden Kopfzeile angeschnitten
    if (ModalRoute.isCurrentOf(e) == false) return false;
    final box = e.findRenderObject()! as RenderBox;
    return box.localToGlobal(Offset(box.size.width, 0)).dx <= 360;
  }),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  late Directory dir;
  late String day;
  late Keystore store;
  late AiServer server;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    lensCloser.forget();
    dir = Directory.systemTemp.createTempSync('schritt_ki_');
    db = await bareDb(dir: dir);
    await db.savePrefs(SettingsCompanion(timeZone: Value(noonZone()), wardrobeOn: const Value(true)));
    await db.noteClothTold(ClothSend.photo);
    await db.noteClothTold(ClothSend.outfits);
    await db.noteClothTold(ClothSend.check);
    day = await db.today();
    store = Keystore()..plugIn();
    store.entries['sync_refresh'] = 'r0';
    server = AiServer();
  });
  tearDown(() async {
    store.unplug();
    await db.close();
    dir.deleteSync(recursive: true);
  });

  // mit shot liegt auch die Datei da
  Future<String> add(String name, {ClothPart? part, String? color, bool shot = false}) async => db.addCloth(
    clothFrom(
      clothIdea(name) ?? ownCloth(name, part ?? ClothPart.top),
      today: day,
    ).copyWith(color: Value(color), photo: Value(shot ? await PhotoFiles(dir).save(clothPhotos, photo) : null)),
  );

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  Future<void> until(WidgetTester tester, bool Function() there, [String? why]) async {
    for (var i = 0; i < 60 && !there(); i++) {
      await settle(tester);
    }
    expect(there(), isTrue, reason: why);
  }

  Future<T> read<T>(WidgetTester tester, Future<T> Function() from) async => (await tester.runAsync(from)) as T;

  bool seen(Finder f) => f.evaluate().isNotEmpty;

  Future<void> open(
    WidgetTester tester, {
    bool withServer = true,
    double scale = 1,
    Brightness look = Brightness.light,
    double height = 2600,
    DaySky? sky = (max: 19.0, min: 14.0, rain: false),
  }) async {
    tester.view.physicalSize = Size(360, height);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    final api = ApiClient(Uri.parse('https://sicherung.example/'), client: () => MockClient(server.call));
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: buildTheme(look),
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: WardrobeScreen(
          db: db,
          kit: PhotoKit(waker: FakeWaker(), lens: PhotoLens.new),
          ai: withServer ? (account: Account(api, pauses: const []), api: api) : null,
          sky: sky == null ? null : (_) => sky,
        ),
      ),
    );
    await settle(tester);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await settle(tester);
  }

  Future<void> show(WidgetTester tester, String view) =>
      tap(tester, find.descendant(of: find.byWidgetPredicate((w) => w is SegmentedButton), matching: find.text(view)));

  // das Formular allein, der Weg dahin führt über „Sachen“
  Future<void> openEditor(WidgetTester tester, {bool withServer = true}) async {
    tester.view.physicalSize = const Size(360, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final cloth = (await read(tester, db.liveClothes)).first;
    final cuts = CutOuts(db);
    addTearDown(cuts.dispose);
    final api = ApiClient(Uri.parse('https://sicherung.example/'), client: () => MockClient(server.call));
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: buildTheme(Brightness.light),
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: OutlinedButton(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => ClothEditor(
                      db: db,
                      kit: PhotoKit(waker: FakeWaker(), lens: PhotoLens.new),
                      cloth: cloth,
                      cuts: cuts,
                      ai: withServer ? (account: Account(api, pauses: const []), api: api) : null,
                    ),
                  ),
                ),
                child: const Text('Formular'),
              ),
            ),
          ),
        ),
      ),
    );
    await tap(tester, find.text('Formular'));
  }

  Future<void> release(WidgetTester tester) async {
    await until(
      tester,
      () => seen(find.byType(Shutter)) && tester.widget<Shutter>(find.byType(Shutter)).onPressed != null,
    );
    await tester.tap(find.byType(Shutter));
    await until(tester, () => !seen(find.byType(Shutter)), 'Kamera zu');
  }

  final tiles = find.byWidgetPredicate((w) => w is Semantics && (w.properties.label ?? '').startsWith('Outfit: '));
  final withPhoto = find.widgetWithText(OutlinedButton, 'Mit Foto anlegen');
  final fromPhoto = find.widgetWithText(OutlinedButton, 'Vom Foto ausfüllen');
  final fromLabel = find.widgetWithText(OutlinedButton, 'Vom Etikett ausfüllen');
  final combine = find.widgetWithText(OutlinedButton, 'Was passt zusammen?');
  final stop = find.widgetWithText(OutlinedButton, 'Abbrechen');
  final save = find.widgetWithText(FilledButton, 'Speichern');

  // bis der Server geantwortet hat
  Future<void> shootNew(WidgetTester tester) async {
    if (!seen(withPhoto)) await tap(tester, find.text('Sache'));
    await tap(tester, withPhoto);
    await release(tester);
    await until(tester, () => server.asked.isNotEmpty, 'gefragt');
    await settle(tester);
  }

  Finder field(String label) => find.descendant(
    of: find.byWidgetPredicate((w) => w is Semantics && w.properties.label == label),
    matching: find.byType(TextField),
  );
  String typed(WidgetTester tester, String label) => tester.widget<TextField>(field(label)).controller!.text;

  Future<List<ClothRow>> clothes(WidgetTester tester) => read(tester, db.liveClothes);
  List<String> files() => [
    for (final f in dir.listSync(recursive: true))
      if (f is File && f.path.endsWith('.jpg')) f.path.substring(dir.path.length + 1),
  ];

  // so weit, dass die Zeile mit der Frage abgebaut würde, und wieder zurück
  Future<void> awayAndBack(WidgetTester tester, Finder there, {bool up = false}) async {
    final list = find.byType(Scrollable).first;
    final far = up ? 3000.0 : -3000.0;
    for (final by in [far, -far]) {
      // eine Liste kennt ihre Länge erst nach und nach
      for (var i = 0; i < 4; i++) {
        await tester.drag(list, Offset(0, by), warnIfMissed: false);
        await settle(tester);
      }
      if (by == far) expect(there, findsNothing, reason: 'weggescrollt');
    }
  }

  // jede Störung mit dem Satz, der dann dasteht
  final hitches = <String, (FutureOr<http.Response> Function(), String)>{
    'kein Netz': (
      () => throw http.ClientException('weg'),
      'Gerade kein Netz, oder dein Server ist nicht zu erreichen.',
    ),
    'der Proxy antwortet': (() => http.Response('<html>', 502), 'Dein Server antwortet gerade nicht richtig.'),
    'fremdes JSON': (
      () => AiServer.reply({'name': 7, 'outfits': 7, 'care': 7}),
      'Dein Server antwortet gerade nicht richtig.',
    ),
    for (final (code, status, text) in const [
      ('ai_off', 503, 'Die Fotoerkennung ist auf deinem Server aus.'),
      ('ai_busy', 503, 'Gerade ist zu viel los. Versuch es in ein paar Minuten noch mal.'),
      ('ai_limit', 429, 'Für heute sind alle Anfragen an die KI verbraucht. Nach Mitternacht geht es wieder.'),
      ('too_large', 413, 'Das hat nicht geklappt.'),
    ])
      code: (() => AiServer.reply({'error': code}, status), text),
  };

  group('Mit Foto anlegen', () {
    setUp(() => server.says(pulli));

    testWidgets('füllt Name, Art, Farbe und Wärme, gespeichert wird erst mit „Speichern“, Rückgängig', (tester) async {
      await open(tester);
      await shootNew(tester);
      expect(find.text('Neue Sache'), findsOneWidget);
      expect(
        find.text('Vom Foto: Grüner Wollpullover, Darüber, Grün, Warm. Stimmt etwas nicht, ändere es.'),
        findsOneWidget,
      );
      expect(fromPhoto, findsNothing);
      expect(find.text('Weggeben'), findsNothing);
      expect(await clothes(tester), isEmpty);
      expect(server.asked.single.url.path, '/v1/ai/garment');
      expect(server.body.keys, ['image']);
      final sent = latin1.decode(base64Decode(server.body['image']! as String));
      expect([
        for (final trace in ['Exif', place, taken]) sent.contains(trace),
      ], everyElement(isFalse));

      await tap(tester, save);
      final c = (await clothes(tester)).single;
      expect(
        (c.name, c.part, c.color, c.tone, c.warmth, c.wears),
        ('Grüner Wollpullover', ClothPart.layer, 'Grün', Tone.color, 3, 3),
      );
      expect(files(), [c.photo]);
      expect(find.text('Eingetragen: Grüner Wollpullover'), findsWidgets);
      await tap(tester, find.text('Rückgängig'));
      expect(await clothes(tester), isEmpty);
    });

    testWidgets('was vorher schon dastand, bleibt: Name und angetippte Art', (tester) async {
      await open(tester);
      await tap(tester, find.text('Sache'));
      await tap(tester, find.text('Jacke'));
      await tester.enterText(find.byType(TextField), 'Omas Cardigan');
      await shootNew(tester);
      expect(find.text('Vom Foto: Grün, Warm. Stimmt etwas nicht, ändere es.'), findsOneWidget);
      await tap(tester, save);
      final c = (await clothes(tester)).single;
      expect((c.name, c.part, c.color, c.warmth, c.wears), ('Omas Cardigan', ClothPart.jacket, 'Grün', 3, 0));
    });

    testWidgets('was Mika beim Warten einträgt, bleibt; Leeres wird gefüllt', (tester) async {
      final held = Completer<http.Response>();
      server.answer = () => held.future;
      await open(tester);
      await shootNew(tester);
      expect(find.text(looking), findsOneWidget);
      expect(stop, findsOneWidget);
      await tap(tester, find.text('Mehr angeben'));
      await tap(tester, find.text('Dünn'));
      await tap(tester, find.text('Rot'));
      await tester.enterText(field('Name'), 'X');
      await tester.enterText(field('Name'), '');
      held.complete(AiServer.reply(pulli));
      await until(tester, () => !seen(find.text(looking)));
      expect(find.text('Vom Foto: Grüner Wollpullover, Darüber. Stimmt etwas nicht, ändere es.'), findsOneWidget);
      await tap(tester, save);
      final c = (await clothes(tester)).single;
      expect(
        (c.name, c.part, c.color, c.tone, c.warmth),
        ('Grüner Wollpullover', ClothPart.layer, 'Rot', Tone.color, 1),
      );
    });

    testWidgets('Abbrechen gilt sofort, eine späte Antwort ändert nichts, noch mal fragen geht', (tester) async {
      final held = Completer<http.Response>();
      server.answer = () => held.future;
      await open(tester);
      await shootNew(tester);
      await tap(tester, stop);
      expect(find.text(looking), findsNothing);
      held.complete(AiServer.reply(pulli));
      await settle(tester);
      expect(typed(tester, 'Name'), '');
      server.says(pulli);
      await tap(tester, fromPhoto);
      await until(tester, () => typed(tester, 'Name') == 'Grüner Wollpullover');
    });

    testWidgets('unlesbar: dasselbe Foto geht nicht noch einmal hinaus, ein neues schon', (tester) async {
      server.says({'error': 'ai_unreadable'}, 422);
      await open(tester);
      await shootNew(tester);
      await until(tester, () => seen(find.textContaining('Versuch es mit einem anderen.')));
      expect(fromPhoto, findsNothing);
      await tap(tester, find.text('Neues Foto'));
      await release(tester);
      expect(fromPhoto, findsOneWidget);
      expect(server.asked, hasLength(1));
    });

    testWidgets('wegscrollen und zurück fragt nicht noch einmal, die Antwort kommt an', (tester) async {
      final held = Completer<http.Response>();
      server.answer = () => held.future;
      await open(tester, height: 640);
      await shootNew(tester);
      await tester.scrollUntilVisible(find.text('Mehr angeben'), 100, scrollable: find.byType(Scrollable).first);
      await tap(tester, find.text('Mehr angeben'));
      await awayAndBack(tester, find.text('Neues Foto'));
      expect(server.asked, hasLength(1));
      expect(find.text(looking), findsOneWidget);
      held.complete(AiServer.reply(pulli));
      await until(tester, () => seen(find.textContaining('Vom Foto:')));
      await awayAndBack(tester, find.text('Neues Foto'));
      expect(find.textContaining('Vom Foto:'), findsOneWidget);
      expect(server.asked, hasLength(1));
    });

    testWidgets('auch nach „Abbrechen“ schickt Zurückscrollen nichts von selbst', (tester) async {
      final held = Completer<http.Response>();
      server.answer = () => held.future;
      await open(tester, height: 640);
      await shootNew(tester);
      await tap(tester, stop);
      await tester.scrollUntilVisible(find.text('Mehr angeben'), 100, scrollable: find.byType(Scrollable).first);
      await tap(tester, find.text('Mehr angeben'));
      await awayAndBack(tester, find.text('Neues Foto'));
      await awayAndBack(tester, find.text('Neues Foto'));
      expect(server.asked, hasLength(1));
      expect(find.text(looking), findsNothing);
      expect(fromPhoto, findsOneWidget);
      held.complete(AiServer.reply(pulli));
      await settle(tester);
    });

    testWidgets('nicht gespeichert: nach der Frage ist auch das Foto weg', (tester) async {
      await open(tester);
      await shootNew(tester);
      expect(files(), hasLength(1));
      await tester.binding.handlePopRoute();
      await settle(tester);
      await tap(tester, find.text('Verwerfen'));
      await settle(tester);
      expect(files(), isEmpty);
      expect(await clothes(tester), isEmpty);
    });

    testWidgets('Speichern scheitert: es steht noch alles da und geht danach', (tester) async {
      await open(tester);
      await shootNew(tester);
      await tester.runAsync(
        () => db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON clothes BEGIN SELECT RAISE(ABORT, 'voll'); END"),
      );
      await tap(tester, save);
      expect(find.text(notSaved), findsOneWidget);
      expect(typed(tester, 'Name'), 'Grüner Wollpullover');
      await tester.runAsync(() => db.customStatement('DROP TRIGGER voll'));
      await tap(tester, save);
      expect(await clothes(tester), hasLength(1));
      expect(files(), hasLength(1));
    });

    testWidgets('nichts zu erkennen: ein Satz, von Hand geht es', (tester) async {
      server.says({});
      await open(tester);
      await shootNew(tester);
      expect(
        find.text('Auf dem Foto war keine Kleidung zu erkennen. Versuch es mit einem anderen. $byHand'),
        findsOneWidget,
      );
      expect(fromPhoto, findsNothing);
      await tap(tester, save);
      expect(find.text('Gib der Sache noch einen Namen.'), findsOneWidget);
      await tester.enterText(field('Name'), 'Weste');
      await tap(tester, save);
      expect((await clothes(tester)).single.name, 'Weste');
    });

    testWidgets('unbekannte Art, Farbe und Wärme zählen nicht, ein langer Name wird gekürzt', (tester) async {
      server.says({'name': 'W' * 60, 'part': 'cape', 'warmth': 9, 'color': 'Mauve'});
      await open(tester);
      await shootNew(tester);
      await tap(tester, save);
      final c = (await clothes(tester)).single;
      expect((c.name, c.part, c.color, c.warmth), ('W' * 40, ClothPart.top, null, 2));
    });

    for (final MapEntry(key: name, value: (answer, text)) in hitches.entries) {
      testWidgets('$name: ein ruhiger Satz, Speichern geht', (tester) async {
        server.answer = answer;
        await open(tester);
        await shootNew(tester);
        await until(tester, () => seen(find.text('$text $byHand')), text);
        expect(fromPhoto, findsOneWidget);
        await tester.enterText(field('Name'), 'Weste');
        await tap(tester, save);
        final c = (await clothes(tester)).single;
        expect(c.name, 'Weste');
        expect(files(), [c.photo]);
      });
    }

    testWidgets('abgemeldet: der Satz bleibt, der Knopf geht', (tester) async {
      server.refused = () => AiServer.reply({'error': 'session_revoked'}, 401);
      await open(tester);
      await tap(tester, find.text('Sache'));
      await tap(tester, withPhoto);
      await release(tester);
      const text = 'Dein Server möchte eine neue Anmeldung. Die machst du in den Einstellungen unter „Server“. $byHand';
      await until(tester, () => seen(find.text(text)));
      expect(fromPhoto, findsNothing);
      expect(server.asked, isEmpty);
    });

    testWidgets('vor dem ersten Mal steht da, was verschickt wird; zugemacht geht nichts raus', (tester) async {
      await tester.runAsync(() => db.customStatement('DELETE FROM hints_dismissed'));
      await open(tester);
      await tap(tester, find.text('Sache'));
      await tap(tester, withPhoto);
      expect(find.text('Was verschickt wird'), findsOneWidget);
      await takePicture(tester, 'ki_hinweis_foto');
      await tester.tapAt(const Offset(180, 20));
      await settle(tester);
      expect(find.byType(Shutter), findsNothing);
      expect(await read(tester, () => db.clothTold(ClothSend.photo)), isFalse);

      await tap(tester, withPhoto);
      await tap(tester, find.text('Weiter'));
      await release(tester);
      await until(tester, () => server.asked.isNotEmpty);
      expect(await read(tester, () => db.clothTold(ClothSend.photo)), isTrue);
      // für die Outfits gehen alle Fotos hinaus, das steht extra da
      expect(await read(tester, () => db.clothTold(ClothSend.outfits)), isFalse);
    });

    testWidgets('ohne Foto weiter: alles wie vorher, nichts geht hinaus', (tester) async {
      await open(tester);
      await tap(tester, find.text('Sache'));
      await tap(tester, withPhoto);
      await until(tester, () => seen(find.byType(Shutter)));
      await tap(tester, find.text('Ohne Foto weiter'));
      expect(withPhoto, findsOneWidget);
      expect(server.asked, isEmpty);
    });
  });

  group('eine Sache, die es schon gibt', () {
    testWidgets('das alte Foto füllt nur, was leer war', (tester) async {
      await tester.runAsync(() => add('Hemd', shot: true));
      server.says(pulli);
      await openEditor(tester);
      expect(server.asked, isEmpty);
      await tap(tester, fromPhoto);
      await until(tester, () => seen(find.textContaining('Vom Foto:')));
      expect(find.text('Vom Foto: Grün, Warm. Stimmt etwas nicht, ändere es.'), findsOneWidget);
      await tap(tester, save);
      final c = (await clothes(tester)).single;
      expect((c.name, c.part, c.color, c.tone, c.warmth), ('Hemd', ClothPart.top, 'Grün', Tone.color, 3));
      expect(files(), [c.photo]);
    });

    testWidgets('die von Hand gewählte Wärme bleibt', (tester) async {
      await tester.runAsync(() async {
        await db.changeCloth(await add('Hemd', shot: true), const ClothesCompanion(warmth: Value(2)));
      });
      server.says(pulli);
      await openEditor(tester);
      await tap(tester, fromPhoto);
      await until(tester, () => seen(find.text('Vom Foto: Grün. Stimmt etwas nicht, ändere es.')));
      await tap(tester, save);
      expect((await clothes(tester)).single.warmth, 2);
    });

    testWidgets('stehen Farbe und „Wie schick?“ schon da, gibt es nichts zu fragen', (tester) async {
      final id = (await tester.runAsync(() => add('Hemd', color: 'Blau', shot: true)))!;
      server.says({...pulli, 'formal': 4, 'delicate': true});
      await openEditor(tester);
      await tap(tester, fromPhoto);
      await until(tester, () => seen(find.text('Vom Foto: Schick, empfindlich. Stimmt etwas nicht, ändere es.')));
      await tap(tester, save);
      final c = (await clothes(tester)).single;
      expect((c.id, c.name, c.color, c.formal, c.delicate), (id, 'Hemd', 'Blau', 4, true));
      await openEditor(tester);
      expect(fromPhoto, findsNothing);
    });

    testWidgets('„Wie schick?“ zeigt die Vorlage, gespeichert wird nur die eigene Wahl; ohne Ton ist keiner gewählt', (
      tester,
    ) async {
      await tester.runAsync(() => add('Hemd'));
      await openEditor(tester);
      await tap(tester, find.text('Mehr angeben'));
      bool picked(String word) => tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, word).last).selected;
      expect([for (final word in formalLabels.values) picked(word)], [false, false, false, true, false]);
      expect([for (final word in toneLabels.values) picked(word)], everyElement(isFalse));
      await tap(tester, save);
      expect((await clothes(tester)).single.formal, isNull);
      await openEditor(tester);
      await tap(tester, find.text('Mehr angeben'));
      await tap(tester, find.text('Festlich'));
      await tap(tester, save);
      expect((await clothes(tester)).single.formal, 5);
    });

    testWidgets('ohne Foto kein Knopf, der nichts tut', (tester) async {
      await tester.runAsync(() => add('Hemd'));
      await openEditor(tester);
      await tap(tester, find.text('Mehr angeben'));
      expect([fromPhoto, fromLabel], everyElement(findsNothing));
    });

    Future<void> label(WidgetTester tester) async {
      await openEditor(tester);
      await tap(tester, find.text('Mehr angeben'));
      await tap(tester, find.text('Etikett fotografieren'));
      await release(tester);
      expect(server.asked, isEmpty);
    }

    testWidgets('Etikett: die Wäsche wird gewählt, mit der Bitte zu vergleichen', (tester) async {
      await tester.runAsync(() => add('Hemd'));
      server.says({'care': 'gentle'});
      await label(tester);
      await tap(tester, fromLabel);
      await until(tester, () => seen(find.textContaining('Vom Etikett:')));
      expect(find.text('Vom Etikett: Schonwäsche. Bitte kurz mit dem Etikett vergleichen.'), findsOneWidget);
      expect(server.asked.single.url.path, '/v1/ai/care-label');
      expect(fromLabel, findsNothing);
      await takePicture(tester, 'ki_etikett');
      await tap(tester, save);
      expect((await clothes(tester)).single.care, Care.gentle);
    });

    testWidgets('Etikett: die eigene Angabe bleibt stehen', (tester) async {
      await tester.runAsync(() async {
        await db.changeCloth(await add('Hemd'), const ClothesCompanion(care: Value(Care.c40)));
      });
      server.says({'care': 'c30'});
      await label(tester);
      await tap(tester, fromLabel);
      await until(tester, () => seen(find.textContaining('Auf dem Etikett')));
      expect(find.text('Auf dem Etikett steht wohl: 30 Grad. Deine Angabe bleibt stehen.'), findsOneWidget);
      await tap(tester, save);
      expect((await clothes(tester)).single.care, Care.c40);
    });

    testWidgets('Etikett unlesbar: dasselbe Foto geht nicht noch einmal hinaus', (tester) async {
      await tester.runAsync(() => add('Hemd'));
      server.says({'error': 'ai_unreadable'}, 422);
      await label(tester);
      await tap(tester, fromLabel);
      await until(tester, () => seen(find.textContaining('Das Etikett war nicht sicher zu lesen.')));
      expect(fromLabel, findsNothing);
      expect(server.asked, hasLength(1));
    });

    testWidgets('Etikett nicht sicher zu lesen: nichts wird gewählt', (tester) async {
      await tester.runAsync(() => add('Hemd'));
      server.says({});
      await label(tester);
      await tap(tester, fromLabel);
      const unsure = 'Das Etikett war nicht sicher zu lesen. Wähl die Wäsche oben selbst aus.';
      await until(tester, () => seen(find.text(unsure)));
      await tap(tester, save);
      expect((await clothes(tester)).single.care, isNull);
    });
  });

  group('Was passt zusammen?', () {
    late List<String> ids;
    const why = 'Das ruhige Grau lässt die Streifen wirken.';
    const some = {
      'outfits': [
        {
          'numbers': [1, 2],
          'why': why,
        },
      ],
    };

    // Nummern nach der Reihenfolge des Anlegens: Oberteil, Hose, Schuhe, dann das zweite Oberteil
    setUp(() async {
      ids = [
        await add('Ringelshirt', color: 'Bunt', shot: true),
        await add('Shorts', color: 'lila gepunktet'),
        await add('Sandalen'),
        await add('Hemd'),
      ];
      server.says(some);
    });

    Future<void> ask(WidgetTester tester) async {
      final before = server.asked.length;
      await tap(tester, combine);
      await until(tester, () => server.asked.length > before, 'gefragt');
      await settle(tester);
    }

    testWidgets('von selbst geht nichts raus; nach dem Tipp stehen Outfit und Satz da, auch ohne Server', (
      tester,
    ) async {
      await open(tester);
      expect(find.text('4 neue Sachen, noch nicht kombiniert.'), findsOneWidget);
      expect(server.asked, isEmpty);
      await ask(tester);
      expect(find.text('1 neues Outfit. Es steht oben, sobald Wetter und Anlass passen.'), findsOneWidget);
      expect(find.text('1 Outfit gespeichert.'), findsOneWidget);
      await tap(tester, tiles.first);
      expect(find.text(why), findsOneWidget);

      expect(server.asked.single.url.path, '/v1/ai/outfits');
      expect(server.body['avoid'], isEmpty);
      final pieces = (server.body['pieces']! as List).cast<Map<String, Object?>>();
      expect(
        [
          for (final p in pieces) {...p}..remove('image'),
        ],
        [
          {'number': 1, 'part': 'top', 'name': 'Ringelshirt', 'color': 'Bunt'},
          // eigene Farben nähme der Server nicht an
          {'number': 2, 'part': 'bottom', 'name': 'Shorts'},
          {'number': 3, 'part': 'shoes', 'name': 'Sandalen'},
          {'number': 4, 'part': 'top', 'name': 'Hemd'},
        ],
      );
      expect([for (final p in pieces) p.containsKey('image')], [true, false, false, false]);
      final sent = latin1.decode(base64Decode(pieces.first['image']! as String));
      expect([
        for (final trace in ['Exif', place, taken]) sent.contains(trace),
      ], everyElement(isFalse));

      await open(tester, withServer: false);
      expect(find.text('1 Outfit gespeichert.'), findsOneWidget);
      expect(combine, findsNothing);
      await tap(tester, tiles.first);
      expect(find.text(why), findsOneWidget);
    });

    testWidgets('eine Sache später dazu: nur sie zählt als neu', (tester) async {
      await tester.runAsync(() => db.keepMatches(ids, const []));
      await open(tester);
      expect(find.text('Alle Sachen sind schon kombiniert.'), findsOneWidget);
      await tester.runAsync(() => add('Jeans'));
      await settle(tester);
      expect(find.text('1 neue Sache, noch nicht kombiniert.'), findsOneWidget);
      await tester.runAsync(() => add('T-Shirt'));
      await settle(tester);
      expect(find.text('2 neue Sachen, noch nicht kombiniert.'), findsOneWidget);
    });

    testWidgets('„Passt nicht“: weg mit Rückgängig, und beim nächsten Mal Gegenbeispiel', (tester) async {
      await open(tester);
      await ask(tester);
      final striped = find.text('Ringelshirt, Shorts');
      await tap(tester, striped);
      await tap(tester, find.text('Passt nicht'));
      expect(striped, findsNothing);
      expect(find.text(matchGone), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      expect(striped, findsOneWidget);

      await tap(tester, striped);
      await tap(tester, find.text('Passt nicht'));
      server.says(some);
      await ask(tester);
      expect(server.body['avoid'], [
        [1, 2],
      ]);
      // dieselbe Kombination kommt nicht noch einmal
      expect(find.text('Diesmal war nichts Neues dabei.'), findsOneWidget);
      expect(striped, findsNothing);
      await open(tester);
      expect(striped, findsNothing);
    });

    testWidgets('als Gegenbeispiel geht nur mit, was auch „Heute“ ausblendet', (tester) async {
      await tester.runAsync(() async {
        final [shirt, shorts, sandals, plain] = ids;
        final (sneakers, dress, old) = (await add('Sneaker'), await add('Kleid'), await add('Halbschuhe'));
        await db.changeCloth(sneakers, const ClothesCompanion(occasions: Value(0)));
        await db.refuseOutfit([plain, shorts, old]);
        await db.dropCloth(old);
        await db.refuseOutfit([dress, sandals]);
        for (final shoes in [sandals, sneakers]) {
          final now = DateTime.now();
          await db
              .into(db.clothMatches)
              .insert(
                ClothMatchesCompanion.insert(
                  id: newId(),
                  pieces: jsonEncode([shirt, shorts, shoes]),
                  why: '',
                  refused: const Value(true),
                  updatedAt: now,
                ),
              );
        }
      });
      await open(tester);
      await ask(tester);
      final names = {for (final p in (server.body['pieces']! as List).cast<Map>()) p['number']: p['name']};
      expect(names.values, isNot(contains('Sneaker')));
      expect(
        [
          for (final combo in (server.body['avoid']! as List).cast<List>()) {for (final n in combo) names[n]},
        ],
        unorderedEquals([
          {'Ringelshirt', 'Shorts'},
          {'Kleid', 'Sandalen'},
        ]),
      );
    });

    testWidgets('getauscht gilt der Satz nicht mehr', (tester) async {
      await tester.runAsync(() => db.keepMatches(ids, [(ids: ids.sublist(0, 3), why: why, style: 8)]));
      await open(tester);
      expect(find.text('Passt: 8\u00a0von\u00a010'), findsOneWidget);
      await tap(tester, tiles.first);
      await tap(tester, find.text('Tauschen'));
      expect(find.text(why), findsOneWidget);
      await tap(tester, find.byTooltip('Nächstes Oberteil'));
      expect(find.text(why), findsNothing);
      await tap(tester, find.byTooltip('Voriges Oberteil'));
      expect(find.text(why), findsOneWidget);
    });

    testWidgets('kalt: das Outfit passt nicht zum Wetter, die Regel wählt', (tester) async {
      await tester.runAsync(() async {
        await db.keepMatches(ids, [(ids: ids.sublist(0, 2), why: why, style: null)]);
        await add('Wollpullover');
      });
      await open(tester, sky: (max: 2, min: -3, rain: false));
      expect(tiles, findsWidgets);
      await tap(tester, tiles.first);
      expect(find.text(why), findsNothing);
    });

    testWidgets('gespeicherte: dieselben Kacheln, „Passt nicht“ im Blatt mit Rückgängig, zuletzt leer', (tester) async {
      await tester.runAsync(() => db.keepMatches(ids, [(ids: ids.sublist(0, 2), why: why, style: 8)]));
      await open(tester);
      await tap(tester, find.text('Outfits ansehen'));
      expect(find.text('Ringelshirt, Shorts'), findsOneWidget);
      expect(find.text('Passt: 8\u00a0von\u00a010'), findsOneWidget);
      await tap(tester, tiles);
      expect(find.text(why), findsOneWidget);
      await tap(tester, find.text('Passt nicht'));
      expect(find.text('Gerade ist kein Outfit gespeichert.'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      expect(find.text('Ringelshirt, Shorts'), findsOneWidget);
    });

    testWidgets('von 12 Outfits werden nur die gebaut, die zu sehen sind', (tester) async {
      await tester.runAsync(() async {
        final more = [for (var i = 0; i < 11; i++) await add('Shirt $i')];
        await db.keepMatches(ids, [
          for (final top in [ids.first, ...more]) (ids: [top, ids[1]], why: why, style: 7),
        ]);
      });
      await open(tester, height: 4600);
      await tester.ensureVisible(find.text('Outfits ansehen'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Outfits ansehen'));
      await tester.pump();
      tester.view.physicalSize = const Size(360, 800);
      await settle(tester);
      expect(tiles.evaluate().length, inInclusiveRange(2, 10));
    });

    testWidgets('in der Liste scheitert „Passt nicht“: ein Satz, das Outfit bleibt', (tester) async {
      await tester.runAsync(() => db.keepMatches(ids, [(ids: ids.sublist(0, 2), why: why, style: null)]));
      await open(tester);
      await tap(tester, find.text('Outfits ansehen'));
      await tester.runAsync(
        () => db.customStatement(
          "CREATE TRIGGER voll BEFORE UPDATE ON cloth_matches BEGIN SELECT RAISE(ABORT, 'voll'); END",
        ),
      );
      await tap(tester, tiles);
      await tap(tester, find.text('Passt nicht'));
      expect(find.text(notSaved), findsOneWidget);
      expect(find.text('Ringelshirt, Shorts'), findsOneWidget);
    });

    testWidgets('ein Teil ist weggegeben: sein Outfit steht nirgends mehr', (tester) async {
      await tester.runAsync(() async {
        await db.keepMatches(ids, [(ids: ids.sublist(0, 2), why: why, style: null)]);
        await db.dropCloth(ids.first);
      });
      await open(tester);
      expect(find.textContaining('Ringelshirt'), findsNothing);
      expect(find.text('Outfits ansehen'), findsNothing);
    });

    testWidgets('eine Nummer, die es nicht gibt, fällt weg', (tester) async {
      server.says({
        'outfits': [
          {
            'numbers': [1, 9],
            'why': 'Nein.',
          },
          {
            'numbers': [4, 2],
            'why': 'Ja.',
          },
        ],
      });
      await open(tester);
      await ask(tester);
      final kept = await read(tester, db.liveMatches);
      expect(matchPieces(kept.single), [ids[3], ids[1]]);
    });

    testWidgets('lässt es sich nicht speichern, sagt ein Satz das, und alle gelten weiter als neu', (tester) async {
      await tester.runAsync(
        () => db.customStatement(
          "CREATE TRIGGER voll BEFORE INSERT ON cloth_matches BEGIN SELECT RAISE(ABORT, 'voll'); END",
        ),
      );
      await open(tester);
      await ask(tester);
      expect(find.text(notSaved), findsOneWidget);
      expect(find.text('4 neue Sachen, noch nicht kombiniert.'), findsOneWidget);
    });

    for (final MapEntry(key: name, value: (answer, text)) in {
      ...hitches,
      'ai_unreadable': (
        () => AiServer.reply({'error': 'ai_unreadable'}, 422),
        'Daraus ließ sich nichts zusammenstellen.',
      ),
    }.entries) {
      testWidgets('$name: ein Satz, die Outfits stehen weiter da', (tester) async {
        server.answer = answer;
        await open(tester);
        await ask(tester);
        await until(tester, () => seen(find.text('$text $anyway')), text);
        expect(combine, findsOneWidget);
        expect(tiles, findsWidgets);
        expect(await read(tester, db.askedClothes), isEmpty);
      });
    }

    testWidgets('Warten: ein Satz, Abbrechen gilt sofort, ein Doppeltipp fragt einmal', (tester) async {
      final held = Completer<http.Response>();
      server.answer = () => held.future;
      await open(tester);
      await tester.ensureVisible(combine);
      await tester.tap(combine);
      await tester.tap(combine, warnIfMissed: false);
      await until(tester, () => server.asked.isNotEmpty);
      expect(server.asked, hasLength(1));
      expect(find.text(combining), findsOneWidget);
      await takePicture(tester, 'ki_warten');
      await tap(tester, stop);
      held.complete(AiServer.reply(some));
      await settle(tester);
      expect(find.text(combining), findsNothing);
      expect(await read(tester, db.liveMatches), isEmpty);
    });

    testWidgets('beim Warten scrollen bricht nicht ab, die Antwort wird gespeichert', (tester) async {
      final held = Completer<http.Response>();
      server.answer = () => held.future;
      await open(tester, height: 640);
      await tester.scrollUntilVisible(combine, 200, scrollable: find.byType(Scrollable).first);
      await ask(tester);
      await awayAndBack(tester, find.text(combining), up: true);
      await tester.scrollUntilVisible(find.text('Von Claude'), 200, scrollable: find.byType(Scrollable).first);
      expect(find.text(combining), findsOneWidget);
      held.complete(AiServer.reply(some));
      await until(tester, () => !seen(find.text(combining)));
      expect(await read(tester, db.liveMatches), hasLength(1));
      await tester.scrollUntilVisible(combine, 200, scrollable: find.byType(Scrollable).first);
      expect(find.text('1 neues Outfit. Es steht oben, sobald Wetter und Anlass passen.'), findsOneWidget);
      expect(server.asked, hasLength(1));
    });

    testWidgets('beim Warten in eine andere Ansicht: die Frage läuft weiter', (tester) async {
      final held = Completer<http.Response>();
      server.answer = () => held.future;
      await open(tester);
      await ask(tester);
      for (final view in ['Sachen', 'Wäsche']) {
        await show(tester, view);
        expect(find.text(combining), findsNothing);
      }
      held.complete(AiServer.reply(some));
      await settle(tester);
      expect(await read(tester, db.liveMatches), hasLength(1));
      await show(tester, 'Heute');
      expect(find.text('1 neues Outfit. Es steht oben, sobald Wetter und Anlass passen.'), findsOneWidget);
      expect(server.asked, hasLength(1));
    });

    testWidgets('scheitert beim Warten das Laden der Seite, geht die Frage weiter', (tester) async {
      final held = Completer<http.Response>();
      server.answer = () => held.future;
      await open(tester);
      await ask(tester);
      await tester.runAsync(() async {
        await db.customStatement('ALTER TABLE clothes_log RENAME TO weg');
        db.notifyUpdates({TableUpdate.onTable(db.clothes)});
      });
      await until(tester, () => seen(find.text('Noch mal versuchen')));
      expect(find.text(combining), findsOneWidget);
      await tester.runAsync(() => db.customStatement('ALTER TABLE weg RENAME TO clothes_log'));
      held.complete(AiServer.reply(some));
      await until(tester, () => !seen(find.text(combining)));
      expect(await read(tester, db.liveMatches), hasLength(1));
      expect(server.asked, hasLength(1));
    });

    testWidgets('vor dem ersten Mal steht da, was verschickt wird', (tester) async {
      await tester.runAsync(() => db.customStatement('DELETE FROM hints_dismissed'));
      await open(tester);
      await tap(tester, combine);
      expect(find.textContaining('Bis zu 40 Sachen'), findsOneWidget);
      await takePicture(tester, 'ki_hinweis_outfits');
      await tester.tapAt(const Offset(180, 20));
      await settle(tester);
      expect(server.asked, isEmpty);
      await tap(tester, combine);
      await tap(tester, find.text('Weiter'));
      await until(tester, () => server.asked.isNotEmpty);
    });

    testWidgets('fehlt die Fotodatei, geht die Sache ohne Foto mit', (tester) async {
      for (final path in files()) {
        File('${dir.path}/$path').deleteSync();
      }
      await open(tester);
      await ask(tester);
      expect((server.body['pieces']! as List).first, isNot(contains('image')));
    });
  });

  group('Claude fragen', () {
    late List<String> ids;
    const why = 'Das ruhige Grau lässt die Streifen wirken.';
    const verdict = {'style': 6, 'why': 'Fürs Büro etwas zu entspannt.'};
    final check = find.widgetWithText(OutlinedButton, 'Claude fragen');
    final keep = find.text('Behalten');
    final refuse = find.widgetWithText(TextButton, 'Passt nicht');

    setUp(() async {
      ids = [
        await add('Ringelshirt', color: 'Bunt', shot: true),
        await add('Shorts'),
        await add('Sandalen'),
        await add('Hemd'),
      ];
      server.says(verdict);
    });

    Future<void> ask(WidgetTester tester) async {
      final before = server.asked.length;
      await tap(tester, check);
      await until(tester, () => server.asked.length > before, 'gefragt');
      await settle(tester);
    }

    Future<void> openSheet(WidgetTester tester) => tap(tester, find.text('Ringelshirt, Shorts'));
    Future<void> close(WidgetTester tester) async {
      await tester.tapAt(const Offset(180, 10));
      await settle(tester);
    }

    testWidgets('die Note steht gleich da und nennt, was Claude beurteilt hat', (tester) async {
      await tester.runAsync(() => db.keepMatches(ids, [(ids: ids.sublist(0, 2), why: why, style: 8)]));
      await open(tester);
      expect(find.text(fitText(8)), findsOneWidget);
      await openSheet(tester);
      expect(find.text(styleText(8, ['Ringelshirt', 'Shorts'])), findsOneWidget);
      expect(find.text(why), findsOneWidget);
      expect(check, findsNothing);
      await close(tester);
      await tester.runAsync(() => db.keepMatches(ids, [(ids: ids.sublist(0, 3), why: 'Zu dritt.', style: 9)]));
      await settle(tester);
      await openSheet(tester);
      expect(find.text(styleText(9)), findsOneWidget);
      await close(tester);
      await tap(tester, find.text('Outfits ansehen'));
      expect(tester.getTopLeft(find.text(fitText(9))).dx, lessThan(tester.getTopLeft(find.text(fitText(8))).dx));
    });

    testWidgets('von selbst geht nichts raus; gefragt wird nach genau diesen Teilen und dem Anlass', (tester) async {
      await open(tester);
      await tap(tester, find.text('Büro'));
      await tap(tester, find.text('Locker'));
      expect(server.asked, isEmpty);
      await tap(tester, find.text('Alltag'));
      await openSheet(tester);
      expect(server.asked, isEmpty);
      await ask(tester);
      expect(server.asked.single.url.path, '/v1/ai/outfit-check');
      expect(server.body.keys, ['pieces', 'occasion']);
      expect(server.body['occasion'], 'everyday');
      final pieces = (server.body['pieces']! as List).cast<Map<String, Object?>>();
      expect([for (final p in pieces) p['name']], ['Ringelshirt', 'Shorts', 'Sandalen']);
      expect([for (final p in pieces) p['number']], [1, 2, 3]);
      final sent = latin1.decode(base64Decode(pieces.first['image']! as String));
      expect([
        for (final trace in ['Exif', place, taken]) sent.contains(trace),
      ], everyElement(isFalse));
      expect(find.text(styleText(6)), findsOneWidget);
      expect(find.text('Fürs Büro etwas zu entspannt.'), findsOneWidget);
      expect(check, findsNothing);
      expect(await read(tester, db.liveMatches), isEmpty);
    });

    testWidgets('„Behalten“ speichert, mit Rückgängig; „Passt nicht“ und neu fragen hebt es wieder auf', (
      tester,
    ) async {
      await open(tester);
      await openSheet(tester);
      await ask(tester);
      await tap(tester, keep);
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('Outfit gespeichert.'), findsOneWidget);
      expect(await read(tester, db.liveMatches), hasLength(1));
      await tap(tester, find.text('Rückgängig'));
      expect(await read(tester, db.liveMatches), isEmpty);
      // die Antwort hält die Seite, noch einmal gefragt wird nicht
      await openSheet(tester);
      expect(find.text(styleText(6)), findsOneWidget);
      await tap(tester, keep);
      final m = (await read(tester, db.liveMatches)).single;
      expect(matchPieces(m), ids.sublist(0, 3));
      expect((m.style, m.why), (6, verdict['why']));
      await openSheet(tester);
      expect([keep, check], everyElement(findsNothing));
      expect(server.asked, hasLength(1));

      await tap(tester, refuse);
      expect(find.text('Ringelshirt, Shorts'), findsNothing);
      await tap(tester, find.text('Selbst kombinieren'));
      await ask(tester);
      await tap(tester, keep);
      final again = (await read(tester, db.liveMatches)).single;
      expect((again.id, again.refused), (m.id, false));
    });

    testWidgets('„Passt nicht“ und „Rückgängig“: die bezahlte Note steht wieder da', (tester) async {
      await open(tester);
      await openSheet(tester);
      await ask(tester);
      await tap(tester, refuse);
      expect(find.text('Ringelshirt, Shorts'), findsNothing);
      await tap(tester, find.text('Rückgängig'));
      expect(find.text(fitText(6)), findsOneWidget);
      await openSheet(tester);
      expect(find.text(verdict['why']! as String), findsOneWidget);
      expect(check, findsNothing);
      expect(server.asked, hasLength(1));
    });

    testWidgets('eine Note hebt kein „Passt nicht“ mit anderen Schuhen auf', (tester) async {
      await tester.runAsync(() async {
        await db.refuseOutfit(ids.sublist(0, 2));
        await db.keepMatches(ids, [(ids: ids.sublist(0, 3), why: why, style: null)]);
      });
      await open(tester);
      await tap(tester, find.text('Outfits ansehen'));
      await openSheet(tester);
      await ask(tester);
      expect(
        {for (final m in await read(tester, db.liveMatches)) matchPieces(m).length: (m.style, m.refused)},
        {2: (null, true), 3: (6, false)},
      );
    });

    testWidgets('ein altes Outfit ohne Note: Satz ohne Zahl, nach dem Fragen gleich gespeichert', (tester) async {
      await tester.runAsync(() => db.keepMatches(ids, [(ids: ids.sublist(0, 3), why: why, style: null)]));
      await open(tester);
      await openSheet(tester);
      expect(find.text(why), findsOneWidget);
      expect(find.textContaining('Passt zusammen'), findsNothing);
      await ask(tester);
      expect(find.text(styleText(6)), findsOneWidget);
      expect(find.text(why), findsNothing);
      expect(keep, findsNothing);
      expect((await read(tester, db.liveMatches)).single.style, 6);
    });

    testWidgets('ein selbst gespeichertes bekommt die Note erst mit „Behalten“', (tester) async {
      await tester.runAsync(() => db.keepOutfit(ids.sublist(0, 3)));
      await open(tester);
      expect(find.text('Selbst gespeichert'), findsOneWidget);
      await openSheet(tester);
      await ask(tester);
      expect((await read(tester, db.liveMatches)).single.style, isNull);
      await tap(tester, keep);
      expect((await read(tester, db.liveMatches)).single.style, 6);
    });

    testWidgets('getauscht gilt es nicht mehr, zurückgetauscht wieder, ohne neue Frage', (tester) async {
      await open(tester);
      await openSheet(tester);
      await ask(tester);
      await tap(tester, find.text('Tauschen'));
      expect(find.text(styleText(6)), findsOneWidget);
      await tap(tester, find.byTooltip('Nächstes Oberteil'));
      expect(find.text(styleText(6)), findsNothing);
      expect(check, findsOneWidget);
      await tap(tester, find.byTooltip('Voriges Oberteil'));
      expect(find.text(styleText(6)), findsOneWidget);
      expect(server.asked, hasLength(1));
    });

    testWidgets('gefragt unter den Reihen: die Antwort gilt auch auf der Seite', (tester) async {
      await open(tester);
      await tap(tester, find.text('Selbst kombinieren'));
      await ask(tester);
      expect(find.text(styleText(6)), findsOneWidget);
      await tester.pageBack();
      await settle(tester);
      expect(find.text(fitText(6)), findsOneWidget);
      await openSheet(tester);
      expect(find.text(styleText(6)), findsOneWidget);
      expect(check, findsNothing);
    });

    testWidgets('solange gefragt ist, geht das Blatt nicht zu, der Ausweg ist „Abbrechen“', (tester) async {
      final held = Completer<http.Response>();
      server.answer = () => held.future;
      await open(tester);
      await openSheet(tester);
      await ask(tester);
      expect(find.text(judging), findsOneWidget);
      await takePicture(tester, 'ki_urteil_warten');
      final sheet = find.byType(BottomSheet);
      final where = tester.getTopLeft(sheet);
      // daneben tippen, Zurück, am Griff ziehen, Knöpfe
      await close(tester);
      expect(sheet, findsOneWidget);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(sheet, findsOneWidget);
      await tester.flingFrom(where + const Offset(180, 20), const Offset(0, 500), 2000);
      await settle(tester);
      expect(tester.getTopLeft(sheet), where);
      expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Habe ich an')).onPressed, isNull);

      await tap(tester, stop);
      held.complete(AiServer.reply(verdict));
      await settle(tester);
      expect(find.textContaining('Passt zusammen'), findsNothing);
      await tester.flingFrom(tester.getTopLeft(sheet) + const Offset(180, 20), const Offset(0, 500), 2000);
      await settle(tester);
      expect(sheet, findsNothing);
    });

    testWidgets('unter den Reihen steht beim Fragen alles still', (tester) async {
      final held = Completer<http.Response>();
      server.answer = () => held.future;
      await open(tester);
      await tap(tester, find.text('Selbst kombinieren'));
      await ask(tester);
      await tester.tap(find.byTooltip('Nächstes Oberteil'));
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.byType(CombineScreen), findsOneWidget);
      held.complete(AiServer.reply(verdict));
      await until(tester, () => seen(find.text(styleText(6))));
      expect(server.asked, hasLength(1));
    });

    testWidgets('ohne Hose gibt es kein „Behalten“', (tester) async {
      await tester.runAsync(() => db.dropCloth(ids[1]));
      await open(tester);
      await tap(tester, tiles.first);
      await ask(tester);
      expect(find.text(styleText(6)), findsOneWidget);
      expect(keep, findsNothing);
    });

    for (final MapEntry(key: name, value: (answer, text)) in {
      ...hitches,
      'alter Server': (() => AiServer.reply({'error': 'not_found'}, 404), 'Das geht gerade nicht.'),
      'ai_unreadable': (() => AiServer.reply({'error': 'ai_unreadable'}, 422), 'Dazu kam keine brauchbare Antwort.'),
      'ohne Note': (() => AiServer.reply({'why': 'Ja.'}), 'Dein Server antwortet gerade nicht richtig.'),
    }.entries) {
      testWidgets('$name: ein Satz, das Outfit bleibt', (tester) async {
        server.answer = answer;
        await open(tester);
        await openSheet(tester);
        await ask(tester);
        await until(tester, () => seen(find.text('$text Anziehen kannst du es auch so.')), text);
        expect(check, findsOneWidget);
        expect(find.text('Habe ich an'), findsOneWidget);
      });
    }

    testWidgets('vor dem ersten Mal steht da, was verschickt wird, auch der Anlass', (tester) async {
      await tester.runAsync(() => db.customStatement("DELETE FROM hints_dismissed WHERE what = 'cloth-check-told'"));
      await open(tester);
      await openSheet(tester);
      await tap(tester, check);
      expect(find.textContaining('Dazu kommt der Anlass, den du gewählt hast'), findsOneWidget);
      await takePicture(tester, 'ki_hinweis_urteil');
      await close(tester);
      expect(server.asked, isEmpty);
      await tap(tester, check);
      await tap(tester, find.text('Weiter'));
      await until(tester, () => server.asked.isNotEmpty);
    });
  });

  group('Mehrere fotografieren', () {
    final many = find.widgetWithText(OutlinedButton, 'Mehrere fotografieren');
    final all = find.widgetWithText(OutlinedButton, 'Alle vom Foto ausfüllen');
    final again = find.widgetWithText(TextButton, 'Vom Foto ausfüllen');

    Future<void> ready(WidgetTester tester) => until(
      tester,
      () => seen(find.byType(Shutter)) && tester.widget<Shutter>(find.byType(Shutter)).onPressed != null,
    );

    Future<void> shoot(WidgetTester tester, int count) async {
      if (!seen(many)) await tap(tester, find.text('Sache'));
      await tap(tester, many);
      for (var i = 1; i <= count; i++) {
        await ready(tester);
        await tester.tap(find.byType(Shutter));
        if (i < 10) await until(tester, () => seen(find.text('$i von 10')));
      }
      if (count < 10) await tap(tester, find.text('Fertig'));
      await until(tester, () => !seen(find.byType(Shutter)), 'Kamera zu');
      await settle(tester);
    }

    testWidgets('jedes Foto ist gleich eine Sache, danach füllt Claude eine nach der anderen', (tester) async {
      final held = Completer<http.Response>();
      server.answer = () =>
          server.asked.length == 1 ? AiServer.reply({...pulli, 'formal': 3, 'delicate': true}) : held.future;
      await open(tester);
      await shoot(tester, 3);
      await until(tester, () => server.asked.length == 2);
      await settle(tester);
      expect(server.asked.map((r) => r.url.path), everyElement('/v1/ai/garment'));
      expect(find.text('Kriegich schaut sich Foto 2 von 3 an …'), findsOneWidget);
      expect(find.text('Darüber, Grün, Warm'), findsOneWidget);
      expect(find.text('Neue Sache'), findsNWidgets(2));
      final [first, second, third] = await clothes(tester);
      expect(
        (first.name, first.part, first.color, first.tone, first.occasions, first.formal, first.delicate),
        ('Grüner Wollpullover', ClothPart.layer, 'Grün', Tone.color, 3, 3, true),
      );
      expect(
        [
          for (final c in [second, third]) (c.name, c.occasions),
        ],
        [('Neue Sache', 0), ('Neue Sache', 0)],
      );

      await tap(tester, stop);
      held.complete(AiServer.reply(pulli));
      await settle(tester);
      expect((await clothes(tester))[1].name, 'Neue Sache');
      expect(all, findsOneWidget);
      server.says({'name': 'Jeans', 'part': 'bottom'});
      await tap(tester, all);
      await until(tester, () => seen(find.text('2 Sachen sind eingetragen.')));
      expect([for (final c in await clothes(tester)) c.name], ['Grüner Wollpullover', 'Jeans', 'Jeans']);
      expect(all, findsNothing);
    });

    testWidgets('was nicht erkannt wurde, bleibt auch nach dem Neuöffnen stehen und lässt sich selbst ausfüllen', (
      tester,
    ) async {
      server.answer = () => AiServer.reply({'error': 'ai_unreadable'}, 422);
      await open(tester);
      await shoot(tester, 1);
      await until(
        tester,
        () => seen(find.text('Ein Foto war nicht zu erkennen, die Sache kannst du selbst ausfüllen.')),
      );
      await open(tester);
      await show(tester, 'Sachen');
      expect(find.text('Neu fotografiert'), findsOneWidget);
      expect(again, findsOneWidget);
      expect(find.text('Oberteile'), findsNothing);
      await tap(tester, find.bySemanticsLabel('Neue Sache, Foto 1 ändern'));
      expect(typed(tester, 'Name'), '');
      await tester.enterText(field('Name'), 'Jeans');
      await tap(tester, find.text('Hose oder Rock'));
      await tap(tester, save);
      final jeans = (await clothes(tester)).single;
      expect((jeans.name, jeans.part, jeans.wears, jeans.occasions), ('Jeans', ClothPart.bottom, 5, 3));
      expect(find.text('Neu fotografiert'), findsNothing);
    });

    testWidgets('sind die Anfragen für heute verbraucht, hört es auf und sagt es', (tester) async {
      server.answer = () => AiServer.reply({'error': 'ai_limit'}, 429);
      await open(tester);
      await shoot(tester, 3);
      const spent = 'Für heute sind alle Anfragen an die KI verbraucht. Nach Mitternacht geht es wieder.';
      await until(tester, () => seen(find.text('$spent Die Fotos bleiben hier stehen.')));
      expect(server.asked, hasLength(1));
      expect(all, findsOneWidget);
      expect(again, findsNothing);
    });

    testWidgets('nach zehn geht die Kamera von selbst zu', (tester) async {
      server.answer = () => AiServer.reply({'error': 'ai_off'}, 503);
      await open(tester);
      await shoot(tester, 10);
      expect(await clothes(tester), hasLength(10));
    });

    testWidgets('von Hand geändert, während sie wartet: keine Frage mehr dafür', (tester) async {
      final held = Completer<http.Response>();
      server.answer = () => held.future;
      await open(tester);
      await shoot(tester, 2);
      await until(tester, () => server.asked.length == 1);
      await tap(tester, find.bySemanticsLabel('Neue Sache, Foto 2 ändern'));
      await tester.enterText(field('Name'), 'Hemd');
      await tap(tester, save);
      held.complete(AiServer.reply(pulli));
      await until(tester, () => seen(find.text('1 Sache ist eingetragen.')));
      expect(server.asked, hasLength(1));
      expect([for (final c in await clothes(tester)) c.name], ['Grüner Wollpullover', 'Hemd']);
    });

    testWidgets('lässt sich ein Foto nicht eintragen, bleibt keine Datei liegen', (tester) async {
      await open(tester);
      await tester.runAsync(
        () => db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON clothes BEGIN SELECT RAISE(ABORT, 'voll'); END"),
      );
      await tap(tester, find.text('Sache'));
      await tap(tester, many);
      await ready(tester);
      await tester.tap(find.byType(Shutter));
      await until(tester, () => seen(find.text('Das Foto ließ sich nicht speichern. Versuch es noch mal.')));
      expect(files(), isEmpty);
    });
  });

  group('kein toter Knopf', () {
    for (final (name, setUp) in [('ohne Server gebaut', false), ('nicht angemeldet', true)]) {
      testWidgets('$name: alles wie bisher', (tester) async {
        await tester.runAsync(() async {
          await add('Hemd', shot: true);
          await add('Shorts');
        });
        if (setUp) store.entries.remove('sync_refresh');
        await open(tester, withServer: setUp);
        expect([find.text('Von Claude'), find.text('Gespeichert'), combine], everyElement(findsNothing));
        await tap(tester, tiles);
        expect(find.text('Claude fragen'), findsNothing);
        await tester.tapAt(const Offset(180, 10));
        await settle(tester);
        await tap(tester, find.text('Selbst kombinieren'));
        expect(find.text('Claude fragen'), findsNothing);
        await tester.pageBack();
        await settle(tester);
        await show(tester, 'Sachen');
        await tap(tester, find.text('Sache'));
        expect(withPhoto, findsNothing);
        await openEditor(tester, withServer: false);
        expect(fromPhoto, findsNothing);
        expect(server.asked, isEmpty);
      });
    }

    testWidgets('nur Oberteile: daraus gibt es nichts zu kombinieren', (tester) async {
      await tester.runAsync(() => add('Hemd'));
      await open(tester);
      expect([find.text('Von Claude'), combine], everyElement(findsNothing));
    });
  });

  for (final (name, look, scale) in [
    ('hell', Brightness.light, 1.0),
    ('dunkel', Brightness.dark, 1.0),
    ('200', Brightness.light, 2.0),
  ]) {
    testWidgets('Bilder, Tippflächen und Kontrast, $name', (tester) async {
      final handle = tester.ensureSemantics();
      Future<void> check(String what) async {
        await takePicture(tester, 'ki_${what}_$name');
        expect(tester.takeException(), isNull, reason: what);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await expectLater(tester, meetsGuideline(bigText));
      }

      await tester.runAsync(() async {
        final ids = [
          await add('Ringelshirt mit langen Ärmeln', shot: true),
          await add('Shorts'),
          await add('Sandalen'),
          await add('Hemd'),
        ];
        await db.keepMatches(ids.sublist(0, 3), [
          (
            ids: ids.sublist(0, 3),
            why: 'Das ruhige Grau lässt die Streifen wirken, und die Sandalen halten es leicht.',
            style: 8,
          ),
          (ids: [ids[3], ids[1]], why: 'Beides ist schlicht.', style: null),
        ]);
      });
      final height = scale == 1 ? 2800.0 : 6400.0;
      await open(tester, look: look, scale: scale, height: height);
      await check('seite');
      await tap(tester, find.text('Outfits ansehen'));
      await check('liste');
      await open(tester, look: look, scale: scale, height: height);
      await tap(tester, find.text('Büro'));
      await tap(tester, find.text('Locker'));
      await tap(tester, tiles.first);
      server.says({'style': 6, 'why': 'Die Farben passen gut zusammen, fürs Büro sind die Shorts etwas zu entspannt.'});
      await tap(tester, find.widgetWithText(OutlinedButton, 'Claude fragen'));
      await until(tester, () => seen(find.text(styleText(6))));
      await check('urteil');
      await open(tester, look: look, scale: scale, height: height);
      server.says(pulli);
      await show(tester, 'Sachen');
      await tap(tester, find.text('Sache'));
      // ein gesperrtes „Anlegen“ darf blass sein
      await tester.enterText(find.byType(TextField), 'Weste');
      await tester.pumpAndSettle();
      await check('neu');
      await shootNew(tester);
      await check('editor');
      await tester.runAsync(() async {
        for (var i = 0; i < 3; i++) {
          await db.addCloth(shotCloth(await PhotoFiles(dir).save(clothPhotos, photo), today: day));
        }
      });
      await open(tester, look: look, scale: scale, height: height);
      await show(tester, 'Sachen');
      await check('fotografiert');
      handle.dispose();
    });
  }
}
